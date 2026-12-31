// New versions of this app: GitHub is asked once a day which is the newest. Installing one is a click, or
// happens by itself while nothing is open in the headset, if that's switched on. What was downloaded has to
// be signed by whoever signed this copy, so one built here (without a developer's certificate) isn't replaced.
import AppKit

enum Updates {
    struct Found { let version: String, page: URL, image: URL, digest: String? }

    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static var feed = URL(string: "https://api.github.com/repos/J5892/MacFrames/releases/latest")!
    static var opens = true                             // (not in the tests)
    private(set) static var found: Found?               // a newer one; all here is for the main queue
    private(set) static var newest = ""                 // for the headset (see Session)
    private(set) static var busy = false
    private static var timer: Timer?, askedAt = 0.0, failed = ""
    private static var idle: () -> Bool = { false }

    static var daily: Bool {
        get { UserDefaults.standard.object(forKey: "updatesDaily") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "updatesDaily"); tick() }
    }
    static var alone: Bool {
        get { UserDefaults.standard.bool(forKey: "updatesAlone") }
        set { UserDefaults.standard.set(newValue, forKey: "updatesAlone"); tick() }
    }

    static func start(idle: @escaping () -> Bool) {
        self.idle = idle
        timer = .scheduledTimer(withTimeInterval: 300, repeats: true) { _ in tick() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { tick() }
    }

    private static func tick() {
        if daily, askedAt == 0 || now() - askedAt > 86400 { Task { @MainActor in try? await look() } }
        if alone, let found, found.version != failed, !busy, idle() { Task { @MainActor in await install(found, asked: false) } }
    }

    @MainActor static func look() async throws {
        askedAt = now()
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("MacFrames", forHTTPHeaderField: "User-Agent")
        do {
            let (data, answer) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard (answer as? HTTPURLResponse)?.statusCode == 200, let release = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = release["tag_name"] as? String, tag.range(of: #"^v\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil,
                  let page = (release["html_url"] as? String).flatMap(URL.init), let assets = release["assets"] as? [[String: Any]],
                  let image = assets.first(where: { $0["name"] as? String == "MacFrames.dmg" }), let from = (image["browser_download_url"] as? String).flatMap(URL.init)
            else { throw WireError("GitHub's answer wasn't understood") }
            newest = String(tag.dropFirst())
            let newer = newest.compare(current, options: .numeric) == .orderedDescending
            found = newer ? Found(version: newest, page: page, image: from, digest: (image["digest"] as? String)?.replacingOccurrences(of: "sha256:", with: "")) : nil
            log("updates: \(newest) is the newest, this is \(current)")
        } catch { askedAt = now() - 82800; log("updates: \(error.localizedDescription)"); throw error }   // (again in an hour)
    }

    /// "Look for updates now".
    @MainActor static func lookNow() async {
        do { try await look() } catch { return tell("Couldn't look for updates", "\(error.localizedDescription)") }
        if found != nil { await offer() } else { tell("MacFrames is up to date", "\(current) is the newest version.") }
    }

    @MainActor static func offer() async {
        guard let found, !busy else { return }
        let ask = NSAlert()
        ask.messageText = "Update to MacFrames \(found.version)?"
        ask.informativeText = "You have \(current). MacFrames closes for a few seconds, and windows it shows in the headset close with it."
        for title in ["Update", "Later", "What's New"] { ask.addButton(withTitle: title) }
        NSApp.activate(ignoringOtherApps: true)
        switch ask.runModal() {
        case .alertFirstButtonReturn: await install(found, asked: true)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(found.page)
        default: break
        }
    }

    @MainActor static func install(_ new: Found, asked: Bool, sure: Bool = false) async {
        busy = true
        defer { busy = false }
        do {
            let copy = try await fetched(new)
            if !asked, !sure, !idle() { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()); return }  // (someone came back meanwhile)
            log("updates: \(current) makes way for \(new.version)")
            // The new one puts itself in this one's place once this one has quit: macOS lets an app's own
            // developer do that, and a running app must not lose its files (it could capture no more).
            let next = Process()
            next.executableURL = copy.appendingPathComponent("Contents/MacOS/macframes")
            next.arguments = ["--take-over", Bundle.main.bundlePath, "\(getpid())"] + (opens ? [] : ["stay"])
            try next.run()
            NSApp.terminate(nil)
        } catch {
            failed = new.version
            log("updates: \(error)")
            guard asked else { return }
            let say = NSAlert()
            say.messageText = "MacFrames couldn't update itself"
            say.informativeText = "\((error as? WireError)?.description ?? error.localizedDescription). You can download it instead."
            say.addButton(withTitle: "Open the Download Page"); say.addButton(withTitle: "Cancel")
            if say.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(new.page) }
        }
    }

    /// Downloads the disk image and copies the app out of it, next to where it's to go.
    private static func fetched(_ new: Found) async throws -> URL {
        let files = FileManager.default, place = Bundle.main.bundleURL
        guard files.isWritableFile(atPath: place.deletingLastPathComponent().path) else { throw WireError("This user can't change the folder MacFrames is in") }
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        do {
            let (download, answer) = try await URLSession(configuration: .ephemeral).download(from: new.image)
            let image = folder.appendingPathComponent("MacFrames.dmg")
            try files.moveItem(at: download, to: image)
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw WireError("The download failed") }
            if let digest = new.digest, try digest != run("/usr/bin/shasum", "-a", "256", image.path).prefix(64) { throw WireError("The download isn't the file it should be") }
            let disk = folder.appendingPathComponent("disk"), copy = folder.appendingPathComponent("MacFrames.app")
            try files.createDirectory(at: disk, withIntermediateDirectories: false)
            _ = try run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", disk.path, image.path)
            defer { _ = try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", disk.path) }
            _ = try run("/usr/bin/ditto", disk.appendingPathComponent("MacFrames.app").path, copy.path)
            guard isOurs(copy) else { throw WireError("The new version isn't signed like this one") }
            guard Bundle(url: copy)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == new.version else { throw WireError("The download is another version") }
            return copy
        } catch { try? files.removeItem(at: folder); throw error }
    }

    /// Whether it's whole, and signed as this app is: the same name, by the same developer.
    private static func isOurs(_ app: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, wanted: SecRequirement?, it: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &wanted) == errSecSuccess, let wanted,
              SecStaticCodeCreateWithPath(app as CFURL, [], &it) == errSecSuccess, let it else { return false }
        return SecStaticCodeCheckValidity(it, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), wanted) == errSecSuccess
    }

    /// The new version's part, before it starts: "--take-over /Applications/MacFrames.app 1234".
    static func takeOver(_ path: String, from pid: Int32, open: Bool) -> Never {
        let place = URL(fileURLWithPath: path), new = Bundle.main.bundleURL
        for _ in 0..<300 where kill(pid, 0) == 0 { usleep(100_000) }
        // (only in the place of another MacFrames, whoever asks)
        guard kill(pid, 0) != 0, isOurs(place), renamex_np(new.path, place.path, UInt32(RENAME_SWAP)) == 0 else {
            print("updates: the new version couldn't take the old one's place (\(String(cString: strerror(errno))))")
            if open { _ = try? run("/usr/bin/open", place.path) }
            exit(1)
        }
        if open { _ = try? run("/usr/bin/open", place.path) }
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())  // (the old one, and the disk image)
        exit(0)
    }

    private static func run(_ tool: String, _ arguments: String...) throws -> String {
        let task = Process(), out = Pipe()
        task.executableURL = URL(fileURLWithPath: tool); task.arguments = arguments
        task.standardOutput = out; task.standardError = FileHandle.nullDevice
        try task.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw WireError("\(URL(fileURLWithPath: tool).lastPathComponent) failed") }
        return said
    }

    @MainActor private static func tell(_ what: String, _ more: String) {
        let say = NSAlert()
        say.messageText = what; say.informativeText = more
        NSApp.activate(ignoringOtherApps: true)
        say.runModal()
    }
}
