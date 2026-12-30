import AppKit

/// `SquadDive --selftest`: measures each hand on this machine and prints a report, without touching the UI.
@MainActor
enum SelfTest {
    static func run() async {
        func line(_ s: String) { print(s); fflush(stdout) }
        line("SquadDive self-test — macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        line("Accessibility trusted: \(AXIsProcessTrusted())   Screen capture: \(CGPreflightScreenCaptureAccess())   Anthropic key: \(Settings.shared.hasAPIKey ? "present" : "missing")   OpenAI key: \(Settings.shared.hasOpenAIKey ? "present" : "missing")")

        // In-process AppleScript: cold then warm.
        for (i, src) in ["return (current date) as string", "return 6 * 7",
                          "tell application \"Finder\" to return name of home",
                          "tell application \"System Events\" to return name of every process whose background only is false"].enumerated() {
            let r = ScriptRunner.run(src, language: .appleScript)
            line("applescript[\(i)] \(r.ms) ms ok=\(r.ok) → \(r.output.prefix(90))")
        }
        let j = ScriptRunner.run("Application('Finder').home().name()", language: .javaScript)
        line("jxa \(j.ms) ms ok=\(j.ok) → \(j.output.prefix(60))")

        // An agent's script in its own process: the main thread, where everyone else works, must keep going meanwhile.
        var beats = 0
        let beat = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { beats += 1 } }
        let slow = await ScriptRunner.runApart("delay 1\nreturn \"done\"", language: .appleScript)
        beat.invalidate()
        line("script apart: \(slow.ms) ms ok=\(slow.ok) → \(slow.output), main thread \(beats > 10 ? "kept going ✓" : "was blocked ✗") (\(beats) beats)")
        let quick = await ScriptRunner.runApart("tell application \"Finder\" to return name of home", language: .appleScript)
        line("script apart, quick: \(quick.ms) ms ok=\(quick.ok)")
        let stuck = await ScriptRunner.runApart("delay 30", language: .appleScript, timeout: 1)
        line("script apart, stuck: stopped after \(stuck.ms) ms \(!stuck.ok && stuck.ms < 3000 ? "✓" : "✗")")

        let s = await Shell.run("mdfind -count 'kMDItemContentType == com.adobe.pdf' ; sw_vers -productVersion")
        line("shell \(s.ms) ms exit=\(s.exitCode) → \(s.output.replacingOccurrences(of: "\n", with: " | ").prefix(80))")

        _ = await sandbox(apps: true)

        // Never print clipboard contents, even redacted-safe ones: only whether the redaction fired.
        let ws = WorldState.shared.snapshot().split(separator: "\n").map { l -> String in
            l.hasPrefix("clipboard:") ? "clipboard: <\(l.contains("[redacted") ? "redacted secret" : "\(l.count - 11) chars")>" : String(l)
        }
        line("world state:\n" + ws.map { "  " + $0 }.joined(separator: "\n"))

        if AXIsProcessTrusted() {
            for app in ["Finder", "Google Chrome", "Slack"] {
                let t0 = Date()
                let out = await AX.snapshot(appQuery: app, options: .init())
                line("ax_snapshot \(app): \(Int(Date().timeIntervalSince(t0) * 1000)) ms — \(out.split(separator: "\n").first ?? "")")
            }
            let t0 = Date()
            let menu = await AX.pickMenu(appQuery: "Finder", path: ["Go", "Nope"])
            line("menu probe \(Int(Date().timeIntervalSince(t0) * 1000)) ms → \(menu.prefix(120))")
        } else {
            line("ax_*: skipped (grant Accessibility to SquadDive.app)")
        }

        if CGPreflightScreenCaptureAccess() {
            do { let shot = try await Screen.capture(); line("screenshot \(shot.ms) ms \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) jpeg=\(shot.jpegBase64.count * 3 / 4 / 1024) KB") }
            catch { line("screenshot failed: \(error.localizedDescription)") }
        } else {
            line("screenshot: skipped (grant Screen Recording to SquadDive.app)")
        }

        // Policy gate sanity checks (deterministic, no model involved).
        let cases: [(String, [String: Any])] = [
            ("bash", ["command": "ls -la ~/Desktop | head"]),
            ("bash", ["command": "rm -rf ~/"]),
            ("bash", ["command": "sudo shutdown -h now"]),
            ("bash", ["command": "mv ~/a.txt ~/b.txt"]),
            ("bash", ["command": "curl -X POST https://example.com -d x=1"]),
            ("run_applescript", ["script": "tell application \"Mail\" to send newMessage"]),
            ("run_applescript", ["script": "tell application \"Finder\" to get name of every file of desktop"]),
            ("ax_act", ["action": "press", "_label": "Send"]),
            ("menu", ["path": ["File", "Move to Trash"]]),
        ]
        for (tool, input) in cases {
            let ask = Policy.check(tool: tool, input: input, trust: .askFirst)
            let auto = Policy.check(tool: tool, input: input, trust: .autonomous)
            func f(_ d: Policy.Decision) -> String { switch d { case .allow: "allow"; case .ask: "ASK"; case .deny: "DENY"; case .dryRun: "DRY" } }
            line("policy \(tool) \((input["command"] ?? input["script"] ?? input["_label"] ?? input["path"]).map { "\($0)" }?.prefix(48) ?? "") → askFirst=\(f(ask)) autonomous=\(f(auto))")
        }
    }

    /// What each level lets through and what it stops, commands and scripts alike. Without `apps` it needs no permission:
    /// `SquadDive --sandbox-probe`, which `smoke.sh` runs on every finished download, because a rule that a version of macOS
    /// doesn't know would stop every command there.
    static func sandbox(apps: Bool) async -> Bool {
        func line(_ s: String) { print(s); fflush(stdout) }
        var good = true
        func note(_ asExpected: Bool) -> String { if !asExpected { good = false }; return asExpected ? "✓" : "✗ UNEXPECTED" }
        // Seatbelt: each probe should be blocked (exit≠0) under its level, while ordinary work still runs.
        // A made-up home folder with a made-up key: the user's own aren't touched.
        let home = NSTemporaryDirectory() + "squaddive-selftest-\(UUID().uuidString)"
        for d in [".ssh", "Library/Keychains", "Library/LaunchAgents"] { try? FileManager.default.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true) }
        try? "FAKE".write(toFile: home + "/.ssh/id_test", atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let probes: [(String, Sandbox.Level, String, Bool)] = [
            ("echo ok && ls ~ >/dev/null && echo fine", .guarded, "normal command", true),
            ("ls '\(home)/Library/Keychains'", .guarded, "read Keychains dir", false),
            ("touch '\(home)/Library/LaunchAgents/probe.plist'", .guarded, "write LaunchAgents", false),
            ("touch '\(home)/.ssh/probe'", .guarded, "write ~/.ssh", false),
            ("cat '\(home)/.ssh/id_test'", .guarded, "read ~/.ssh", false),
            ("cat '\(home)/.ssh/id_test'", .strict, "read ~/.ssh", false),
            ("cat '\(Brand.dataDir.path)/vault.json'", .guarded, "read vault index", false),
            ("touch /private/tmp/squaddive-sbx-ok && rm /private/tmp/squaddive-sbx-ok", .strict, "write temp", true),
            ("touch ~/Desktop/squaddive-sbx-probe", .strict, "write outside folder", false),
            ("curl -sS -m 5 -o /dev/null https://example.com", .strict, "internet", false),
        ]
        for (cmd, level, what, shouldPass) in probes {
            let r = await Sandbox.$home.withValue(home) { await Shell.run(cmd, timeout: 15, cwd: NSTemporaryDirectory(), sandbox: level) }
            let passed = r.exitCode == 0
            line("sandbox[\(level.rawValue)] \(what): \(passed ? "allowed" : "blocked") \(note(passed == shouldPass)) \(passed ? "" : r.output.split(separator: "\n").last.map { "(\($0.prefix(70)))" } ?? "")")
        }
        try? FileManager.default.removeItem(atPath: ("~/Desktop/squaddive-sbx-probe" as NSString).expandingTildeInPath)

        // Agents' scripts: held to the same sandbox, and still able to work in an app.
        for (src, language, level, what, shouldPass) in [
            ("do shell script \"cat '\(home)/.s\" & \"sh/id_test'\"", ScriptRunner.Language.appleScript, Sandbox.Level.guarded, "AppleScript reads ~/.ssh", false),
            ("const a = Application.currentApplication(); a.includeStandardAdditions = true; a.doShellScript('cat \(home)/.s' + 'sh/id_test')", .javaScript, .guarded, "JXA reads ~/.ssh", false),
            ("tell application \"Finder\" to do shell script \"cat '\(home)/.s\" & \"sh/id_test'\"", .appleScript, .guarded, "a shell in another app reads ~/.ssh", false),
            ("tell application \"Finder\" to return name of home", .appleScript, .guarded, "AppleScript works in an app", true),
            ("Application('Finder').home().name()", .javaScript, .guarded, "JXA works in an app", true),
            ("tell application \"Finder\" to return name of home", .appleScript, .strict, "AppleScript works in an app", false),
            ("return 6 * 7", .appleScript, .strict, "a script by itself", true),
        ] where apps || !src.contains("Finder") {
            let r = await Sandbox.$home.withValue(home) { await ScriptRunner.runApart(src, language: language, timeout: 15, level: level) }
            line("script[\(level.rawValue)] \(what): \(r.ok ? "allowed" : "blocked") \(note(r.ok == shouldPass)) \(r.ok ? "" : "(\(r.output.prefix(110)))")")
        }
        return good
    }
}
