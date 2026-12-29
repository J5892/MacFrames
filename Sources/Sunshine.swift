// Who may connect, and what this Mac shows them. Frametop's window client uses the certificate one
// of this Mac's displays was paired with, and expects Sunshine's own certificate back (its key is
// pinned when the Mac is added). So both come from Sunshine's files, which are only read.
import Foundation
import Security

struct Sunshine {
    struct Paths { var cert, key: String; var states: [String] }

    /// Frametop's Mac kit keeps one instance folder per display, all with one certificate.
    static func find(in directory: String? = nil) -> Paths? {
        let home = NSHomeDirectory()
        let kit = directory ?? home + "/Library/Application Support/Frametop/sunshine"
        var configs = ((try? FileManager.default.contentsOfDirectory(atPath: kit)) ?? [])
            .filter { $0.hasPrefix("instance-") }.sorted().map { "\(kit)/\($0)/sunshine.conf" }
        if directory == nil { configs.append(home + "/.config/sunshine/sunshine.conf") }
        var found: Paths?
        for config in configs {
            guard let text = try? String(contentsOfFile: config, encoding: .utf8) else { continue }
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { values[parts[0]] = (parts[1] as NSString).expandingTildeInPath }
            }
            guard let cert = values["cert"], let key = values["pkey"], let state = values["file_state"] else { continue }
            if found == nil { found = Paths(cert: cert, key: key, states: []) }
            // Another certificate is another host to the headset: its clients aren't ours.
            if found!.cert == cert { found!.states.append(state) }
        }
        return found
    }

    /// The certificates (DER) of the clients paired with any of the instances, read again for each
    /// connection, so one removed in Sunshine is refused from then on.
    static func pairedClients(_ paths: Paths) -> Set<Data> {
        var out = Set<Data>()
        for state in paths.states {
            guard let data = FileManager.default.contents(atPath: state),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let devices = (json["root"] as? [String: Any])?["named_devices"] as? [[String: Any]] else { continue }
            for device in devices {
                let enabled = device["enabled"].map { "\($0)".lowercased() } ?? "true"
                if enabled == "true" || enabled == "1", let pem = device["cert"] as? String, let der = der(pem) { out.insert(der) }
            }
        }
        return out
    }

    static func der(_ pem: String) -> Data? {
        guard let start = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----", range: start.upperBound..<pem.endIndex) else { return nil }
        return Data(base64Encoded: String(pem[start.upperBound..<end.lowerBound]), options: .ignoreUnknownCharacters)
    }

    /// A certificate and its key (Sunshine's, or this app's own) as an identity for TLS, in this process's memory only: nothing
    /// goes into a keychain or onto the disk.
    static func identity(cert: String, key: String) throws -> SecIdentity {
        let password = UUID().uuidString
        let openssl = Process(), out = Pipe()
        openssl.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        openssl.arguments = ["pkcs12", "-export", "-in", cert, "-inkey", key, "-passout", "env:FT_P12"]
        openssl.environment = ["FT_P12": password]
        openssl.standardOutput = out
        openssl.standardError = FileHandle.nullDevice
        try openssl.run()
        let p12 = out.fileHandleForReading.readDataToEndOfFile()
        openssl.waitUntilExit()
        guard openssl.terminationStatus == 0 else { throw WireError("\(cert) or its key can't be read") }
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password, kSecImportToMemoryOnly as String: true] as CFDictionary
        let status = SecPKCS12Import(p12 as CFData, options, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let identity = first[kSecImportItemIdentity as String] else {
            throw WireError("\(cert) can't be used (\(status))")
        }
        return identity as! SecIdentity
    }
}
