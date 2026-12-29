// MacFrames: this Mac's app windows as panels in a Steam Frame.
import AppKit

if getppid() == 1 {  // opened as an app: its log goes to a file
    let folder = NSHomeDirectory() + "/Library/Logs/MacFrames"
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    freopen(folder + "/macframes.log", "a", stdout)
}
var options = Options(), headless = false
options.pattern = UserDefaults.standard.bool(forKey: "testPicture")
if UserDefaults.standard.double(forKey: "scale") >= 0.5 { options.scale = min(3, UserDefaults.standard.double(forKey: "scale")) }
var arguments = CommandLine.arguments.dropFirst()
while let a = arguments.popFirst() {
    switch a {
    case "--headless": headless = true
    case "--pattern": options.pattern = true
    case "--noise": options.noise = true
    case "--only-pattern": options.pattern = true; options.only = true
    case "--port": options.port = arguments.popFirst().flatMap(UInt16.init) ?? options.port
    case "--listen": options.listen = arguments.popFirst()
    case "--sunshine": options.sunshine = arguments.popFirst()
    case "--own-port": options.ownPort = arguments.popFirst().flatMap(UInt16.init) ?? options.ownPort
    case "--own": options.own = arguments.popFirst()
    case "--scale": options.scale = arguments.popFirst().flatMap(Double.init) ?? 1
    case "--windows":
        for (w, minimized) in WindowInfo.shareable() { print(w.uuid, w.app, "\(Int(w.frame.width))x\(Int(w.frame.height))", w.onScreen ? "" : minimized ? "minimized" : "elsewhere", w.title) }
        exit(0)
    default: break  // (macOS adds its own)
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let server: Server
    var item: NSStatusItem?
    private lazy var pairWindow = PairWindow(server)

    init(_ server: Server) { self.server = server }

    func applicationDidFinishLaunching(_: Notification) {
        if !headless {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "MacFrames")
            item.menu = NSMenu()
            item.menu?.delegate = self
            self.item = item
            server.onChange = { [weak self] in
                guard let self else { return }
                self.item?.button?.appearsDisabled = !self.server.sessions.contains { $0.kind == .stream }
            }
        }
        log("started: Screen Recording \(CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed"), Accessibility \(AX.allowed ? "allowed" : "not allowed")")
        server.start()
        if headless, options.own != nil { readCommands() }
    }

    /// For the tests, in the window's place: "pair", "code 123456", "close" and "forget", a line each.
    private func readCommands() {
        FileHandle.standardInput.readabilityHandler = { [server] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                DispatchQueue.main.async {
                    switch line.split(separator: " ").first {
                    case "pair": server.pairing.begin(); print("pairing")
                    case "code": server.pairing.enter(UInt32(line.dropFirst(5)) ?? 0) { print("paired: \($0 ?? "nobody")") ; fflush(stdout) }
                    case "close": server.pairing.end(); print("closed")
                    case "forget": server.own.headsets.forEach(server.forget); print("forgot")
                    default: break
                    }
                    fflush(stdout)
                }
            }
        }
    }

    func applicationWillTerminate(_: Notification) {
        server.stop()
        Input.queue.sync {}  // (the keys a panel holds are let go of)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = action == nil ? nil : self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        let streams = server.sessions.filter { $0.kind == .stream }.count
        add(!server.problem.isEmpty ? server.problem : streams > 0 ? "\(streams) window\(streams == 1 ? "" : "s") in the headset"
            : server.paired == 0 ? "Pair a headset first" : "Ready for the headset")
        menu.addItem(.separator())
        if !CGPreflightScreenCaptureAccess() { add("Allow Screen Recording…", #selector(allowScreen)) }
        if !AX.allowed { add("Allow Accessibility…", #selector(allowInput)) }
        if !CGPreflightScreenCaptureAccess() { add("Reopen after allowing", #selector(reopen)) }
        add("Pair a headset…", #selector(pair))
        for headset in server.own.headsets {
            add("Forget \(headset.name)", #selector(forget(_:)))
            menu.items.last?.representedObject = headset.cert
        }
        add("Offer a test picture", #selector(togglePattern), on: server.options.pattern)
        menu.addItem(.separator())
        add("Quit MacFrames", #selector(quit))
    }

    @objc func allowScreen() {
        if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    }
    @objc func allowInput() { AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
    @objc func togglePattern() {
        server.options.pattern.toggle()
        UserDefaults.standard.set(server.options.pattern, forKey: "testPicture")
    }
    @objc func pair() { pairWindow.show() }
    @objc func forget(_ item: NSMenuItem) {
        guard let headset = server.own.headsets.first(where: { $0.cert == item.representedObject as? Data }) else { return }
        let ask = NSAlert()
        ask.messageText = "Forget \(headset.name)?"
        ask.informativeText = "It can't show this Mac's windows any more until it's paired again."
        ask.addButton(withTitle: "Forget"); ask.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if ask.runModal() == .alertFirstButtonReturn { server.forget(headset) }
    }
    @objc func reopen() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App(Server(options))
app.delegate = delegate
app.setActivationPolicy(.accessory)
for sig in [SIGINT, SIGTERM] { signal(sig, SIG_IGN) }
let signals = [SIGINT, SIGTERM].map { number in
    let s = DispatchSource.makeSignalSource(signal: number, queue: .main)
    s.setEventHandler { NSApp.terminate(nil) }
    s.resume()
    return s
}
app.run()
