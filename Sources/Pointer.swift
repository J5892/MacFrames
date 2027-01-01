// The Mac's own pointer, moved with its mouse or trackpad, among the panels in the headset. Two things, each with a
// switch: past a window's edge it goes on in the panel that's next to it in the headset, wherever that window is on the
// Mac; and when the mouse starts to move it goes to the panel that's looked at, if that's another than it's in. Where the panels are, and where the eyes
// look, comes from the headset (headset/vr.h), and what follows from that is in Panels.swift. Main queue only.
import AppKit
import Carbon.HIToolbox

final class Pointer {
    static let shared = Pointer()
    /// On events this app posts, so that they aren't taken for the mouse's.
    static let mark: Int64 = 0x4d46_7074

    struct Window { var id: CGWindowID, pid: pid_t, panel: Panel? }
    private(set) var windows: [Int: Window] = [:]        // by the session's number
    private var gaze = Gaze<Int>(), gazeFrom: Int?
    private var monitors: [Any] = []
    private var inside: Int? { didSet { let id = across || follows ? inside.flatMap { windows[$0]?.id } : nil; Self.lock.withLock { Self.holder = id } } }   // the panel whose window the pointer is in
    private var last = CGPoint.zero, moved = 0.0, laser = 0.0, locked = 0.0, push = 0.0
    private var away: [CGWindowID: CGRect] = [:]         // those on a desktop that isn't shown now
    private var frames: [CGWindowID: CGRect] = [:], framesAt = 0.0, looked = 0.0
    private static let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0            // (or the mouse stands still for a moment after each jump)
        return s
    }()

    var onChange: () -> Void = {}                        // the switches
    var across = false { didSet { changed("pointerAcross", across) } }
    var follows = false { didSet { changed("pointerGaze", follows) } }
    private var kept = false
    /// The switches are as they were left, and are kept from now on. (The tests don't, for those are the real app's.)
    func remember() {
        across = UserDefaults.standard.bool(forKey: "pointerAcross"); follows = UserDefaults.standard.bool(forKey: "pointerGaze")
        kept = true
    }
    var state: [String: Any] { ["across": across, "gaze": follows] }

    private func changed(_ key: String, _ on: Bool) {
        if kept { UserDefaults.standard.set(on, forKey: key) }
        log("pointer: across panels \(across ? "on" : "off"), to where you look \(follows ? "on" : "off")")
        watch()
        onChange()
    }

    // MARK: from the headset

    func add(_ session: Int, _ window: WindowInfo) { windows[session] = Window(id: window.id, pid: window.pid, panel: nil); watch() }
    func remove(_ session: Int) {
        guard windows.removeValue(forKey: session) != nil else { return }
        if inside == session { inside = nil }
        if gazeFrom == session { gazeFrom = nil; gaze.stop() }
        watch()
    }
    func place(_ session: Int, _ panel: Panel?) { windows[session]?.panel = panel }
    func look(_ session: Int, from eye: SIMD3<Double>, along way: SIMD3<Double>) {
        gazeFrom = session
        gaze.look(from: eye, along: way, in: panels, at: now())
    }
    func lookedAway(_ session: Int) { if gazeFrom == session { gazeFrom = nil; gaze.stop() } }
    /// The laser has moved the pointer into a window: for a moment it's the laser's.
    func laserMoved(_ window: CGWindowID) { laser = now(); inside = windows.first { $0.value.id == window }?.key }
    /// Whether the mouse was moved just now, so that a laser that only lies on a panel doesn't take the pointer away.
    /// From any queue.
    static var mouseIsBusy: Bool { lock.withLock { now() < busyUntil } }
    private static let lock = NSLock()
    private static var busyUntil = 0.0, holder: CGWindowID?
    /// The window the pointer was brought into, or came into, from any queue. Something on the Mac may cover it.
    static var window: CGWindowID? { lock.withLock { holder } }

    private var panels: [Int: Panel] { windows.compactMapValues(\.panel) }

    // MARK: the strip on top of a window

    private var strips: [Int: (strip: Strip, id: CGWindowID, pid: pid_t)] = [:]
    /// The pointer is on the Mac's real menu bar, or in a menu of it, for the strip of that panel.
    private var onBar: (session: Int, x: Double, since: Double, raised: Bool)?
    private var stripFrames: [Int: CGRect] = [:], stripFramesAt = 0.0

    func strip(_ session: Int, _ strip: Strip?, on window: WindowInfo?) {
        if let strip, let window { strips[session] = (strip, window.id, window.pid) } else {
            guard strips.removeValue(forKey: session) != nil else { return }
            if onBar?.session == session { onBar = nil }
        }
        watch()
    }

    private func jump(to p: CGPoint) {
        guard let e = CGEvent(mouseEventSource: Self.source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        e.post(tap: .cghidEventTap)
        last = p; push = 0
    }

    /// The strip isn't anywhere on the Mac's displays. So past the top of its window the pointer goes to the same place on
    /// the real menu bar, where everything works, and is drawn in the strip; and from there back into the window.
    /// Whether that's all there is to do about this move.
    private func stripMoved(_ p: CGPoint, _ d: CGVector, _ t: Double) -> Bool {
        guard !strips.isEmpty, AX.allowed else { return false }
        if t - stripFramesAt > 0.1 {
            stripFramesAt = t
            stripFrames = strips.compactMapValues { s in WindowInfo.one(s.id).flatMap { $0.onScreen ? $0.frame : nil } }
        }
        if let on = onBar, let (strip, _, _) = strips[on.session], let f = stripFrames[on.session] {
            guard let bar = Strip.bar(near: p) else { onBar = nil; return false }
            if bar.insetBy(dx: 0, dy: -1).contains(p) {
                strip.pointer(at: p, on: bar)
                onBar?.x = strip.here(p.x) ?? on.x
                if strip.isOpen { if let part = strip.part(there: p.x), !strip.isOpen(part) { strip.opened(part) } }
                else if !on.raised, t - on.since > 0.15 { front(on.session) }
                // Up and out again, to the panel above.
                if across, !strip.isOpen, d.dy < 0, abs(d.dy) > abs(d.dx), p.y <= bar.minY + 1 {
                    push += abs(d.dy)
                    if push > 40 { onBar = nil; strip.pointer(at: nil, on: bar); inside = on.session; leave(on.session, at: CGPoint(x: f.minX + on.x, y: f.minY), through: .top) }
                } else { push = 0 }
                return true
            }
            strip.pointer(at: nil, on: bar)
            if strip.isOpen, strip.holds(p) ?? true { return true }   // (in its menu, or on the way there)
            onBar = nil; inside = on.session
            let below: CGFloat = min(20, max(0, p.y - bar.maxY))
            let at = strip.back(p, from: last) ?? CGPoint(x: CGFloat(on.x), y: below + 4)
            let to = CGPoint(x: f.minX + min(max(at.x, 3), f.width - 4), y: f.minY + min(max(at.y, 3), f.height - 4))
            // The menu stays open, as it does on the Mac. Where the real one covers that place in the real window, the
            // pointer would be back in it: then it goes on from where it is.
            if strip.isOpen, strip.has(to), f.contains(p) { return true }
            jump(to: to)
            return true
        }
        onBar = nil
        for (session, s) in strips {
            guard let f = stripFrames[session] else { continue }
            if s.strip.isOpen {
                // A menu the laser opened, or that the pointer isn't in yet.
                if s.strip.has(p) { onBar = (session, 0, t, true); return true }
                if f.contains(p), let real = s.strip.inside(CGPoint(x: p.x - f.minX, y: p.y - f.minY)) { onBar = (session, 0, t, true); jump(to: real); return true }
            }
            guard d.dy < 0, f.insetBy(dx: -1, dy: -1).contains(last), p.y < f.minY || pinnedAtTop(p, f), inside == session || top(last) == s.id else { continue }
            guard let to = s.strip.there(p.x - f.minX) else { continue }
            onBar = (session, p.x - f.minX, t, NSWorkspace.shared.frontmostApplication?.processIdentifier == s.pid)
            inside = session
            jump(to: to)
            if let bar = Strip.bar(near: to) { s.strip.pointer(at: to, on: bar) }
            return true
        }
        return false
    }

    private func top(_ p: CGPoint) -> CGWindowID? { WindowInfo.all(onScreen: true).first { $0.layer == 0 && $0.alpha > 0 && !$0.isBadge && $0.frame.contains(p) }?.id }
    private func pinnedAtTop(_ p: CGPoint, _ f: CGRect) -> Bool {
        var n: UInt32 = 0
        return p.y - f.minY < 2 && CGGetDisplaysWithPoint(CGPoint(x: p.x, y: p.y - 2), 0, nil, &n) == .success && n == 0
    }

    /// The bar has the menus of the app that's in front. Only once the pointer has stayed: on its way to a panel
    /// above, it leaves the apps as they are.
    private func front(_ session: Int) {
        guard let s = strips[session] else { return }
        onBar?.raised = true
        Input.queue.async {
            AX.raise(s.id, pid: s.pid)
            for _ in 0..<40 where NSWorkspace.shared.frontmostApplication?.processIdentifier != s.pid { usleep(15_000) }
            usleep(60_000)
            s.strip.read()
            DispatchQueue.main.async {
                // (they're in other places than the app's before)
                guard let on = self.onBar, on.session == session, !s.strip.isOpen, let to = s.strip.there(on.x) else { return }
                self.jump(to: to)
                if let bar = Strip.bar(near: to) { s.strip.pointer(at: to, on: bar) }
            }
        }
    }

    /// A press on the real bar opens a menu there: it's to be shown here.
    private func stripPressed(_ p: CGPoint) {
        guard let on = onBar, let s = strips[on.session], let bar = Strip.bar(near: p), bar.contains(p) else { return }
        if let part = s.strip.part(there: p.x) { s.strip.opened(s.strip.isOpen(part) ? nil : part) }
    }

    // MARK: the mouse

    private func watch() {
        let wanted = (across || follows) && !windows.isEmpty || !strips.isEmpty
        if wanted, monitors.isEmpty {
            let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            // (one for events of other apps, one for this app's own windows)
            if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] in self?.event($0) }) { monitors.append(m) }
            if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] in self?.event($0); return $0 }) { monitors.append(m) }
        } else if !wanted, !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []; inside = nil; clicks.watch(nil)
        }
    }

    private func event(_ e: NSEvent) {
        guard let c = e.cgEvent, c.getIntegerValueField(.eventSourceUserData) != Self.mark else { return }
        let p = c.location, delta = CGVector(dx: e.deltaX, dy: e.deltaY)
        if e.type == .leftMouseDown { return stripPressed(p) }
        if let w = clicks.window, inside.flatMap({ windows[$0]?.id }) != w.id { clicks.watch(nil) }
        guard delta.dx != 0 || delta.dy != 0 else { return }
        let t = now(), rested = t - moved
        moved = t
        Self.lock.withLock { Self.busyUntil = t + 1 }
        defer { last = p }
        guard e.type == .mouseMoved, NSEvent.pressedMouseButtons == 0, t - laser > 0.4, t > locked else { push = 0; return }
        if t - framesAt > 0.1 {
            framesAt = t
            frames = [:]; away = [:]
            for w in windows.values where w.panel != nil { if let i = WindowInfo.one(w.id) { if i.onScreen { frames[w.id] = i.frame } else { away[w.id] = i.frame } } }
        }
        // Only over to another panel, and only when the mouse is taken up again: looking about moves nothing.
        if follows, rested > 0.3, let on = gaze.rests(t), on.id != here(last == .zero ? p : last), let w = windows[on.id], let f = frames[w.id] ?? away[w.id], !busy() {
            // Not to the very edge, where the next move would lead out again.
            return go(on.id, w, f, min(max(on.u, 0.04), 0.96), min(max(on.v, 0.04), 0.96), "looked at")
        }
        if stripMoved(p, delta, t) { return }
        guard across else { if let now = inside, !contains(now, p) { inside = nil }; return }
        if let now = inside, contains(now, p) {
            // At the edge of the display it can't get out, however far the mouse moves.
            guard let edge = pinned(now, p, delta) else { push = 0; return }
            push += edge == .left || edge == .right ? abs(delta.dx) : abs(delta.dy)
            if push > 40 { push = 0; leave(now, at: p, through: edge) }
            return
        }
        push = 0
        if let now = inside {
            inside = nil
            if let f = windows[now].flatMap({ frames[$0.id] }), f.insetBy(dx: -1, dy: -1).contains(last), let edge = side(of: f, from: last, to: p) { leave(now, at: p, through: edge) }
            return
        }
        // Not in a panel's window so far: is it in one now? (Seldom enough: the list of all windows takes a moment.)
        if t - looked > 0.1 {
            looked = t
            inside = under(p)
        }
    }

    /// The panel whose window is on top at a point of the desktop.
    private func under(_ p: CGPoint) -> Int? {
        guard let top = WindowInfo.all(onScreen: true).first(where: { $0.layer == 0 && $0.alpha > 0 && !$0.isBadge && $0.frame.contains(p) }) else { return nil }
        return windows.first { $0.value.id == top.id && $0.value.panel != nil }?.key
    }

    /// The panel the pointer is in: the one it was brought to or came into, even if something on the Mac covers it.
    private func here(_ p: CGPoint) -> Int? { if let on = onBar { return on.session }; if let now = inside, contains(now, p) { return now }; return under(p) }

    private func contains(_ session: Int, _ p: CGPoint) -> Bool { windows[session].flatMap { frames[$0.id] }.map { $0.contains(p) } ?? false }

    /// The edge the pointer is held at by the end of the displays, if the mouse is moving that way.
    private func pinned(_ session: Int, _ p: CGPoint, _ d: CGVector) -> Panels.Edge? {
        guard let f = windows[session].flatMap({ frames[$0.id] }) else { return nil }
        func out(_ x: Double, _ y: Double) -> Bool {
            var n: UInt32 = 0
            return CGGetDisplaysWithPoint(CGPoint(x: p.x + x, y: p.y + y), 0, nil, &n) == .success && n == 0
        }
        if d.dx < 0, abs(d.dx) > abs(d.dy), p.x - f.minX < 2, out(-2, 0) { return .left }
        if d.dx > 0, abs(d.dx) > abs(d.dy), f.maxX - p.x < 3, out(3, 0) { return .right }
        if d.dy < 0, abs(d.dy) > abs(d.dx), p.y - f.minY < 2, out(0, -2) { return .top }
        if d.dy > 0, abs(d.dy) > abs(d.dx), f.maxY - p.y < 3, out(0, 3) { return .bottom }
        return nil
    }

    /// The edge a way out of a frame crosses first.
    private func side(of f: CGRect, from a: CGPoint, to b: CGPoint) -> Panels.Edge? {
        var best: (Double, Panels.Edge)?
        func cross(_ from: Double, _ to: Double, _ line: Double, _ e: Panels.Edge) {
            guard to != from else { return }
            let k = (line - from) / (to - from)
            if k >= -0.01, best == nil || k < best!.0 { best = (k, e) }
        }
        if b.x < f.minX { cross(a.x, b.x, f.minX, .left) } else if b.x >= f.maxX { cross(a.x, b.x, f.maxX, .right) }
        if b.y < f.minY { cross(a.y, b.y, f.minY, .top) } else if b.y >= f.maxY { cross(a.y, b.y, f.maxY, .bottom) }
        return best?.1
    }

    /// With a menu open the pointer has things to do outside the window.
    private func busy() -> Bool {
        let list = WindowInfo.all(onScreen: true)
        return list.contains { $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) && $0.alpha > 0 && $0.frame.width > 4 && $0.frame.height > 4 }
    }

    private func leave(_ session: Int, at p: CGPoint, through edge: Panels.Edge) {
        guard let w = windows[session], let f = frames[w.id], f.width > 1, f.height > 1 else { return }
        let u = min(max((p.x - f.minX) / f.width, 0), 1), v = min(max((f.maxY - p.y) / f.height, 0), 1)
        let from: (Double, Double) = switch edge { case .left: (0, v); case .right: (1, v); case .top: (u, 1); case .bottom: (u, 0) }
        let there = windows.filter { frames[$0.value.id] != nil || away[$0.value.id] != nil }.compactMapValues(\.panel)
        guard let to = Panels.next(from: session, from.0, from.1, through: edge, in: there), let next = windows[to.id], let g = frames[next.id] ?? away[next.id], !busy() else { return }
        go(to.id, next, g, to.u, to.v, "next to it")
    }

    /// Puts the pointer into a panel's window, at a part of its width from the left and of its height from below.
    private func go(_ session: Int, _ w: Window, _ f: CGRect, _ u: Double, _ v: Double, _ why: String) {
        guard AX.allowed else { return }
        if frames[w.id] == nil { return fetch(session, w, u, v, why) }
        let p = CGPoint(x: min(max(f.minX + f.width * u, f.minX + 4), f.maxX - 5), y: min(max(f.maxY - f.height * v, f.minY + 4), f.maxY - 5))
        guard let e = CGEvent(mouseEventSource: Self.source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        e.post(tap: .cghidEventTap)
        if let on = onBar { strips[on.session]?.strip.pointer(at: nil, on: .zero); onBar = nil }
        inside = session; locked = now() + 0.12; last = p; push = 0
        log("pointer: to connection \(session)'s window, \(why)")
        // A click goes to what's on top there, so the window comes up if something covers it. Only once the
        // pointer has stayed: on its way across it leaves the windows as they are.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.inside == session else { return }
            Input.queue.async {
                AX.lift(w.id, pid: w.pid)
                usleep(50_000)
                DispatchQueue.main.async { if self.inside == session { self.clicks.watch(self.under(p) == session ? nil : w) } }
            }
        }
    }
    private let clicks = Clicks()

    /// The window is on a desktop that isn't shown. macOS only goes there with the focus, as for a click, and takes a
    /// moment to; the pointer follows once the window is there.
    private func fetch(_ session: Int, _ w: Window, _ u: Double, _ v: Double, _ why: String) {
        locked = now() + 2; push = 0
        log("pointer: connection \(session)'s window is on another desktop")
        Input.queue.async {
            AX.raise(w.id, pid: w.pid)
            var there: CGRect?
            for _ in 0..<75 {
                usleep(20_000)
                // (it slides in: it's there once it stays where it is)
                guard let i = WindowInfo.one(w.id), i.onScreen else { there = nil; continue }
                if i.frame == there { break }
                there = i.frame
            }
            DispatchQueue.main.async {
                self.locked = 0
                guard let there, self.windows[session] != nil else { return log("pointer: that desktop didn't come") }
                self.away[w.id] = nil; self.frames[w.id] = there
                self.go(session, w, there, u, v, why)
            }
        }
    }

    // MARK: the shortcuts

    private var keys: [EventHotKeyRef?] = []
    /// Control-Option-Command with P for the panels and G for the gaze, in any app.
    func shortcuts() {
        guard keys.isEmpty else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            if id.id == 1 { Pointer.shared.across.toggle() } else { Pointer.shared.follows.toggle() }
            return noErr
        }, 1, &kind, nil, nil)
        for (n, key) in [(1, kVK_ANSI_P), (2, kVK_ANSI_G)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x4d46_7074, id: UInt32(n)), GetApplicationEventTarget(), 0, &ref)
            if status != noErr { log("pointer: another app has the shortcut \(n == 1 ? "Control-Option-Command-P" : "Control-Option-Command-G")") }
            keys.append(ref)
        }
    }
}

/// macOS doesn't put a window over those of the app that has the focus without giving it the focus. So the pointer can
/// be in a panel whose window is still covered there, and a click would go to what covers it. While that is so, a press
/// waits here until its window has come up, focus and all, and then goes on. Main thread only.
private final class Clicks {
    private(set) var window: Pointer.Window?
    private var tap: CFMachPort?, loop: CFRunLoopSource?
    private var held: [CGEvent] = [], raising = false

    func watch(_ w: Pointer.Window?) {
        window = w
        if w != nil, tap == nil {
            let kinds: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged]
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: kinds.reduce(0) { $0 | 1 << $1.rawValue }, callback: { _, type, event, me in
                Unmanaged<Clicks>.fromOpaque(me!).takeUnretainedValue().came(type, event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let tap else { return }
            loop = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        } else if w == nil, !raising { stop() }
    }

    private func stop() {
        if let loop { CFRunLoopRemoveSource(CFRunLoopGetMain(), loop, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; loop = nil; window = nil
    }

    /// Whether the event may go on.
    private func came(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard type != .tapDisabledByTimeout, type != .tapDisabledByUserInput else { DispatchQueue.main.async { self.stop() }; return true }
        guard event.getIntegerValueField(.eventSourceUserData) != Pointer.mark else { return true }
        if !raising {
            guard type == .leftMouseDown || type == .rightMouseDown, let w = window else { return true }
            raising = true
            let p = event.location
            Input.queue.async {
                AX.raise(w.id, pid: w.pid)
                for _ in 0..<30 {
                    if WindowInfo.all(onScreen: true).first(where: { $0.layer == 0 && $0.alpha > 0 && !$0.isBadge && $0.frame.contains(p) })?.id == w.id { break }
                    usleep(10_000)
                }
                DispatchQueue.main.async { self.release() }
            }
        }
        if let copy = event.copy() { held.append(copy) }
        return false
    }

    private func release() {
        let events = held
        held = []; raising = false
        stop()
        for e in events { e.setIntegerValueField(.eventSourceUserData, value: Pointer.mark); e.post(tap: .cgSessionEventTap) }
    }
}
