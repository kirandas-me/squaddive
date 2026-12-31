import CryptoKit
import Foundation

/// A version such as 1.10.0 or 1.2.0-beta.3, compared by number and not as text.
struct AppVersion: Comparable, CustomStringConvertible {
    let numbers: [Int], pre: [String]
    let description: String

    init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("v") { t.removeFirst() }
        description = t
        t = String(t.prefix { $0 != "+" })
        let parts = t.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let n = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard !n.isEmpty, !n.contains(nil) else { return nil }
        numbers = n.compactMap { $0 }
        pre = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        guard description.range(of: #"^[0-9A-Za-z.+-]+$"#, options: .regularExpression) != nil else { return nil }
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0, y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty }   // a beta comes before its release
        for (x, y) in zip(a.pre, b.pre) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.pre.count < b.pre.count
    }
}

struct Release: Equatable {
    let version: AppVersion
    let tag: String, notes: String
}

/// Finds the latest release, downloads it, checks it and puts it in the running app's place. Nothing is replaced until every
/// check has passed, and the swap is one step, so a failure at any point leaves the app as it was.
enum UpdateInstaller {
    struct Failure: LocalizedError, Equatable {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static let repo = "kirandas-me/squaddive"
    static let dmg = "SquadDive.dmg", sums = "SHA256SUMS"
    static let page = URL(string: "https://github.com/\(repo)/releases/latest")!

    /// A server on this Mac to update from instead of GitHub, for trying the whole path out. Any other host is ignored.
    static func testServer(_ value: String? = ProcessInfo.processInfo.environment["SQUADDIVE_UPDATE_FROM"]) -> URL? {
        guard let value, let u = URL(string: value), u.scheme == "http", ["127.0.0.1", "localhost"].contains(u.host ?? ""), u.user == nil else { return nil }
        return u
    }

    static func latestURL(_ server: URL? = testServer()) -> URL {
        (server ?? URL(string: "https://api.github.com")!).appendingPathComponent("repos/\(repo)/releases/latest")
    }

    static func fileURL(_ name: String, tag: String, server: URL? = testServer()) -> URL {
        (server ?? URL(string: "https://github.com")!).appendingPathComponent("\(repo)/releases/download/\(tag)/\(name)")
    }

    /// Says nothing about the user or this Mac: no cookies, and no language list or system version in the headers.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": Brand.appName, "Accept-Language": "en"]
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    // MARK: Looking

    /// nil when there is no release to be had: none published yet, or its files aren't all there yet.
    static func latest() async throws -> Release? {
        let (data, response) = try await session.data(from: latestURL())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw Failure(status == 403 || status == 429 ? "GitHub is busy. Try again later." : "GitHub answered with an error (\(status)).") }
        return try release(from: data)
    }

    static func release(from data: Data) throws -> Release? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let tag = o["tag_name"] as? String, let v = AppVersion(tag) else {
            throw Failure("The release on GitHub couldn't be read.")
        }
        let files = Set((o["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        guard files.isSuperset(of: [dmg, sums]) else { return nil }
        return Release(version: v, tag: tag, notes: String((o["body"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n").prefix(6000)))
    }

    // MARK: Installing

    /// Downloads and checks `release` and leaves it ready beside `app`. Returns where it is, for `swap`.
    static func prepare(_ release: Release, for app: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let folder = app.deletingLastPathComponent()
        guard Doctor.place(of: app) != .diskImage else { throw Failure("Move \(Brand.appName) to the Applications folder first, then update it from there.") }
        guard access(folder.path, W_OK) == 0, access(app.path, W_OK) == 0 else {
            throw Failure("You don't have permission to change the folder \(Brand.appName) is in. Ask whoever installed it to update it.")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SquadDive-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let list = try await download(fileURL(sums, tag: release.tag), to: tmp.appendingPathComponent(sums)) { _ in }
        guard let expected = checksum(in: (try? String(contentsOf: list, encoding: .utf8)) ?? "") else { throw Failure("The release has no checksum, so nothing was installed.") }
        let image = try await download(fileURL(dmg, tag: release.tag), to: tmp.appendingPathComponent(dmg), progress: progress)
        guard try sha256(image) == expected else { throw Failure("The download doesn't match its checksum, so nothing was installed. Try again.") }
        try Task.checkCancellation()
        return try unpack(image, version: release.version, beside: app, mount: tmp.appendingPathComponent("mount", isDirectory: true))
    }

    private static func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        do {
            let (got, response) = try await session.download(from: url, delegate: ProgressReporter(progress))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("The download isn't available right now. Try again later.") }
            try FileManager.default.moveItem(at: got, to: file)
            return file
        } catch let e as URLError where e.code != .cancelled {
            throw Failure(e.code == .notConnectedToInternet ? "You're offline. Nothing was installed." : "The download was interrupted, so nothing was installed. Try again.")
        }
    }

    private final class ProgressReporter: NSObject, URLSessionTaskDelegate {
        private let report: @Sendable (Double) -> Void
        private var watch: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) }
        }
    }

    /// The checksum `SHA256SUMS` lists for the disk image.
    static func checksum(in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *")) }
            if f.count == 2, f[1] == dmg, f[0].count == 64, f[0].allSatisfy(\.isHexDigit) { return f[0].lowercased() }
        }
        return nil
    }

    static func sha256(_ file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var sum = SHA256()
        while let part = try h.read(upToCount: 4 << 20), !part.isEmpty { sum.update(data: part) }
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ image: URL, version: AppVersion, beside app: URL, mount: URL) throws -> URL {
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path]) else {
            throw Failure("The download couldn't be opened, so nothing was installed.")
        }
        defer { if !run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"]) { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"]) } }
        let source = mount.appendingPathComponent("SquadDive.app"), ready = app.deletingLastPathComponent().appendingPathComponent(".SquadDive.update.app")
        try? FileManager.default.removeItem(at: ready)   // left by an update that was cut off
        do {
            guard size(of: source) < freeSpace(at: app) else { throw Failure("There isn't enough free space for the update. Nothing was changed.") }
            guard run("/usr/bin/ditto", [source.path, ready.path]) else { throw Failure("The update couldn't be copied next to \(Brand.appName). Nothing was changed.") }
            try check(ready, version: version, against: app)
            return ready
        } catch {
            try? FileManager.default.removeItem(at: ready)
            throw error
        }
    }

    /// The new app must be SquadDive, in the version that was offered, intact, and signed by whoever signed the running one.
    /// An ad hoc signature names nobody, so a running app that has one can only ask that the new one is intact.
    static func check(_ new: URL, version: AppVersion, against app: URL) throws {
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard info["CFBundleIdentifier"] as? String == Brand.bundleID else { throw Failure("The download isn't \(Brand.appName), so nothing was installed.") }
        guard let v = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), v == version else {
            throw Failure("The download is a different version than the release says, so nothing was installed.")
        }
        if let needs = (info["LSMinimumSystemVersion"] as? String).flatMap(AppVersion.init) {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: needs.numbers[0], minorVersion: needs.numbers.dropFirst().first ?? 0, patchVersion: 0)) else {
                throw Failure("\(Brand.appName) \(version) needs macOS \(needs) or newer. This Mac has \(os.majorVersion).\(os.minorVersion).")
            }
        }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]) else { throw Failure("The update's signature is broken, so nothing was installed.") }
        guard Signature.of(app).kind == .adHoc || Signature.isSameSigner(new, as: app) else {
            throw Failure("The update has a different signer than this copy of \(Brand.appName), so nothing was installed. You can still install it yourself from the download page.")
        }
    }

    /// Trades places between the new app and the old one in a single step. The old one is then where the new one was.
    static func swap(_ ready: URL, with app: URL) throws {
        guard renamex_np(ready.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            let why = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: ready)
            throw Failure("macOS didn't let \(Brand.appName) replace itself (\(why)). Nothing was changed.")
        }
    }

    /// The settings a restart keeps. Never a key: other users on this Mac can read a command line.
    static func carriedOver(_ env: [String: String]) -> [String: String] {
        env.filter { e in e.key.hasPrefix("SQUADDIVE_") && !["KEY", "TOKEN", "SECRET", "PASSWORD"].contains(where: e.key.contains) }
    }

    /// Opens the new app once this process is gone and then removes the old one, or puts the old one back if macOS can't open
    /// the new one. A copy that was started with its own data folder or arguments starts again with the same.
    static func relaunch(_ app: URL, old: URL) throws {
        let env = carriedOver(ProcessInfo.processInfo.environment).flatMap { ["--env", "\($0.key)=\($0.value)"] }
        let args = CommandLine.arguments.dropFirst()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
        pid="$1"; app="$2"; old="$3"; shift 3
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        if open -n -g "$app" "$@"; then rm -rf "$old"
        else rm -rf "$app"; mv "$old" "$app"; open -n -g "$app" "$@"; fi
        """, "sh", String(getpid()), app.path, old.path] + env + (args.isEmpty ? [] : ["--args"] + args)
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }

    // MARK: Helpers

    private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard p.runToEnd() else { return false }
        return p.terminationStatus == 0
    }

    /// What can be used on the volume `url` is on. The first figure counts what macOS would clear by itself, but some volumes don't have it, and it
    /// can be 0 while the Mac is busy.
    static func freeSpace(at url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return max(v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeAvailableCapacity ?? 0))
    }

    private static func size(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileSizeKey]
        var n: Int64 = 0
        for case let f as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) ?? .init() { n += Int64((try? f.resourceValues(forKeys: keys))?.totalFileSize ?? 0) }
        return n
    }
}
