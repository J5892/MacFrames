// The Mac's app windows, and the ids the headset knows them by.
import AppKit
import ApplicationServices

/// Apple's own, and not documented, though window managers have used it for years. Looked up while it
/// runs: on a macOS without it the app still opens, and only can't bring one window of several forward.
private let windowOf: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? =
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self) }

struct WindowInfo {
    var id: CGWindowID
    var pid: pid_t
    var app: String
    var title: String
    var frame: CGRect        // points, from the main display's top left, as CGEvent has it
    var layer: Int
    var alpha: Double
    var onScreen: Bool

    init?(_ d: [String: Any]) {
        guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = d[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        self.id = id; self.pid = pid; self.frame = frame
        app = d[kCGWindowOwnerName as String] as? String ?? ""
        title = d[kCGWindowName as String] as? String ?? ""
        layer = d[kCGWindowLayer as String] as? Int ?? 0
        alpha = d[kCGWindowAlpha as String] as? Double ?? 1
        onScreen = d[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// Front to back.
    static func all(onScreen: Bool) -> [WindowInfo] {
        let options: CGWindowListOption = onScreen ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        return (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(WindowInfo.init)
    }

    static func one(_ id: CGWindowID) -> WindowInfo? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.compactMap(WindowInfo.init).first { $0.id == id }
    }

    /// The id Frametop keeps for the window: in KWin's form, since it takes no other. The window's
    /// number is in it, and a mark of the process it belongs to: numbers start over with a login,
    /// and a panel kept from before must not show another window that has its number now.
    var uuid: String { WindowInfo.uuid(id, pid: pid) }

    static func uuid(_ id: CGWindowID, pid: pid_t) -> String {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let started = info.kp_proc.p_starttime
        var hash: UInt64 = 0xcbf29ce484222325  // FNV-1a
        for value in [UInt64(UInt32(bitPattern: pid)), UInt64(bitPattern: Int64(started.tv_sec)), UInt64(UInt32(bitPattern: started.tv_usec))] {
            for byte in 0..<8 { hash = (hash ^ (value >> (UInt64(byte) * 8)) & 0xff) &* 0x100000001b3 }
        }
        return String(format: "{%08x-4d57-8000-%04x-%012llx}", id, UInt32(hash >> 48), hash & 0xffff_ffff_ffff)
    }

    static func find(_ uuid: String) -> WindowInfo? {
        guard let number = UInt32(uuid.trimmingCharacters(in: CharacterSet(charactersIn: "{}")).prefix(8), radix: 16),
              let window = one(number), window.uuid == uuid.lowercased() else { return nil }
        return window
    }

    /// The windows to offer: ordinary windows of ordinary apps. One that isn't on screen (minimized,
    /// or on another desktop) needs a title, since apps keep many hidden windows without one.
    static func shareable() -> [(window: WindowInfo, minimized: Bool)] {
        let me = getpid()
        var policies: [pid_t: Bool] = [:], minimized: [pid_t: Set<CGWindowID>] = [:]
        return all(onScreen: false).compactMap { w in
            guard w.layer == 0, w.alpha > 0, w.pid != me, w.frame.width >= 100, w.frame.height >= 60,
                  w.onScreen || !w.title.isEmpty else { return nil }
            let regular = policies[w.pid] ?? (NSRunningApplication(processIdentifier: w.pid)?.activationPolicy == .regular)
            policies[w.pid] = regular
            guard regular else { return nil }
            if w.onScreen { return (w, false) }
            let down = minimized[w.pid] ?? Set(AX.windows(w.pid).filter { AX.flag($0.element, kAXMinimizedAttribute) }.map(\.id))
            minimized[w.pid] = down
            return (w, down.contains(w.id))
        }
    }

    /// The menus and pop-ups of a window's app that lie over it. macOS makes each a window of its
    /// own, so a capture of the one window leaves them out.
    static func popups(over target: WindowInfo, in list: [WindowInfo]) -> [WindowInfo] {
        guard let mine = list.firstIndex(where: { $0.id == target.id }) else { return [] }
        return list[..<mine].filter {
            $0.pid == target.pid && $0.alpha > 0 && $0.frame.intersects(target.frame) && $0.frame.width > 4 && $0.frame.height > 4
                && ($0.layer > 0 && $0.layer <= Int(CGWindowLevelForKey(.popUpMenuWindow)) || $0.layer == 0 && $0.isPart(of: target))
        }
    }

    /// Whether the pointer, there, is in this window or in one of those over it, and not in something that covers it.
    func has(_ p: CGPoint, with popups: [WindowInfo], in list: [WindowInfo]) -> Bool {
        let me = getpid(), menus = 1...Int(CGWindowLevelForKey(.popUpMenuWindow))
        guard let top = list.first(where: { $0.alpha > 0 && $0.frame.contains(p) && !$0.isBadge && $0.pid != me && ($0.layer == 0 || $0.pid == pid && menus.contains($0.layer)) }) else { return false }
        return top.id == id || popups.contains { $0.id == top.id }
    }

    /// Whether this ordinary window of the same app goes with that one: a bubble, which has no title,
    /// or a dialog, such as the one to choose a file, which has.
    func isPart(of target: WindowInfo) -> Bool { title.isEmpty || !isBadge && Dialogs.has(self, over: target) }

    /// While a window is captured, macOS keeps a tiny one of the same app over it, its sharing indicator as
    /// it seems. It covers nothing, and Accessibility can take it for a dialog. Capturing it as well kept
    /// the pictures of real menus and dialogs from coming.
    var isBadge: Bool { layer == 0 && !title.isEmpty && frame.width <= 60 && frame.height <= 24 }
}

/// Which titled windows are dialogs. Only Accessibility tells, and asking takes a moment, so each
/// window is asked about until the answer is yes: often at first, then now and then for a minute, since a
/// dialog can be slow to say what it is.
private enum Dialogs {
    private struct Known { var yes = false, first: Double, asked = -1.0 }
    private static let lock = NSLock()
    private static var known: [String: Known] = [:]

    static func has(_ w: WindowInfo, over target: WindowInfo) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let t = now(), key = "\(w.pid) \(w.id) \(target.id)"
        var k = known[key] ?? Known(first: t)
        let age = k.asked - k.first
        if !k.yes, k.asked < 0 || (age < 3 && t - k.asked > 0.3) || (age < 60 && t - k.asked > 2) {
            k.yes = AX.isDialog(w.id, over: target.id, pid: w.pid); k.asked = now()
            if known.count > 500 { known = [:] }
            known[key] = k
        }
        return k.yes
    }
}

extension WindowInfo {
    /// Whether another window lies over any of it.
    static func covered(_ target: WindowInfo, in list: [WindowInfo]) -> Bool {
        guard let mine = list.firstIndex(where: { $0.id == target.id }) else { return false }
        let me = getpid()
        return list[..<mine].contains {
            $0.pid != me && $0.alpha > 0 && $0.frame.intersects(target.frame)
                && !($0.pid == target.pid && $0.isBadge)
        }
    }
}

/// Two faint pixels in a corner of a display that change all the time. macOS draws a display only when
/// something in sight on it changes, and a covered window's capture waits for that: a video behind
/// another window came at 8 pictures a second without this, and at 57 with it. Main thread only.
final class Ticker {
    private var dot: NSWindow?, timer: Timer?, corner: NSPoint?

    func run(on frame: CGRect, fps: Int) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let middle = NSPoint(x: frame.midX, y: top - frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(middle) }) ?? NSScreen.screens.first else { return }
        if dot == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 2, height: 2), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.alphaValue = 0.05
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            dot = w
            timer = Timer.scheduledTimer(withTimeInterval: 1 / Double(fps), repeats: true) { _ in
                w.backgroundColor = w.backgroundColor == .black ? .darkGray : .black
            }
        }
        guard corner != screen.frame.origin else { return }
        corner = screen.frame.origin
        dot?.setFrameOrigin(screen.frame.origin)
        dot?.orderFrontRegardless()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        dot?.orderOut(nil); dot = nil
        corner = nil
    }
}

/// Accessibility: what's needed to bring one window, not just its app, to the front.
enum AX {
    static var allowed: Bool { AXIsProcessTrusted() }

    static func windows(_ pid: pid_t) -> [(id: CGWindowID, element: AXUIElement)] {
        guard allowed else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)  // (an app that hangs must not hang the input with it)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return [] }
        return elements.compactMap { e in
            var id: CGWindowID = 0
            return windowOf?(e, &id) == .success ? (id, e) : nil
        }
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Where it is on the desktop.
    static func frame(_ element: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute), CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(at as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func flag(_ element: AXUIElement, _ name: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success && (value as? Bool ?? false)
    }

    private static func text(_ element: AXUIElement, _ name: String) -> String {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value as? String ?? "" : ""
    }

    /// A sheet of that window (or a sheet of its sheet), or a window of the app that is a dialog or floats
    /// over its others.
    static func isDialog(_ id: CGWindowID, over target: CGWindowID, pid: pid_t) -> Bool {
        let all = windows(pid)
        if let w = all.first(where: { $0.id == id })?.element {
            return flag(w, kAXModalAttribute) || [kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole].contains(text(w, kAXSubroleAttribute))
        }
        func sheet(of element: AXUIElement, _ deep: Int) -> Bool {
            var value: CFTypeRef?
            guard deep < 4, AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return false }
            return (value as? [AXUIElement] ?? []).contains { e in
                guard text(e, kAXRoleAttribute) == kAXSheetRole else { return false }
                var n: CGWindowID = 0
                return windowOf?(e, &n) == .success && n == id || sheet(of: e, deep + 1)
            }
        }
        return all.first { $0.id == target }.map { sheet(of: $0.element, 0) } ?? false
    }

    static func focusedWindow(_ pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var id: CGWindowID = 0
        return windowOf?(value as! AXUIElement, &id) == .success ? id : nil
    }

    /// Puts a window over what covers it, without bringing its app to the front if that does.
    static func lift(_ id: CGWindowID, pid: pid_t) {
        guard let w = WindowInfo.one(id), w.onScreen, WindowInfo.covered(w, in: WindowInfo.all(onScreen: true)), let e = windows(pid).first(where: { $0.id == id })?.element else { return }
        AXUIElementPerformAction(e, kAXRaiseAction as CFString)
    }

    /// These steps and their order are Frame Control's (MIT, see LICENSE-frame-control).
    static func raise(_ id: CGWindowID, pid: pid_t) {
        if let w = windows(pid).first(where: { $0.id == id })?.element {
            if flag(w, kAXMinimizedAttribute) { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
