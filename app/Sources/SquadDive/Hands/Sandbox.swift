import Foundation

/// macOS Seatbelt profiles for what agents write and run: shell commands, jobs, checks, and AppleScript or JXA
/// (`sandbox-exec`). The kernel enforces them on the program and everything it starts, so a prompt-injected or careless
/// one can't get around them the way it could a regex. Nothing an agent or an approval says turns them off: only the
/// user's own setting does.
enum Sandbox {
    enum Level: String, CaseIterable, Identifiable {
        /// No sandbox.
        case off
        /// Full autonomy with guard rails: everything allowed except reading credential stores and SSH keys, and installing
        /// things that persist (login items, SquadDive's own rules and vault).
        case guarded
        /// Guarded, plus writes only inside the working folder, temp and ~/.squaddive, no internet, and no scripting of other apps.
        case strict

        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: return "Off"
            case .guarded: return "Guarded — protect credentials, SSH keys and login items"
            case .strict: return "Strict — working folder only, no internet, no scripting of other apps"
            }
        }
    }

    /// The home folder whose credentials are kept safe. Tests put a made-up one here, and one for their whole run in
    /// SQUADDIVE_TEST_HOME, so they never look into the real one. The released app doesn't know that name.
    @TaskLocal static var home = standardHome
    private static let standardHome: String = {
        #if DEBUG
        if let made = ProcessInfo.processInfo.environment["SQUADDIVE_TEST_HOME"], !made.isEmpty { return (made as NSString).standardizingPath }
        #endif
        return NSHomeDirectory()
    }()
    /// Whether macOS can enforce a profile. Tests can say it can't.
    @TaskLocal static var available = FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec")

    static let unavailable = "Not run: this Mac can't enforce the sandbox this agent is set to, and nothing runs without it. Only the user can change that, in Settings › Advanced."

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    /// A path as part of a pattern.
    private static func r(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s).replacingOccurrences(of: "\\/", with: "/") }

    /// What says what agents may do, and which programs start with SquadDive: all in its data folder.
    private static func rules(in data: String) -> String {
        #"(literal \#(q(data + "/mcp.json"))) (subpath \#(q(data + "/plugins"))) "# + ##"(regex #"^\##(r(data))/agents/[^/]+/(SOUL\.md|agent\.json)$")"##
    }
    /// The folders on the way there: moved, what is in them would have another name.
    private static func ways(to data: String) -> String { ##"(regex #"^\##(r(data))(/agents(/[^/]+)?)?$")"## }

    static func profile(_ level: Level, cwd: String) -> String? {
        guard level != .off else { return nil }
        let data = Brand.dataDir.path
        // The kernel compares real paths, so a home that is reached through a link counts by both names.
        let homes = Array(Set([home, real(home) ?? home])).sorted(), folders = Array(Set([data, real(data) ?? data])).sorted()
        var p = "(version 1)\n(allow default)\n"
        if level == .strict {
            p += """
            (deny file-write*)
            (allow file-write*
              (subpath \(q(real(cwd) ?? cwd)))
              (subpath "/private/tmp")
              (subpath "/private/var/folders")
              (subpath \(q(real(data) ?? data)))
              (regex #"^/dev/"))
            (deny network-outbound)
            (allow network-outbound (remote unix-socket) (remote ip "localhost:*"))
            ; another app would write and go online on a script's behalf
            (deny appleevent-send)

            """
        }
        // From here on nothing is allowed again: the last rule that matches wins, and the working folder may be the home folder.
        for h in homes {
            p += """
            ; credential stores agents never need to read directly (use the Vault instead)
            (deny file-read* file-write*
              (subpath \(q(h + "/Library/Keychains")))
              (subpath \(q(h + "/Library/Cookies")))
              (subpath \(q(h + "/Library/Messages")))
              (subpath \(q(h + "/Library/Application Support/Google/Chrome/Default/Login Data")))
              (regex #"^\(r(h))/Library/Application Support/[^/]+/[^/]+/(Login Data|Cookies)(-journal)?$")
              (regex #"^\(r(h))/Library/Application Support/Firefox/Profiles/[^/]+/(logins\\.json|key4\\.db|cookies\\.sqlite)$")
              (regex #"^\(r(h))/\\.[sS][sS][hH](/|$)"))
            ; that the folder is there may be known: listing the home folder would fail otherwise
            (allow file-read-metadata (literal \(q(h + "/.ssh"))))
            (deny file-write* (subpath \(q(h + "/Library/LaunchAgents"))))
            ; SquadDive's settings, this sandbox's own level among them
            (deny file-write* (regex #"^\(r(h))/Library/Preferences/(ByHost/)?\(r(Brand.bundleID))\\."))

            """
        }
        // Keys that live elsewhere, and the folders on the way there: moved, they would have another name.
        for k in linkedKeys() {
            p += "(deny file-read* file-write* (subpath \(q(k))))\n"
            var up = (k as NSString).deletingLastPathComponent
            while up.count > 1, !homes.contains(up) { p += "(deny file-write-unlink (literal \(q(up))))\n"; up = (up as NSString).deletingLastPathComponent }
        }
        p += """
        (deny file-read* file-write* \(folders.map { "(literal \(q($0 + "/vault.json"))) (literal \(q($0 + "/dashboard.json")))" }.joined(separator: " ")))
        ; persistence and tampering
        (deny file-write*
          (subpath "/Library/LaunchAgents")
          (subpath "/Library/LaunchDaemons")
          (literal \(q(PrivateApps.file.path)))
          \(folders.map(rules(in:)).joined(separator: "\n  ")))
        (deny file-write-unlink \(folders.map(ways(to:)).joined(separator: " ")))
        (deny user-preference-write (preference-domain \(q(Brand.bundleID))))
        ; What another program starts isn't in this sandbox: apps opened from here, jobs for the system, and commands
        ; handed to a terminal. Agents have the `open` tool for apps, files and links.
        (deny lsopen)
        (deny job-creation)
        (deny appleevent-send \(Launch.terminals.map { "(appleevent-destination \(q($0)))" }.joined(separator: " ")))
        ; apps the user keeps private: no pictures around `Sight`, no scripting them, no starting their programs
        (deny process-exec (literal "/usr/sbin/screencapture"))
        \(PrivateApps.all.map { "(deny process-exec (subpath \(q($0.path))))\n(deny appleevent-send (appleevent-destination \(q($0.id))))" }.joined(separator: "\n"))
        """
        return p
    }

    /// The program and arguments that run `exe` under the given level. Nil when the level can't be enforced here: then it
    /// must not run at all.
    static func launch(_ exe: String, _ args: [String], level: Level, cwd: String) -> (URL, [String])? {
        guard let prof = profile(level, cwd: cwd) else { return (URL(fileURLWithPath: exe), args) }
        guard available else { return nil }
        return (URL(fileURLWithPath: "/usr/bin/sandbox-exec"), ["-p", prof, exe] + args)
    }

    /// The same for `zsh -lc command`.
    static func command(_ command: String, level: Level, cwd: String) -> (URL, [String])? { launch("/bin/zsh", ["-lc", command], level: level, cwd: cwd) }

    @MainActor
    static func level(for agent: AgentProfile) -> Level {
        agent.sandbox.flatMap(Level.init(rawValue:)) ?? Settings.shared.sandbox
    }

    // MARK: SSH keys

    /// Where a path really leads, or nil when nothing is there.
    private static func real(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// Where `~/.ssh`, or something in it, is a link to.
    private static func linkedKeys() -> [String] {
        let folder = home + "/.ssh"
        guard let root = real(folder) else { return [] }
        let base = (real(home) ?? home) + "/"
        var out = root.lowercased() == (base + ".ssh").lowercased() ? [] : [root]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            let p = root + "/" + name
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: p)) != nil, let to = real(p), !to.hasPrefix(root + "/") else { continue }
            out.append(to)
        }
        // A link to the home folder itself, or to one above it, must not close everything.
        return out.filter { !base.hasPrefix($0 + "/") && $0 != "/" }
    }

    /// Whether a path leads to SSH keys, whatever it is called: `..`, links, another case, or a path as Finder writes it.
    /// What SquadDive itself reads, copies, opens or puts back for an agent isn't in the sandbox, so it asks here.
    static func holdsKeys(_ path: String) -> Bool { leads(path, to: keys()) }

    /// The same for a whole tree: copied or moved, it would take the keys along.
    static func coversKeys(_ path: String) -> Bool {
        let p = (path as NSString).standardizingPath, under = real(p) ?? p
        return holdsKeys(path) || keys().contains { within($0, p) || within($0, under) }
    }

    /// Whether SquadDive itself must not put something in this place for a command or an agent: keys and credential stores,
    /// what starts by itself, and what says what agents may do.
    static func guards(_ path: String) -> Bool {
        let data = Brand.dataDir.path, resolved = real((path as NSString).deletingLastPathComponent).map { $0 + "/" + (path as NSString).lastPathComponent } ?? path
        let places = ["Keychains", "Cookies", "Messages", "LaunchAgents"].map { home + "/Library/" + $0 } + ["vault.json", "dashboard.json", "mcp.json", "plugins"].map { data + "/" + $0 } + [PrivateApps.file.path]
        return leads(path, to: keys() + places)
            || [path, resolved].contains { $0.range(of: "/agents/[^/]+/agent\\.json$|/Library/Preferences/(ByHost/)?" + r(Brand.bundleID) + "\\.", options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Whether what an agent gave a tool names SSH keys anywhere a file, folder or address goes.
    static func namesKeys(_ input: Any, as key: String = "") -> Bool {
        if let d = input as? [String: Any] { return d.contains { namesKeys($0.value, as: $0.key) } }
        if let a = input as? [Any] { return a.contains { namesKeys($0, as: key) } }
        guard let s = input as? String else { return false }
        return ["path", "paths", "target", "file", "files", "folder", "open", "cwd", "source", "url", "photo", "image"].contains(key) && holdsKeys(s)
    }

    private static func keys() -> [String] { [home + "/.ssh", (real(home) ?? home) + "/.ssh"] + linkedKeys() }

    private static func leads(_ path: String, to roots: [String]) -> Bool {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, p.count < 4096 else { return false }
        if p.lowercased().hasPrefix("view-source:") { p = String(p.dropFirst(12)) }
        if p.lowercased().hasPrefix("file:") { p = URL(string: p)?.path ?? p }
        if p == "~" || p.hasPrefix("~/") { p = home + p.dropFirst() } else { p = (p as NSString).expandingTildeInPath }
        // Finder's way: Macintosh HD:Users:me:.ssh:key
        if !p.contains("/"), p.contains(":") { p = "/" + p.split(separator: ":").dropFirst().joined(separator: "/") }
        if !p.hasPrefix("/") { p = (home as NSString).appendingPathComponent(p) }
        let ids = roots.compactMap(id)
        // By what is really there, each folder on the way up included, then by name for what isn't there yet.
        for start in [p, (p as NSString).standardizingPath] {
            var up = start
            while up.count > 1 {
                if let i = id(up), ids.contains(where: { $0 == i }) { return true }
                if let r = real(up), roots.contains(where: { within(r + start.dropFirst(up.count), $0) }) { return true }
                up = (up as NSString).deletingLastPathComponent
            }
            if roots.contains(where: { within(start, $0) }) { return true }
        }
        return false
    }

    private static func within(_ p: String, _ root: String) -> Bool { (p.lowercased() + "/").hasPrefix(root.lowercased() + "/") }
    private struct ID: Equatable { let dev: dev_t, node: ino_t }
    private static func id(_ p: String) -> ID? { var s = stat(); return stat(p, &s) == 0 ? ID(dev: s.st_dev, node: s.st_ino) : nil }

    static let keysError = "SSH keys are off limits to agents. Continue without them, or ask the user to do that part"
}

/// What starts outside the sandbox once it is opened: a command file, or an app somebody could just have put together.
enum Launch {
    /// Apps that run any command they are sent.
    static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.ScriptEditor2", "com.apple.Automator", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
    ]
    private static let commands: Set<String> = ["command", "tool", "terminal", "workflow", "action", "fileloc", "inetloc"]
    private static let folders = ["/Applications/", "/System/", "/Library/", "/usr/local/", "/opt/"]

    private static let outside = "opening an app that isn't in an Applications folder would run it outside this agent's sandbox. Ask the user to open it, or run its program with bash"

    /// Why an agent held to a sandbox can't start this app.
    static func refusal(app url: URL?, level: Sandbox.Level) -> String? {
        guard level != .off, let path = url?.resolvingSymlinksInPath().path else { return nil }
        return (folders + [Sandbox.home + "/Applications/"]).contains { path.hasPrefix($0) } ? nil : outside
    }

    /// Why an agent held to a sandbox can't open this, in the app that was asked for.
    static func refusal(_ target: String, with app: URL?, level: Sandbox.Level) -> String? {
        if let why = refusal(app: app, level: level) { return why }
        guard level != .off else { return nil }
        let path = URL(string: target).flatMap { $0.isFileURL ? $0.path : nil } ?? (target as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath(), ext = url.pathExtension.lowercased()
        let terminal = app.flatMap { Bundle(url: $0)?.bundleIdentifier }.map { id in terminals.contains { $0.caseInsensitiveCompare(id) == .orderedSame } } ?? false
        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if ext == "app" { return refusal(app: url, level: level) }
        if commands.contains(ext) || !isDir.boolValue && (terminal || ext.isEmpty && FileManager.default.isExecutableFile(atPath: url.path)) {
            return "opening that would run it outside this agent's sandbox. Run it with bash instead"
        }
        return nil
    }
}
