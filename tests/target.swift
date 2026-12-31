// target: a window for tests/real.js. It prints where its parts are and every event it gets, a JSON
// line each, and takes commands on stdin: size W H, animate 0|1, panel 0|1, sheet, back, front, where, text, clear, quit.
import AppKit

func say(_ d: [String: Any]) {
    FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: d, options: .sortedKeys) + [10])
}
final class Canvas: NSView {
    var count = 0, drawn = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_: NSRect) {
        drawn += 1
        for (i, c) in [NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                       NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)].enumerated() {
            c.setFill(); NSRect(x: CGFloat(i) * bounds.width / 4, y: 0, width: bounds.width / 4, height: bounds.height).fill()
        }
        NSColor.black.setFill(); NSRect(x: CGFloat(count * 6 % Int(bounds.width)), y: 10, width: 12, height: 60).fill()
        ("Small text to read: The quick brown fox 0123456789 #\(count)" as NSString).draw(at: NSPoint(x: bounds.width * 0.76, y: 20),
            withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
    }
    func event(_ name: String, _ e: NSEvent, _ more: [String: Any] = [:]) {
        let p = convert(e.locationInWindow, from: nil)
        say(["event": name, "x": Double(p.x), "y": Double(p.y)].merging(more) { $1 })
    }
    override func mouseDown(with e: NSEvent) { event("down", e, ["clicks": e.clickCount, "shift": e.modifierFlags.contains(.shift)]) }
    override func mouseUp(with e: NSEvent) { event("up", e) }
    override func mouseDragged(with e: NSEvent) { event("drag", e) }
    override func otherMouseDown(with e: NSEvent) { event("other", e, ["number": e.buttonNumber]) }
    override func scrollWheel(with e: NSEvent) { event("scroll", e, ["dx": Double(e.scrollingDeltaX), "dy": Double(e.scrollingDeltaY)]) }
    override func menu(for _: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for i in 1...6 { m.addItem(NSMenuItem(title: "Choice number \(i)", action: #selector(App.chosen(_:)), keyEquivalent: "")); m.items.last!.target = NSApp.delegate as AnyObject; m.items.last!.tag = i }
        return m
    }
}
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let canvas = Canvas(frame: NSRect(x: 0, y: 300, width: 800, height: 260))
    let scroller = NSTextView.scrollableTextView()
    lazy var text = scroller.documentView as! NSTextView
    let choice = NSPopUpButton(frame: NSRect(x: 20, y: 260, width: 200, height: 28), pullsDown: false)
    var panel: NSPanel?, bubble: NSWindow?, files: NSOpenPanel?, timer: Timer?
    func applicationDidFinishLaunching(_: Notification) {
        window.title = "Window panel test"
        let v = window.contentView!
        canvas.autoresizingMask = [.width, .minYMargin]; choice.autoresizingMask = [.minYMargin]
        scroller.frame = NSRect(x: 20, y: 20, width: 760, height: 220); scroller.autoresizingMask = [.width, .height]
        choice.addItems(withTitles: ["One", "Two", "Three", "Four"]); choice.target = self; choice.action = #selector(picked)
        text.isAutomaticSpellingCorrectionEnabled = false; text.isAutomaticTextCompletionEnabled = false; text.isAutomaticQuoteSubstitutionEnabled = false
        text.isContinuousSpellCheckingEnabled = false; text.inlinePredictionType = .no; text.font = .systemFont(ofSize: 13); text.delegate = self
        v.addSubview(canvas); v.addSubview(choice); v.addSubview(scroller)
        window.delegate = self
        let edit = NSMenu(title: "Edit"), bar = NSMenu()  // (Command-A and Command-X are its items)
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for m in [NSMenu(), edit] { let i = NSMenuItem(); i.submenu = m; bar.addItem(i) }
        NSApp.mainMenu = bar
        let s = NSScreen.screens[0].frame
        window.setFrameTopLeftPoint(NSPoint(x: s.minX + 160, y: s.maxY - 140))
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.place() }
        Thread.detachNewThread { while let line = readLine() { DispatchQueue.main.async { self.command(line) } }; exit(0) }
    }
    /// Middles, in points from the window's top left.
    func place() {
        let f = window.frame
        func mid(_ v: NSView) -> [Double] { let r = v.convert(v.bounds, to: nil); return [Double(r.midX), Double(f.height - r.midY)] }
        say(["event": "place", "drawn": canvas.drawn, "id": window.windowNumber, "w": Double(f.width), "h": Double(f.height), "x": Double(f.minX), "top": Double(NSScreen.screens[0].frame.maxY - f.maxY),
             "canvas": mid(canvas), "canvasSize": [Double(canvas.bounds.width), Double(canvas.bounds.height)], "text": mid(scroller), "choice": mid(choice)])
    }
    func command(_ line: String) {
        let w = line.split(separator: " ").map(String.init)
        switch w.first ?? "" {
        case "size": window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - Double(w[2])!, width: Double(w[1])!, height: Double(w[2])!), display: true); place()
        case "animate":
            timer?.invalidate()
            if w[1] == "1" { timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in self.canvas.count += 1; self.canvas.needsDisplay = true } }
        case "panel":
            panel?.orderOut(nil); panel = nil
            if w[1] != "0" {
                let p = NSPanel(contentRect: NSRect(x: window.frame.minX + 300, y: window.frame.minY + 60, width: 220, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.level = .popUpMenu; p.backgroundColor = .orange
                if w[1] == "2" {  // looks like a menu: see-through, blurred and round
                    let e = NSVisualEffectView(); e.material = .menu; e.state = .active; e.wantsLayer = true; e.layer?.cornerRadius = 10
                    let t = NSTextField(labelWithString: "Open Link in New Tab"); t.frame.origin = NSPoint(x: 16, y: 260); e.addSubview(t)
                    p.isOpaque = false; p.backgroundColor = .clear; p.contentView = e
                }
                p.orderFrontRegardless(); panel = p
            }
        case "bubble":  // a window of its own in the corner, as Chrome shows a link's address: its shadow is a point past the window's edges
            if let b = bubble { window.removeChildWindow(b); b.orderOut(nil); bubble = nil }
            if w[1] == "1" {
                let b = NSWindow(contentRect: NSRect(x: window.frame.minX - 1, y: window.frame.minY - 1, width: 260, height: 22), styleMask: [.borderless], backing: .buffered, defer: false)
                b.backgroundColor = .darkGray; b.ignoresMouseEvents = true
                window.addChildWindow(b, ordered: .above); bubble = b
            }
        case "back": window.orderBack(nil)
        case "sheet":
            let a = NSAlert(); a.messageText = "Save the changes?"; a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: window) { r in say(["event": "answered", "first": r == .alertFirstButtonReturn]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { let b = a.buttons[0], r = b.convert(b.bounds, to: nil), o = a.window.frame, f = self.window.frame
                say(["event": "sheet", "button": [Double(o.minX + r.midX - f.minX), Double(f.maxY - o.minY - r.midY)]]) }
        case "unsheet": if let a = window.attachedSheet { window.endSheet(a) }
        case "files":  // to choose one, on the window; "files alone": in front of it; "files done": closed again
            if w.count > 1, w[1] == "done" { if let p = files { p === window.attachedSheet ? window.endSheet(p) : NSApp.stopModal(); p.orderOut(nil) }; files = nil; break }
            let p = NSOpenPanel(); files = p
            p.directoryURL = URL(fileURLWithPath: "/System/Library/Sounds")
            if w.count > 1 { RunLoop.main.perform { p.runModal() } } else { p.beginSheetModal(for: window) { _ in } }
        case "front": NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        case "where": place()
        case "text": say(["event": "text", "text": text.string, "selected": text.selectedRange().length])
        case "clear": text.string = ""
        case "quit": exit(0)
        default: break
        }
    }
    @objc func picked() { say(["event": "picked", "title": choice.titleOfSelectedItem ?? ""]) }
    @objc func chosen(_ i: NSMenuItem) { say(["event": "chosen", "tag": i.tag]) }
    func windowDidBecomeKey(_: Notification) { say(["event": "key", "on": true]) }
    func windowDidResignKey(_: Notification) { say(["event": "key", "on": false]) }
}
let d = App()
NSApplication.shared.delegate = d
NSApp.setActivationPolicy(.regular)
NSApp.run()
