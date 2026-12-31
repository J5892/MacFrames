// MacFrames: this Mac's app windows as panels in a Steam Frame.
import AppKit

if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--take-over", let pid = Int32(CommandLine.arguments[3]) {
    Updates.takeOver(CommandLine.arguments[2], from: pid, open: CommandLine.arguments.count < 5)
}
if getppid() == 1 {  // opened as an app: its log goes to a file
    let folder = NSHomeDirectory() + "/Library/Logs/MacFrames"
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    umask(0o077)
    logFile = folder + "/macframes.log"
    chmod(logFile!, 0o600)
    trimLog()
    freopen(logFile!, "a", stdout)
}
var options = Options()
options.pattern = UserDefaults.standard.bool(forKey: "testPicture")
if UserDefaults.standard.double(forKey: "scale") >= 0.5 { options.scale = min(3, UserDefaults.standard.double(forKey: "scale")) }
#if TESTS
// Only in the build for the tests (build.sh): with these, another program could start the app with keys of
// its own, and with the permissions this app has.
var headless = false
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
    case "--picture-of-setup":   // for the tests: draws the setup window to a file, with nothing on screen
        guard let path = arguments.popFirst() else { exit(2) }
        _ = NSApplication.shared
        if let version = arguments.popFirst() { Permission.macOS = version.split(separator: ".").compactMap { Int($0) } }
        let setup = SetupWindow(Server(options)) {}
        if arguments.popFirst() == "asked" { setup.pretendAsked() }
        setup.picture(to: path)
        exit(0)
    case "--update":   // for the tests: from this address instead of GitHub's, and without opening it
        guard let feed = arguments.popFirst().flatMap(URL.init) else { exit(2) }
        Updates.feed = feed; Updates.opens = false
        _ = NSApplication.shared
        Task { @MainActor in
            try? await Updates.look()
            if let found = Updates.found { await Updates.install(found, asked: false, sure: true) }
            print("not updated"); exit(1)
        }
        NSApp.run()
    case "--windows":
        for (w, minimized) in WindowInfo.shareable() { print(w.uuid, w.app, "\(Int(w.frame.width))x\(Int(w.frame.height))", w.onScreen ? "" : minimized ? "minimized" : "elsewhere", w.title) }
        exit(0)
    default: break  // (macOS adds its own)
    }
}
#else
let headless = false
#endif

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let server: Server
    var item: NSStatusItem?
    private lazy var pairWindow = PairWindow(server)
    private lazy var setup = SetupWindow(server) { [weak self] in self?.pairWindow.show() }

    init(_ server: Server) { self.server = server }

    func applicationDidFinishLaunching(_: Notification) {
        if !headless {
            guard inItsPlace(), alone() else { return NSApp.terminate(nil) }
            NSApp.mainMenu = mainMenu()
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = Icon.menuBar(busy: false)
            item.menu = NSMenu()
            item.menu?.delegate = self
            self.item = item
            server.onChange = { [weak self] in
                guard let self else { return }
                self.item?.button?.image = Icon.menuBar(busy: self.server.sessions.contains { $0.kind == .stream })
            }
        }
        log("started: Screen Recording \(CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed"), \(Permission.inputName) \(AX.allowed ? "allowed" : "not allowed")")
        server.start()
        Pointer.shared.onChange = { [server] in server.sessions.forEach { $0.pointerChanged(Pointer.shared.state) } }
        if !headless { Pointer.shared.remember(); Pointer.shared.shortcuts() }
        if !headless { Updates.start(idle: { [server] in server.sessions.isEmpty && !NSApp.windows.contains { $0.isVisible && $0.canBecomeKey } }) }
        if !headless, !SetupWindow.done || !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            setup.show()
        }
        #if TESTS
        if headless, options.own != nil { readCommands() }
        #endif
    }

    /// Opened again while it runs, as from Applications: there's no other sign of it than in the menu bar.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool { if !headless { setup.show() }; return false }

    /// In the disk image, or where macOS runs a download that wasn't moved, permissions wouldn't last.
    private func inItsPlace() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return true }
        let say = NSAlert()
        say.messageText = "Move MacFrames to Applications first"
        say.informativeText = "Drag MacFrames to the Applications folder, then open it there."
        NSApp.activate(ignoringOtherApps: true)
        say.runModal()
        return false
    }

    /// Two copies would want the same port, so an older one makes way.
    private func alone() -> Bool {
        let others = { NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current } }
        guard let other = others().first else { return true }
        let ask = NSAlert()
        ask.messageText = "Another copy of MacFrames is open"
        ask.informativeText = "It's in \(other.bundleURL?.deletingLastPathComponent().path ?? "another folder"). Windows it shows in the headset close when it quits."
        ask.addButton(withTitle: "Quit That One"); ask.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard ask.runModal() == .alertFirstButtonReturn else { return false }
        others().forEach { $0.terminate() }
        for _ in 0..<50 where !others().isEmpty { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return others().isEmpty
    }

    /// Only seen while a window is open, but its keys (paste, close, quit) work in every window.
    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [(String, Selector, String)]) {
            let m = NSMenu(title: title)
            for (name, action, key) in items { m.addItem(withTitle: name, action: action, keyEquivalent: key) }
            let item = NSMenuItem(); item.submenu = m; bar.addItem(item)
        }
        menu("MacFrames", [("About MacFrames", #selector(about), ""), ("Hide MacFrames", #selector(NSApplication.hide(_:)), "h"), ("Quit MacFrames", #selector(NSApplication.terminate(_:)), "q")])
        menu("Edit", [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        menu("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return bar
    }

    #if TESTS
    /// For the tests, in the window's place: "pair", "code 123456" (and which of several headsets, from 0),
    /// "close" and "forget", a line each.
    private func readCommands() {
        FileHandle.standardInput.readabilityHandler = { [server] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                DispatchQueue.main.async {
                    switch line.split(separator: " ").first {
                    case "pair": server.pairing.begin(); print("pairing")
                    case "code":
                        let words = line.split(separator: " "), waiting = server.pairing.waiting, which = words.count > 2 ? Int(words[2]) ?? 0 : 0
                        guard waiting.count == 1 || words.count > 2, waiting.indices.contains(which) else { print("paired: nobody, \(waiting.count) waiting"); break }
                        if server.pairing.wasTried(UInt32(words[1]) ?? 0) { print("paired: nobody, tried already"); break }
                        server.pairing.enter(UInt32(words[1]) ?? 0, for: waiting[which].session) { print("paired: \($0 ? waiting[which].name : "nobody")"); fflush(stdout) }
                    case "close": server.pairing.end(); print("closed")
                    case "panels": server.closePanels()
                    case "forget": server.own.headsets.forEach(server.forget); print("forgot")
                    default: break
                    }
                    fflush(stdout)
                }
            }
        }
    }
    #endif

    func applicationWillTerminate(_: Notification) {
        server.stop()
        Input.queue.sync {}  // (the keys a panel holds are let go of)
        Asking.finish()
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
        if streams > 0 { add("Close all panels", #selector(closePanels)) }
        if Updates.busy { add("Updating…") } else if let new = Updates.found { add("Update to \(new.version)…", #selector(update)) }
        menu.addItem(.separator())
        add(SetupWindow.done ? "Setup…" : "Finish setting up…", #selector(showSetup))
        add("Pair a headset…", #selector(pair))
        for headset in server.own.headsets {
            add("Forget \(headset.name)", #selector(forget(_:)))
            menu.items.last?.representedObject = headset.cert
        }
        menu.addItem(.separator())
        add("Menus on top of each window", #selector(toggleMenus), on: Strip.on)
        add("Move the pointer between panels", #selector(toggleAcross), on: Pointer.shared.across)
        menu.items.last?.keyEquivalent = "p"; menu.items.last?.keyEquivalentModifierMask = [.control, .option, .command]
        add("Move the pointer to the panel I look at", #selector(toggleGaze), on: Pointer.shared.follows)
        menu.items.last?.keyEquivalent = "g"; menu.items.last?.keyEquivalentModifierMask = [.control, .option, .command]
        // (for finding out what's wrong, so it's only there with Option held, or while it's on)
        if server.options.pattern || NSEvent.modifierFlags.contains(.option) { add("Offer a test picture", #selector(togglePattern), on: server.options.pattern) }
        menu.addItem(.separator())
        add("Open at login", #selector(toggleLogin), on: Login.on)
        add("Look for updates now", #selector(lookForUpdates))
        add("Look for updates once a day", #selector(toggleDaily), on: Updates.daily)
        add("Update when nothing is open in the headset", #selector(toggleAlone), on: Updates.alone)
        add("About MacFrames", #selector(about))
        add("Quit MacFrames", #selector(quit))
    }

    @objc func showSetup() { setup.show() }
    @objc func update() { Task { @MainActor in await Updates.offer() } }
    @objc func lookForUpdates() { Task { @MainActor in await Updates.lookNow() } }
    @objc func toggleDaily() { Updates.daily.toggle() }
    @objc func toggleAlone() { Updates.alone.toggle() }
    @objc func closePanels() { server.closePanels() }
    @objc func toggleMenus() { Strip.on.toggle(); server.sessions.forEach { $0.stripChanged() } }
    @objc func toggleAcross() { Pointer.shared.across.toggle() }
    @objc func toggleGaze() { Pointer.shared.follows.toggle() }
    @objc func toggleLogin() { Login.toggle() }
    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        let link = NSAttributedString(string: "github.com/J5892/MacFrames", attributes: [.link: URL(string: "https://github.com/J5892/MacFrames")!, .font: NSFont.systemFont(ofSize: 11)])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: link])
    }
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
    static func reopen() {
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
