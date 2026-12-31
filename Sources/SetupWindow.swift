// The window that opens with the app until it has what it needs, and whenever it's opened again.
import AppKit
import ServiceManagement

final class SetupWindow: NSObject, NSWindowDelegate {
    private let server: Server, pair: () -> Void
    private let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    private lazy var screen = Row("rectangle.inset.filled.and.person.filled", "Screen Recording", "To show your windows in the headset.", self, #selector(allowScreen))
    private lazy var input = Row("cursorarrow.click.2", Permission.inputName, "To click, scroll and type in them.", self, #selector(allowInput))
    private lazy var headset = Row("", "Your headset", "", self, #selector(pairNow))
    private let login = NSButton(checkboxWithTitle: "Open MacFrames when you log in", target: nil, action: nil)
    private let end = NSTextField(wrappingLabelWithString: "")
    private var timer: Timer?, asked = false, askedInput = false, pretending = false

    static var done: Bool { CGPreflightScreenCaptureAccess() && AX.allowed }

    init(_ server: Server, pair: @escaping () -> Void) {
        self.server = server; self.pair = pair
        super.init()
        window.title = "MacFrames"
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let title = NSTextField(labelWithString: "Welcome to MacFrames")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let text = NSTextField(labelWithString: "Your Mac's windows, each in a panel of its own in a Steam Frame.")
        text.textColor = .secondaryLabelColor
        login.target = self; login.action = #selector(toggleLogin)
        end.alignment = .center; end.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, title, text, screen, input, headset, login, end])
        stack.orientation = .vertical; stack.spacing = 12
        stack.setCustomSpacing(4, after: icon); stack.setCustomSpacing(4, after: title); stack.setCustomSpacing(20, after: text); stack.setCustomSpacing(18, after: headset)
        stack.edgeInsets = NSEdgeInsets(top: 30, left: 28, bottom: 24, right: 28)
        for view in [screen, input, headset, end] { view.widthAnchor.constraint(equalToConstant: 440).isActive = true }
        stack.widthAnchor.constraint(equalToConstant: 496).isActive = true
        window.contentView = stack
        update()
        window.setContentSize(stack.fittingSize)
    }

    func show() {
        update()
        if !window.isVisible { window.center() }
        NSApp.setActivationPolicy(.regular)   // (in the Dock and with a menu while it's open)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
    }

    func windowWillClose(_: Notification) {
        timer?.invalidate(); timer = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private func update() {
        let sees = CGPreflightScreenCaptureAccess(), clicks = AX.allowed && !pretending, names = server.own.headsets.map(\.name)
        screen.set(done: sees, asked ? "Reopen" : "Allow…", asked && !sees ? "Turn MacFrames on in the list, then reopen it." : nil)
        input.set(done: clicks, "Allow…", askedInput && !clicks ? Permission.inputHelp : nil)
        headset.set(done: !names.isEmpty, "Pair…", names.isEmpty ? "Open MacFrames there, and type its code here once." : names.joined(separator: ", "))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        end.stringValue = sees && clicks && !names.isEmpty ? "All set. You can close this window: MacFrames stays in the menu bar." : "MacFrames lives in the menu bar, at the top right of your screen."
    }

    @objc private func allowScreen() {
        if asked { return App.reopen() }
        asked = true
        Permission.askForScreen()
        update()
    }
    @objc private func allowInput() { askedInput = true; Permission.askForInput(); update() }
    @objc private func pairNow() { pair() }
    @objc private func toggleLogin() { Login.toggle(); update() }

    func pretendAsked() { askedInput = true; pretending = true; update() }   // (for that picture)

    /// A picture of the window, for the tests: drawn by the app itself, so it needs no permission.
    func picture(to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        // (in the common colors: the display's own profile says which display it is)
        try? (rep.converting(to: .sRGB, renderingIntent: .default) ?? rep).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// One thing to do: what it is, and its button or a check mark.
    private final class Row: NSBox {
        private let text: NSTextField, button: NSButton, check: NSImageView, usual: String

        init(_ symbol: String, _ title: String, _ what: String, _ target: AnyObject, _ action: Selector) {
            text = NSTextField(wrappingLabelWithString: what); usual = what
            button = NSButton(title: "", target: target, action: action)
            check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done") ?? NSImage())
            super.init(frame: .zero)
            boxType = .custom; cornerRadius = 10; borderWidth = 0; fillColor = .quaternarySystemFill; titlePosition = .noTitle; contentViewMargins = .zero
            let sign = Icon.menuBar(.visor, busy: false)
            sign.size = NSSize(width: 30, height: 30)
            let picture = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? sign)
            picture.symbolConfiguration = .init(pointSize: 20, weight: .medium); picture.contentTintColor = .controlAccentColor
            picture.widthAnchor.constraint(equalToConstant: 34).isActive = true
            check.symbolConfiguration = .init(pointSize: 18, weight: .medium); check.contentTintColor = .systemGreen
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 13, weight: .semibold)
            text.textColor = .secondaryLabelColor; text.font = .systemFont(ofSize: 12)
            let words = NSStackView(views: [name, text])
            words.orientation = .vertical; words.alignment = .leading; words.spacing = 2
            words.setContentHuggingPriority(.defaultLow, for: .horizontal)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal); check.setContentHuggingPriority(.required, for: .horizontal)
            let row = NSStackView(views: [picture, words, button, check])
            row.spacing = 12; row.distribution = .fill
            row.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            row.translatesAutoresizingMaskIntoConstraints = false
            contentView = NSView()
            contentView!.addSubview(row)
            NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor), heightAnchor.constraint(equalToConstant: 58), row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor)])
        }
        required init?(coder: NSCoder) { nil }

        func set(done: Bool, _ title: String, _ what: String? = nil) {
            button.title = title; button.isHidden = done; check.isHidden = !done
            text.stringValue = what ?? usual
        }
    }
}

/// What macOS has to allow. It ties that to who signed the app, or to the exact build if nobody did. An
/// app that was signed another way before then has an entry that says it's allowed and isn't. So the app takes its own old
/// entry away before it asks. (It can't give itself one.)
enum Permission {
    /// The one for clicks and keys has had three names. (sw_vers, because macOS tells an app that was built
    /// for an older version an older number than its own.)
    static var macOS: [Int] = {
        let task = Process(), out = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sw_vers"); task.arguments = ["-productVersion"]
        task.standardOutput = out
        guard (try? task.run()) != nil else { return [15] }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: ".").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }()
    private static func since(_ version: [Int]) -> Bool { !macOS.lexicographicallyPrecedes(version) }

    static var inputName: String { since([27, 3]) ? "System & App Protection Override" : since([27]) ? "Device Control and Data Access" : "Accessibility" }
    static var inputHelp: String {
        since([27, 3]) ? "Allow it for all apps. With Choose Apps, clicks only work in the apps you pick." : "Turn MacFrames on in the list that opens."
    }

    static func askForScreen() {
        forget("ScreenCapture")
        if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
    }

    static func askForInput() {
        forget("Accessibility")
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private static func forget(_ what: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", what, id]
        task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
        if (try? task.run()) != nil { task.waitUntilExit() }
    }
}

enum Login {
    static var on: Bool { SMAppService.mainApp.status == .enabled }

    static func toggle() {
        do { if on { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { log("open at login: \(error.localizedDescription)") }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
