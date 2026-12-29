// "Pair a headset…": the window that takes the code.
import AppKit

final class PairWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private let server: Server
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 210), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let field = NSTextField(), status = NSTextField(wrappingLabelWithString: ""), button = NSButton(title: "Pair", target: nil, action: nil)
    private var said: String?

    init(_ server: Server) {
        self.server = server
        super.init()
        window.title = "Pair a headset"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let text = NSTextField(wrappingLabelWithString: "In your headset, open MacFrames from Launch a program. It shows a code of six digits. Type it here.")
        field.font = .monospacedDigitSystemFont(ofSize: 28, weight: .medium)
        field.alignment = .center
        field.placeholderString = "000 000"
        field.delegate = self
        status.textColor = .secondaryLabelColor
        button.target = self; button.action = #selector(enter)
        button.keyEquivalent = "\r"
        let stack = NSStackView(views: [text, field, status, button])
        stack.orientation = .vertical; stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
        for view in [text, field, status] { view.widthAnchor.constraint(equalToConstant: 360).isActive = true }
    }

    func show() {
        server.pairing.begin()
        server.pairing.onChange = { [weak self] in self?.update() }
        said = nil
        field.stringValue = ""
        update()
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
    }

    func windowWillClose(_: Notification) { server.pairing.end() }

    private var code: UInt32? {
        let digits = field.stringValue.filter { $0.isASCII && $0.isNumber }
        return digits.count == 6 ? UInt32(digits) : nil
    }

    func controlTextDidChange(_: Notification) { said = nil; update() }

    private func update() {
        let names = server.pairing.names
        status.stringValue = said ?? (names.isEmpty ? "Waiting for a headset…" : "Ready: " + names.joined(separator: ", "))
        button.isEnabled = code != nil && !names.isEmpty
    }

    @objc private func enter() {
        guard let code, !server.pairing.names.isEmpty else { return }
        button.isEnabled = false
        server.pairing.enter(code) { [weak self] name in
            guard let self else { return }
            self.field.stringValue = ""
            self.said = name.map { "\($0) is paired. You can close this window." } ?? "That isn't the code. The headset shows a new one."
            self.update()
            self.server.onChange()
        }
    }
}
