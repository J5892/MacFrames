// The Mac's menu bar as a panel of its own: a picture as big as its display with nothing in it but the bar,
// its icons and the menus that are open from it. The headset is told where those are, and leaves the rest clear.
import AppKit
import ScreenCaptureKit

struct MenuBar {
    static let uuid = "{00000000-4d57-8000-0000-6d656e756261}", name = "Menu bar"
    private static let barLayer = Int(CGWindowLevelForKey(.mainMenuWindow)), iconLayer = Int(CGWindowLevelForKey(.statusWindow)), menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))

    let display: CGDirectDisplayID, screen: CGRect   // in points, as CGEvent has it
    private(set) var bar: WindowInfo?                // nil while it's hidden, as behind an app in full screen
    private(set) var icons: [WindowInfo] = [], menus: [WindowInfo] = []

    /// The one on the display that's in use.
    static func active() -> MenuBar {
        var display = CGMainDisplayID()
        let library = UnsafeMutableRawPointer(bitPattern: -2)
        // (not documented, and only a preference: without it, it's the main display's)
        if let me = dlsym(library, "CGSMainConnectionID").map({ unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }),
           let which = dlsym(library, "CGSCopyActiveMenuBarDisplayIdentifier").map({ unsafeBitCast($0, to: (@convention(c) (Int32) -> Unmanaged<CFString>?).self) }),
           let name = which(me())?.takeRetainedValue(), let uuid = CFUUIDCreateFromString(nil, name) {
            let found = CGDisplayGetDisplayIDFromUUID(uuid)
            if found != 0 { display = found }
        }
        return MenuBar(display)
    }

    init(_ display: CGDirectDisplayID) { self.display = display; screen = CGDisplayBounds(display); look() }

    var isThere: Bool { screen.width > 0 }

    mutating func look(in list: [WindowInfo] = WindowInfo.all(onScreen: true)) {
        let near = list.filter { $0.alpha > 0 && $0.layer >= Self.barLayer && $0.layer <= Self.menuLayer && $0.frame.intersects(screen) && $0.frame.width > 4 && $0.frame.height > 4 }
        bar = near.first { $0.layer == Self.barLayer && abs($0.frame.minY - screen.minY) < 1 && $0.frame.width > screen.width / 2 }
        guard let bar else { icons = []; menus = []; return }
        icons = near.filter { $0.layer == Self.iconLayer && abs($0.frame.minY - bar.frame.minY) < 1 && $0.frame.height <= bar.frame.height + 1 }
        // What hangs from the bar, and what hangs from that: not a menu that was opened in a window.
        var open: [WindowInfo] = [], rest = near.filter { w in w.id != bar.id && !icons.contains { $0.id == w.id } && w.frame.height > bar.frame.height && w.frame.width < screen.width * 0.95 }
        while let i = rest.firstIndex(where: { w in abs(w.frame.minY - bar.frame.maxY) < 14 || open.contains { $0.pid == w.pid && $0.frame.insetBy(dx: -12, dy: -12).intersects(w.frame) } }) { open.append(rest.remove(at: i)) }
        menus = open
    }

    /// Whether a press there is meant for the bar or a menu of it.
    func takes(_ p: CGPoint) -> Bool { bar?.frame.contains(p) == true || menus.contains { $0.frame.contains(p) } }

    /// The bar and the menus in a picture of the display that's `scale` times its size: x, y, width, height and how round.
    func shown(_ scale: Double, _ size: (width: Int, height: Int)) -> [[Int]] {
        ([bar].compactMap { $0 } + menus).map { w in
            let r = w.frame.intersection(screen).offsetBy(dx: -screen.minX, dy: -screen.minY), x = max(0, Int((r.minX * scale).rounded())), y = max(0, Int((r.minY * scale).rounded()))
            return [x, y, min(size.width, Int((r.maxX * scale).rounded())) - x, min(size.height, Int((r.maxY * scale).rounded())) - y, w.id == bar?.id ? 0 : Int(9 * scale)]
        }
    }

    /// For the grid.
    static func icon(size: Int) -> Data? {
        let look = NSImage.SymbolConfiguration(pointSize: CGFloat(size) * 0.62, weight: .regular).applying(.init(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return nil }
        return Grid.png(size) { symbol.draw(in: NSRect(x: (Double(size) - symbol.size.width) / 2, y: (Double(size) - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)) }
    }
}

/// Pictures of the bar's display with only the bar, its icons and its menus on them.
final class BarCapture: NSObject, Source, SCStreamOutput, SCStreamDelegate {
    private let display: CGDirectDisplayID
    private let queue: DispatchQueue
    private let onImage: (CVPixelBuffer) -> Void, onEnd: (String) -> Void
    private var stream: SCStream?
    private var had: Set<CGWindowID> = []

    /// onImage and onEnd run on `queue`.
    init(_ display: CGDirectDisplayID, queue: DispatchQueue, onImage: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping (String) -> Void) {
        self.display = display; self.queue = queue; self.onImage = onImage; self.onEnd = onEnd
    }

    private func filter(_ windows: [WindowInfo]) async throws -> SCContentFilter {
        let content = try await Asking.about { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        guard let on = content.displays.first(where: { $0.displayID == display }) else { throw WireError("The selected window has closed") }
        let f = SCContentFilter(display: on, including: content.windows.filter { w in windows.contains { $0.id == w.windowID } })
        f.includeMenuBar = true   // (its background too; the bar's own window alone comes out empty)
        return f
    }

    func start(width: Int, height: Int, fps: Int, shown: CGSize) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw WireError("allow Screen Recording for MacFrames on the Mac") }
        let c = SCStreamConfiguration()
        c.width = width; c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.sRGB
        c.sourceRect = CGRect(origin: .zero, size: shown)
        c.queueDepth = 6
        c.showsCursor = true
        c.captureResolution = .best
        let now = MenuBar(display)
        let stream = SCStream(filter: try await filter(now.icons + now.menus), configuration: c, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        had = Set((now.icons + now.menus).map(\.id))
        self.stream = stream
        try await Asking.about { try await stream.startCapture() }
    }

    /// `popups`: the icons and menus there are now.
    func follow(_ window: WindowInfo, popups: [WindowInfo]) async {
        let ids = Set(popups.map(\.id))
        guard ids != had, let stream, let filter = try? await filter(popups) else { return }
        do { try await Asking.about { try await stream.updateContentFilter(filter) }; had = ids } catch { log("capture: the menu bar's new menus: \(error.localizedDescription)") }
    }

    func cursor(_ on: Bool) {}

    func stop() {
        let stream = stream
        self.stream = nil
        Task { await Asking.about { try? await stream?.stopCapture() } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, self.stream != nil, let image = sample.picture else { return }
        onImage(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { queue.async { if self.stream != nil { self.onEnd(error.localizedDescription) } } }
}
