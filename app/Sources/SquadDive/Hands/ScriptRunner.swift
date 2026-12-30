import AppKit
import OSAKit

/// Runs AppleScript / JXA *in process* (no `osascript` spawn: ~ms instead of ~150 ms–2.5 s).
/// OSA is not thread-safe, so every call happens on the main thread. Scripts that agents write go through `runApart`: they
/// can take long or wait for a macOS prompt, and the main thread is where every agent and the voice work.
enum ScriptRunner {
    enum Language: String { case appleScript = "applescript", javaScript = "javascript" }

    struct Result { let ok: Bool; let output: String; let ms: Int }

    /// SquadDive's own short scripts. They run where every agent works, so nothing here may wait for a macOS question.
    @MainActor
    static func run(_ source: String, language: Language) -> Result {
        if let why = closed(source) { return Result(ok: false, output: why, ms: 0) }
        return execute(source, language: language)
    }

    @MainActor
    private static func execute(_ source: String, language: Language) -> Result {
        let t0 = Date()
        let lang = OSALanguage(forName: language == .appleScript ? "AppleScript" : "JavaScript")
        let script = language == .appleScript && ScriptRouting.appleScript != nil
            ? OSAScript(source: source, from: nil, languageInstance: ScriptRouting.appleScript!, using: [])
            : OSAScript(source: source, language: lang)
        var err: NSDictionary?
        ScriptRouting.refused = nil
        let desc = script.executeAndReturnError(&err)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if let why = ScriptRouting.refused { return Result(ok: false, output: "Stopped: \(why).", ms: ms) }
        if let err {
            let msg = (err[OSAScriptErrorMessageKey] as? String) ?? (err[OSAScriptErrorBriefMessageKey] as? String) ?? "\(err)"
            let num = err[OSAScriptErrorNumberKey].map { " (\($0))" } ?? ""
            return Result(ok: false, output: "Script error\(num): \(msg)", ms: ms)
        }
        return Result(ok: true, output: render(desc), ms: ms)
    }

    // MARK: In a process of its own

    static let flag = "--script"

    /// Runs a script in a short-lived copy of SquadDive: the same code and permissions, but only the caller waits for it.
    /// When macOS first has to ask the user about an app in it, that wait is short: the user may be away, and the agent
    /// can usually do the same in the app itself.
    /// `level` is the sandbox of the agent whose script it is; SquadDive's own scripts, which an agent can't write, have none.
    static func runApart(_ source: String, language: Language, timeout: TimeInterval = 120, level: Sandbox.Level = .off, cwd: String = NSHomeDirectory()) async -> Result {
        if let why = PrivateApps.refusal(script: source) { return Result(ok: false, output: "Not run: \(why).", ms: 0) }
        if level != .off {
            guard Sandbox.available else { return Result(ok: false, output: Sandbox.unavailable, ms: 0) }
            // Another app would open the file for the script, and that app isn't in the sandbox.
            if ScriptReads.strings(in: source, language).contains(where: { Sandbox.holdsKeys($0) }) { return Result(ok: false, output: "Not run: \(Sandbox.keysError).", ms: 0) }
            if level == .guarded { await start(source) }
        }
        let (unasked, silent): ([(name: String, id: String)], Bool) = await OwnHands.aside { let g = gates(source); return (g.unasked, g.silent) }
        if silent { return Result(ok: false, output: busy, ms: 0) }
        guard unasked.isEmpty else {
            let names = ListFormatter.localizedString(byJoining: unasked.map { $0.name })
            guard present else { return Result(ok: false, output: away(names), ms: 0) }
            let r = await spawn(source, language: language, timeout: min(timeout, 15), level: level, cwd: cwd)
            return r.ok || r.ms < 15_000 ? r : Result(ok: false, output: asking(names), ms: r.ms)
        }
        return await spawn(source, language: language, timeout: timeout, level: level, cwd: cwd)
    }

    /// A script can't start apps from inside the sandbox, so the ones it works in are started for it, behind the user's
    /// windows, as AppleScript would. Not one the script only asks about.
    private static func start(_ source: String) async {
        guard source.range(of: #"(?i)\bis\s+(not\s+)?running\b|\.running\s*\("#, options: .regularExpression) == nil else { return }
        for name in apps(in: source) {
            let url: URL? = await MainActor.run {
                guard AX.lookup(name) == nil, let url = Tools.appURL(name), PrivateApps.refusal(app: url) == nil, Launch.refusal(url.path, with: nil, level: .guarded) == nil else { return nil }
                return url
            }
            guard let url else { continue }
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: UserApps.opening(url, activates: false))
        }
    }

    private static let instead = "Don't script it for now: work in the app itself (act, menu, ax_snapshot) instead."
    private static let busy = "macOS has a permission question open that only the user can answer, and until then it won't say whether SquadDive may script this app. " + instead
    private static func asking(_ names: String) -> String { "macOS is asking the user whether SquadDive may control \(names), and only they can answer. " + instead }
    private static func away(_ names: String) -> String { "macOS would first have to ask the user whether SquadDive may control \(names), and they are away from the Mac. " + instead }

    /// Whether somebody is there to answer a question. Nobody comes back to a pile of them.
    private static var present: Bool { Presence.idleSeconds < 120 && !Presence.screenLocked }

    /// Apps this script would make macOS ask about, and whether macOS won't say because it is asking something already.
    private static func gates(_ source: String) -> (unasked: [(name: String, id: String)], silent: Bool) {
        var out: [(name: String, id: String)] = []
        for name in apps(in: source) {
            let app = NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame || $0.bundleIdentifier?.caseInsensitiveCompare(name) == .orderedSame }
            guard let id = app?.bundleIdentifier else { continue }
            guard let state = AccessModel.automation(id) else { return (out, true) }
            if state == .notAsked { out.append((app?.localizedName ?? name, id)) }
        }
        return (out, false)
    }

    /// Why a script can't run right now. A question it needs is put to the user on the side.
    private static func closed(_ source: String) -> String? {
        let (unasked, silent) = gates(source)
        if silent { return busy }
        guard !unasked.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: unasked.map { $0.name })
        guard present else { return away(names) }
        for a in unasked { DispatchQueue.global().async { _ = AccessModel.automation(a.id, ask: true, within: 0) } }
        return asking(names)
    }

    /// The apps a script names: `application "Pages"`, `application id "com.apple.iWork.Pages"`, `Application('Pages')`.
    static func apps(in source: String) -> [String] {
        var seen = Set<String>()
        return source.matches(of: #/(?i)\bapplication(?:\s+id)?\s*\(?\s*["']([^"'\n]+)["']/#).map { String($0.1) }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The program that runs scripts: SquadDive itself. Tests aren't SquadDive, so they name it.
    @TaskLocal static var runner = Bundle.main.executableURL

    private static func spawn(_ source: String, language: Language, timeout: TimeInterval, level: Sandbox.Level, cwd: String) async -> Result {
        guard let runner else { return level == .off ? await execute(source, language: language) : Result(ok: false, output: Sandbox.unavailable, ms: 0) }
        guard let (exe, args) = Sandbox.launch(runner.path, [flag, language.rawValue], level: level, cwd: cwd) else { return Result(ok: false, output: Sandbox.unavailable, ms: 0) }
        let p = Process(), input = Pipe(), output = Pipe(), t0 = Date()
        p.executableURL = exe
        p.arguments = args
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        let leash = Leash()
        do { try leash.run(p) } catch { return Result(ok: false, output: "Couldn't start the script: \(error.localizedDescription)", ms: ms()) }
        // A runner that has already quit makes the write below fail; it must not end this process with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let late = DispatchWorkItem { p.endAll() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
        let data = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    try? input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
                    try? input.fileHandleForWriting.close()
                    c.resume(returning: output.fileHandleForReading.readDataToEndOfFile())
                }
            }
        } onCancel: { leash.end() }
        late.cancel()
        return explain(parse(data, ms: ms(), timeout: timeout), level: level)
    }

    /// What the sandbox kept a script from, in words the agent can act on.
    static func explain(_ r: Result, level: Sandbox.Level) -> Result {
        guard level != .off, !r.ok else { return r }
        let why: String
        if r.output.contains("(-54)") || r.output.contains("(-10673)") || r.output.contains("LSOpen") { why = "Scripts can't open apps, files or links from inside the sandbox. Use the `open` tool, then go on with the script." }
        else if r.output.contains("(-1743)") || r.output.contains("(-10004)") || r.output.contains("(-600)") || r.output.contains("(-609)"), level == .strict { why = "In the strict sandbox a script can't control other apps. Work in the app itself (act, menu, ax_snapshot) instead." }
        else if r.output.contains("Operation not permitted") || r.output.contains("(-54)") || r.output.contains("(-5000)") { why = "The sandbox (\(level.rawValue)) blocked part of this script. \(Sandbox.keysError)." }
        else { return r }
        return Result(ok: false, output: r.output + "\n[" + why + "]", ms: r.ms)
    }

    /// What the script's process answered; nothing means it was stopped before it finished.
    static func parse(_ data: Data, ms: Int, timeout: TimeInterval) -> Result {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ok = o["ok"] as? Bool else {
            return Result(ok: false, output: Double(ms) >= timeout * 1000
                ? "The script didn't finish within \(Int(timeout)) s and was stopped. The app may be busy or showing a dialog, or macOS may be asking the user for permission, which only they can answer."
                : "The script was stopped before it finished.", ms: ms)
        }
        return Result(ok: ok, output: o["output"] as? String ?? "", ms: ms)
    }

    /// The other end of `runApart`: the script comes in on standard input, its result goes out as JSON.
    @MainActor
    static func serve(_ language: String?) -> Never {
        // Nobody is left to read the answer once the app is gone.
        Thread.detachNewThread { while getppid() != 1 { sleep(1) }; exit(0) }
        let source = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        let r = execute(source, language: language.flatMap(Language.init) ?? .appleScript)
        if let d = try? JSONSerialization.data(withJSONObject: ["ok": r.ok, "output": r.output]) { try? FileHandle.standardOutput.write(contentsOf: d) }
        exit(0)
    }

    /// Turn an Apple event descriptor into readable text (lists, records, strings, numbers).
    private static func render(_ d: NSAppleEventDescriptor?) -> String {
        guard let d else { return "" }
        if d.numberOfItems > 0, d.descriptorType == typeAEList {
            return (1...d.numberOfItems).map { render(d.atIndex($0)) }.joined(separator: ", ")
        }
        if d.descriptorType == typeAERecord {
            return d.stringValue ?? "(record)"
        }
        return d.stringValue ?? ""
    }
}
