// The two listeners. One is for the headset app, with this app's own certificate and the headsets
// paired with it. The other is for Frametop, with Sunshine's certificate and the clients paired with
// this Mac's Sunshine; without Sunshine it isn't there.
import Foundation
import Security

struct Options {
    var port = Wire.port
    var listen: String?          // an address of this Mac, or all of them
    var sunshine: String?        // the folder with instance-N, for the tests
    var ownPort = Wire.ownPort
    var own: String?             // the folder of this app's own pairing, for the tests
    var pattern = false
    var only = false             // the test picture and no real windows, for the tests
    var noise = false            // the tests' hard-to-compress picture, with the time in its stream
    var scale = 1.0              // stream pixels for each point of a window
}

final class Server {
    var options: Options
    let own: Own
    let pairing = Pairing()
    private(set) var problem = "Starting"           // "" while it listens; on the main queue, as all here
    private(set) var sessions: [Session] = []
    var onChange: () -> Void = {}
    private var mine: Listener?, mineProblem = ""
    private var listener: Listener?, frametopProblem = ""
    private var paths: Sunshine.Paths?
    private var certificate: Data?
    private var timer: Timer?

    init(_ options: Options) { self.options = options; own = Own(options.own) }

    var paired: Int { own.headsets.count + (paths.map { Sunshine.pairedClients($0).count } ?? 0) }

    func start() {
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
    }

    func stop() {
        timer?.invalidate()
        pairing.end()
        mine?.stop()
        listener?.stop()
        sessions.forEach { $0.stop() }
    }

    func closePanels() { sessions.forEach { $0.closePanel() } }

    func forget(_ headset: Own.Headset) {
        do { try own.forget(headset.cert) } catch { log("can't forget \(headset.name): \(error.localizedDescription)") }
        sessions.filter { $0.peer == headset.cert }.forEach { $0.stop() }
        onChange()
    }

    private func check() {
        // (tests with a made-up Sunshine must not touch the real pairing)
        if mine == nil, options.sunshine == nil || options.own != nil {
            do { try listen(); mineProblem = "" } catch { mineProblem = "\(error)" }
        }
        checkSunshine()
        trimLog()
        let now = [mineProblem, frametopProblem].filter { !$0.isEmpty }.joined(separator: ". ")
        if now != problem, !now.isEmpty { log(now) }
        problem = now
        onChange()
    }

    private func listen() throws {
        let files = try own.paths(), identity = try Sunshine.identity(cert: files.cert, key: files.key), own = own
        guard let cert = (try? String(contentsOfFile: files.cert, encoding: .utf8)).flatMap(Sunshine.der), let pin = Own.pin(cert) else { throw WireError("This app's certificate can't be read") }
        myself = Myself(cert: cert, pin: pin, port: options.ownPort)
        let sunshine = options.sunshine
        mine = try Listener(port: options.ownPort, address: options.listen) { [weak self] fd, from in
            guard let self else { close(fd); return }
            // Strangers get in to pair and nothing else, a few at a time.
            let strangers = self.sessions.filter { $0.greeted && $0.stranger }
            guard strangers.count < 6, strangers.filter({ $0.from == from }).count < 3 else { close(fd); return }
            self.accept(fd, from, identity, strangers: true) { own.knows($0, clients: Sunshine.find(in: sunshine).map(Sunshine.pairedClients)) }
        }
        log("listening on port \(options.ownPort) for headsets paired with this app")
    }
    struct Myself { var cert: Data, pin: String, port: UInt16 }
    private var myself: Myself?

    /// Listens for Frametop once Sunshine is set up, and again when its certificate changes.
    private func checkSunshine() {
        paths = Sunshine.find(in: options.sunshine)
        guard let paths, let now = FileManager.default.contents(atPath: paths.cert) else {
            listener?.stop(); listener = nil; certificate = nil
            frametopProblem = ""
            return
        }
        if listener != nil, now == certificate { return }
        listener?.stop()
        listener = nil
        do {
            let identity = try Sunshine.identity(cert: paths.cert, key: paths.key)
            // A client's certificate is self-signed: it's good if it's exactly one that's paired.
            listener = try Listener(port: options.port, address: options.listen) { [weak self] fd, from in
                self?.accept(fd, from, identity, strangers: false) { Sunshine.pairedClients(paths).contains($0) }
            }
            certificate = now
            frametopProblem = ""
            log("listening on port \(options.port) for Frametop")
        } catch { frametopProblem = "For Frametop: \(error)" }
    }

    private func accept(_ fd: Int32, _ from: Data, _ identity: SecIdentity, strangers: Bool, _ allowed: @escaping (Data) -> Bool) {
        // Those that haven't shown who they are can't keep the others out. (A headset's panels come all at once.)
        let unknown = sessions.filter { !$0.greeted }
        guard sessions.count - unknown.count < 48, unknown.count < 48, unknown.filter({ $0.from == from }).count < 16 else { close(fd); return }
        let session = Session(from: from, options: options, own: own, mac: myself, pairing: pairing) { [weak self] session in
            DispatchQueue.main.async {
                self?.sessions.removeAll { $0 === session }
                self?.onChange()
            }
        }
        do { try session.start(fd, identity: identity, strangers: strangers, allowed: allowed) } catch {
            close(fd)
            return log("\(error)")
        }
        sessions.append(session)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.onChange() }
    }
}
