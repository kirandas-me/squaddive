import AppKit
import OSAKit

/// Runs AppleScript / JXA *in process* (no `osascript` spawn: ~ms instead of ~150 ms–2.5 s).
/// OSA is not thread-safe, so every call happens on the main thread. Scripts that agents write go through `runApart`: they
/// can take long or wait for a macOS prompt, and the main thread is where every agent and the voice work.
enum ScriptRunner {
    enum Language: String { case appleScript = "applescript", javaScript = "javascript" }

    struct Result { let ok: Bool; let output: String; let ms: Int }

    @MainActor
    static func run(_ source: String, language: Language) -> Result {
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
    static func runApart(_ source: String, language: Language, timeout: TimeInterval = 120) async -> Result {
        if let why = PrivateApps.refusal(script: source) { return Result(ok: false, output: "Not run: \(why).", ms: 0) }
        let asking = await Task.detached { apps(in: source).filter(needsAsking) }.value
        guard asking.isEmpty else {
            let r = await spawn(source, language: language, timeout: min(timeout, 15))
            return r.ok || r.ms < 15_000 ? r : Result(ok: false, output: "macOS is asking the user whether SquadDive may control \(ListFormatter.localizedString(byJoining: asking)), and only they can answer. Don't script it for now: work in the app itself (act, menu, ax_snapshot) instead.", ms: r.ms)
        }
        return await spawn(source, language: language, timeout: timeout)
    }

    /// The apps a script names: `application "Pages"`, `application id "com.apple.iWork.Pages"`, `Application('Pages')`.
    static func apps(in source: String) -> [String] {
        var seen = Set<String>()
        return source.matches(of: #/(?i)\bapplication(?:\s+id)?\s*\(?\s*["']([^"'\n]+)["']/#).map { String($0.1) }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Whether macOS would have to ask the user before a script may control this running app.
    private static func needsAsking(_ name: String) -> Bool {
        let app = NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame || $0.bundleIdentifier?.caseInsensitiveCompare(name) == .orderedSame }
        return app?.bundleIdentifier.map { AccessModel.automationState($0, ask: false) == .notAsked } ?? false
    }

    private static func spawn(_ source: String, language: Language, timeout: TimeInterval) async -> Result {
        guard let exe = Bundle.main.executableURL else { return await run(source, language: language) }
        let p = Process(), input = Pipe(), output = Pipe(), t0 = Date()
        p.executableURL = exe
        p.arguments = [flag, language.rawValue]
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        do { try p.run() } catch { return Result(ok: false, output: "Couldn't start the script: \(error.localizedDescription)", ms: ms()) }
        let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
        let data = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Data, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    try? input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
                    try? input.fileHandleForWriting.close()
                    c.resume(returning: output.fileHandleForReading.readDataToEndOfFile())
                }
            }
        } onCancel: { if p.isRunning { p.terminate() } }
        late.cancel()
        return parse(data, ms: ms(), timeout: timeout)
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
        let r = run(source, language: language.flatMap(Language.init) ?? .appleScript)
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
