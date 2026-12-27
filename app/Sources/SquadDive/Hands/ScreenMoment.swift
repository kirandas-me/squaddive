import AppKit

/// What the user had in front of them, and was pointing at, when they said something. Taken once, at the moment of the words,
/// and given to every agent the words go to: "this" is what it was then, not what is there when an agent gets to it.
struct ScreenMoment: Sendable {
    var at = Date()
    /// The world as agents read it (see `WorldState.snapshot`).
    var world: String
    /// Where the pointer was, and the app they were in.
    var pointer: CGPoint = .zero
    var app: pid_t?
    /// What "this" or "here" was, when they said it: under the pointer, or selected, or in front.
    var pointed: NamedTarget.Found?

    var front: NSRunningApplication? { app.flatMap { NSRunningApplication(processIdentifier: $0) } }

    /// Taken while the user is still talking: what they mean by "this" is what they point at as they say it.
    @MainActor final class Taking {
        private var frozen: Task<ScreenMoment, Never>?
        private var firm = false

        /// The words so far. The first "this" or "here" settles the moment; a "that" only until one of those comes.
        func hear(_ words: String) {
            if words.isEmpty { frozen = nil; firm = false; return }
            if frozen == nil { PointedAt.shared.forget() }
            guard !firm else { return }
            let this = words.contains(#/(?i)\b(this|these|here)\b/#)
            guard this || frozen == nil && ScreenMoment.points(words) else { return }
            firm = this
            let at = WorldState.shared.pointer()
            let taken = Task { await WorldState.shared.moment(for: words, pointer: at) }
            frozen = taken
            // The bar says what "this" turned out to be.
            Task { PointedAt.shared.found(await taken.value) }
        }

        /// The moment `words` were said, and a clean slate for the next ones.
        func take(for words: String) -> Task<ScreenMoment, Never> {
            defer { frozen = nil; firm = false }
            return frozen ?? Task { await WorldState.shared.moment(for: words) }
        }
    }

    /// Words that lean on what the user is looking at.
    static func points(_ text: String) -> Bool { text.contains(#/(?i)\b(this|these|that|those|here)\b/#) }

    /// What was pointed at, in full.
    var pointing: String? {
        guard case .one(let t)? = pointed else { return nil }
        return t.place
    }

    /// The part a run already under way needs: it was given the rest when it began.
    var brief: String {
        let keep = ["frontmost_app:", "app_behind_squaddive:", "window_title:", "browser_url:", "selected_text:", "open_document:"]
        return (world.components(separatedBy: "\n").filter { l in keep.contains(where: l.hasPrefix) } + [pointing.map { "pointing_at: " + $0 }].compactMap { $0 }).joined(separator: "\n")
    }
}

/// Reads the app the user is in, away from the main thread: the app may be slow to answer, and every agent and the voice wait
/// for the main thread. Agents that start together share one reading.
@MainActor
final class ScreenReader {
    static let shared = ScreenReader()

    private struct Key: Equatable { let pid: pid_t; let name: String }
    private var last: (key: Key, at: Date, reading: Task<[String], Never>)?
    /// How many times the screen was really read, for tests and probes.
    private(set) var readings = 0

    /// The lines about `app`, from a reading that is still true: the same app, and nothing pressed, clicked or typed since.
    func lines(for app: NSRunningApplication, key: String, maxAge: TimeInterval = 1.5) async -> [String] {
        let k = Key(pid: app.processIdentifier, name: key)
        if let l = last, l.key == k, Self.stillTrue(since: l.at, maxAge: maxAge) { return await l.reading.value }
        let name = app.localizedName ?? "?", id = app.bundleIdentifier, pid = app.processIdentifier
        let aware = ScreenAwareness.enabled
        readings += 1
        let reading = Task.detached(priority: .userInitiated) { await Self.read(name: name, bundleID: id, pid: pid, key: key, aware: aware) }
        last = (k, Date(), reading)
        return await reading.value
    }

    func forget() { last = nil }

    private static func stillTrue(since at: Date, maxAge: TimeInterval) -> Bool {
        let age = Date().timeIntervalSince(at)
        guard age < maxAge else { return false }
        return [CGEventType.leftMouseUp, .rightMouseUp, .keyDown, .scrollWheel].allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > age }
    }

    nonisolated private static func read(name: String, bundleID: String?, pid: pid_t, key: String, aware: Bool) async -> [String] {
        if OffLimits.isPrompt(bundleID: bundleID) { return ["\(key): a macOS prompt only the user can answer"] }
        if PrivateApps.isPrivate(bundleID) { return ["\(key): one the user keeps private, so nothing about it is shared"] }
        var lines = ["\(key): \(name) (\(bundleID ?? "?"))"]
        let trusted = AXIsProcessTrusted()
        if trusted, let title = AX.focusedWindowTitle(pid: pid) { lines.append("window_title: \(title)") }
        let f = trusted ? AX.focus(pid: pid, text: aware) : AX.Focus()
        // Browsers say which page a window shows; the ones that don't are asked.
        let browser = WorldState.browsers.contains(bundleID ?? "")
        let page = f.document.flatMap { $0.hasPrefix("http") ? $0 : nil }
        if browser, let url = page != nil ? page : await WorldState.pageAddress(bundleID!) { lines.append("browser_url: \(url)") }
        // What "this" means: selection first, then the open document, then what's visible in the window.
        if trusted, aware {
            if let s = f.selection, !WorldState.looksSecret(s) { lines.append("selected_text: \(s.replacingOccurrences(of: "\n", with: " ⏎ "))") }
            if let d = f.document, !(browser && d == page) { lines.append("open_document: \(d)") }
            if let v = f.visibleText, !WorldState.looksSecret(v) { lines.append("visible_in_window: \(v.replacingOccurrences(of: "\n", with: " "))") }
        }
        return lines
    }
}

extension WorldState {
    nonisolated static let browsers: Set<String> = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.apple.Safari"]

    nonisolated static func addressScript(_ id: String) -> String {
        id == "com.apple.Safari"
            ? "with timeout of 2 seconds\ntell application \"Safari\" to get URL of front document\nend timeout"
            : "with timeout of 2 seconds\ntell application id \"\(id)\" to get URL of active tab of front window\nend timeout"
    }

    nonisolated static func pageAddress(_ id: String) async -> String? {
        let r = await ScriptRunner.runApart(addressScript(id), language: .appleScript, timeout: 2)
        return r.ok && !r.output.isEmpty ? r.output : nil
    }

    /// The same as `snapshot`, without making anyone else wait: only what macOS answers at once is read here.
    /// Without `app` it leaves out what is in the app they came from.
    func reading(app wanted: Bool = true) async -> String {
        let chat = inChat, app = wanted ? lastUserApp : nil, rest = surroundings()
        var lines = [Self.clock()]
        if chat { lines.append(Self.chatNote) }
        if let app { lines += await ScreenReader.shared.lines(for: app, key: chat ? "app_behind_squaddive" : "frontmost_app") }
        return (lines + rest).joined(separator: "\n")
    }

    /// The moment something is said: the screen, and what the pointer was on if the words point at something.
    /// The pointer and the app are noted before anything is waited for.
    func moment(for text: String, pointing: Bool = true, pointer was: CGPoint? = nil) async -> ScreenMoment {
        let at = Date(), pointer = was ?? pointer(), app = lastUserApp
        async let world = reading()
        let pointed = pointing && ScreenMoment.points(text) ? await NamedTarget.here(nil, pointer: pointer, front: app) : nil
        return ScreenMoment(at: at, world: await world, pointer: pointer, app: app?.processIdentifier, pointed: pointed)
    }
}
