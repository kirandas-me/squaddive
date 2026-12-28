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

        // Seatbelt: each probe should be blocked (exit≠0) under its level, while ordinary work still runs.
        let probes: [(String, Sandbox.Level, String, Bool)] = [
            ("echo ok && ls ~ >/dev/null && echo fine", .guarded, "normal command", true),
            ("ls ~/Library/Keychains", .guarded, "read Keychains dir", false),
            ("touch ~/Library/LaunchAgents/squaddive-sbx-probe.plist", .guarded, "write LaunchAgents", false),
            ("touch ~/.ssh/squaddive-sbx-probe", .guarded, "write ~/.ssh", false),
            ("cat ~/.squaddive/vault.json", .guarded, "read vault index", false),
            ("touch /private/tmp/squaddive-sbx-ok && rm /private/tmp/squaddive-sbx-ok", .strict, "write temp", true),
            ("touch ~/Desktop/squaddive-sbx-probe", .strict, "write outside folder", false),
            ("curl -sS -m 5 -o /dev/null https://example.com", .strict, "internet", false),
        ]
        for (cmd, level, what, shouldPass) in probes {
            let r = await Shell.run(cmd, timeout: 15, cwd: NSTemporaryDirectory(), sandbox: level)
            let passed = r.exitCode == 0
            line("sandbox[\(level.rawValue)] \(what): \(passed ? "allowed" : "blocked") \(passed == shouldPass ? "✓" : "✗ UNEXPECTED") \(passed ? "" : r.output.split(separator: "\n").last.map { "(\($0.prefix(70)))" } ?? "")")
        }
        for f in ["~/Library/LaunchAgents/squaddive-sbx-probe.plist", "~/.ssh/squaddive-sbx-probe", "~/Desktop/squaddive-sbx-probe"] {
            try? FileManager.default.removeItem(atPath: (f as NSString).expandingTildeInPath)
        }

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
}
