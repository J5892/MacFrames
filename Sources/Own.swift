// This app's own pairing, for the headset app: a certificate made here the first time, and the
// headsets that were paired with a code. Nothing of Sunshine's or Frametop's is needed for it.
import CryptoKit
import Foundation
import Security

final class Own {
    struct Headset: Codable {
        var name: String, cert: Data, added: Date
        var via: Data?   // the client of Sunshine's that asked for this pairing: it lasts as long as that one's
    }

    let folder: String
    private let lock = NSLock()
    private var file: String { folder + "/headsets.json" }

    init(_ folder: String?) { self.folder = folder ?? NSHomeDirectory() + "/Library/Application Support/MacFrames" }

    /// The certificate and its key; made if there's none. Only this user can read the folder.
    func paths() throws -> (cert: String, key: String) {
        let files = FileManager.default, cert = folder + "/mac.pem", key = folder + "/mac.key"
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        switch (files.fileExists(atPath: cert), files.fileExists(atPath: key)) {
        case (true, true): return (cert, key)
        case (false, false): break
        default: throw WireError("Half of this app's certificate is missing from \(folder)")  // (a new one would undo every pairing)
        }
        let openssl = Process()
        openssl.executableURL = URL(fileURLWithPath: "/bin/sh")
        openssl.arguments = ["-c", "umask 077; /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 -subj '/CN=MacFrames' -keyout \"$1.new\" -out \"$2.new\" && mv \"$1.new\" \"$1\" && mv \"$2.new\" \"$2\"", "sh", key, cert]
        openssl.standardOutput = FileHandle.nullDevice
        openssl.standardError = FileHandle.nullDevice
        try openssl.run()
        openssl.waitUntilExit()
        guard openssl.terminationStatus == 0 else { throw WireError("This app's certificate can't be made") }
        return (cert, key)
    }

    static func pin(_ cert: Data) -> String? {
        guard let c = SecCertificateCreateWithData(nil, cert as CFData), let key = SecCertificateCopyKey(c),
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        // An RSA key's SubjectPublicKeyInfo: the algorithm, then the key as a bit string.
        func wrap(_ tag: UInt8, _ body: Data) -> Data {
            var size = Data(), n = body.count
            if n < 128 { size.append(UInt8(n)) } else {
                while n > 0 { size.insert(UInt8(n & 255), at: 0); n >>= 8 }
                size.insert(0x80 | UInt8(size.count), at: 0)
            }
            return Data([tag]) + size + body
        }
        let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        return "sha256//" + Data(SHA256.hash(data: wrap(0x30, algorithm + wrap(0x03, Data([0]) + raw)))).base64EncodedString()
    }

    private func read() -> [Headset] {
        FileManager.default.contents(atPath: file).flatMap { try? JSONDecoder().decode([Headset].self, from: $0) } ?? []
    }
    private func write(_ list: [Headset]) throws {
        try JSONEncoder().encode(list).write(to: URL(fileURLWithPath: file), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
    }

    var headsets: [Headset] { lock.withLock { read() } }
    /// `clients`: those paired with Sunshine now, or nil when there's no Sunshine here (any more).
    func knows(_ cert: Data, clients: @autoclosure () -> Set<Data>?) -> Bool {
        guard let headset = headsets.first(where: { $0.cert == cert }) else { return false }
        guard let via = headset.via, let clients = clients() else { return true }
        return clients.contains(via)
    }
    /// A client of Sunshine's has one pairing of this app's at most.
    func add(_ name: String, _ cert: Data, via: Data? = nil) throws {
        try lock.withLock {
            let others = read().filter { $0.cert != cert && (via == nil || $0.via != via) }
            try write(others + [Headset(name: Own.plain(name), cert: cert, added: Date(), via: via)])
        }
    }
    func forget(_ cert: Data) throws { try lock.withLock { try write(read().filter { $0.cert != cert }) } }

    /// A name as a stranger gave it, fit for a menu.
    static func plain(_ name: String) -> String {
        // (some letters are drawn as nothing at all)
        let kept = String(name.unicodeScalars.filter { ($0.properties.isAlphabetic && !$0.properties.isDefaultIgnorableCodePoint) || $0.isASCII && $0.value >= 32 && $0.value != 127 }.map(Character.init).prefix(40))
        return kept.trimmingCharacters(in: .whitespaces).isEmpty ? "Headset" : kept
    }
}

/// Both sides show each other that they have the same six digits, a bit at a time, as Bluetooth's
/// passkey pairing does: each commits to the bit with a hash before either opens theirs. The hashes
/// cover both certificates, so nobody can pass the messages on. The digits never go over the network.
/// A round that fails tells the other side one bit, so a code is good for one try with one headset
/// (see Pairing). Then a guess has a chance in a million. Someone who sits between a real headset and
/// the Mac while the code is typed learns each bit from the headset until the first wrong guess, and
/// has 21 in a million, about 1 in 50,000, once.
struct Proof {
    static let rounds = 20
    let code: UInt32, headset: Data, mac: Data    // the certificates (DER)
    private(set) var round = 0
    private var theirs: Data?
    private var nonce = Data()

    init(code: UInt32, headset: Data, mac: Data) { self.code = code; self.headset = headset; self.mac = mac }

    var done: Bool { round == Proof.rounds }

    private func commitment(_ role: String, _ nonce: Data) -> Data {
        let bit = UInt8(code >> UInt32(Proof.rounds - 1 - round) & 1)
        return Data(SHA256.hash(data: Data("macframes pairing 1 \(role)".utf8) + Data([UInt8(round), bit]) + nonce
            + Data(SHA256.hash(data: headset)) + Data(SHA256.hash(data: mac))))
    }

    /// Their commitment came: ours.
    mutating func commit(_ commitment: Data) -> Data? {
        guard theirs == nil, commitment.count == 32, !done else { return nil }
        theirs = commitment
        nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })  // (the system's secure generator)
        return self.commitment("mac", nonce)
    }

    /// Their nonce came: ours if theirs is right.
    mutating func open(_ nonce: Data) -> Data? {
        guard let theirs, nonce.count == 32, commitment("headset", nonce) == theirs else { return nil }
        self.theirs = nil
        round += 1
        return self.nonce
    }
}

/// While someone has asked to pair a headset: the ones that are waiting for their code to be typed.
/// A code is tried with one of them only, and after a try that failed all of them have to come again,
/// with new codes.
final class Pairing {
    struct Waiting { let session: Session, name: String }
    private let lock = NSLock()
    private var isOpen = false
    private var list: [Waiting] = []
    private var failed: Set<UInt32> = []   // while the app runs
    var onChange: () -> Void = {}     // on the main queue

    var waiting: [Waiting] { lock.withLock { list } }
    func begin() { lock.withLock { isOpen = true } }
    func end() { lock.withLock { isOpen = false }; clear() }

    private func clear(but kept: Session? = nil) {
        let sessions = lock.withLock { defer { list = [] }; return list.map(\.session) }
        sessions.filter { $0 !== kept }.forEach { $0.stop() }
    }

    func join(_ session: Session, _ name: String) -> Bool {
        let ok = lock.withLock {
            guard isOpen, list.count < 4 else { return false }
            list.append(Waiting(session: session, name: Own.plain(name)))
            return true
        }
        if ok { DispatchQueue.main.async { self.onChange() } }
        return ok
    }

    func leave(_ session: Session) {
        lock.withLock { list.removeAll { $0.session === session } }
        DispatchQueue.main.async { self.onChange() }
    }

    /// Whether the code failed before. Someone in between could keep a headset from showing a new one,
    /// and would know some of its bits by now.
    func wasTried(_ code: UInt32) -> Bool { lock.withLock { failed.contains(code) } }

    /// One try with the code for one headset; `done` gets whether it was right.
    func enter(_ code: UInt32, for one: Session, done: @escaping (Bool) -> Void) {
        guard !wasTried(code), waiting.contains(where: { $0.session === one }) else { return done(false) }
        lock.withLock { _ = failed.insert(code) }   // (until it turns out right)
        one.prove(code) { ok in
            DispatchQueue.main.async {
                if ok { self.lock.withLock { self.failed.remove(code); self.isOpen = false } }
                self.clear(but: one)
                done(ok)
            }
        }
    }
}
