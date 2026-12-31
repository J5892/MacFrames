// "Pair a headset…": the window that takes the code.
import AppKit

final class PairWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private let server: Server
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 210), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let field = NSTextField(), status = NSTextField(wrappingLabelWithString: ""), button = NSButton(title: "Pair", target: nil, action: nil)
    private let which = NSPopUpButton(), several = NSTextField(wrappingLabelWithString: "More than one headset is asking. Choose yours. If you have only one, someone else on this network may be trying to pair.")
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
        which.target = self; which.action = #selector(choose)
        several.textColor = .systemOrange
        let stack = NSStackView(views: [text, field, status, several, which, button])
        stack.orientation = .vertical; stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
        for view in [text, field, status, several] { view.widthAnchor.constraint(equalToConstant: 360).isActive = true }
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
        let waiting = server.pairing.waiting, many = waiting.count > 1
        let chosen = which.selectedItem?.representedObject as? Session
        which.removeAllItems()
        if many {
            which.addItem(withTitle: "Choose a headset")
            for one in waiting {   // (not by title: two can have one name)
                which.menu?.addItem(withTitle: one.name, action: nil, keyEquivalent: "").representedObject = one.session
                if one.session === chosen { which.select(which.lastItem) }
            }
        }
        for view in [which, several] { view.isHidden = !many }
        status.stringValue = said ?? (waiting.isEmpty ? "Waiting for a headset…" : many ? "" : "Ready: " + waiting[0].name)
        button.isEnabled = code != nil && one != nil
    }

    /// The headset the code is for: the only one, or the one that was chosen.
    private var one: Pairing.Waiting? {
        let waiting = server.pairing.waiting
        return waiting.count == 1 ? waiting[0] : waiting.first { $0.session === which.selectedItem?.representedObject as? Session }
    }
    @objc private func choose() { update() }

    @objc private func enter() {
        guard let code, let one else { return }
        if server.pairing.wasTried(code) {
            said = "That code was tried already. Type the new one from the headset. If it shows no new one, close MacFrames there and open it again."
            return update()
        }
        button.isEnabled = false
        server.pairing.enter(code, for: one.session) { [weak self] ok in
            guard let self else { return }
            self.field.stringValue = ""
            self.said = ok ? "\(one.name) is paired. You can close this window." : "That isn't the code. The headset shows a new one."
            self.update()
            self.server.onChange()
        }
    }
}
