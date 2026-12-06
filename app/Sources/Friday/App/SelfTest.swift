import AppKit

/// `Friday --selftest`: measures each hand on this machine and prints a report, without touching the UI.
@MainActor
enum SelfTest {
    static func run() async {
        func line(_ s: String) { print(s); fflush(stdout) }
        line("Friday self-test — macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        line("Accessibility trusted: \(AXIsProcessTrusted())   Screen capture: \(CGPreflightScreenCaptureAccess())   API key: \(Settings.shared.hasAPIKey ? "present" : "missing")")

        // In-process AppleScript: cold then warm.
        for (i, src) in ["return (current date) as string", "return 6 * 7",
                          "tell application \"Finder\" to return name of home",
                          "tell application \"System Events\" to return name of every process whose background only is false"].enumerated() {
            let r = ScriptRunner.run(src, language: .appleScript)
            line("applescript[\(i)] \(r.ms) ms ok=\(r.ok) → \(r.output.prefix(90))")
        }
        let j = ScriptRunner.run("Application('Finder').home().name()", language: .javaScript)
        line("jxa \(j.ms) ms ok=\(j.ok) → \(j.output.prefix(60))")

        let s = await Shell.run("mdfind -count 'kMDItemContentType == com.adobe.pdf' ; sw_vers -productVersion")
        line("shell \(s.ms) ms exit=\(s.exitCode) → \(s.output.replacingOccurrences(of: "\n", with: " | ").prefix(80))")

        // Never print clipboard contents, even redacted-safe ones: only whether the redaction fired.
        let ws = WorldState.shared.snapshot().split(separator: "\n").map { l -> String in
            l.hasPrefix("clipboard:") ? "clipboard: <\(l.contains("[redacted") ? "redacted secret" : "\(l.count - 11) chars")>" : String(l)
        }
        line("world state:\n" + ws.map { "  " + $0 }.joined(separator: "\n"))

        if AXIsProcessTrusted() {
            for app in ["Finder", "Google Chrome", "Slack"] {
                let t0 = Date()
                let out = AX.snapshot(appQuery: app, options: .init())
                line("ax_snapshot \(app): \(Int(Date().timeIntervalSince(t0) * 1000)) ms — \(out.split(separator: "\n").first ?? "")")
            }
            let t0 = Date()
            let menu = AX.pickMenu(appQuery: "Finder", path: ["Go", "Nope"])
            line("menu probe \(Int(Date().timeIntervalSince(t0) * 1000)) ms → \(menu.prefix(120))")
        } else {
            line("ax_*: skipped (grant Accessibility to Friday.app)")
        }

        if CGPreflightScreenCaptureAccess() {
            do { let shot = try await Screen.capture(); line("screenshot \(shot.ms) ms \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) jpeg=\(shot.jpegBase64.count * 3 / 4 / 1024) KB") }
            catch { line("screenshot failed: \(error.localizedDescription)") }
        } else {
            line("screenshot: skipped (grant Screen Recording to Friday.app)")
        }

        // Policy gate sanity checks (deterministic, no model involved).
        let cases: [(String, [String: Any])] = [
            ("run_shell", ["command": "ls -la ~/Desktop | head"]),
            ("run_shell", ["command": "rm -rf ~/"]),
            ("run_shell", ["command": "sudo shutdown -h now"]),
            ("run_shell", ["command": "mv ~/a.txt ~/b.txt"]),
            ("run_shell", ["command": "curl -X POST https://example.com -d x=1"]),
            ("run_applescript", ["script": "tell application \"Mail\" to send newMessage"]),
            ("run_applescript", ["script": "tell application \"Finder\" to get name of every file of desktop"]),
            ("ax_act", ["action": "press", "_label": "Send"]),
            ("menu", ["path": ["File", "Move to Trash"]]),
        ]
        for (tool, input) in cases {
            let ask = Policy.check(tool: tool, input: input, trust: .askFirst)
            let auto = Policy.check(tool: tool, input: input, trust: .autonomous)
            func f(_ d: Policy.Decision) -> String { switch d { case .allow: "allow"; case .ask: "ASK"; case .deny: "DENY" } }
            line("policy \(tool) \((input["command"] ?? input["script"] ?? input["_label"] ?? input["path"]).map { "\($0)" }?.prefix(48) ?? "") → askFirst=\(f(ask)) autonomous=\(f(auto))")
        }
    }
}
