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
        "which", "ps", "top", "pgrep", "lsof", "defaults", "pbpaste", "plutil", "sysctl", "system_profiler",
        "shortcuts", "networksetup", "scutil", "pmset", "ioreg", "diff", "md5", "shasum", "basename", "dirname",
        "realpath", "readlink", "tree", "less", "more", "python3", "node", "git", "curl", "ping", "dig", "host", "say",
        "osascript", "mdutil", "xattr", "pbcopy", "column", "xargs", "true", "test", "[",
        "for", "do", "done", "if", "then", "else", "elif", "fi", "while", "until", "case", "esac", "in", "{", "}", "(", ")", "!",
        "cd", "pushd", "popd", "export", "env", "printenv", "type", "command", "uptime", "id", "groups", "hostname", "man",
        "nl", "fold", "rev", "seq", "bc", "expr", "basename", "comm", "join", "paste", "strings", "otool", "codesign", "spctl", "mdimport", "textutil", "pdftotext", "sips", "afinfo", "ls", "tail",
    ]

    @MainActor
    static func check(tool: String, input: [String: Any], trust: TrustMode) -> Decision {
        guard trust == .dryRun else { return gate(tool: tool, input: input, trust: trust) }
        if case .deny(let why) = gate(tool: tool, input: input, trust: .autonomous) { return .deny(why) }
        return DryRun.readsOnly(tool, input) ? .allow : .dryRun(DryRun.wouldHave(tool, input))
    }

    @MainActor
    private static func gate(tool: String, input: [String: Any], trust: TrustMode) -> Decision {
        // SquadDive opens and reads these for the agent, outside any sandbox. Commands and scripts have the sandbox itself.
        if Sandbox.namesKeys(input) { return .deny("Blocked: \(Sandbox.keysError).") }
        // A command to wait on or to watch is run again and again, so it is judged like any other command.
        if tool == "wait_for" && input["kind"] as? String == "command" || tool == "proactive" && input["action"] as? String == "watch_add" {
            switch gate(tool: "bash", input: ["command": input[tool == "wait_for" ? "target" : "command"] as? String ?? ""], trust: trust) {
            case .allow: return .allow
            case .deny(let why): return .deny(why)
            default: return .ask("Run a command again and again until something changes")
            }
        }
        // A task's pre-check script later runs unattended, so it is gated now like a shell command (and always shown).
        if tool == "create_task" || tool == "update_task", let script = input["check_script"] as? String, !script.isEmpty {
            switch gate(tool: "bash", input: ["command": script], trust: trust) {
            case .deny(let why): return .deny(why)
            default: return trust == .autonomous ? .allow : .ask("Save a pre-check script that runs on every scheduled run")
            }
        }
        // The same goes for what a dashboard card sends or runs to refresh itself.
        if tool == "dashboard", let source = input["source"] as? [String: Any], let body = source["body"], trust != .autonomous {
            return .ask("Save a card that sends “\(String("\(body)".prefix(120)))” to \(source["url"] as? String ?? "a service") whenever it refreshes")
        }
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
        case "routine":
            // Its steps are what an agent would do itself, so each is judged as that; one question covers the run.
            guard trust != .autonomous, input["action"] as? String == "run", let r = Routines.shared.find(input["name"] as? String ?? "") else { return .allow }
            let given = (input["inputs"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
            var asks: [String] = []
            for s in r.steps {
                let text = Routines.fill(s.text ?? "", r, given)
                let direct: (String, [String: Any])
                switch s.kind {
                case "click", "right_click": direct = ("left_click", ["_label": s.target.map { $0.label.isEmpty ? $0.identifier ?? "" : $0.label } ?? ""])
                case "key": direct = ("key", ["text": text])
                case "menu": direct = ("menu", ["path": s.path ?? []])
                case "script": direct = ("run_applescript", ["script": text])
                case "open": direct = ("open", ["target": text])
                default: continue
                }
                switch gate(tool: direct.0, input: direct.1, trust: trust) {
                case .allow: break
                case .deny(let why): return .deny(why)
                case .ask(let what), .dryRun(let what): asks.append(what)
                }
            }
            guard let first = asks.first else { return .allow }
            return .ask("Run “\(r.name)”: \(first)" + (asks.count > 1 ? " and \(asks.count - 1) more like it" : ""))
        case "extensions":
            if input["kind"] as? String == "mcp", let run = input["source"] as? String, !run.hasPrefix("http"), case .deny(let why) = gate(tool: "bash", input: ["command": run], trust: .autonomous) { return .deny(why) }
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
            let script = input["script"] as? String ?? "", s = script.lowercased()
            let language: ScriptRunner.Language = input["language"] as? String == "javascript" ? .javaScript : .appleScript
            if s.contains("administrator privileges") || s.contains("keychain") || s.contains("password") {
                return .deny("Blocked: scripts that request admin rights or touch passwords must be run by you.")
            }
            if s.range(of: scriptedPrompt, options: [.regularExpression, .caseInsensitive]) != nil {
                return .deny("Blocked: only you can answer macOS permission prompts.")
            }
            // A command inside a script is held to what the same command is held to by itself.
            let shell = ScriptReads.runsCommands(s)
            if shell, ScriptReads.strings(in: script, language).contains(where: { text in hardDenyShell.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } }) {
                return .deny("Blocked: this script touches credentials or system security. Run it yourself if you really mean it.")
            }
            if trust == .autonomous || ScriptReads.onlyReads(script, language) { return .allow }
            let kind = language == .javaScript ? "a JavaScript for Automation script" : "an AppleScript"
            if shell { return .ask("Run \(kind) with a shell command in it") }
            return .ask(isRisky(s) ? "Run \(kind) that may send, delete or change things" : "Run \(kind)")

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
            if action == "click_at" { return .ask("Click a place on the page in the browser") }   // what is there isn't known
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
            let path = (((input["path"] as? String ?? "") as NSString).expandingTildeInPath as NSString).standardizingPath
            let home = NSHomeDirectory()
            let sensitive = ["/Library/Keychains", "/.gnupg", "/.aws/credentials", "/.netrc"]
            if sensitive.contains(where: { path.hasPrefix(home + $0) }) { return .deny("Blocked: that file holds credentials.") }
            if cmd == "view" || trust == .autonomous { return .allow }
            return path.hasPrefix(home + "/") ? .allow : .ask("Edit a file outside your home folder")

        default:
            if tool.hasPrefix("mcp__") {
                let does = "Use " + (input["_does"] as? String ?? tool.replacingOccurrences(of: "mcp__", with: "").replacingOccurrences(of: "__", with: " › "))
                // What the person chose for this tool comes before the trust setting.
                switch input["_rule"] as? String {
                case "off": return .deny("The user turned this tool off in Connectors.")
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
        // Output redirection is a write, from any stream — allowed only into SquadDive's own folder (scratch scripts, notes).
        let redirect = try! NSRegularExpression(pattern: #"[0-9&]?>{1,2}\|?\s*(&?[^\s;&|)`]+)"#)
        for m in redirect.matches(in: cmd, range: NSRange(cmd.startIndex..., in: cmd)) {
            guard let r = Range(m.range(at: 1), in: cmd) else { return false }
            let target = String(cmd[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if target == "/dev/null" || target.range(of: #"^&[0-9-]$"#, options: .regularExpression) != nil { continue }
            if !inSquadDive(target) { return false }
        }
        if cmd.contains("-delete") || cmd.contains("-exec") || cmd.contains("--force") { return false }
        var body = cmd
        // Heredoc bodies are data, not commands, unless something in them is run to fill them in.
        if let h = body.range(of: "<<") , let nl = body[h.upperBound...].firstIndex(of: "\n") {
            let tag = body[h.upperBound..<nl].trimmingCharacters(in: CharacterSet(charactersIn: " '\"-"))
            if let end = body.range(of: "\n\(tag)", range: nl..<body.endIndex) {
                let text = body[nl..<end.lowerBound], quoted = body[h.upperBound..<nl].contains { "'\"".contains($0) }
                if !quoted, text.contains("`") || text.contains("$(") { return false }
                body.removeSubrange(nl..<end.upperBound)
            }
        }
        // The redirections were judged above; left in, the & of 2>&1 would end a command.
        body = redirect.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..., in: body), withTemplate: " ")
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
            if !onlyReads(name, words.dropFirst().map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }, seg) { return false }
        }
        return true
    }

    /// Commands that look things up and change them too: whether these arguments only look.
    private static func onlyReads(_ name: String, _ a: [String], _ line: String) -> Bool {
        let first = a.first ?? ""
        func has(_ pattern: String) -> Bool { a.contains { $0.range(of: "^(\(pattern))", options: .regularExpression) != nil } }
        func says(_ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }
        /// Where these commands write their result: nowhere but the terminal.
        func out(_ option: String) -> Bool { a.firstIndex(of: option).map { $0 + 1 < a.count && ["-", "/dev/null"].contains(a[$0 + 1]) } ?? false }
        switch name {
        case "git": return gitReads(a)
        case "curl": return curlReads(a)
        case "python3", "node", "osascript", "swift": return a.count == 1 && ["--version", "-V", "-v", "version"].contains(first)
        case "shortcuts": return ["list", "help", "--help"].contains(first)
        case "networksetup": return a.isEmpty || has("-(get|list|show|is|print|version|help)")
        case "pmset": return first == "-g"
        case "scutil": return ["--get", "--dns", "--proxy", "--nwi", "-r"].contains(first) || first == "--nc" && a.count > 1 && ["list", "status", "show", "statistics"].contains(a[1])
        case "defaults":
            var a = a[...]
            if a.first == "-currentHost" { a = a.dropFirst() } else if a.first == "-host" { a = a.dropFirst(2) }
            return ["read", "read-type", "domains", "find", "help"].contains(a.first ?? "")
        case "awk": return !says(#"system\s*\("#) && !has("-[fi]|--(file|include|exec)")
        case "sed": return !has("-[a-zA-Z]*[if]|--[if]") && !says(#"(['";{$/0-9pgI]|^)\s*w\s+\S"#)
        case "sort": return !has("-[a-zA-Z]*o|--(o|co)")
        case "uniq": return a.filter { !$0.hasPrefix("-") && Int($0) == nil }.count < 2   // the second file is written
        case "tree", "say": return !has("-[a-zA-Z]*o|--o")
        case "find": return !has("-(ok|fprint|fls)")
        case "rg": return !has("--pre|--hostname-bin")
        case "sysctl": return !has("-[a-zA-Z]*[wf]") && !a.contains { $0.contains("=") }
        case "xattr": return !has("-[a-zA-Z]*[wdc]")
        case "plutil": return ["-p", "-lint", "-type", "-help"].contains(first) || out("-o")
        case "sips": return has("-g|--get|--verify|-h|--help") && !has("-[sorzZcpfeEdjm]|--(set|out|re|rotate|flip|crop|pad|embed|match|delete|add|debug|js|optimize)")
        case "codesign": return has("-[dvh]|--(display|verify|help)") && !has("-[a-zA-Z]*[sf]|--(sign|force|remove|extract|file-list)") && (!a.contains("--entitlements") || a.contains(":-") || a.contains("-"))
        case "spctl": return has("--status|--assess|-[a-zA-Z]*a") && !has("--(add|remove|enable|disable|global|master|reset)")
        case "mdutil": return has("-[a-zA-Z]*s") && !has("-[a-zA-Z]*[iEdX]")
        case "mdimport": return has("-[LAXt]")
        case "textutil": return first == "-info" || has("-stdout")
        case "pdftotext": return a.last == "-"
        case "hostname": return a.allSatisfy { $0.hasPrefix("-") }
        default: return true
        }
    }

    private static func gitReads(_ a: [String]) -> Bool {
        var a = a[...]
        while let f = a.first, f.hasPrefix("-") {
            if ["--no-pager", "--version", "--no-optional-locks"].contains(f) || f.hasPrefix("--git-dir=") || f.hasPrefix("--work-tree=") { a = a.dropFirst() }
            else if ["-C", "--git-dir", "--work-tree"].contains(f) { a = a.dropFirst(2) }
            else { return false }   // -c can make git run anything
        }
        guard let sub = a.first else { return true }
        let options = a.dropFirst().filter { $0.hasPrefix("-") }, names = a.dropFirst().filter { !$0.hasPrefix("-") }
        func only(_ pattern: String) -> Bool { options.allSatisfy { $0.range(of: "^(\(pattern))$", options: .regularExpression) != nil } }
        /// Listing branches or tags; a bare name would make one.
        func lists(_ short: String) -> Bool {
            let looks = "--(list|contains|no-contains|merged|no-merged|points-at|sort|format)(=.*)?"
            guard only("\(short)|\(looks)|--(all|remotes|show-current|verbose|ignore-case|(no-)?color|(no-)?column|(no-)?abbrev)(=.*)?") else { return false }
            return names.isEmpty || options.contains { $0.range(of: "^(-[a-z]*l.*|\(looks))$", options: .regularExpression) != nil }
        }
        switch sub {
        case "branch": return lists("-[arvil]+")
        case "tag": return lists("-[li]+|-n[0-9]*")
        case "remote": return names.isEmpty || ["show", "get-url"].contains(names[0])
        case "config":
            let scope = "--(global|system|local|worktree|show-origin|show-scope|name-only|null|includes|type=.*|file=.*|bool|int|path)|-z"
            if options.contains(where: { $0 == "-l" || $0 == "--list" || $0.hasPrefix("--get") }) { return only("-l|--list|--get.*|\(scope)") }
            return only(scope) && (names.count == 1 && !["edit", "unset"].contains(names[0]) || ["get", "list"].contains(names.first ?? ""))
        case "stash", "worktree", "reflog", "submodule", "notes", "bisect":
            guard let what = names.first else { return ["reflog", "submodule", "notes"].contains(sub) }
            return ["list", "show", "status", "log"].contains(what)
        // git takes any unambiguous beginning of a long option.
        case "grep": return !options.contains { $0.hasPrefix("-O") || $0.hasPrefix("--op") }
        default:
            return ["status", "log", "show", "diff", "rev-parse", "rev-list", "ls-files", "ls-tree", "ls-remote", "blame", "describe", "shortlog", "cat-file", "for-each-ref", "show-ref",
                    "name-rev", "merge-base", "whatchanged", "count-objects", "check-ignore", "diff-tree", "diff-index", "var", "version", "help"].contains(sub)
                && !options.contains { o in ["--ou", "--up", "--ex"].contains { o.hasPrefix($0) } && !o.hasPrefix("--exc") }
        }
    }

    /// A plain fetch: nothing is sent along, and nothing is saved.
    private static func curlReads(_ a: [String]) -> Bool {
        let reading = ["GET", "HEAD", "OPTIONS"]
        for (i, w) in a.enumerated() where w.hasPrefix("-") && w.count > 1 {
            let next = i + 1 < a.count ? a[i + 1] : ""
            if w.hasPrefix("--") {
                let name = String(w.prefix { $0 != "=" })
                if name == "--output" { guard ["/dev/null", "-"].contains(next) else { return false }; continue }
                if name == "--request" { guard reading.contains(next.uppercased()) else { return false }; continue }
                // curl takes the beginning of a long option too.
                if ["--data", "--form", "--remote-name", "--url-query"].contains(where: { name.hasPrefix($0) }) { return false }
                if ["--data", "--form", "--json", "--upload-file", "--output", "--output-dir", "--remote-name", "--remote-header-name", "--request", "--config", "--cookie-jar",
                    "--dump-header", "--quote", "--postquote", "--prequote", "--trace", "--trace-ascii", "--stderr", "--hsts", "--etag-save", "--alt-svc"].contains(where: { $0.hasPrefix(name) }) { return false }
                continue
            }
            // Short options run together, and the first that takes a value has the rest of the word.
            let letters = Array(w.dropFirst())
            for (n, c) in letters.enumerated() {
                let value = n + 1 < letters.count ? String(letters[(n + 1)...]) : next
                if c == "X" { guard reading.contains(value.uppercased()) else { return false }; break }
                if c == "o" { guard ["/dev/null", "-"].contains(value) else { return false }; break }
                if "dFTOJKcDQ".contains(c) { return false }
                if "AbCeEHmPrtuUwxyYz".contains(c) { break }
            }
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
