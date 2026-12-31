// A TLS connection on a plain socket. Network.framework would be the modern way, but it doesn't say
// how much of what it took is still waiting to go, and the picture's pacing (Session.pump) is built on
// that number. A socket has it exactly (SO_NWRITE). The price is Secure Transport, which Apple has
// deprecated but which macOS still has: TLS 1.2.
import Foundation
import Security

final class Link {
    enum Event { case ready, data(Data), closed(String) }

    private let fd: Int32
    private let queue: DispatchQueue
    private let context: SSLContext
    private let allowed: (Data) -> Bool
    private let onEvent: (Event) -> Void
    private var reader: DispatchSourceRead!, writer: DispatchSourceWrite!
    private var writing = false, open = false, checked = false, closed = false
    private var out = Data(), outAt = 0           // encrypted, not in the socket yet

    /// `allowed` gets the certificate (DER) the client shows. Everything runs on `queue`.
    init(_ fd: Int32, identity: SecIdentity, queue: DispatchQueue, allowed: @escaping (Data) -> Bool, onEvent: @escaping (Event) -> Void) throws {
        self.fd = fd; self.queue = queue; self.allowed = allowed; self.onEvent = onEvent
        guard let context = SSLCreateContext(nil, .serverSide, .streamType) else { throw WireError("no TLS") }
        self.context = context
        func set(_ level: Int32, _ option: Int32, _ value: Int32) {
            var v = value
            setsockopt(fd, level, option, &v, socklen_t(MemoryLayout<Int32>.size))
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        set(SOL_SOCKET, SO_NOSIGPIPE, 1)
        set(SOL_SOCKET, SO_SNDBUF, 512 << 10)
        set(SOL_SOCKET, SO_NET_SERVICE_TYPE, NET_SERVICE_TYPE_VI)  // Wi-Fi sends it ahead of downloads
        set(IPPROTO_TCP, TCP_NODELAY, 1)
        set(SOL_SOCKET, SO_KEEPALIVE, 1)  // a headset that vanished while its panel was hidden
        set(IPPROTO_TCP, TCP_KEEPALIVE, 30); set(IPPROTO_TCP, TCP_KEEPINTVL, 10); set(IPPROTO_TCP, TCP_KEEPCNT, 3)

        let ciphers = [TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384].map { SSLCipherSuite($0) }
        for status in [
            SSLSetIOFuncs(context, { ref, data, length in Unmanaged<Link>.fromOpaque(ref).takeUnretainedValue().readSocket(data, length) },
                          { ref, data, length in
                              Unmanaged<Link>.fromOpaque(ref).takeUnretainedValue().out.append(data.assumingMemoryBound(to: UInt8.self), count: length.pointee)
                              return noErr  // (flush() sends it)
                          }),
            SSLSetConnection(context, Unmanaged.passUnretained(self).toOpaque()),
            SSLSetProtocolVersionMin(context, .tlsProtocol12),
            // Only those with a new key for each connection: one that leaks later opens nothing from before.
            SSLSetEnabledCiphers(context, ciphers, ciphers.count),
            SSLSetCertificate(context, [identity] as CFArray),
            SSLSetClientSideAuthenticate(context, .alwaysAuthenticate),
            SSLSetSessionOption(context, .breakOnClientAuth, true),  // we judge the certificate: it's self-signed
        ] where status != noErr { throw WireError("TLS can't be set up (\(status))") }
    }

    func start() {
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.read() }
        writer.setEventHandler { [weak self] in self?.flush() }
        // The socket closes once neither source can touch it.
        let both = DispatchGroup(), fd = fd
        both.enter(); both.enter()
        reader.setCancelHandler { both.leave() }
        writer.setCancelHandler { both.leave() }
        both.notify(queue: queue) { Darwin.close(fd) }
        reader.resume()  // (the writer only while there's something to send)
    }

    /// What was sent and the headset's side hasn't confirmed yet, in bytes.
    var unsent: Int {
        var n: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_NWRITE, &n, &size)
        return out.count - outAt + Int(n)
    }

    func send(_ data: Data) {
        guard open, !closed else { return }
        data.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                var done = 0
                let status = SSLWrite(context, bytes.baseAddress! + at, bytes.count - at, &done)
                at += done
                guard status == noErr, done > 0 else { return close("the connection failed (\(status))") }
            }
        }
        flush()
    }

    func close(_ why: String) {
        guard !closed else { return }
        if open {
            open = false  // (the goodbye can fail too, and that comes back here)
            SSLClose(context)
            flush()
            if closed { return }
        }
        closed = true
        if !writing { writer.resume() }  // (a suspended source can't be cancelled)
        reader.cancel(); writer.cancel()
        onEvent(.closed(why))
    }

    private func readSocket(_ data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        let wanted = length.pointee
        var got = 0
        while got < wanted {
            let n = recv(fd, data + got, wanted - got, 0)
            if n > 0 { got += n; continue }
            length.pointee = got
            if n == 0 { return errSSLClosedGraceful }
            if errno == EINTR { continue }
            return errno == EAGAIN ? errSSLWouldBlock : errSSLClosedAbort
        }
        length.pointee = got
        return noErr
    }

    private func read() {
        if !open {
            handshake()
            guard open else { return }
        }
        var bytes = [UInt8](repeating: 0, count: 16384)
        while !closed {
            var got = 0
            let status = SSLRead(context, &bytes, bytes.count, &got)
            if got > 0 { onEvent(.data(Data(bytes[..<got]))) }
            if status == errSSLWouldBlock { return }
            if status != noErr { return close("the headset hung up") }
        }
    }

    private func handshake() {
        while !closed {
            let status = SSLHandshake(context)
            flush()
            switch status {
            case errSSLPeerAuthCompleted:
                var trust: SecTrust?
                SSLCopyPeerTrust(context, &trust)
                guard let trust, let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                      allowed(SecCertificateCopyData(leaf) as Data) else { return close("not a client paired with this Mac's Sunshine") }
                checked = true
            case noErr:
                guard checked else { return close("no certificate came") }
                open = true
                return onEvent(.ready)
            case errSSLWouldBlock: return
            default: return close("the TLS handshake failed (\(status))")
            }
        }
    }

    private func flush() {
        while !closed, outAt < out.count {
            let n = out.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + outAt, $0.count - outAt, 0) }
            if n > 0 { outAt += n; continue }
            if errno == EINTR { continue }
            if errno == EAGAIN {
                if !writing { writing = true; writer.resume() }
                return
            }
            return close("the headset hung up")
        }
        out.removeAll(keepingCapacity: out.count < 1 << 20)
        outAt = 0
        if writing { writing = false; writer.suspend() }
    }
}

/// Listens on a TCP port, on every address or only on one.
final class Listener {
    private let source: DispatchSourceRead

    init(port: UInt16, address: String?, onConnection: @escaping (Int32, Data) -> Void) throws {
        let fd = socket(address == nil ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1, off: Int32 = 0
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size)
        let bound: Int32
        if let address {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
            guard inet_pton(AF_INET, address, &a.sin_addr) == 1 else { Darwin.close(fd); throw WireError("\(address) isn't an address") }
            bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        } else {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, size)  // IPv4 too
            var a = sockaddr_in6()
            a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); a.sin6_family = sa_family_t(AF_INET6); a.sin6_port = port.bigEndian
            bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            let why = String(cString: strerror(errno))
            Darwin.close(fd)
            throw WireError("Can't listen on port \(port): \(why)")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler {
            while case let connection = accept(fd, nil, nil), connection >= 0 {
                let from = Listener.address(connection, getpeername)
                #if !TESTS
                // Nothing on this Mac has a reason to connect: it would be after this app's permissions.
                guard !from.isEmpty, !Listener.isHere(from, connection) else { Darwin.close(connection); continue }
                #endif
                onConnection(connection, from)
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
    }

    func stop() { source.cancel() }

    /// One end's address: 16 bytes, an IPv4 one in its IPv6 form.
    private static func address(_ fd: Int32, _ end: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32) -> Data {
        var a = sockaddr_storage(), size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { end(fd, $0, &size) } }) == 0 else { return Data() }
        return withUnsafePointer(to: &a) { bytes(UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr.self)) }
    }
    private static func bytes(_ a: UnsafePointer<sockaddr>) -> Data {
        switch Int32(a.pointee.sa_family) {
        case AF_INET: return Data(count: 10) + Data([0xff, 0xff]) + UnsafeRawPointer(a).withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Data($0) } }
        case AF_INET6: return UnsafeRawPointer(a).withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Data($0) } }
        default: return Data()
        }
    }
    /// Whether an address is one of this Mac's own.
    private static func isHere(_ from: Data, _ fd: Int32) -> Bool {
        if from == address(fd, getsockname) || from == Data(count: 15) + [1] || from.dropFirst(10).prefix(3) == Data([0xff, 0xff, 127]) { return true }
        var all: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&all) == 0 else { return true }
        defer { freeifaddrs(all) }
        func plain(_ a: Data) -> Data { var b = Data(a); if b.count == 16, b[0] == 0xfe, b[1] & 0xc0 == 0x80 { b[2] = 0; b[3] = 0 }; return b }  // (macOS keeps the interface in a local one)
        return sequence(first: all, next: { $0?.pointee.ifa_next }).contains { $0?.pointee.ifa_addr.map { plain(bytes($0)) == plain(from) } ?? false }
    }
}
