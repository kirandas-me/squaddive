import AppKit

/// Apps the user keeps to themselves: password managers, plus any app they add in Settings › Mac permissions. Agents can't see
/// them, read them or work in them. Pictures leave them out in `Sight`; everything else asks here.
enum PrivateApps {
    struct App: Codable, Hashable, Identifiable {
        /// Bundle identifier.
        let id: String
        let name: String
        let path: String
    }

    /// Password managers, which are always private.
    static let builtIn = [
        "com.apple.Passwords", "com.apple.keychainaccess",
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword4", "com.agilebits.onepassword-osx", "com.agilebits.onepassword",
        "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass", "com.lastpass.lastpassmacdesktop",
        "org.keepassxc.keepassxc", "org.keepassx.keepassxc", "com.hicknhacksoftware.MacPass", "com.keepassium.ios", "com.keepassium.ios.pro",
        "com.markmcguill.strongbox", "com.markmcguill.strongbox.pro", "com.markmcguill.strongbox.mac", "com.outercorner.Secrets",
        "in.sinew.Enpass-Desktop", "com.keepersecurity.passwordmanager", "com.callpod.keepermac.lite", "me.proton.pass.electron", "com.nordsec.nordpass",
        "com.SiberSystems.RoboForm", "com.sibersystems.RoboFormMac", "pw.buttercup.desktop", "com.keepsolid.passwarden",
    ]

    // MARK: The user's own list

    /// A file, not a preference: test runs with their own data folder must not share the user's list.
    static var file: URL { Brand.dataDir.appendingPathComponent("private-apps.json") }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var read: (at: Date?, apps: [App]) = (nil, [])

    static var own: [App] {
        let at = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return lock.withLock {
            if at != read.at {
                if at == nil { read = (nil, []) }
                // A list that can't be read keeps what was known: forgetting it would open those apps up.
                else if let l: [App] = SafeStore.load(file, aside: false, salvage: { $0.list() }) { read = (at, l) }
            }
            return read.apps
        }
    }

    static func save(_ apps: [App]) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        // Until now a list that can't be read was left alone; what is in it is kept before it is replaced.
        _ = SafeStore.list(file) as [App]
        SafeStore.write(try? enc.encode(apps), to: file)
    }

    /// Adds the app at `url`. Returns why not, if it can't be.
    static func add(_ url: URL) -> String? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return "That app has no identifier, so it can't be recognised." }
        if id == Brand.bundleID { return "\(Brand.appName) can't be private from itself." }
        if !isPrivate(id) { save(own + [App(id: id, name: name(of: url), path: url.path)]) }
        return nil
    }

    static func remove(_ id: String) { save(own.filter { $0.id != id }) }

    /// The built-in ones on this Mac.
    static var installedBuiltIn: [App] {
        builtIn.compactMap { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { App(id: id, name: name(of: $0), path: $0.path) } }
    }

    static var all: [App] { own + installedBuiltIn }

    private static func name(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    // MARK: Matching

    /// An app's helpers carry its identifier with a suffix: com.apple.Passwords.MenuBarExtra.
    static func matches(_ id: String, _ entry: String) -> Bool {
        let id = id.lowercased(), entry = entry.lowercased()
        return id == entry || id.hasPrefix(entry + ".")
    }

    static func isOwn(_ id: String?) -> Bool { id.map { id in own.contains { matches(id, $0.id) } } ?? false }
    static func isPrivate(_ id: String?) -> Bool { id.map { id in builtIn.contains { matches(id, $0) } } ?? false || isOwn(id) }

    /// What pictures and readings leave out: private apps, and macOS's own password and permission windows.
    static func hides(_ id: String?) -> Bool { isPrivate(id) || OffLimits.isPrompt(bundleID: id) }
    static func hides(pid: pid_t?) -> Bool { pid.flatMap { NSRunningApplication(processIdentifier: $0) }.map { hides($0.bundleIdentifier) } ?? false }

    // MARK: Refusing

    static func error(_ name: String?) -> String {
        "the user keeps \(name ?? "that app") private, so agents can't see it or work in it. Continue without it, or ask the user to do that part"
    }
    static let coveredError = "a window the user keeps private is at that spot, so nothing was done there"

    static func refusal(_ app: NSRunningApplication?) -> String? {
        guard let app, isPrivate(app.bundleIdentifier) else { return nil }
        return error(app.localizedName)
    }

    static func refusal(app url: URL?) -> String? {
        guard let url, isPrivate(Bundle(url: url)?.bundleIdentifier) else { return nil }
        return error(name(of: url))
    }

    /// For something about to be opened: a private app itself, or a link or file that opens in one.
    static func refusal(opening target: URL?) -> String? {
        guard let target else { return nil }
        if target.isFileURL, target.pathExtension == "app" { return refusal(app: target) }
        return refusal(app: NSWorkspace.shared.urlForApplication(toOpen: target))
    }

    /// The private app a name or identifier stands for, running or not.
    static func named(_ q: String) -> App? {
        let q = q.trimmingCharacters(in: .whitespaces)
        return all.first { a in a.id.caseInsensitiveCompare(q) == .orderedSame || a.names.contains { $0.caseInsensitiveCompare(q) == .orderedSame } }
    }

    /// Whether a private window is what a real click at `p` would land on. `info` runs front to back.
    static func covers(_ p: CGPoint, in info: [[String: Any]], hidden: (pid_t) -> Bool, under: () -> pid_t?) -> Bool {
        var above: Set<pid_t> = []
        for w in info {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), let r = AppWindows.rect(w), r.contains(p),
                  w[kCGWindowAlpha as String] as? Double ?? 1 > 0.05 else { continue }
            // A menu or panel over it takes the click; the pointer's own window, the Dock's and other overlays let it through.
            // Only the system knows which, and without an answer the private window counts.
            if hidden(pid) { return above.isEmpty || !(under().map(above.contains) ?? false) }
            if w[kCGWindowLayer as String] as? Int ?? 0 == 0 { return false }
            above.insert(pid)
        }
        return false
    }

    static func covers(_ p: CGPoint) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return covers(p, in: info, hidden: { hides(pid: $0) }, under: {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.4)
            var el: AXUIElement?, pid: pid_t = 0
            guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &el) == .success, let el, AXUIElementGetPid(el, &pid) == .success else { return nil }
            return pid
        })
    }

    // MARK: Scripts and commands

    /// The private app a script or command is about, going by its text: `application "X"`, `process "X"`, `open -a X`,
    /// its identifier, or the path of its bundle. One that builds the name as it runs gets past this.
    static func mention(in text: String, of apps: [App]) -> App? {
        // Shells and nested quotes escape spaces and quotes.
        let t = text.replacingOccurrences(of: "\\", with: "")
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return apps.first { a in
            has("(?<![\\w.-])\(NSRegularExpression.escapedPattern(for: a.id))(?![\\w-])") || a.names.contains { n in
                let n = NSRegularExpression.escapedPattern(for: n)
                return has("\\b(application|process)(es)?\\b[^\"'\\n]{0,28}[\"']\(n)(\\.app)?[\"']")
                    || has("\\bopen\\b[^;|&\\n]*\\s-[a-z]*a\\s*[\"']?\(n)(\\.app)?(?=[\"'\\s;|&)]|$)")
                    || has("(^|[\"'/\\s=(])\(n)\\.app(?![\\w.])")
            }
        }
    }

    /// Why a script or shell command mustn't run, or nil.
    static func refusal(script text: String) -> String? {
        if let a = mention(in: text, of: all) { return error(a.name) }
        if text.contains(file.lastPathComponent) { return "only the user decides which apps are private, in Settings › Mac permissions" }
        // It would take in every window, private ones too.
        if text.range(of: #"(^|[\s;&|/("'`])screencapture(?=$|[\s;&|)"'`])"#, options: .regularExpression) != nil {
            return "use the screen_capture tool for pictures and recordings of the screen: it leaves out the apps the user keeps private"
        }
        return nil
    }

    /// The check every tool call goes through, whoever makes it. Tools that find their app another way ask for themselves.
    @MainActor
    static func refusal(tool: String, input: [String: Any]) -> String? {
        func text(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func app(_ q: String?) -> String? {
            guard let q else { return nil }
            return AX.lookup(q).map { refusal($0) } ?? named(q).map { error($0.name) }
        }
        switch tool {
        case "bash", "run_shell", "start_job": return text("command").flatMap(refusal(script:))
        case "create_task", "update_task": return text("check_script").flatMap(refusal(script:))
        case "run_applescript": return text("script").flatMap(refusal(script:))
        case "str_replace_based_edit_tool":
            guard text("command") != "view", let p = text("path") else { return nil }
            let path = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
            return path == file.resolvingSymlinksInPath().path ? "only the user decides which apps are private, in Settings › Mac permissions" : nil
        case "act": return app(Act.appName(input["app"]))
        case "ax_snapshot", "menu": return text("app") == nil ? refusal(WorldState.shared.lastUserApp) : app(text("app"))
        case "see_window", "screen_capture": return app(text("app"))
        case "open": return app(text("with_app")) ?? text("target").flatMap { opening($0) }
        default: return nil
        }
    }

    /// The same for the target of an open step or tool: an app's name, a file or a link.
    @MainActor
    static func opening(_ target: String) -> String? {
        let path = (target as NSString).expandingTildeInPath
        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") { return refusal(opening: url) }
        if FileManager.default.fileExists(atPath: path) { return refusal(opening: URL(fileURLWithPath: path)) }
        return AX.lookup(target).flatMap { refusal($0) } ?? named(target).map { error($0.name) }
    }
}

extension PrivateApps.App {
    /// What people and scripts call it: its name, and its bundle's when that differs.
    var names: [String] {
        let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return file.isEmpty || file == name ? [name] : [name, file]
    }
}

extension PrivateApps.App: Kept {
    static var blank: Self { .init(id: "", name: "", path: "") }
    static var needs: [String] { ["id"] }
}
