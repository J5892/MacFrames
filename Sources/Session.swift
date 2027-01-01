// One connection from the headset: a list of the windows, a grid of them with pictures, or one window's
// stream and its input.
import AppKit

final class Session {
    enum Kind { case new, list, grid, stream, pair }
    private static var numbers = 0

    let number: Int
    private(set) var kind = Kind.new
    private var link: Link!
    private var incoming = Data()
    private let queue: DispatchQueue
    private let options: Options
    private let onEnd: (Session) -> Void
    private let own: Own, mac: Server.Myself?, pairing: Pairing
    private(set) var peer: Data?             // the certificate it showed
    private(set) var stranger = false        // not paired: it may do that, and nothing else
    private(set) var greeted = false         // it has shown a certificate, and that it has its key
    let from: Data                           // its address
    private var mine = false                 // it came to this app's own port
    private var proof: Proof?, proved: ((Bool) -> Void)?, name = ""
    private var pointer = false              // the headset app knows of the switches for the pointer
    private var ended = false

    // the stream
    private var window: WindowInfo?          // nil: the test picture
    private var uuid = ""
    private var fps = 60, maxBitrate = 20_000_000
    private var size = (width: 0, height: 0)
    private var strip: Strip?, stripReadAt = 0.0, stripWaits = false   // the app's menus on top of the window
    private var screen: CGSize?              // what the headset draws the window on, if it's this project's own app
    private var source: Source?, encoder: Encoder?
    private var sequence = 0                 // counts captures: what comes from an old one is dropped
    private var input: Input?
    private var activity: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var hiddenSince: Double?
    private var settling: (size: CGSize, since: Double)?
    private var following = false, followedAt = 0.0
    private var ticker: Ticker?
    private var lastInput = 0.0, lastLook = 0.0, pointer0 = CGPoint.zero

    // pacing
    private var latest: CVPixelBuffer?
    private var fresh = false                // `latest` hasn't been encoded yet
    private var repeats = 0, changedAt = 0.0, sentAt = 0.0
    private var waiting = false              // for room on the network
    private var stuckSince: Double?, clearSince = 0.0
    private var blocked = 0.0, measuredAt = 0.0, handed = 0, takenBefore = 0, cutAt = 0.0, linkRate = 0.0   // since measuredAt: time without room, bytes
    private var frames = 0, bytes = 0, reportAt = 0.0

    // the grid
    private var cell = (width: 480, height: 300)
    private var looking = false
    private var listed = Data(), sent: [String: Data] = [:]  // what the headset has

    init(from: Data, options: Options, own: Own, mac: Server.Myself?, pairing: Pairing, onEnd: @escaping (Session) -> Void) {
        Self.numbers += 1
        number = Self.numbers
        self.from = from
        self.options = options; self.own = own; self.mac = mac; self.pairing = pairing; self.onEnd = onEnd
        queue = DispatchQueue(label: "session \(number)", qos: .userInteractive)
    }

    func start(_ fd: Int32, identity: SecIdentity, strangers: Bool, allowed: @escaping (Data) -> Bool) throws {
        mine = strangers
        stranger = strangers  // (until it shows it isn't one)
        link = try Link(fd, identity: identity, queue: queue, allowed: { [weak self] cert in
            guard let self else { return false }
            self.peer = cert
            let known = allowed(cert)
            self.stranger = !known
            return known || strangers
        }) { [weak self] event in
            switch event {
            case .ready: self?.greeted = true
            case .data(let data): self?.received(data)
            case .closed(let why): self?.end(why)
            }
        }
        queue.async { self.link.start() }
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            if let self, !self.greeted { self.end("no handshake came") }
        }
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if let self, self.kind == .new { self.end("no request came") }
        }
    }

    func stop() { queue.async { self.end("stopped") } }

    /// Closes the panel. (An older headset app closes it for this message too, a moment later.)
    func closePanel() {
        queue.async {
            guard self.kind == .stream, !self.ended else { return }
            self.link.send(Wire.json(["error": "The selected window has closed", "close": true]))
            self.end("closed from the menu")
        }
    }

    private func end(_ why: String) {
        guard !ended else { return }
        ended = true
        if kind != .list { log("connection \(number): \(why)") }
        timer?.cancel(); timer = nil
        stopCapture()
        if let input { Input.queue.async { input.release() } }
        input = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        link.close(why)
        if kind == .pair { pairing.leave(self); proved?(false); proved = nil }
        if pointer { let id = number; DispatchQueue.main.async { Pointer.shared.strip(id, nil, on: nil); Pointer.shared.remove(id) } }
        onEnd(self)
    }

    /// Tells the headset why, then ends.
    private func fail(_ why: String) {
        guard !ended else { return }
        link.send(Wire.json(["error": why]))
        end(why)
    }

    // MARK: messages

    private func received(_ data: Data) {
        incoming.append(data)
        while !ended, incoming.count >= 5 {
            let bytes = [UInt8](incoming.prefix(5))
            let length = bytes[1...].reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= Wire.maxControl else { return fail("a message of a bad length") }
            guard incoming.count >= 5 + length else { return }
            let body = Data(incoming.dropFirst(5).prefix(length))
            incoming = Data(incoming.dropFirst(5 + length))
            do { try message(Character(UnicodeScalar(bytes[0])), body) } catch { fail("\(error)") }
        }
    }

    private func message(_ type: Character, _ body: Data) throws {
        if kind == .new {
            guard type == "J", let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw WireError("Expected a JSON stream request") }
            guard request["version"] as? Int == 1 else { throw WireError("Unsupported window protocol version") }
            let op = request["op"] as? String
            guard !stranger || op == "pair" else { throw WireError("This headset isn't paired with this Mac") }
            switch op {
            case "pair" where mac != nil && mine:
                name = Own.plain(request["name"] as? String ?? "")
                guard pairing.join(self, name) else { throw WireError("Choose “Pair a headset…” in the menu of MacFrames on your Mac") }
                kind = .pair
                log("connection \(number): a headset wants to pair")
                link.send(Wire.json(["version": 1, "pair": "code", "name": Host.current().localizedName ?? "this Mac"]))
            case "enroll" where !mine:
                // From a headset Sunshine already trusts, on that port: it gets a key of this app's, and needs
                // Frametop's files no more. Taken out of Sunshine, it's out here as well.
                guard let mac, let cert = (request["cert"] as? String).flatMap({ Data(base64Encoded: $0) }), SecCertificateCreateWithData(nil, cert as CFData) != nil else { throw WireError("Expected a certificate") }
                try own.add(request["name"] as? String ?? "", cert, via: peer)
                kind = .list
                log("connection \(number): a headset paired with Sunshine is paired with this app now too")
                link.send(Wire.json(["version": 1, "pin": mac.pin, "port": Int(mac.port)]))
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.end("listed") }
            case "list": list()
            case "grid":
                guard let w = request["width"] as? Int, let h = request["height"] as? Int, (64...1024).contains(w), (64...1024).contains(h) else { throw WireError("Expected a size") }
                kind = .grid
                cell = (w, h)
                pointer = request["pointer"] as? Int == 1
                log("connection \(number): showing the headset what's open")
                look()
            case nil: try begin(request)
            default: throw WireError("This Mac doesn't send that")  // (sound: the window's J says audio is false)
            }
            return
        }
        if kind == .pair { return try pair(type, body) }
        if kind == .grid, type == "C" {
            let words = String(decoding: body, as: UTF8.self).split(separator: " ")
            if words == ["again"] { return look() }
            // "menus {a window's id} 1", for all windows of its app
            if pointer, words.count == 3, words[0] == "menus", ["0", "1"].contains(words[2]) {
                if let w = WindowInfo.find(String(words[1])) { Strip.set(w.app, words[2] == "1") }
                return
            }
            // "pointer across 1", "pointer gaze 0"
            guard pointer, words.count == 3, words[0] == "pointer", ["across", "gaze"].contains(words[1]), ["0", "1"].contains(words[2]) else { throw WireError("Expected a request") }
            let (across, on) = (words[1] == "across", words[2] == "1")
            return DispatchQueue.main.async { if across { Pointer.shared.across = on } else { Pointer.shared.follows = on } }
        }
        guard kind == .stream, type == "C", let text = String(data: body, encoding: .utf8) else { throw WireError("Expected window input") }
        let words = text.split(separator: " ")
        switch words.first {
        case "quit": end("the headset is done")
        case "place" where pointer, "gaze" where pointer: try room(words)
        case "attention":
            guard words.count == 2, ["hidden", "view", "focused"].contains(words[1]) else { throw WireError("Invalid attention state") }
            attention(hidden: words[1] == "hidden")
        case "size":
            guard words.count == 3, let w = Int(words[1]), let h = Int(words[2]) else { throw WireError("Invalid size") }
            if (w, h) == size, let input { let size = size; Input.queue.async { input.resized(size) } }
        default:
            guard let window else { return }  // (the test picture takes no input)
            lastInput = now()
            let input = self.input ?? Input(window, video: size, strip: strip, screen: screen)
            self.input = input
            Input.queue.async { [weak self] in
                do { try input.handle(text) } catch { self?.queue.async { self?.fail("\(error)") } }
            }
        }
    }

    // MARK: the panel in the room, and the eyes (see Pointer)

    /// "place" and twelve numbers (Panel's), or "place off"; "gaze" and six, from where and which way, or "gaze off".
    private func room(_ words: [Substring]) throws {
        let id = number, numbers = words.dropFirst().compactMap { Double($0) }
        if words.count == 2, words[1] == "off" {
            let place = words[0] == "place"
            return DispatchQueue.main.async { if place { Pointer.shared.place(id, nil) } else { Pointer.shared.lookedAway(id) } }
        }
        guard numbers.count == words.count - 1, numbers.allSatisfy({ $0.isFinite && abs($0) < 100 }) else { throw WireError("Invalid place") }
        if words[0] == "place" {
            guard var panel = Panel(numbers) else { throw WireError("Invalid place") }
            if strip != nil, let window { panel.up *= window.frame.height / outer(window.frame.size).height }   // (the window's own part)
            let placed = panel
            DispatchQueue.main.async { Pointer.shared.place(id, placed) }
        } else {
            guard numbers.count == 6 else { throw WireError("Invalid gaze") }
            let eye = SIMD3(numbers.prefix(3)), way = SIMD3(numbers.suffix(3))
            guard (0.5...1.5).contains((way * way).sum()) else { throw WireError("Invalid gaze") }
            DispatchQueue.main.async { Pointer.shared.look(id, from: eye, along: way) }
        }
    }

    /// The switches changed. The grid has them in its next list.
    func pointerChanged(_ state: [String: Any]) {
        queue.async {
            guard self.pointer, !self.ended else { return }
            if self.kind == .stream, self.window != nil { self.link.send(Wire.json(["version": 1, "pointer": state])) }
            if self.kind == .grid { self.look() }
        }
    }

    // MARK: pairing (see Proof)

    /// The code was typed on the Mac: the headset gets one try to show it has the same.
    func prove(_ code: UInt32, done: @escaping (Bool) -> Void) {
        queue.async {
            guard !self.ended, self.kind == .pair, self.proof == nil, let peer = self.peer, let mac = self.mac else { return done(false) }
            self.proof = Proof(code: code, headset: peer, mac: mac.cert)
            self.proved = done
            self.link.send(Wire.json(["version": 1, "pair": "go"]))
            self.queue.asyncAfter(deadline: .now() + 20) { [weak self] in if let self, self.proved != nil { self.end("pairing took too long") } }
        }
    }

    private func pair(_ type: Character, _ body: Data) throws {
        guard type == "J", proof != nil, let peer, let message = try? JSONSerialization.jsonObject(with: body) as? [String: String] else { throw WireError("Not now") }
        if let theirs = message["commit"].flatMap({ Data(base64Encoded: $0) }), let mine = proof!.commit(theirs) {
            link.send(Wire.json(["commit": mine.base64EncodedString()]))
        } else if let theirs = message["nonce"].flatMap({ Data(base64Encoded: $0) }), let mine = proof!.open(theirs) {
            if proof!.done {
                try own.add(name, peer)
                proved?(true); proved = nil
                log("connection \(number): paired with \(name)")
            }
            link.send(Wire.json(["nonce": mine.base64EncodedString()]))
        } else { throw WireError("That wasn't the code") }
    }

    private func list() {
        kind = .list
        let windows = described(options.only ? [] : WindowInfo.shareable())
        log("connection \(number): listed \(windows.count) windows")
        link.send(Wire.json(["version": 1, "windows": windows]))
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.end("listed") }  // (the headset hangs up before)
    }

    private func described(_ shareable: [(window: WindowInfo, minimized: Bool)]) -> [[String: Any]] {
        let choice = kind == .grid && pointer && AX.allowed
        var windows: [[String: Any]] = shareable.map { w, minimized in
            let size = Wire.streamSize(w.frame.size, scale: options.scale)
            return ["id": w.uuid, "title": w.title.isEmpty ? w.app : w.title, "app": w.app,
                    "width": size.width, "height": size.height, "minimized": minimized, "elsewhere": !w.onScreen && !minimized].merging(choice ? ["menus": Strip.isOn(w.app)] : [:]) { $1 }
        }
        if options.pattern {
            windows.append(["id": PatternSource.uuid, "title": "Test picture", "app": "MacFrames",
                            "width": Int(PatternSource.size.width), "height": Int(PatternSource.size.height), "minimized": false])
        }
        return windows
    }

    // MARK: the grid

    /// Once over all windows: the list if it's another than before, then the pictures that are, front
    /// windows first. The headset asks for the next round, so a slow link gets fewer of them.
    private func look() {
        guard !looking else { return }
        looking = true
        let shareable = options.only ? [] : WindowInfo.shareable()
        var message: [String: Any] = ["version": 1, "windows": described(shareable)]
        if pointer { message["pointer"] = DispatchQueue.main.sync { Pointer.shared.state } }
        if pointer { message["app"] = DispatchQueue.main.sync { ["version": Updates.current, "newest": Updates.newest] } }   // (the headset app sees by it whether there's a newer one of itself)
        if !options.only, !CGPreflightScreenCaptureAccess() { message["note"] = "For pictures, allow Screen Recording in MacFrames' menu on the Mac" }
        let list = (try? JSONSerialization.data(withJSONObject: message, options: .sortedKeys)) ?? Data()
        if list != listed { listed = list; link.send(Wire.packet("J", list)) }
        var ids = Set(shareable.map(\.window.uuid))
        if options.pattern { ids.insert(PatternSource.uuid) }
        Grid.forget(except: ids)
        sent = sent.filter { ids.contains($0.key) || $0.key.hasPrefix("icon:") }
        let apps = Dictionary(shareable.map { ($0.window.app, $0.window.pid) }, uniquingKeysWith: { a, _ in a }).filter { sent["icon:" + $0.key] == nil }
        let cell = cell, pattern = options.pattern
        Task { [weak self] in
            for (app, pid) in apps { if let icon = Grid.icon(pid, size: 96) { await self?.show("icon:" + app, icon) } }
            if pattern, let picture = Grid.pattern(width: cell.width, height: cell.height) { await self?.show(PatternSource.uuid, picture) }
            let targets = shareable.isEmpty ? [:] : await Grid.targets()
            for (window, _) in shareable {
                guard let self, !self.queue.sync(execute: { self.ended }) else { return }
                let uuid = window.uuid
                if let target = targets[window.id], let picture = await Grid.picture(window, target, width: cell.width, height: cell.height) {
                    Grid.keep(uuid, picture)
                    await self.show(uuid, picture)
                } else if let picture = Grid.last(uuid) {
                    await self.show(uuid, picture)
                }
            }
            self?.queue.async {
                guard let self else { return }
                self.looking = false
                self.link.send(Wire.json(["version": 1, "round": true]))
            }
        }
    }

    /// Sends a picture the headset doesn't have yet, once there's room for it.
    private func show(_ name: String, _ picture: Data) async {
        while true {
            let room = queue.sync {
                guard !ended, sent[name] != picture, name.utf8.count < 256 else { return true }
                guard link.unsent < 64_000 else { return false }
                sent[name] = picture
                link.send(Wire.packet("P", Data([UInt8(name.utf8.count)]) + Data(name.utf8) + picture))
                return true
            }
            if room { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: the stream

    private func begin(_ request: [String: Any]) throws {
        guard let id = request["window"] as? String, let fps = request["fps"] as? Int, let bitrate = request["bitrate"] as? Int,
              (1...120).contains(fps), (100...150_000).contains(bitrate) else { throw WireError("Expected a window, fps and bitrate") }
        uuid = id.lowercased()
        self.fps = fps
        maxBitrate = bitrate * 1000
        if !(options.pattern && uuid == PatternSource.uuid) {
            guard let found = WindowInfo.find(uuid), WindowInfo.shareable().contains(where: { $0.window.id == found.id }) else {
                throw WireError("The selected window has closed")
            }
            guard CGPreflightScreenCaptureAccess() else { throw WireError("Allow Screen Recording for MacFrames on the Mac") }
            window = found
            if !found.onScreen { Input.queue.async { AX.raise(found.id, pid: found.pid) } }  // out of the Dock
        }
        kind = .stream
        pointer = request["pointer"] as? Int == 1
        if pointer, let w = request["width"] as? Int, let h = request["height"] as? Int, (640...8192).contains(w), (480...8192).contains(h) { screen = CGSize(width: w, height: h) }
        setStrip()
        log("connection \(number): streaming a window of \(window?.app ?? "the test picture") at up to \(fps) fps, \(bitrate) kbit/s")
        startCapture()
        if pointer, let window {
            let id = number
            link.send(Wire.json(["version": 1, "pointer": DispatchQueue.main.sync { Pointer.shared.add(id, window); return Pointer.shared.state }]))
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private static let reading = DispatchQueue(label: "menus", qos: .userInitiated)

    /// The menus are on top of the window, or not, as was chosen in the grid. Only for this project's own headset app.
    private func setStrip() {
        guard pointer, let window, Strip.isOn(window.app), AX.allowed else {
            if strip != nil { strip = nil; let id = number; DispatchQueue.main.async { Pointer.shared.strip(id, nil, on: nil) } }
            return
        }
        guard strip == nil else { return }
        let s = Strip(window.pid) { [weak self] in self?.queue.async { self?.drawStripSoon() } }
        strip = s; stripReadAt = now()
        let id = number
        DispatchQueue.main.async { Pointer.shared.strip(id, s, on: window) }
        Self.reading.async { s.read() }
    }

    /// Pixels for each point, for a picture of that size in points.
    private func scale(_ points: CGSize) -> Double { Wire.fitting(points, scale: options.scale, screen: screen) }

    /// Soon: the pointer can change it a hundred times a second.
    private func drawStripSoon() {
        guard !stripWaits else { return }
        stripWaits = true
        queue.asyncAfter(deadline: .now() + 0.012) { [weak self] in self?.stripWaits = false; self?.drawStrip() }
    }

    private func drawStrip() {
        guard let strip, let source, let window else { return }
        let points = outer(window.frame.size), scale = Double(size.width) / Wire.shown(points, scale: scale(points)).width
        source.lid(strip.picture(scale: scale, pixels: (size.width, Int((Strip.height * scale).rounded()))))
    }

    /// What the headset shows of a window of that size.
    private func outer(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: size.height + (strip == nil ? 0 : Strip.height)) }

    /// An app's windows were given one, or not any more.
    func stripChanged() {
        queue.async {
            if self.kind == .grid, !self.ended { return self.look() }
            guard self.kind == .stream, !self.ended, self.window != nil else { return }
            let had = self.strip != nil
            self.setStrip()
            guard had != (self.strip != nil) else { return }
            if let input = self.input { Input.queue.async { input.release() } }
            self.input = nil
            if self.source != nil { self.startCapture() }
        }
    }

    private func startCapture() {
        stopCapture()
        let points = window.map { outer($0.frame.size) } ?? PatternSource.size
        size = Wire.streamSize(points, scale: window == nil ? 1 : scale(points))
        settling = nil
        // The display must stay on: macOS draws nothing on one that sleeps.
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Showing a window in the headset")
        }
        do {
            encoder = try Encoder(width: size.width, height: size.height, fps: fps, bitrate: encoder?.bitrate ?? maxBitrate, queue: queue,
                onFrame: { [weak self, sequence] data, captured in self?.encoded(data, captured, sequence) }, onDone: { [weak self] in self?.pump() })
        } catch { return fail("\(error)") }
        link.send(Wire.json(["version": 1, "codec": "hevc", "width": size.width, "height": size.height, "audio": false,
                        "window": ["id": uuid, "app": window?.app ?? "Test picture"]]))
        let mine = sequence
        let onImage: (CVPixelBuffer) -> Void = { [weak self] in self?.captured($0, mine) }
        let source: Source = window.map { w in
            WindowCapture(w, top: strip == nil ? 0 : Strip.height, queue: queue, onImage: onImage) { [weak self] why in
                guard let self, self.sequence == mine else { return }
                self.fail(WindowInfo.one(w.id) == nil ? "The selected window has closed" : "The Mac stopped the capture: \(why)")
            }
        } ?? PatternSource(queue: queue, noise: options.noise, onImage: onImage)
        self.source = source
        if let strip, let window { strip.fit(window.frame.width); drawStrip() }
        let (width, height, fps) = (size.width, size.height, fps), shown = Wire.shown(points, scale: scale(points))
        Task { [weak self] in
            do { try await source.start(width: width, height: height, fps: fps, shown: shown) } catch {
                self?.queue.async { if self?.sequence == mine { self?.fail((error as? WireError)?.description ?? error.localizedDescription) } }
            }
            // Stopped while it was starting: a capture that came up late has no one to stop it.
            self?.queue.async { if self?.sequence != mine { source.stop() } }
        }
        clearSince = now(); stuckSince = nil; measuredAt = now(); blocked = 0; takenBefore = handed - link.unsent; reportAt = now(); frames = 0; bytes = 0
    }

    private func stopCapture() {
        sequence += 1
        if let ticker { DispatchQueue.main.async { ticker.stop() } }
        ticker = nil
        source?.stop(); source = nil
        encoder?.close()
        latest = nil; fresh = false
        following = false
    }

    private func attention(hidden: Bool) {
        if hidden, hiddenSince == nil {
            hiddenSince = now()
            if let input { Input.queue.async { input.release() } }
        } else if !hidden, hiddenSince != nil {
            hiddenSince = nil
            if source == nil { startCapture() }
        }
    }

    // MARK: frames

    private func captured(_ image: CVPixelBuffer, _ from: Int) {
        guard from == sequence, !ended else { return }
        latest = image
        fresh = true
        repeats = 0
        changedAt = now()
        pump()
    }

    /// Encodes the newest picture if the network has room for it. One that has to wait is replaced
    /// by the next, before encoding, so nothing the decoder needs is ever dropped.
    private func pump() {
        guard fresh, let latest, let encoder, source != nil, !ended, encoder.pending < 2 else { return }
        // Room: under 30 ms' worth of its bitrate on the way, or a small picture's.
        guard link.unsent < max(24_000, encoder.bitrate / 8 * 30 / 1000) else {
            if stuckSince == nil { stuckSince = now() }
            if !waiting {
                waiting = true
                queue.asyncAfter(deadline: .now() + 0.003) { [weak self] in self?.waiting = false; self?.pump() }
            }
            return
        }
        if let since = stuckSince { blocked += now() - since; stuckSince = nil }
        fresh = false
        encoder.encode(latest, from: changedAt)
    }

    private func encoded(_ data: Data, _ captured: Double, _ from: Int) {
        guard from == sequence, !ended else { return }
        guard data.count <= Wire.maxVideo else {
            log("connection \(number): a picture of \(data.count) bytes is more than the headset takes")
            if let latest { encoder?.setBitrate(max(1_000_000, (encoder?.bitrate ?? maxBitrate) / 2)); encoder?.encode(latest, from: changedAt, keyframe: true) }
            return
        }
        frames += 1; bytes += data.count; handed += data.count
        sentAt = now()
        guard options.noise else { return link.send(Wire.packet("V", data)) }
        // (a NAL unit of a type decoders skip, so the test sees how old a picture is when it comes)
        let stamp = String(Int((Date().timeIntervalSince1970 - (now() - captured)) * 1000))
        link.send(Wire.packet("V", data + [0, 0, 0, 1, 62 << 1, 1] + Data(stamp.utf8)))
    }

    private func tick() {
        guard !ended else { return }
        let t = now()
        if let since = hiddenSince, source != nil, t - since >= 1 {
            stopCapture()
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            log("connection \(number): paused while out of sight")
        }
        // (sooner while the pointer moves over the window: it has to show there at once)
        let p = CGEvent(source: nil)?.location ?? .zero, moves = p != pointer0 && window.map { $0.frame.insetBy(dx: -20, dy: -20).contains(p) || $0.frame.contains(pointer0) } ?? false
        pointer0 = p
        if t - lastLook >= (t - lastInput < 3 || moves ? 0.05 : 0.2) { lastLook = t; look(t) }
        guard source != nil, let encoder else { return }
        // The last picture again: soon after a change, so that a decoder that holds one back shows it
        // and small text gets sharp, then once a second as a sign of life.
        if latest != nil, !fresh, encoder.pending == 0, link.unsent == 0 {
            let due = repeats < 3 ? t - changedAt > [0.05, 0.15, 0.4][repeats] : t - sentAt > 1
            if due { repeats += 1; fresh = true; pump() }
        }
        adapt(t, encoder)
        if t - reportAt >= 10 {
            log(String(format: "connection %d: %.1f fps, %.2f Mbit/s of %.1f", number, Double(frames) / (t - reportAt),
                       Double(bytes) * 8 / (t - reportAt) / 1e6, Double(encoder.bitrate) / 1e6))
            reportAt = t; frames = 0; bytes = 0
        }
    }

    /// A link that can't keep up gets a little less than it was seen to take, and more again once it
    /// has been clear a while. Without that pictures would still come through, but later: each would
    /// wait behind the ones before it.
    private func adapt(_ t: Double, _ encoder: Encoder) {
        if let since = stuckSince { blocked += t - since; stuckSince = t }
        let time = t - measuredAt
        if time >= 0.3 {
            let taken = handed - link.unsent, rate = Double(taken - takenBefore) * 8 / time
            if blocked > time * 0.3, t - cutAt > 0.8 {  // (a cut takes a moment to clear what's on the way)
                // (at most halved at a time: a moment's silence on Wi-Fi isn't its speed)
                let next = max(min(Double(encoder.bitrate) * 0.9, rate * 0.85), Double(encoder.bitrate) / 2)
                encoder.setBitrate(max(min(2_000_000, maxBitrate), Int(next)))
                cutAt = t; linkRate = max(rate, linkRate * 0.8)
            }
            if blocked > time * 0.05 { clearSince = t }
            measuredAt = t; blocked = 0; takenBefore = taken
        }
        // Quickly back to near what the link took before, slowly past it.
        let wait = Double(encoder.bitrate) < linkRate * 0.75 ? 1.0 : 3.0
        if t - clearSince > wait, encoder.bitrate < maxBitrate {
            encoder.setBitrate(min(maxBitrate, encoder.bitrate * 23 / 20))
            clearSince = t - wait + (wait == 1 ? 0.3 : 1)
        }
    }

    /// For a window that others cover, and for what lies over it, pictures come only as often as something in sight changes.
    private func keepDrawing(_ window: WindowInfo, _ covered: Bool) {
        if covered {
            let t = ticker ?? Ticker(), fps = fps
            ticker = t
            DispatchQueue.main.async { t.run(on: window.frame, fps: fps) }
        } else if let t = ticker {
            ticker = nil
            DispatchQueue.main.async { t.stop() }
        }
    }

    /// What became of the window: closed, resized, or with a menu open.
    private func look(_ t: Double) {
        guard let old = window else { return }
        guard let window = WindowInfo.one(old.id), window.pid == old.pid else { return fail("The selected window has closed") }
        guard source != nil else { self.window = window; return }
        if Wire.streamSize(outer(window.frame.size), scale: scale(outer(window.frame.size))) != size {
            if settling?.size != window.frame.size { settling = (window.frame.size, t) }
            if t - settling!.since >= 0.2 {
                self.window = window
                log("connection \(number): the window is \(Int(window.frame.width))x\(Int(window.frame.height)) now")
                return startCapture()
            }
        } else {
            settling = nil
        }
        self.window = window
        if let strip, t - stripReadAt > (strip.isOpen ? 30 : 2) { stripReadAt = t; Self.reading.async { strip.read() } }
        if !following || t - followedAt > 3, let source {   // (nor may one look that hangs be the last)
            following = true; followedAt = t
            let list = window.onScreen ? WindowInfo.all(onScreen: true) : []
            let menus = strip?.follow(list, over: window.frame.size) ?? []
            let popups = WindowInfo.popups(over: window, in: list).filter { p in !menus.contains { $0.window.id == p.id } }
            let p = pointer0, held = Pointer.window
            // Only off where it's over this window but in another, so that it's there at once wherever it comes.
            source.cursor(!window.frame.contains(p) || held == window.id || (held == nil && window.has(p, with: popups, in: list)))
            keepDrawing(window, !popups.isEmpty || !menus.isEmpty || WindowInfo.covered(window, in: list))
            let mine = sequence, placed = menus.reversed() + popups.map { Placed(window: $0, place: $0.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)) }
            Task { [weak self] in
                await source.follow(placed)
                self?.queue.async { if self?.sequence == mine { self?.following = false } }
            }
        }
    }
}
