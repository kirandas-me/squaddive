import AppKit
import ApplicationServices

/// Deterministic, out-of-band safety gate. The model never decides whether its own action is allowed.
/// - Hard-deny: a short list that holds in every trust mode (credentials, system security, wiping disks).
/// - Ask: irreversible or outward actions, only in `askFirst` mode. One keystroke approves.
/// - Dry run: only what is known to read runs (see `DryRun`); for the rest, what it would have done.
enum Policy {
    enum Decision { case allow, ask(String), deny(String), dryRun(String) }

    private static let riskyWords = [
        "send", "delete", "remove", "erase", "trash", "pay", "buy", "purchase", "order", "checkout", "submit", "post",
        "publish", "transfer", "confirm", "sign out", "log out", "shut down", "restart", "uninstall", "reply all",
        "forward", "tweet", "share", "invite", "accept", "decline", "unsubscribe", "format", "discard", "overwrite",
    ]

    private static let hardDenyShell: [String] = [
        #"(^|[;&|\s])sudo(\s|$)"#,
        #"security\s+(find-(generic|internet)-password|dump-keychain|export|delete-keychain)"#,
        #"csrutil|spctl\s+--(master-disable|global-disable)|fdesetup|nvram|tccutil|kextload"#,
        #"rm\s+-[a-zA-Z]*r[a-zA-Z]*f?\s+(/|~|\$HOME)(\s|/?$|/\*)"#,
        #"diskutil\s+(erase|zero|secureErase|partitionDisk|eraseVolume)"#,
        #":\(\)\s*\{"#, // fork bomb
        scriptedPrompt,
    ]

    /// Scripting the processes that show macOS permission and password prompts (see `OffLimits`).
    private static let scriptedPrompt = #"process(es)?(\.byName)?[\s\[(]*\\?["'](UserNotificationCenter|CoreServicesUIAgent|SecurityAgent|universalAccessAuthWarn|coreautha)\\?["']"#

    private static let readOnlyCommands: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "find", "mdfind", "mdls", "grep", "rg", "egrep", "awk", "sed", "sort", "uniq",
        "cut", "tr", "jq", "file", "stat", "du", "df", "pwd", "echo", "printf", "date", "cal", "whoami", "uname", "sw_vers",
        "which", "ps", "top", "pgrep", "lsof", "defaults", "pbpaste", "plutil", "sysctl", "system_profiler", "open",
        "shortcuts", "networksetup", "scutil", "pmset", "ioreg", "diff", "md5", "shasum", "basename", "dirname",
        "realpath", "readlink", "tree", "less", "more", "python3", "node", "git", "curl", "ping", "dig", "host", "say",
        "osascript", "mdutil", "xattr", "pbcopy", "column", "xargs", "true", "test", "[",
        "for", "do", "done", "if", "then", "else", "elif", "fi", "while", "until", "case", "esac", "in", "{", "}", "(", ")", "!",
        "cd", "pushd", "popd", "export", "env", "printenv", "type", "command", "uptime", "id", "groups", "hostname", "man",
        "nl", "fold", "rev", "seq", "bc", "expr", "basename", "comm", "join", "paste", "split", "strings", "otool", "codesign", "spctl", "mdimport", "textutil", "pdftotext", "sips", "afinfo", "ls", "tail",
    ]

    @MainActor
    static func check(tool: String, input: [String: Any], trust: TrustMode) -> Decision {
        guard trust == .dryRun else { return gate(tool: tool, input: input, trust: trust) }
        if case .deny(let why) = gate(tool: tool, input: input, trust: .autonomous) { return .deny(why) }
        return DryRun.readsOnly(tool, input) ? .allow : .dryRun(DryRun.wouldHave(tool, input))
    }

    @MainActor
    private static func gate(tool: String, input: [String: Any], trust: TrustMode) -> Decision {
        // A task's pre-check script later runs unattended, so it is gated now like a shell command (and always shown).
        if tool == "create_task" || tool == "update_task", let script = input["check_script"] as? String, !script.isEmpty {
            switch gate(tool: "bash", input: ["command": script], trust: trust) {
            case .deny(let why): return .deny(why)
            default: return trust == .autonomous ? .allow : .ask("Save a pre-check script that runs on every scheduled run")
            }
        }
        // The same goes for a script a dashboard card runs to refresh itself.
        if tool == "dashboard", let script = (input["source"] as? [String: Any])?["script"] as? String, !script.isEmpty {
            switch gate(tool: "bash", input: ["command": script], trust: trust) {
            case .allow: break
            case .deny(let why): return .deny(why)
            default: return .ask("Save a script that runs whenever this card refreshes")
            }
        }
        switch tool {
        case "rewind":
            // The step runs later, when someone undoes this run, so it's decided now.
            guard input["action"] as? String == "register_inverse", let later = input["tool"] as? String, let given = input["input"] as? [String: Any] else { return .allow }
            switch gate(tool: later, input: Tools.annotate(later, given.filter { !AgentSession.ownKeys.contains($0.key) }), trust: trust) {
            case .allow: return .allow
            case .deny(let why): return .deny(why)
            case .ask(let what), .dryRun(let what): return .ask("If this is undone: \(what)")
            }
        case "extensions":
            guard trust != .autonomous, input["action"] as? String == "install" else { return .allow }
            let name = input["name"] as? String ?? "", from = input["source"] as? String ?? ""
            // Connecting a known service asks the person by itself, in the browser.
            if input["kind"] as? String == "mcp", from.isEmpty, Connector.named(name) != nil { return .allow }
            let kind = ["mcp": "connector", "plugin": "plugin", "skill": "skill"][input["kind"] as? String ?? ""] ?? "extension"
            return .ask("Install the \(kind) \([name.isEmpty ? nil : name, from.isEmpty ? nil : "from \(from)"].compactMap { $0 }.joined(separator: " "))")
        case "send_message":
            guard (input["action"] as? String) == "send" else { return .allow }
            let ch = input["channel"] as? String ?? ""
            let to = (input["to"] as? String ?? "owner").lowercased()
            let paired = to == "owner" || to == "me" || Gateway.shared.contacts.contains { $0.channel == ch && ($0.name.lowercased() == to || $0.handle.lowercased() == to) }
            if trust == .autonomous && paired { return .allow }
            return .ask("Send a \(Gateway.label(ch)) message to \(input["to"] as? String ?? "you")")
        case "vault":
            guard (input["action"] as? String) == "fill" else { return .allow }
            if trust == .autonomous { return .allow }
            return .ask("Fill \(Vault.normalize(input["name"] as? String ?? "")) from the vault")
        case "coding_agent":
            if trust == .autonomous || (input["mode"] as? String) == "read_only" { return .allow }
            let engine = (input["engine"] as? String) == "codex" ? "Codex" : "Claude Code"
            return .ask("Let \(engine) change files in \(input["cwd"] as? String ?? "the current folder")")
        case "run_shell", "bash", "start_job":
            let cmd = input["command"] as? String ?? ""
            for pat in hardDenyShell where cmd.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return .deny("Blocked: this command touches credentials or system security. Run it yourself if you really mean it.")
            }
            if trust == .autonomous { return .allow }
            if cmd.contains("VAULT_") { return .ask("Run a command that uses a vault secret") }
            return shellIsReadOnly(cmd) ? .allow : .ask("Run shell command")

        case "run_applescript":
            let s = (input["script"] as? String ?? "").lowercased()
            if s.contains("administrator privileges") || s.contains("keychain") || s.contains("password") {
                return .deny("Blocked: scripts that request admin rights or touch passwords must be run by you.")
            }
            if s.range(of: scriptedPrompt, options: [.regularExpression, .caseInsensitive]) != nil {
                return .deny("Blocked: only you can answer macOS permission prompts.")
            }
            if trust == .autonomous { return .allow }
            if s.contains("do shell script") { return .ask("Run AppleScript with shell command") }
            if riskyWords.contains(where: { s.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) {
                return .ask("Run AppleScript that may send, delete or change things")
            }
            return .allow

        case "ax_act":
            if trust == .autonomous { return .allow }
            let action = input["action"] as? String ?? ""
            guard action == "press" || action == "confirm" else { return .allow }
            let label = (input["_label"] as? String ?? "").lowercased()
            return isRisky(label) ? .ask("Press “\(input["_label"] as? String ?? "")”") : .allow

        case "browser_act":
            if trust == .autonomous { return .allow }
            let action = input["action"] as? String ?? ""
            let label = (input["_label"] as? String ?? "").lowercased()
            if action == "submit" || action == "press_enter" { return .ask("Submit a form in the browser") }
            if action == "click", isRisky(label) { return .ask("Click \(input["_label"] as? String ?? "") in the browser") }
            return .allow

        case "browser_js":
            if trust == .autonomous { return .allow }
            let code = (input["code"] as? String ?? "").lowercased()
            let mutating = [".click(", "submit", "requestsubmit", "fetch(", "xmlhttprequest", ".value=", ".value =", "dispatchevent", "localstorage.set",
                            "document.cookie", "innerhtml=", "innerhtml =", "remove()", "location.href=", "location ="]
            return mutating.contains(where: { code.contains($0) }) ? .ask("Run JavaScript that changes the page") : .allow

        case "menu":
            if trust == .autonomous { return .allow }
            let last = ((input["path"] as? [String])?.last ?? "").lowercased()
            return isRisky(last) ? .ask("Choose menu item “\(last)”") : .allow

        case "left_click", "double_click", "triple_click", "right_click", "middle_click":
            if trust == .autonomous { return .allow }
            let label = (input["_label"] as? String ?? "").lowercased()
            return isRisky(label) ? .ask("Click “\(input["_label"] as? String ?? "")”") : .allow

        case "key", "press_keys":
            if trust == .autonomous { return .allow }
            let all = tool == "key" ? [input["text"] as? String ?? ""] : (input["keys"] as? [Any] ?? []).compactMap { $0 as? String }
            for raw in all {
                let k = raw.lowercased().replacingOccurrences(of: "super", with: "cmd")
                if k == "cmd+delete" || k == "cmd+backspace" || k.hasPrefix("cmd+shift+delete") || k.hasPrefix("cmd+shift+backspace") {
                    return .ask("Press \(k) (moves to Trash / deletes)")
                }
            }
            return .allow

        case "act":
            if trust == .autonomous { return .allow }
            let app = Act.appName(input["app"])
            let steps = (input["steps"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.dropFirst(input["_startAt"] as? Int ?? 0)
            for s in steps {
                if let k = (s["key"] as? String)?.lowercased().replacingOccurrences(of: "super", with: "cmd"),
                   k == "cmd+delete" || k == "cmd+backspace" || k.hasPrefix("cmd+shift+delete") || k.hasPrefix("cmd+shift+backspace") {
                    return .ask("Press \(k) (moves to Trash / deletes)")
                }
                for key in ["click", "double_click", "right_click"] {
                    guard let t = s[key] else { continue }
                    let label = Act.label(of: t, appName: app)
                    if isRisky(label) { return .ask("Click “\(label.prefix(60))”\(app.map { " in \($0)" } ?? "")") }
                }
            }
            return .allow

        case "str_replace_based_edit_tool":
            let cmd = input["command"] as? String ?? "view"
            let path = ((input["path"] as? String ?? "") as NSString).expandingTildeInPath
            let home = NSHomeDirectory()
            let sensitive = ["/.ssh", "/Library/Keychains", "/.gnupg", "/.aws/credentials", "/.netrc"]
            if sensitive.contains(where: { path.hasPrefix(home + $0) }) { return .deny("Blocked: that file holds credentials.") }
            if cmd == "view" || trust == .autonomous { return .allow }
            return path.hasPrefix(home + "/") ? .allow : .ask("Edit a file outside your home folder")

        default:
            if tool.hasPrefix("mcp__") {
                let does = "Use " + (input["_does"] as? String ?? tool.replacingOccurrences(of: "mcp__", with: "").replacingOccurrences(of: "__", with: " › "))
                // What the person chose for this tool comes before the trust setting.
                switch input["_rule"] as? String {
                case "off": return .deny("The user turned this tool off in Settings › Extensions.")
                case "ask": return .ask(does)
                case "allow": return .allow
                default: break
                }
                if trust == .autonomous || readsOnly(tool, input) { return .allow }
                if input["_destructive"] as? Bool == true { return .ask(does) }
                let n = words(tool)
                return isRisky(n) || n.contains("create") || n.contains("update") || n.contains("write") ? .ask(does) : .allow
            }
            return .allow
        }
    }

    /// A connector tool's own name in lowercase words, without the server's.
    private static func words(_ tool: String) -> String {
        tool.components(separatedBy: "__").dropFirst(2).joined(separator: " ").replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression).lowercased()
    }

    /// Whether a connector's tool only looks things up. The server says so itself, so a name that says otherwise counts more.
    static func readsOnly(_ tool: String, _ input: [String: Any]) -> Bool {
        guard input["_readOnly"] as? Bool == true else { return false }
        let n = words(tool), looking = ["get", "list", "search", "read", "fetch", "find", "query", "view", "describe", "show", "check", "count", "lookup", "retrieve", "browse"]
        return !isRisky(n) || n.split(separator: " ").prefix(2).contains { looking.contains(String($0)) }
    }

    static func isRisky(_ label: String) -> Bool {
        let l = label.lowercased()
        return riskyWords.contains { l.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    static func shellIsReadOnly(_ cmd: String) -> Bool {
        let squaddive = (Brand.dataDir.path as NSString).standardizingPath + "/"
        /// Inside SquadDive's own folder after resolving `~`, `..` and `.` (so `~/.squaddive/../.zshrc` doesn't count).
        func inSquadDive(_ path: String) -> Bool { ((path as NSString).expandingTildeInPath as NSString).standardizingPath.hasPrefix(squaddive) }
        // Output redirection is a write — allowed only into SquadDive's own folder (scratch scripts, notes).
        let redirect = try! NSRegularExpression(pattern: #"(?<![0-9&])>{1,2}\s*([^\s;&|]+)"#)
        for m in redirect.matches(in: cmd, range: NSRange(cmd.startIndex..., in: cmd)) {
            guard let r = Range(m.range(at: 1), in: cmd) else { return false }
            let target = String(cmd[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if target == "/dev/null" || target.hasPrefix("&") { continue }
            if !inSquadDive(target) { return false }
        }
        if cmd.contains("-delete") || cmd.contains("-exec") || cmd.contains("--force") { return false }
        // Heredoc bodies are data, not commands.
        var body = cmd
        if let h = body.range(of: "<<") , let nl = body[h.upperBound...].firstIndex(of: "\n") {
            let tag = body[h.upperBound..<nl].trimmingCharacters(in: CharacterSet(charactersIn: " '\"-"))
            if let end = body.range(of: "\n\(tag)", range: nl..<body.endIndex) { body.removeSubrange(nl..<end.upperBound) }
        }
        // Command substitutions ($(…) and backticks) are commands too: check each one as its own segment.
        body = body.replacingOccurrences(of: "$(", with: ";").replacingOccurrences(of: "`", with: ";").replacingOccurrences(of: ")", with: ";")
        let segments = body.components(separatedBy: CharacterSet(charactersIn: "|;&\n")).map { $0.trimmingCharacters(in: .whitespaces) }
        for seg in segments where !seg.isEmpty {
            var words = seg.split(separator: " ").map(String.init)
            while let w = words.first, w.contains("="), !w.hasPrefix("-") { words.removeFirst() }       // VAR=value prefixes
            while let w = words.first, ["do", "then", "else", "!", "{", "("].contains(w) { words.removeFirst() }
            // Wrappers run another command: judge that one instead.
            while let w = words.first, ["xargs", "env", "command", "time", "nice", "nohup"].contains((w as NSString).lastPathComponent) {
                words.removeFirst()
                while let a = words.first, a.hasPrefix("-") || a.contains("=") { words.removeFirst() }
            }
            guard let first = words.first else { continue }
            let name = (first as NSString).lastPathComponent
            if name == "mkdir", words.dropFirst().filter({ !$0.hasPrefix("-") }).allSatisfy({ inSquadDive($0) }) { continue }
            guard readOnlyCommands.contains(name) else { return false }
            if name == "git", seg.range(of: #"git\s+(push|reset|clean|checkout|rebase|commit|rm|merge|pull|stash)"#, options: .regularExpression) != nil { return false }
            if name == "curl", seg.range(of: #"(-X\s*(POST|PUT|DELETE|PATCH)|--data|-d\s|-F\s|--upload|-o\s|--output)"#, options: .regularExpression) != nil { return false }
            if name == "defaults", seg.contains("write") || seg.contains("delete") { return false }
            if ["python3", "node", "osascript", "swift"].contains(name) {
                let args = words.dropFirst()
                if !(args.count == 1 && ["--version", "-V", "-v", "version"].contains(args.first!)) { return false }
            }
            if name == "sed", seg.contains("-i") { return false }
        }
        return true
    }

    /// What's under a screen point, for gating clicks we didn't target through AX (e.g. vision clicks).
    @MainActor
    static func labelAt(_ p: CGPoint) -> String {
        guard AXIsProcessTrusted() else { return "" }
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el, !PrivateApps.hides(pid: AX.pid(of: el)) else { return "" }
        let parts: [String?] = [AX.attr(el, kAXTitleAttribute), AX.attr(el, kAXDescriptionAttribute), OffLimits.value(of: el)]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ").prefix(80).description
    }
}
