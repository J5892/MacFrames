// Pictures of one window. ScreenCaptureKit sends one only when the window has changed.
import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

/// Requests to macOS's capture service that it hasn't answered. The app waits for them before it quits: the
/// service (replayd, on macOS 15.3) looks up who asked, and crashes when that app is gone. Then every
/// app's capture on the Mac ends.
enum Asking {
    private static let lock = NSLock()
    private static var open = 0

    static func about<T>(_ request: () async throws -> T) async rethrows -> T {
        lock.withLock { open += 1 }
        defer { lock.withLock { open -= 1 } }
        return try await request()
    }

    /// At most a second: some are never answered.
    static func finish() {
        usleep(50_000)  // (what was just stopped has yet to ask for that)
        for _ in 0..<95 where lock.withLock({ open > 0 }) { usleep(10_000) }
    }
}

protocol Source: AnyObject {
    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws
    func follow(_ popups: [Placed]) async
    func lid(_ picture: CIImage?)
    func cursor(_ on: Bool)
    func stop()
}

/// The window's own capture never changes: menus, pop-ups and bubbles over it, which are windows of
/// their own, are captured by themselves and drawn onto its picture. (Capturing the window's part of the
/// display with them in it needs no drawing, but each change to that and back showed as a blink.)
final class WindowCapture: NSObject, Source, SCStreamOutput, SCStreamDelegate {
    private let window: WindowInfo
    private let queue: DispatchQueue
    private let onImage: (CVPixelBuffer) -> Void
    private let onEnd: (String) -> Void
    private var stream: SCStream?, settings: SCStreamConfiguration?
    private let top: Double                                                  // what the strip on top of it takes, in points
    private var size = (width: 0, height: 0, fps: 60), part = CGSize.zero   // the picture, and the part of the window in it
    // On `queue`: the window's last picture, and what lies over it, front to back.
    private var base: CVPixelBuffer?, over: [Popup] = [], stopped = false, looks = 0, pointed = true, strip: CIImage?
    private var pool: CVPixelBufferPool?, transfer: VTPixelTransferSession?
    private lazy var drawing = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// onImage and onEnd run on `queue`.
    init(_ window: WindowInfo, top: Double, queue: DispatchQueue, onImage: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping (String) -> Void) {
        self.window = window; self.top = top; self.queue = queue; self.onImage = onImage; self.onEnd = onEnd
    }

    private static func content() async throws -> SCShareableContent {
        try await Asking.about { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
    }

    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw WireError("allow Screen Recording for MacFrames on the Mac") }
        guard let target = try await Self.content().windows.first(where: { $0.windowID == window.id }) else {
            throw WireError("The selected window has closed")
        }
        size = (width, height, fps); part = CGSize(width: shown.width, height: shown.height - top)
        let c = Self.config(width, height, fps)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.sourceRect = CGRect(origin: .zero, size: part)
        if top > 0 {
            let above = (top * Double(width) / part.width).rounded()
            c.destinationRect = CGRect(x: 0, y: above, width: Double(width), height: Double(height) - above)
        }
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: c, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream; settings = c
        try await Asking.about { try await stream.startCapture() }
    }

    fileprivate static func config(_ width: Int, _ height: Int, _ fps: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = width; c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.colorSpaceName = CGColorSpace.sRGB
        c.queueDepth = 6
        c.showsCursor = true   // (see cursor())
        c.scalesToFit = true
        c.captureResolution = .best      // a Retina window is scaled down from its full pixels
        c.ignoreShadowsSingleWindow = true
        c.ignoreGlobalClipSingleWindow = true  // the part past the display's edge too
        c.includeChildWindows = false    // (one past the window's edge would shift the whole picture)
        return c
    }

    /// The strip's picture, as wide as the stream. On `queue`.
    func lid(_ picture: CIImage?) { strip = picture; redraw() }

    func follow(_ popups: [Placed]) async {
        let (had, look) = queue.sync { looks += 1; return (over, looks) }
        guard !popups.isEmpty || !had.isEmpty, part.width > 0 else { return }
        let scale = Double(size.width) / part.width
        let new = popups.filter { p in !had.contains { $0.id == p.window.id } }
        let windows = new.isEmpty ? [] : (try? await Self.content().windows) ?? []
        var next: [Popup] = []
        for p in popups {
            let place = p.place
            if let popup = had.first(where: { $0.id == p.window.id }) {
                popup.resize(to: p.window.frame.size, scale: scale)
                queue.async { popup.place = place }
                next.append(popup)
            } else if let w = windows.first(where: { $0.windowID == p.window.id }) {
                let popup = Popup(w, id: p.window.id, size: p.window.frame.size, place: place, scale: scale, fps: size.fps, pointed: queue.sync { pointed }, queue: queue) { [weak self] in self?.redraw() }
                next.append(popup)
            }
        }
        let gone = had.filter { h in !next.contains { $0 === h } }
        let before = had.map { ($0.id, $0.drawnAt) }, final = next
        queue.async {
            // (a later look didn't wait for this one)
            guard !self.stopped, look == self.looks else { return final.filter { p in !self.over.contains { $0 === p } }.forEach { $0.stop() } }
            self.over = final
            gone.forEach { $0.stop() }
            let changed = !gone.isEmpty || before.contains { id, at in final.first { $0.id == id }.map { $0.place != at } ?? false }
            if changed { self.redraw() }
        }
        // (not waited for: macOS can leave the start of one that has closed again without any answer)
        for popup in next where !had.contains(where: { $0 === popup }) {
            Task { await popup.start() }
            Task { await popup.fillIn() }
        }
    }

    /// Whether the Mac's pointer may be drawn into this window. macOS does so for every window under it, those that
    /// others cover there too. On `queue`.
    func cursor(_ on: Bool) {
        guard on != pointed, let stream, let settings, !stopped else { return }
        pointed = on
        settings.showsCursor = on
        Task { await Asking.about { try? await stream.updateConfiguration(settings) } }
        over.forEach { $0.cursor(on) }
    }

    private func redraw() {
        guard !stopped, let base else { return }
        onImage(drawn(on: base))
    }

    /// The window's picture with what lies over it. Only the parts under those are drawn anew.
    private func drawn(on base: CVPixelBuffer) -> CVPixelBuffer {
        let whole = CGRect(x: 0, y: 0, width: size.width, height: size.height), scale = Double(size.width) / max(1, part.width)
        // (Core Image counts from the bottom left)
        var parts = over.reversed().compactMap { p -> (CIImage, CGRect)? in
            p.drawnAt = p.place
            guard let image = p.image else { return nil }
            let r = CGRect(x: p.place.minX * scale, y: Double(size.height) - (p.place.maxY + top) * scale, width: p.place.width * scale, height: p.place.height * scale)
            let seen = r.intersection(whole)
            guard !seen.isNull, seen.width >= 1, seen.height >= 1 else { return nil }
            let picture = CIImage(cvPixelBuffer: image, options: [.colorSpace: NSNull()])
            return (picture.transformed(by: CGAffineTransform(scaleX: r.width / picture.extent.width, y: r.height / picture.extent.height))
                .transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY)), seen)
        }
        if let strip { parts.append((strip.transformed(by: CGAffineTransform(translationX: 0, y: Double(size.height) - strip.extent.height)), CGRect(x: 0, y: Double(size.height) - strip.extent.height, width: Double(size.width), height: strip.extent.height))) }
        guard !parts.isEmpty else { return base }
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey: size.width,
                kCVPixelBufferHeightKey: size.height, kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pool)
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
        }
        var made: CVPixelBuffer?
        guard let pool, let transfer, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let made else { return base }
        CVBufferPropagateAttachments(base, made)
        guard VTPixelTransferSessionTransferImage(transfer, from: base, to: made) == noErr else { return base }
        var picture = CIImage(cvPixelBuffer: base, options: [.colorSpace: NSNull()]), bounds = CGRect.null
        for (image, seen) in parts { picture = image.composited(over: picture); bounds = bounds.union(seen) }
        // (whole pairs of pixels, which share their color)
        let x = floor(bounds.minX / 2) * 2, y = floor(bounds.minY / 2) * 2
        bounds = CGRect(x: x, y: y, width: ceil((bounds.maxX - x) / 2) * 2, height: ceil((bounds.maxY - y) / 2) * 2).intersection(whole)
        drawing.render(picture.cropped(to: bounds), to: made, bounds: bounds, colorSpace: nil)
        return made
    }

    func stop() {
        let stream = stream
        self.stream = nil
        queue.async {
            self.stopped = true
            self.over.forEach { $0.stop() }
            self.over = []; self.base = nil
        }
        Task { await Asking.about { try? await stream?.stopCapture() } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, self.stream != nil, let image = sample.picture else { return }
        base = image
        onImage(over.isEmpty && strip == nil ? image : drawn(on: image))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if self.stream != nil { self.onEnd(error.localizedDescription) } }
    }
}

/// A menu, pop-up or bubble that lies over a window that is shown.
private final class Popup: NSObject, SCStreamOutput {
    let id: CGWindowID
    var place: CGRect, drawnAt = CGRect.null   // from the window's top left, in points; now, and in the last picture (on the queue)
    private(set) var image: CVPixelBuffer?     // on the queue
    private var stream: SCStream?, stopped = false, streams = false   // a picture came from the stream
    private var size: CGSize, scale: Double
    private let filter: SCContentFilter
    private let fps: Int, queue: DispatchQueue, onChange: () -> Void
    private var pointed: Bool

    init(_ window: SCWindow, id: CGWindowID, size: CGSize, place: CGRect, scale: Double, fps: Int, pointed: Bool, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.id = id; self.place = place; self.size = size; self.scale = scale; filter = SCContentFilter(desktopIndependentWindow: window); self.fps = fps; self.pointed = pointed; self.queue = queue; self.onChange = onChange
        super.init()
        let stream = SCStream(filter: filter, configuration: config(scale), delegate: nil)
        try? stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
    }

    private func config(_ scale: Double) -> SCStreamConfiguration {
        let c = WindowCapture.config(max(2, Int((size.width * scale).rounded())), max(2, Int((size.height * scale).rounded())), fps)
        c.pixelFormat = kCVPixelFormatType_32BGRA   // (with what is see-through)
        c.backgroundColor = .clear
        c.showsCursor = pointed
        return c
    }

    func start() async {
        for again in [true, false] {
            do { try await Asking.about { try await stream?.startCapture() }; break } catch {
                // (most often it has closed again already)
                guard WindowInfo.one(id)?.onScreen == true else { break }
                if again { try? await Task.sleep(for: .milliseconds(100)) } else { log("capture: can't show a menu or pop-up: \(error.localizedDescription)") }
            }
        }
        // (closed while it was starting)
        queue.async { if self.stopped { self.end() } }
    }

    /// Now and then no picture comes from a capture that did start. Then single ones have to do, until one comes.
    func fillIn() async {
        while true {
            try? await Task.sleep(for: .milliseconds(250))
            guard queue.sync(execute: { !stopped && !streams }), WindowInfo.one(id)?.onScreen == true else { return }
            let now = queue.sync { config(scale) }
            guard let picture = await Asking.about({ try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: now) })?.imageBuffer else { continue }
            queue.async {
                guard !self.stopped, !self.streams else { return }
                self.image = picture
                self.onChange()
            }
        }
    }

    func resize(to new: CGSize, scale: Double) {
        guard new != size else { return }
        size = new
        let stream = stream, config = config(scale)
        Task { await Asking.about { try? await stream?.updateConfiguration(config) } }
    }

    func cursor(_ on: Bool) {
        guard on != pointed else { return }
        pointed = on
        let stream = stream, config = config(scale)
        Task { await Asking.about { try? await stream?.updateConfiguration(config) } }
    }

    func stop() { stopped = true; image = nil; end() }

    private func end() { let stream = stream; Task { await Asking.about { try? await stream?.stopCapture() } } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stopped, let picture = sample.picture else { return }
        image = picture; streams = true
        onChange()
    }
}

private extension CMSampleBuffer {
    /// The picture in it, if it has a new and whole one.
    var picture: CVPixelBuffer? {
        guard isValid, let image = imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, SCFrameStatus(rawValue: status) == .complete else { return nil }
        return image
    }
}

/// A made-up window: a clock and a moving bar. It needs no permission, so the headset's side can be
/// tried before Screen Recording is allowed, and the tests use it.
final class PatternSource: Source {
    static let uuid = "{00000000-4d57-8000-0000-746573747061}"
    static let size = CGSize(width: 1280, height: 720)
    private let queue: DispatchQueue
    private let onImage: (CVPixelBuffer) -> Void
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var count = 0
    private let noise: Bool

    init(queue: DispatchQueue, noise: Bool, onImage: @escaping (CVPixelBuffer) -> Void) { self.queue = queue; self.noise = noise; self.onImage = onImage }

    private func prepare(_ width: Int, _ height: Int) {
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
    }

    /// One picture, right away.
    func still(_ width: Int, _ height: Int) { prepare(width, height); draw(width, height) }

    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws {
        prepare(width, height)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Double(fps))
        timer.setEventHandler { [weak self] in self?.draw(width, height) }
        timer.resume()
        self.timer = timer
    }

    func follow(_ popups: [Placed]) async {}
    func lid(_ picture: CIImage?) {}
    func cursor(_ on: Bool) {}
    func stop() { timer?.cancel(); timer = nil }

    private func draw(_ w: Int, _ h: Int) {
        var image: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &image) == kCVReturnSuccess, let image else { return }
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(image), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(image), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        c.setFillColor(red: 0.1, green: 0.12, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, rgb) in [(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), (1.0, 1.0, 1.0)].enumerated() {
            c.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            c.fill(CGRect(x: i * w / 4, y: h - h / 6, width: w / 4, height: h / 6))
        }
        c.setFillColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: count * 8 % w, y: h / 4, width: 24, height: h / 3))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        ("MacFrames  \(f.string(from: Date()))  #\(count)" as NSString).draw(at: NSPoint(x: 32, y: 48),
            withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .medium), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
        if noise, let base = CVPixelBufferGetBaseAddress(image) {
            arc4random_buf(base + CVPixelBufferGetBytesPerRow(image) * (h / 3), CVPixelBufferGetBytesPerRow(image) * (h / 4))
        }
        count += 1
        onImage(image)
    }
}
