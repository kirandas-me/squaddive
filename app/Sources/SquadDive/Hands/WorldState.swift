import AppKit

/// Tracks what the user is looking at. SquadDive's own panels steal focus briefly, so we remember the last *other* app.
@MainActor
final class WorldState {
    static let shared = WorldState()
    private(set) var lastUserApp: NSRunningApplication?
    /// Probes set this to stand in for "the user is typing in SquadDive's chat window".
    var testInSquadDiveChat: Bool?
    /// Probes set the app that stands in for the one the user is in, so theirs is neither read nor covered.
    var pointer: () -> CGPoint = { Input.cursor }
    var testUserApp: NSRunningApplication? { didSet { if let a = testUserApp { lastUserApp = a } } }

    private init() {
        lastUserApp = Self.nonSquadDive(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if WorldState.shared.testUserApp == nil, let a = Self.nonSquadDive(app) { WorldState.shared.lastUserApp = a }
            }
        }
    }

    private static func nonSquadDive(_ app: NSRunningApplication?) -> NSRunningApplication? {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    /// Bring the user's app back to the front before SquadDive acts on it.
    /// Puts the user's app back in front, but only when SquadDive's own window is in the way: if something else is
    /// frontmost (an app the agent just opened, say), that is what the agent is working on, so leave it.
    @discardableResult
    func reactivateUserApp() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return false }
        return lastUserApp?.activate() ?? false
    }

    /// Where the request was typed matters for what "it" and "this" mean: in SquadDive's own chat the user is talking
    /// to the agent, and the app behind SquadDive is only background; from the command bar or voice it's what they're on.
    var inChat: Bool { testInSquadDiveChat ?? (NSApp?.isActive == true && ChatWindowController.shared.isKey) }
    static let chatNote = "user_is_in: SquadDive's chat window (the app below is behind it, not necessarily what they mean)"

    static func clock() -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "EEEE yyyy-MM-dd HH:mm zzz"
        return "now: \(fmt.string(from: Date()))"
    }

    /// Compact context block sent with each request, read in one go on the main thread. Runs use `reading`, which doesn't
    /// hold anyone up.
    func snapshot() -> String {
        var lines = [Self.clock()]
        if inChat { lines.append(Self.chatNote) }
        if let app = lastUserApp { lines += describe(app, key: inChat ? "app_behind_squaddive" : "frontmost_app") }
        return (lines + surroundings()).joined(separator: "\n")
    }

    /// What macOS itself answers at once: the running apps, the clipboard and the home folder.
    func surroundings() -> [String] {
        var lines: [String] = []
        let running = UserApps.running
            .filter { $0.activationPolicy == .regular && !PrivateApps.hides($0.bundleIdentifier) }
            .compactMap(\.localizedName)
        lines.append("running_apps: \(running.joined(separator: ", "))")
        // Something copied in a private app is as private as the app.
        if !PrivateApps.hides(lastUserApp?.bundleIdentifier), let clip = Self.safeClipboard() {
            lines.append("clipboard: \(clip.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ "))")
        }
        lines.append("home: \(NSHomeDirectory())")
        return lines
    }

    /// The app the user is in: its name, window, selection, document and visible text. Of one they keep private, nothing.
    func describe(_ app: NSRunningApplication, key: String) -> [String] {
        if OffLimits.isPrompt(bundleID: app.bundleIdentifier) { return ["\(key): a macOS prompt only the user can answer"] }
        if PrivateApps.isPrivate(app.bundleIdentifier) { return ["\(key): one the user keeps private, so nothing about it is shared"] }
        var lines = ["\(key): \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "?"))"]
        if AXIsProcessTrusted(), let title = AX.focusedWindowTitle(pid: app.processIdentifier) {
            lines.append("window_title: \(title)")
        }
        if let url = browserURL(for: app) { lines.append("browser_url: \(url)") }
        // What "this" means: selection first, then the open document, then what's visible in the window.
        if AXIsProcessTrusted(), ScreenAwareness.enabled {
            let f = AX.focus(pid: app.processIdentifier)
            if let s = f.selection, !Self.looksSecret(s) { lines.append("selected_text: \(s.replacingOccurrences(of: "\n", with: " ⏎ "))") }
            if let d = f.document { lines.append("open_document: \(d)") }
            if let v = f.visibleText, !Self.looksSecret(v) { lines.append("visible_in_window: \(v.replacingOccurrences(of: "\n", with: " "))") }
        }
        return lines
    }

    /// Clipboard text, unless it is (or looks like) a secret. Password managers mark copies as concealed/transient;
    /// we also pattern-match common key and token formats so they never reach the model.
    static func safeClipboard() -> String? {
        // While an agent copies or pastes, the user's is the one it borrowed the place of.
        if let theirs = AgentClipboard.theirs { return theirs.isHidden ? nil : theirs.text.map(safe) }
        let pb = NSPasteboard.general
        guard AgentClipboard.hidden.isDisjoint(with: (pb.types ?? []).map(\.rawValue)) else { return nil }
        guard let clip = pb.string(forType: .string), !clip.isEmpty else { return nil }
        return safe(clip)
    }

    nonisolated static func safe(_ clip: String) -> String {
        looksSecret(clip) ? "[redacted: clipboard looks like a password, key or token]" : clip
    }

    nonisolated static func looksSecret(_ s: String) -> Bool {
        let patterns = [
            #"sk-ant-[A-Za-z0-9_\-]{10,}"#, #"\bsk-[A-Za-z0-9_\-]{20,}"#, #"\bgh[pousr]_[A-Za-z0-9]{20,}"#, #"\bAKIA[0-9A-Z]{16}\b"#,
            #"\bxox[abpr]-[A-Za-z0-9\-]{10,}"#, #"\bAIza[0-9A-Za-z_\-]{30,}"#, #"\bAQ\.[0-9A-Za-z_\-]{30,}"#, #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#,   // JWT
            #"(?i)(password|passwd|secret|api[_-]?key|token)\s*[:=]\s*\S{6,}"#,
        ]
        if patterns.contains(where: { s.range(of: $0, options: .regularExpression) != nil }) { return true }
        // A single long high-entropy word with mixed classes is most likely a credential.
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains(" "), t.count >= 24, t.count <= 200,
           t.rangeOfCharacter(from: .decimalDigits) != nil, t.rangeOfCharacter(from: .uppercaseLetters) != nil,
           t.rangeOfCharacter(from: .lowercaseLetters) != nil, !t.contains("/"), !t.contains(".") { return true }
        return false
    }

    func browserURL(for app: NSRunningApplication) -> String? {
        guard let id = app.bundleIdentifier, Self.browsers.contains(id) else { return nil }
        let r = ScriptRunner.run(Self.addressScript(id), language: .appleScript)
        return r.ok ? r.output : nil
    }
}

/// Whether agents see what's on screen (selection, open document, visible window text) with each request.
enum ScreenAwareness {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "screenAwareness") as? Bool ?? true }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: "screenAwareness") }
}
