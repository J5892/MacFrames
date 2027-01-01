// The Mac's menu bar, shortened, on top of a window's picture: its app's menus on the left, the Mac's icons on the
// right. The menus' names and places come from Accessibility, which has them for apps that aren't in front as well.
// A press opens the real menu where it is on the Mac; its window is drawn under its name here (see WindowCapture),
// and what points at it here points at it there.
import AppKit
import CoreImage
import ScreenCaptureKit

/// A menu or pop-up that lies over a window, and where that is, in points from the window's top left.
struct Placed { var window: WindowInfo, place: CGRect }

final class Strip {
    static let height = 28.0                             // in points
    /// The apps whose windows have one: chosen in the headset's grid. Kept for the next time, but not by the tests,
    /// which share the real app's settings. From any queue.
    private static let choice = NSLock()
    private static var chosen: Set<String> = [], kept = false
    static func remember() { choice.withLock { chosen = Set(UserDefaults.standard.stringArray(forKey: "menusOnWindows") ?? []); kept = true } }
    static func isOn(_ app: String) -> Bool { choice.withLock { chosen.contains(app) } }
    static func set(_ app: String, _ on: Bool) {
        choice.withLock {
            if on { chosen.insert(app) } else { chosen.remove(app) }
            if kept { UserDefaults.standard.set(chosen.sorted(), forKey: "menusOnWindows") }
        }
        log("menus: \(on ? "on top of" : "not on") the windows of \(app)")
        DispatchQueue.main.async { changed() }
    }
    static var changed: () -> Void = {}                  // on the main queue
    enum Part: Equatable { case menu(Int), icon(CGWindowID) }
    enum Hit { case part(Part), empty, open(CGPoint), outside }   // open: in an open menu, and where that is on the Mac

    private struct Item { var title: String, element: AXUIElement, real: CGRect, x = 0.0, width = 0.0 }
    private struct Shown { var icon: Icons.Icon, x: Double }

    private let pid: pid_t, onChange: () -> Void
    private let lock = NSLock()
    // With the lock:
    private var items: [Item] = [], icons: [Shown] = [], width = 0.0
    private var pointed: Part?, pressed: Part?, pressedAt = 0.0, seen = false
    private var menus: [Placed] = [], were: [Placed] = []   // open now, and those that were last
    private var cursor: CGPoint?                         // where the Mac's own pointer is in the strip, from its top left

    /// onChange: it looks different now. From any queue.
    init(_ pid: pid_t, onChange: @escaping () -> Void) { self.pid = pid; self.onChange = onChange }

    var isOpen: Bool { lock.withLock { pressed != nil } }

    // MARK: what's in it

    /// Reads the menus again. It takes some 30 ms, more if the app is busy.
    func read() {
        guard AX.allowed else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let bar = AX.value(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let all = AX.value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return }
        // (the first is Apple's own menu)
        let new = all.dropFirst().compactMap { e -> Item? in
            guard let title = AX.value(e, kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
            return Item(title: title, element: e, real: AX.frame(e) ?? .zero)
        }
        let near = new.first?.real.origin
        let icons = Icons.shared.now(near: near)
        let changed = lock.withLock {
            let same = new.map(\.title) == items.map(\.title) && icons.map(\.id) == self.icons.map(\.icon.id) && icons.map(\.stamp) == self.icons.map(\.icon.stamp)
            items = new
            self.icons = icons.map { Shown(icon: $0, x: 0) }
            layOut()
            return !same
        }
        if changed { onChange() }
    }

    func fit(_ width: Double) { lock.withLock { self.width = width; layOut() } }

    private static func font(_ first: Bool) -> NSFont { .systemFont(ofSize: 14, weight: first ? .bold : .medium) }

    private func layOut() {
        let words = items.enumerated().map { Double(($1.title as NSString).size(withAttributes: [.font: Self.font($0 == 0)]).width) }
        let pad = [11.0, 7, 4].first { p in words.reduce(8) { $0 + $1 + p * 2 } <= width } ?? 4
        var x = 4.0
        for i in items.indices {
            items[i].x = x; items[i].width = words[i] + pad * 2
            x += items[i].width
            if x > width { items[i].width = 0 }          // (no room: it isn't there)
        }
        // The icons from the right, as far as there's room.
        var right = width - 4
        for i in icons.indices.reversed() {
            let w = icons[i].icon.frame.width
            icons[i].x = right - w >= x + 20 ? right - w : -1
            right -= w
        }
    }

    // MARK: how it looks

    func picture(scale: Double, pixels: (width: Int, height: Int)) -> CIImage? {
        let (items, icons, pointed, pressed) = lock.withLock { (self.items, self.icons, self.pointed, self.pressed) }
        guard let c = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.setFillColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        c.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        func back(_ part: Part, _ x: Double, _ width: Double) {
            guard part == pressed || part == pointed else { return }
            (part == pressed ? NSColor(srgbRed: 0.25, green: 0.47, blue: 0.95, alpha: 1) : NSColor(white: 1, alpha: 0.16)).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 2, width: width, height: Self.height - 4), xRadius: 5, yRadius: 5).fill()
        }
        for (i, item) in items.enumerated() where item.width > 0 {
            back(.menu(i), item.x, item.width)
            let text = item.title as NSString, with: [NSAttributedString.Key: Any] = [.font: Self.font(i == 0), .foregroundColor: NSColor(white: 1, alpha: 0.95)]
            let size = text.size(withAttributes: with)
            text.draw(at: NSPoint(x: item.x + (item.width - size.width) / 2, y: (Self.height - size.height) / 2), withAttributes: with)
        }
        for one in icons where one.x >= 0 {
            back(.icon(one.icon.id), one.x, one.icon.frame.width)
            // (a taller bar, as beside a camera, has its icons in the middle)
            c.saveGState()
            c.clip(to: CGRect(x: one.x, y: 0, width: one.icon.frame.width, height: Self.height))
            one.icon.draw(in: CGRect(x: one.x, y: (Self.height - one.icon.frame.height) / 2, width: one.icon.frame.width, height: one.icon.frame.height), c)
            c.restoreGState()
        }
        if let cursor = lock.withLock({ cursor }) {
            let arrow = NSCursor.arrow
            arrow.image.draw(at: NSPoint(x: cursor.x - arrow.hotSpot.x, y: Self.height - cursor.y + arrow.hotSpot.y - arrow.image.size.height), from: .zero, operation: .sourceOver, fraction: 1)
        }
        return c.makeImage().map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
    }

    // MARK: what's pointed at

    /// In points from the window's top left; the strip is above that.
    func hit(_ p: CGPoint) -> Hit {
        lock.withLock {
            // (the last is the one that opened last)
            if let m = menus.last(where: { $0.place.contains(p) }) {
                let k = m.window.frame.width / m.place.width
                return .open(CGPoint(x: m.window.frame.minX + (p.x - m.place.minX) * k, y: m.window.frame.minY + (p.y - m.place.minY) * k))
            }
            guard p.y < 0 else { return .outside }
            if let i = items.firstIndex(where: { $0.width > 0 && p.x >= $0.x && p.x < $0.x + $0.width }) { return .part(.menu(i)) }
            if let one = icons.first(where: { $0.x >= 0 && p.x >= $0.x && p.x < $0.x + $0.icon.frame.width }) { return .part(.icon(one.icon.id)) }
            return .empty
        }
    }

    func point(at part: Part?) {
        guard lock.withLock({ let new = pointed != part; pointed = part; return new }) else { return }
        onChange()
    }

    /// The middle of a menu's name, or of an icon, on the Mac now.
    func real(_ part: Part) -> CGPoint? {
        switch part {
        case .menu(let i):
            guard let e = lock.withLock({ items.indices.contains(i) ? items[i].element : nil }), let f = AX.frame(e), f.width > 0 else { return nil }
            lock.withLock { if items.indices.contains(i) { items[i].real = f } }
            return CGPoint(x: f.midX, y: f.midY)
        case .icon(let id): return WindowInfo.one(id).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        }
    }

    /// For a bar that's hidden, as behind an app in full screen.
    func pressByName(_ part: Part) {
        guard case .menu(let i) = part, let e = lock.withLock({ items.indices.contains(i) ? items[i].element : nil }) else { return }
        AXUIElementPerformAction(e, kAXPressAction as CFString)
    }

    func opened(_ part: Part?) {
        lock.withLock { pressed = part; pressedAt = now(); seen = false; if part == nil { menus = [] } }
        onChange()
    }
    // MARK: the Mac's own pointer (see Pointer)

    /// Where the bar and the strip belong together: from, to, there and here, from the left on.
    private var map: [(part: Part, here: ClosedRange<Double>, there: ClosedRange<Double>)] {
        items.enumerated().filter { $0.element.width > 0 && $0.element.real.width > 0 }.map { (.menu($0.offset), $0.element.x...($0.element.x + $0.element.width), $0.element.real.minX...$0.element.real.maxX) }
            + icons.filter { $0.x >= 0 }.map { (.icon($0.icon.id), $0.x...($0.x + $0.icon.frame.width), $0.icon.frame.minX...$0.icon.frame.maxX) }
    }
    private static func across(_ x: Double, _ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>]) -> Double? {
        guard let first = a.first, let last = a.last else { return nil }
        if x <= first.lowerBound { return b[0].lowerBound + 1 }
        if x >= last.upperBound { return b[b.count - 1].upperBound - 1 }
        for i in a.indices {
            if a[i].contains(x) { return b[i].lowerBound + (x - a[i].lowerBound) / max(1, a[i].upperBound - a[i].lowerBound) * (b[i].upperBound - b[i].lowerBound) }
            if i + 1 < a.count, x < a[i + 1].lowerBound {   // (between them, as after the last menu)
                return b[i].upperBound + (x - a[i].upperBound) / max(1, a[i + 1].lowerBound - a[i].upperBound) * (b[i + 1].lowerBound - b[i].upperBound)
            }
        }
        return nil
    }

    /// The place on the real bar for one in the strip, from its left.
    func there(_ x: Double) -> CGPoint? {
        lock.withLock {
            let m = map
            guard let to = Self.across(x, m.map(\.here), m.map(\.there)), let bar = Self.bar(near: CGPoint(x: to, y: items.first?.real.midY ?? 0)) else { return nil }
            return CGPoint(x: to, y: bar.maxY - 6)
        }
    }
    func here(_ x: Double) -> Double? { lock.withLock { let m = map; return Self.across(x, m.map(\.there), m.map(\.here)) } }
    func part(there x: Double) -> Part? { lock.withLock { map.first { $0.there.contains(x) }?.part } }

    /// The real bar on the display with that point.
    static func bar(near p: CGPoint) -> CGRect? {
        let layer = Int(CGWindowLevelForKey(.mainMenuWindow))
        return WindowInfo.all(onScreen: true).filter { $0.layer == layer && $0.frame.width > 400 && $0.frame.minX <= p.x && p.x < $0.frame.maxX }.min { abs($0.frame.midY - p.y) < abs($1.frame.midY - p.y) }?.frame
    }

    /// The pointer is there on the real bar, or not on it any more: it's drawn here.
    func pointer(at p: CGPoint?, on bar: CGRect) {
        let part = p.flatMap { self.part(there: $0.x) }, x = p.flatMap { here($0.x) }
        lock.withLock { cursor = p.flatMap { q in x.map { CGPoint(x: $0, y: (q.y - bar.minY) / max(1, bar.height) * Self.height) } }; pointed = part }
        onChange()
    }

    /// In a menu that's open here, that place in the real one.
    func inside(_ p: CGPoint) -> CGPoint? { if p.y >= 0, case .open(let real) = hit(p) { return real }; return nil }
    /// Whether that's in one of the real menus that are open.
    func has(_ p: CGPoint) -> Bool { lock.withLock { menus.contains { $0.window.frame.contains(p) } } }
    /// The same with what's between it and the bar. Nil if none has shown up yet.
    func holds(_ p: CGPoint) -> Bool? {
        lock.withLock { menus.isEmpty ? nil : menus.contains { let f = $0.window.frame; return CGRect(x: f.minX, y: f.minY - 12, width: f.width, height: f.height + 12).contains(p) } }
    }
    /// Out of a real menu, where the pointer was just now: the same place here, from the window's top left.
    func back(_ p: CGPoint, from last: CGPoint) -> CGPoint? {
        lock.withLock {
            let all = menus + were
            guard let m = all.last(where: { $0.window.frame.contains(last) }) ?? all.last(where: { $0.window.frame.insetBy(dx: -6, dy: -6).contains(p) }) else { return nil }
            let k = m.place.width / m.window.frame.width
            return CGPoint(x: m.place.minX + (p.x - m.window.frame.minX) * k, y: m.place.minY + (p.y - m.window.frame.minY) * k)
        }
    }

    func isOpen(_ part: Part) -> Bool { lock.withLock { pressed == part } }

    // MARK: the open menus

    /// Looks which menus are open from the bar, and where they go here. Those aren't to be shown where they are.
    func follow(_ list: [WindowInfo], over window: CGSize) -> [Placed] {
        let changed: Bool, result: [Placed]
        (changed, result) = lock.withLock {
            guard let part = pressed else { return (false, []) }
            let real: CGRect, x: Double
            switch part {
            case .menu(let i): guard items.indices.contains(i) else { return (false, []) }; real = items[i].real; x = items[i].x
            case .icon(let id): guard let one = icons.first(where: { $0.icon.id == id }) else { return (false, []) }; real = WindowInfo.one(id)?.frame ?? one.icon.frame; x = one.x
            }
            let open = Self.hanging(list, from: real)
            if open.isEmpty {
                menus = []
                // (it takes a moment to open; and with the pointer going from one to the next there's none for a moment)
                guard now() - pressedAt > (seen ? 0.25 : 1.2) else { return (false, []) }
                pressed = nil
                return (true, [])
            }
            if !seen { seen = true }
            pressedAt = now()
            // As big as they are, unless that's too tall for the window; and moved to the left if they'd stick out.
            let top: CGFloat = real.maxY, deepest: CGFloat = open.map { w in w.frame.maxY - top }.max() ?? 1
            let k: CGFloat = min(1, max(0.5, (window.height - 4) / deepest))
            menus = open.map { w in
                let size = CGSize(width: w.frame.width * k, height: w.frame.height * k)
                let left: CGFloat = min(CGFloat(x) + (w.frame.minX - real.minX) * k, window.width - size.width - 2)
                return Placed(window: w, place: CGRect(x: max(0, left), y: max(0, w.frame.minY - top) * k, width: size.width, height: size.height))
            }
            were = menus
            return (false, menus)
        }
        if changed { onChange() }
        return result
    }

    /// What hangs from the bar at that place, and what hangs from that. The last is the one that opened last.
    private static func hanging(_ list: [WindowInfo], from bar: CGRect) -> [WindowInfo] {
        let layers = Int(CGWindowLevelForKey(.mainMenuWindow))...Int(CGWindowLevelForKey(.popUpMenuWindow))
        var rest = list.filter { layers.contains($0.layer) && $0.alpha > 0 && $0.frame.height > 44 && $0.frame.width > 20 && $0.frame.width < 1600 }
        var open: [WindowInfo] = []
        while let i = rest.firstIndex(where: { w in
            open.isEmpty ? abs(w.frame.minY - bar.maxY) < 16 && w.frame.minX < bar.maxX + 4 && w.frame.maxX > bar.minX - 4
                : open.contains { $0.pid == w.pid && $0.frame.insetBy(dx: -14, dy: -14).intersects(w.frame) } }) { open.append(rest.remove(at: i)) }
        return open
    }
}

private func uptime() -> Double { now() }   // (Icons has a now of its own)

/// The icons at the right of the Mac's menu bar, for all the strips.
final class Icons {
    static let shared = Icons()
    struct Icon {
        let id: CGWindowID, frame: CGRect, image: CGImage, isShape: Bool, stamp: Int
        /// One that's only a shape is drawn white, whatever the bar's own color made it.
        func draw(in r: CGRect, _ c: CGContext) {
            guard isShape else { return c.draw(image, in: r) }
            c.saveGState(); c.clip(to: r, mask: image); c.setFillColor(gray: 1, alpha: 0.95); c.fill(r); c.restoreGState()
        }
    }
    private let lock = NSLock()
    private var kept: [CGWindowID: Icon] = [:], askedAt = -1e9, asking = false, stamp = 0

    /// Those of the bar at that place, as they looked at most some seconds ago.
    func now(near bar: CGPoint?) -> [Icon] {
        let layer = Int(CGWindowLevelForKey(.statusWindow))
        guard let bar else { return [] }
        // (an app that isn't in front may have its bar a little lower: only which display it's on counts)
        let screen = CGDisplayBounds(Self.display(bar))
        let there = WindowInfo.all(onScreen: true).filter { $0.layer == layer && $0.alpha > 0 && $0.frame.minY - screen.minY < 1 && $0.frame.height < 60 && screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .sorted { $0.frame.minX < $1.frame.minX }
        let ask = lock.withLock {
            let old = uptime() - askedAt > 8 || there.contains { kept[$0.id] == nil } && uptime() - askedAt > 0.5
            if old, !asking { asking = true; askedAt = uptime(); return true }
            return false
        }
        if ask { Task { await look(there.map(\.id)); lock.withLock { asking = false } } }
        return lock.withLock { there.compactMap { w in kept[w.id].map { Icon(id: w.id, frame: w.frame, image: $0.image, isShape: $0.isShape, stamp: $0.stamp) } } }
    }

    private static func display(_ p: CGPoint) -> CGDirectDisplayID {
        var id = CGMainDisplayID(), n: UInt32 = 0
        CGGetDisplaysWithPoint(CGPoint(x: p.x + 1, y: p.y + 1), 1, &id, &n)
        return id
    }

    private func look(_ ids: [CGWindowID]) async {
        guard CGPreflightScreenCaptureAccess(), let content = await Asking.about({ try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }) else { return }
        for w in content.windows where ids.contains(w.windowID) {
            let c = SCStreamConfiguration()
            c.width = Int(w.frame.width * 2); c.height = Int(w.frame.height * 2)
            c.pixelFormat = kCVPixelFormatType_32BGRA; c.backgroundColor = .clear; c.showsCursor = false; c.captureResolution = .best
            c.ignoreShadowsSingleWindow = true
            guard let image = await Asking.about({ try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) }),
                  let (made, shape) = Self.cleaned(image) else { continue }
            lock.withLock {
                if let old = kept[w.windowID], old.image.dataProvider?.data == made.dataProvider?.data { return }
                stamp += 1
                kept[w.windowID] = Icon(id: w.windowID, frame: w.frame, image: made, isShape: shape, stamp: stamp)
            }
        }
    }

    /// The icon itself if it has colors, or how much of each pixel it fills, as grays. On a display that isn't in use
    /// macOS draws them faintly, so the strongest counts as full.
    private static func cleaned(_ image: CGImage) -> (CGImage, Bool)? {
        let w = image.width, h = image.height
        var p = [UInt8](repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: &p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var most = 0, colored = 0, filled = 0
        for i in stride(from: 0, to: p.count, by: 4) {
            let a = Int(p[i + 3]); most = max(most, a)
            if a > 40 { filled += 1; if Int(max(p[i], p[i + 1], p[i + 2])) - Int(min(p[i], p[i + 1], p[i + 2])) > 40 { colored += 1 } }
        }
        guard most > 8 else { return nil }
        if colored * 6 > filled { return (image, false) }
        let gray = (0..<w * h).map { UInt8(min(255, Int(p[$0 * 4 + 3]) * 255 / most)) }
        guard let data = CGDataProvider(data: Data(gray) as CFData),
              let made = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return (made, true)
    }
}
