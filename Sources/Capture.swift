// Pictures of one window. ScreenCaptureKit sends one only when the window has changed.
import AppKit
import CoreMedia
import ScreenCaptureKit

protocol Source: AnyObject {
    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws
    func follow(_ window: WindowInfo, popups: [WindowInfo]) async
    func stop()
}

final class WindowCapture: NSObject, Source, SCStreamOutput, SCStreamDelegate {
    private let window: WindowInfo
    private let queue: DispatchQueue
    private let onImage: (CVPixelBuffer) -> Void
    private let onEnd: (String) -> Void
    private var stream: SCStream?
    private var size = (width: 0, height: 0, fps: 60), part = CGSize.zero   // the picture, and the part of the window in it
    private var switching = false, held: CVPixelBuffer?   // on `queue`
    private var shown: (popups: [CGWindowID], frame: CGRect) = ([], .zero)

    /// onImage and onEnd run on `queue`.
    init(_ window: WindowInfo, queue: DispatchQueue, onImage: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping (String) -> Void) {
        self.window = window; self.queue = queue; self.onImage = onImage; self.onEnd = onEnd
    }

    private static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw WireError("allow Screen Recording for MacFrames on the Mac") }
        guard let target = try await Self.content().windows.first(where: { $0.windowID == window.id }) else {
            throw WireError("The selected window has closed")
        }
        size = (width, height, fps); part = shown
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: config(), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
    }

    /// `at`: where the window is on the display that is captured, when it's a display and not the window.
    private func config(at: CGPoint = .zero) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = size.width; c.height = size.height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(size.fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.sRGB
        c.queueDepth = 6
        c.showsCursor = true
        c.scalesToFit = true
        c.captureResolution = .best      // a Retina window is scaled down from its full pixels
        c.ignoreShadowsSingleWindow = true
        c.ignoreShadowsDisplay = true
        c.ignoreGlobalClipSingleWindow = true  // the part past the display's edge too
        c.includeChildWindows = true
        c.sourceRect = CGRect(origin: at, size: part)
        return c
    }

    /// While a menu or pop-up lies over the window, the picture is the window's part of its display
    /// with only the window and those in it; without one, the window by itself.
    func follow(_ now: WindowInfo, popups: [WindowInfo]) async {
        let ids = popups.map(\.id)
        guard let stream, ids != shown.popups || (!ids.isEmpty && now.frame != shown.frame) else { return }
        shown = (ids, now.frame)
        // The change takes two steps, and a picture from between them is of the wrong part.
        queue.async { self.switching = true }
        defer {
            queue.async {
                self.switching = false
                if let image = self.held, self.stream != nil { self.onImage(image) }
                self.held = nil
            }
        }
        do {
            let content = try await Self.content()
            guard let target = content.windows.first(where: { $0.windowID == window.id }) else { return }
            let display = content.displays.max { a, b in
                area(a.frame.intersection(now.frame)) < area(b.frame.intersection(now.frame))
            }
            if ids.isEmpty || display == nil {
                try await stream.updateConfiguration(config())
                try await stream.updateContentFilter(SCContentFilter(desktopIndependentWindow: target))
            } else if let display {
                let over = content.windows.filter { ids.contains($0.windowID) }
                try await stream.updateContentFilter(SCContentFilter(display: display, including: [target] + over))
                try await stream.updateConfiguration(config(at: CGPoint(x: now.frame.minX - display.frame.minX, y: now.frame.minY - display.frame.minY)))
            }
        } catch {
            log("capture: can't follow a menu: \(error.localizedDescription)")
        }
    }

    private func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    func stop() {
        let stream = stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, self.stream != nil, sample.isValid, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, SCFrameStatus(rawValue: status) == .complete else { return }
        if switching { held = image } else { onImage(image) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if self.stream != nil { self.onEnd(error.localizedDescription) } }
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

    func follow(_ window: WindowInfo, popups: [WindowInfo]) async {}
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
