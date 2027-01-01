// The headset's pointer and keys as the Mac's. Everything here runs on one queue for all panels: the
// Mac has one cursor and one keyboard focus.
import AppKit
import Carbon.HIToolbox

final class Input {
    static let queue = DispatchQueue(label: "input", qos: .userInteractive)
    private static let source = CGEventSource(stateID: .hidSystemState)
    private static var lastDown = (time: 0.0, point: CGPoint.zero, button: 0, count: 0)

    private let window: WindowInfo, strip: Strip?, screen: CGSize?
    private var video: (width: Int, height: Int), whole: (width: Int, height: Int), above = 0   // the window's part of the picture, all of it, and the strip on top
    private var onStrip: Set<Int> = [], stripAt = CGPoint.zero   // buttons that went down there
    private var buttons = Set<Int>(), keys = Set<Int>()
    private var at: (x: Double, y: Double)?
    private var press: (frame: CGRect, video: (width: Int, height: Int))?   // when the button went down
    private var scrollRest = (x: 0.0, y: 0.0)
    private var focusedUntil = 0.0
    private var repeatTimer: DispatchSourceTimer?

    init(_ window: WindowInfo, video: (width: Int, height: Int), strip: Strip?, screen: CGSize?) { self.window = window; self.strip = strip; self.screen = screen; self.video = video; whole = video; resized(video) }

    func resized(_ size: (width: Int, height: Int)) {
        whole = size
        above = strip == nil ? 0 : Int((Strip.height * scale).rounded())
        video = (size.width, max(2, size.height - above))
    }
    /// Pixels of the picture for each point of the window.
    private var scale: Double {
        let size = outer(WindowInfo.one(window.id)?.frame.size ?? window.frame.size)
        return Double(whole.width) / max(1, Wire.shown(size, scale: Wire.fitting(size, scale: options.scale, screen: screen)).width)
    }
    private func outer(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: size.height + (strip == nil ? 0 : Strip.height)) }

    /// One command. Throws for one that isn't in the protocol, which ends the connection.
    func handle(_ message: String) throws {
        let words = message.split(separator: " ")
        func number(_ i: Int) throws -> Double {
            guard let v = Double(words[i]), v.isFinite else { throw WireError("a bad number in an input command") }
            return v
        }
        func pressed() throws -> (code: Int, down: Bool) {
            guard let code = Int(words[1]), let down = Int(words[2]), down == 0 || down == 1 else { throw WireError("a bad key state") }
            return (code, down == 1)
        }
        switch (words.first ?? "", words.count) {
        case ("blur", 1): release()
        case ("move", 3): at = (try number(1), try number(2) - Double(above)); if !stripMoved() { move() }
        case ("button", 3): let p = try pressed(); if !stripPressed(p.code - 272, p.down) { button(p.code, p.down) }
        case ("key", 3): let p = try pressed(); key(p.code, p.down)
        case ("scroll", 3):
            let x = try number(1), y = try number(2)
            guard abs(x) <= 100, abs(y) <= 100 else { throw WireError("a bad scroll amount") }
            if case .outside? = stripHit() { if strip?.isOpen != true { scroll(x, y) } } else { scroll(x, y) }
        default: throw WireError("an unknown input command")
        }
    }

    // MARK: the strip on top, and what's open from it

    /// Nil without a strip.
    private func stripHit() -> Strip.Hit? {
        guard let strip, let at else { return nil }
        return strip.hit(CGPoint(x: at.x / scale, y: at.y / scale))
    }

    private func stripMoved() -> Bool {
        guard buttons.isEmpty, let strip, let hit = stripHit() else { return false }
        switch hit {
        case .part(let part):
            strip.point(at: part)
            // With a menu open, the next one opens as soon as it's pointed at.
            if strip.isOpen, !strip.isOpen(part), let p = strip.real(part) { post(.mouseMoved, p, .left); strip.opened(part) }
        case .open(let p): strip.point(at: nil); stripAt = p; post(onStrip.isEmpty ? .mouseMoved : .leftMouseDragged, p, .left)
        case .empty: strip.point(at: nil)
        case .outside: strip.point(at: nil); return strip.isOpen
        }
        return true
    }

    private func stripPressed(_ n: Int, _ down: Bool) -> Bool {
        guard AX.allowed, (0...4).contains(n) else { return false }
        if !down {
            guard onStrip.remove(n) != nil else { return false }
            if n == 0, stripAt != .zero { post(.leftMouseUp, stripAt, .left, clicks: 1) }
            stripAt = .zero
            return true
        }
        guard buttons.isEmpty, let strip, let hit = stripHit() else { return false }
        if case .outside = hit, !strip.isOpen { return false }
        onStrip.insert(n); stripAt = .zero
        guard n == 0 else { return true }
        switch hit {
        case .part(let part): if strip.isOpen(part) { shut(strip) } else { open(part, of: strip) }
        case .open(let p): stripAt = p; post(.mouseMoved, p, .left); post(.leftMouseDown, p, .left, clicks: 1)
        case .empty, .outside: if strip.isOpen { shut(strip) }   // (as a click beside a menu does)
        }
        return true
    }

    private func shut(_ strip: Strip) {
        for down in [true, false] { postKey(kVK_Escape, down, again: false) }
        strip.opened(nil)
    }

    private func open(_ part: Strip.Part, of strip: Strip) {
        if strip.isOpen { shut(strip); usleep(60_000) }
        // The bar shows the menus of the app that's in front.
        if case .menu = part, NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid || AX.focusedWindow(window.pid) != window.id {
            AX.raise(window.id, pid: window.pid)
            for _ in 0..<40 where NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid { usleep(15_000) }
            usleep(80_000)   // (and has to draw them)
        }
        guard let p = strip.real(part) else { return log("input: a menu isn't where it was") }
        strip.opened(part)
        let bar = Int(CGWindowLevelForKey(.mainMenuWindow)), icon = Int(CGWindowLevelForKey(.statusWindow))
        if WindowInfo.all(onScreen: true).contains(where: { ($0.layer == bar || $0.layer == icon) && $0.frame.contains(p) }) {
            post(.mouseMoved, p, .left)
            post(.leftMouseDown, p, .left, clicks: 1); usleep(30_000); post(.leftMouseUp, p, .left, clicks: 1)
        } else { DispatchQueue.global().async { strip.pressByName(part) } }   // (it can take as long as the menu is open)
    }

    // MARK: the pointer

    /// Where the pointer is on the desktop. While a button is held it's worked out from where the
    /// window was at the press: a drag of the title bar moves the window, and following it would
    /// send it running from the pointer.
    private func point() -> CGPoint? {
        guard let at, let frame = press?.frame ?? WindowInfo.one(window.id)?.frame else { return nil }
        return Wire.desktopPoint(x: at.x, y: at.y, video: press?.video ?? video, frame: frame, scale: Wire.fitting(outer(frame.size), scale: options.scale, screen: screen))
    }

    /// Whether what's under the point is this window, or a menu or pop-up of its app. Other apps' windows
    /// on higher layers don't count: many are see-through and cover the whole display.
    private func isOnTop(at p: CGPoint) -> Bool {
        guard let top = WindowInfo.all(onScreen: true).first(where: { $0.alpha > 0 && $0.frame.contains(p) && $0.layer >= 0
            && ($0.pid == window.pid || $0.layer == 0) }) else { return false }
        return top.id == window.id || (top.pid == window.pid && (top.layer > 0 || top.isPart(of: window)))
    }

    /// Brings the window up so that a press lands on it, not on what covers it. False if it didn't
    /// come: then nothing is pressed.
    private func bringUp(at p: CGPoint) -> Bool {
        if isOnTop(at: p) { return true }
        AX.raise(window.id, pid: window.pid)
        for _ in 0..<30 {
            usleep(10_000)
            if isOnTop(at: p) { return true }
        }
        log("input: the window didn't come to the front, so the press was dropped")
        return false
    }

    private func post(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton, number: Int = 0, clicks: Int = 0) {
        guard let e = CGEvent(mouseEventSource: Self.source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        if number > 1 { e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number)) }
        if clicks > 0 { e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        e.flags = modifiers
        e.setIntegerValueField(.eventSourceUserData, value: Pointer.mark)
        e.post(tap: .cghidEventTap)
        let id = window.id
        DispatchQueue.main.async { Pointer.shared.laserMoved(id) }
    }

    private func move() {
        guard AX.allowed, let p = point() else { return }
        if buttons.isEmpty, Pointer.mouseIsBusy { return }
        if buttons.contains(0) { post(.leftMouseDragged, p, .left) }
        else if buttons.contains(1) { post(.rightMouseDragged, p, .right) }
        else if let other = buttons.first { post(.otherMouseDragged, p, .center, number: other) }
        else if isOnTop(at: p) { post(.mouseMoved, p, .left) }  // (hovering doesn't raise it, nor wake what covers it)
    }

    private func button(_ code: Int, _ down: Bool) {
        // evdev's BTN_LEFT, RIGHT, MIDDLE, SIDE, EXTRA are the Mac's 0 to 4
        let n = code - 272
        guard (0...4).contains(n), AX.allowed, down != buttons.contains(n),
              let p = point() ?? (down ? nil : CGEvent(source: nil)?.location) else { return }  // (let go even if the window has closed)
        let type: CGEventType = n == 0 ? (down ? .leftMouseDown : .leftMouseUp)
            : n == 1 ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .otherMouseDown : .otherMouseUp)
        let button: CGMouseButton = n == 0 ? .left : n == 1 ? .right : .center
        if down {
            guard bringUp(at: p) else { return }
            if buttons.isEmpty {
                post(.mouseMoved, p, .left)
                press = WindowInfo.one(window.id).map { ($0.frame, video) }
            }
            let last = Self.lastDown
            let again = last.button == n && now() - last.time < NSEvent.doubleClickInterval && hypot(last.point.x - p.x, last.point.y - p.y) < 6
            Self.lastDown = (now(), p, n, again ? last.count + 1 : 1)
            buttons.insert(n)
            focusedUntil = 0
        } else {
            buttons.remove(n)
        }
        post(type, p, button, number: n, clicks: Self.lastDown.button == n ? Self.lastDown.count : 1)
        if buttons.isEmpty { press = nil }
    }

    /// In wheel notches, down and right positive.
    private func scroll(_ x: Double, _ y: Double) {
        guard AX.allowed, let p = point(), bringUp(at: p) else { return }
        // A joystick sends parts of a wheel's steps, about 130 a second and up to 0.24 each when it's pushed all the way. At
        // a wheel's 40 points for a step that's slow; a wheel's own steps are whole. (Frametop has its own speed.)
        let step: Double = screen != nil && (x != x.rounded() || y != y.rounded()) ? 200 : 40
        scrollRest.x += x * step; scrollRest.y += y * step
        let dx = scrollRest.x.rounded(.towardZero), dy = scrollRest.y.rounded(.towardZero)
        guard dx != 0 || dy != 0 else { return }
        scrollRest.x -= dx; scrollRest.y -= dy
        post(.mouseMoved, p, .left)
        guard let e = CGEvent(scrollWheelEvent2Source: Self.source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0) else { return }
        e.location = p
        e.flags = modifiers
        e.post(tap: .cghidEventTap)
    }

    // MARK: the keyboard

    private var modifiers: CGEventFlags {
        var f = CGEventFlags()
        for (codes, flag) in Self.modifierKeys where !keys.isDisjoint(with: codes) { f.insert(flag) }
        return f
    }

    /// Typing goes to whatever has the focus, so this window gets it first. False if it can't.
    private func focus() -> Bool {
        if strip?.isOpen == true { return true }   // (an open menu has the keys)
        if now() < focusedUntil { return true }
        for attempt in 0..<25 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid, AX.focusedWindow(window.pid) == window.id {
                focusedUntil = now() + 0.5
                return true
            }
            if attempt == 0 { AX.raise(window.id, pid: window.pid) }
            usleep(20_000)
        }
        // Some apps don't say which window has their focus: the app in front, with this window its
        // frontmost, is as good.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
           WindowInfo.all(onScreen: true).first(where: { $0.pid == window.pid && $0.layer == 0 })?.id == window.id {
            focusedUntil = now() + 0.5
            return true
        }
        log("input: the window didn't take the focus, so the key was dropped")
        return false
    }

    private func key(_ code: Int, _ down: Bool) {
        guard let mac = Self.keyCodes[code], AX.allowed else { return }
        if down {
            guard !keys.contains(code), focus() else { return }
            keys.insert(code)
        } else {
            guard keys.remove(code) != nil else { return }
        }
        repeatTimer?.cancel()
        repeatTimer = nil
        postKey(mac, down, again: false)
        // The Mac repeats a real keyboard's held keys, not posted ones.
        if down, !Self.modifierKeys.contains(where: { $0.0.contains(code) }), code != 58 {
            let timer = DispatchSource.makeTimerSource(queue: Self.queue)
            timer.schedule(deadline: .now() + NSEvent.keyRepeatDelay, repeating: max(0.015, NSEvent.keyRepeatInterval))
            timer.setEventHandler { [weak self] in self?.postKey(mac, true, again: true) }
            timer.resume()
            repeatTimer = timer
        }
    }

    private func postKey(_ mac: Int, _ down: Bool, again: Bool) {
        guard let e = CGEvent(keyboardEventSource: Self.source, virtualKey: CGKeyCode(mac), keyDown: down) else { return }
        // Its own flags (the arrows' and function keys') stay; the modifiers are the ones held here.
        e.flags = e.flags.subtracting([.maskShift, .maskControl, .maskAlternate, .maskCommand]).union(modifiers)
        if again { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        e.post(tap: .cghidEventTap)
    }

    /// Lets go of everything this panel holds.
    func release() {
        repeatTimer?.cancel()
        repeatTimer = nil
        for code in keys { keys.remove(code); if let mac = Self.keyCodes[code] { postKey(mac, false, again: false) } }
        for n in buttons { button(272 + n, false) }
        for n in onStrip { _ = stripPressed(n, false) }
        strip?.point(at: nil)
        buttons.removeAll()
        press = nil
        focusedUntil = 0
    }

    private static let modifierKeys: [(Set<Int>, CGEventFlags)] = [
        ([42, 54], .maskShift), ([29, 97], .maskControl), ([56, 100], .maskAlternate), ([125, 126], .maskCommand)]

    /// Linux's key codes (input-event-codes.h) as the Mac's. Meta is Command and Alt is Option, as
    /// Sunshine has them.
    static let keyCodes: [Int: Int] = [
        1: kVK_Escape, 2: kVK_ANSI_1, 3: kVK_ANSI_2, 4: kVK_ANSI_3, 5: kVK_ANSI_4, 6: kVK_ANSI_5, 7: kVK_ANSI_6, 8: kVK_ANSI_7,
        9: kVK_ANSI_8, 10: kVK_ANSI_9, 11: kVK_ANSI_0, 12: kVK_ANSI_Minus, 13: kVK_ANSI_Equal, 14: kVK_Delete, 15: kVK_Tab,
        16: kVK_ANSI_Q, 17: kVK_ANSI_W, 18: kVK_ANSI_E, 19: kVK_ANSI_R, 20: kVK_ANSI_T, 21: kVK_ANSI_Y, 22: kVK_ANSI_U,
        23: kVK_ANSI_I, 24: kVK_ANSI_O, 25: kVK_ANSI_P, 26: kVK_ANSI_LeftBracket, 27: kVK_ANSI_RightBracket, 28: kVK_Return,
        29: kVK_Control, 30: kVK_ANSI_A, 31: kVK_ANSI_S, 32: kVK_ANSI_D, 33: kVK_ANSI_F, 34: kVK_ANSI_G, 35: kVK_ANSI_H,
        36: kVK_ANSI_J, 37: kVK_ANSI_K, 38: kVK_ANSI_L, 39: kVK_ANSI_Semicolon, 40: kVK_ANSI_Quote, 41: kVK_ANSI_Grave,
        42: kVK_Shift, 43: kVK_ANSI_Backslash, 44: kVK_ANSI_Z, 45: kVK_ANSI_X, 46: kVK_ANSI_C, 47: kVK_ANSI_V, 48: kVK_ANSI_B,
        49: kVK_ANSI_N, 50: kVK_ANSI_M, 51: kVK_ANSI_Comma, 52: kVK_ANSI_Period, 53: kVK_ANSI_Slash, 54: kVK_RightShift,
        55: kVK_ANSI_KeypadMultiply, 56: kVK_Option, 57: kVK_Space, 58: kVK_CapsLock, 59: kVK_F1, 60: kVK_F2, 61: kVK_F3,
        62: kVK_F4, 63: kVK_F5, 64: kVK_F6, 65: kVK_F7, 66: kVK_F8, 67: kVK_F9, 68: kVK_F10, 69: kVK_ANSI_KeypadClear,
        71: kVK_ANSI_Keypad7, 72: kVK_ANSI_Keypad8, 73: kVK_ANSI_Keypad9, 74: kVK_ANSI_KeypadMinus, 75: kVK_ANSI_Keypad4,
        76: kVK_ANSI_Keypad5, 77: kVK_ANSI_Keypad6, 78: kVK_ANSI_KeypadPlus, 79: kVK_ANSI_Keypad1, 80: kVK_ANSI_Keypad2,
        81: kVK_ANSI_Keypad3, 82: kVK_ANSI_Keypad0, 83: kVK_ANSI_KeypadDecimal, 86: kVK_ISO_Section, 87: kVK_F11, 88: kVK_F12,
        96: kVK_ANSI_KeypadEnter, 97: kVK_RightControl, 98: kVK_ANSI_KeypadDivide, 100: kVK_RightOption, 102: kVK_Home,
        103: kVK_UpArrow, 104: kVK_PageUp, 105: kVK_LeftArrow, 106: kVK_RightArrow, 107: kVK_End, 108: kVK_DownArrow,
        109: kVK_PageDown, 110: kVK_Help, 111: kVK_ForwardDelete, 113: kVK_Mute, 114: kVK_VolumeDown, 115: kVK_VolumeUp,
        117: kVK_ANSI_KeypadEquals, 125: kVK_Command, 126: kVK_RightCommand, 183: kVK_F13, 184: kVK_F14, 185: kVK_F15,
        186: kVK_F16, 187: kVK_F17, 188: kVK_F18, 189: kVK_F19, 190: kVK_F20]
}
