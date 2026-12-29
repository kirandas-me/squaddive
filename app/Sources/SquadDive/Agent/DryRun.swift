import AppKit
import ApplicationServices

/// Dry run: the agent looks, reads and plans as usual, and its cursor goes to what it would touch, but nothing is
/// clicked, typed, sent or changed. Only what is known to read runs; anything else answers with what it would have done.
@MainActor
enum DryRun {
    /// Told to the agent at the start of every dry run.
    static let note = "<dry_run>\nDry run is on: looking and reading work as normal, but nothing that would click, type, send, open or change something is carried out. Such a step answers with what it would have done. Treat it as done and carry on, so the user sees the whole plan. Don't look for another way to make the change. Finish with the steps you would take, in order, and say that nothing was changed.\n</dry_run>"
    /// Told once to the first real run after a dry run in the same conversation.
    static let over = "<dry_run>\nDry run is off now. Nothing from the dry run above was carried out; steps you take from here on are real.\n</dry_run>"

    static func result(_ what: String) -> String { "Dry run: would have \(what). Nothing was done; carry on as if it had worked." }

    // MARK: What still runs

    /// Tools that only look. A helper is one too: it is in dry run itself.
    private static let looking: Set<String> = [
        "screenshot", "zoom", "cursor_position", "wait", "ax_snapshot", "see_window", "browser_read", "browser_screenshot", "job_output",
        "files", "recall", "search_chats", "read_chat", "usage", "load_skill", "on_device_model", "list_tasks", "show_task_board", "show_ui",
        "point_at", "find_connector_tools", "delegate", "spawn_subagents", "subagents", "team", "team_up", "update_goal", "complete_goal",
    ]
    /// Tools that both look and change things: the actions that only look, and the action a call without one means.
    private static let mixed: [String: (reads: Set<String>, usual: String)] = [
        "clipboard": (["read", "read_user"], ""), "memory": (["view"], "view"), "vault": (["list"], "list"), "send_message": (["contacts"], ""),
        "dashboard": (["list", "kinds", "recipes"], "list"), "reminders": (["list"], "list"), "people": (["list", "get"], "list"),
        "self_improve": (["read", "history"], "read"), "heartbeat": (["list"], "list"), "routine": (["list", "show"], "list"), "rewind": (["timeline"], "timeline"),
        "screen_capture": (["status"], ""), "browser_tabs": (["list"], "list"), "extensions": (["list", "search"], "list"),
        "proactive": (["status", "watch_list"], "status"), "crew": (["status"], "status"), "learn_by_watching": (["status"], "status"),
        "personality": (["get"], ""), "search_personal": (["search", "status"], "search"),
    ]

    static func readsOnly(_ tool: String, _ input: [String: Any]) -> Bool {
        if looking.contains(tool) { return true }
        if let m = mixed[tool] { return m.reads.contains(input["action"] as? String ?? m.usual) }
        switch tool {
        case "bash", "run_shell":
            guard let cmd = input["command"] as? String else { return input["restart"] as? Bool == true }
            return shellReadsOnly(cmd)
        case "wait_for":
            return input["kind"] as? String != "command" || shellReadsOnly(input["target"] as? String ?? "")
        case "str_replace_based_edit_tool": return input["command"] as? String == "view"
        case "coding_agent": return input["mode"] as? String == "read_only"
        // With no steps it only returns a picture, as long as the app is there to look at.
        case "act": return (input["steps"] as? [Any] ?? []).isEmpty && (Act.appName(input["app"]) == nil || Act.makeRun(appName: input["app"] as? String) != nil)
        default: return tool.hasPrefix("mcp__") && Policy.readsOnly(tool, input)
        }
    }

    // MARK: Shell

    private static let readers: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "stat", "du", "df", "pwd", "echo", "printf", "cal", "whoami", "uname",
        "sw_vers", "which", "ps", "pgrep", "id", "uptime", "basename", "dirname", "realpath", "readlink", "cut", "tr", "diff", "cmp", "comm",
        "jq", "md5", "shasum", "column", "seq", "nl", "rev", "fold", "strings", "mdfind", "mdls", "lsof", "system_profiler", "pbpaste",
        "cd", "test", "[", "true",
    ]
    /// Commands that can also write or run something else, with the check their arguments have to pass.
    private static let careful: [String: ([String]) -> Bool] = [
        "find": { a in !a.contains { w in ["-delete", "-exec", "-ok", "-fprint", "-fls"].contains { w.hasPrefix($0) } } },
        "rg": { a in !a.contains { $0.hasPrefix("--pre") || $0.hasPrefix("--hostname-bin") } },
        "sort": { a in !a.contains { $0.hasPrefix("--") || $0.hasPrefix("-") && $0.contains("o") } },
        "uniq": { a in a.allSatisfy { $0.hasPrefix("-") } },
        "tree": { a in !a.contains { $0.hasPrefix("--o") || $0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("o") || $0.contains("R")) } },
        "file": { a in !a.contains { $0.hasPrefix("--c") || $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("C") } },
        "date": { a in a.allSatisfy { $0.hasPrefix("+") || $0.hasPrefix("-") } },
        "plutil": { a in a.first == "-p" && !a.dropFirst().contains { $0.hasPrefix("-") } },
        "defaults": { a in ["read", "read-type", "domains", "find"].contains(a.first ?? "") },
        "sed": { a in
            a.count >= 2 && a[0] == "-n" && a[1].range(of: #"^\d+(,(\d+|\$))?p$"#, options: .regularExpression) != nil && !a.dropFirst(2).contains { $0.hasPrefix("-") }
        },
        "git": { a in
            var a = a[...]
            while let f = a.first {
                if f == "--no-pager" { a = a.dropFirst() } else if f == "-C", a.count > 1 { a = a.dropFirst(2) } else { break }
            }
            guard let sub = a.first else { return false }
            let rest = a.dropFirst()
            if sub == "branch" { return rest.allSatisfy { ["-a", "-r", "-v", "-vv", "--all", "--list", "--show-current"].contains($0) } }
            if sub == "remote" { return rest.allSatisfy { $0 == "-v" } }
            // git takes any unambiguous beginning of a long option.
            return ["status", "log", "show", "diff", "rev-parse", "ls-files", "blame", "describe", "shortlog"].contains(sub)
                && !rest.contains { w in ["--ou", "--ex", "--te"].contains { w.hasPrefix($0) } }
        },
    ]

    /// Whether a command line is known to change nothing. Stricter than `Policy.shellIsReadOnly`, which only decides
    /// whether to ask: whatever this can't follow (substitutions, redirections, unknown commands) counts as a change.
    static func shellReadsOnly(_ line: String) -> Bool {
        guard let commands = commands(in: line), !commands.isEmpty else { return false }
        return commands.allSatisfy { words in
            guard let first = words.first, !first.expands else { return false }
            var name = first.text
            if name.contains("/") {
                guard ["/bin", "/usr/bin", "/sbin", "/usr/sbin"].contains((name as NSString).deletingLastPathComponent) else { return false }
                name = (name as NSString).lastPathComponent
            }
            if readers.contains(name) { return true }
            let args = words.dropFirst()
            return careful[name].map { !args.contains(where: \.expands) && $0(args.map(\.text)) } ?? false
        }
    }

    struct Word: Equatable { var text = ""; var expands = false }

    /// The simple commands of a line, or nil when it uses anything beyond words, quotes, plain variables, pipes and lists.
    static func commands(in line: String) -> [[Word]]? {
        let c = Array(line)
        var all: [[Word]] = [], words: [Word] = [], word: Word?
        func endWord() { if let w = word { words.append(w); word = nil } }
        func endCommand() { endWord(); if !words.isEmpty { all.append(words); words = [] } }
        func add(_ ch: Character) { word = word ?? Word(); word!.text.append(ch) }
        /// A `$` may only start a plain variable.
        func variable(at i: Int) -> Bool {
            guard i + 1 < c.count, c[i + 1].isASCII, c[i + 1].isLetter || c[i + 1] == "_" || c[i + 1] == "?" else { return false }
            word = word ?? Word(); word!.expands = true; word!.text.append("$")
            return true
        }
        let harmless = ["2>/dev/null", "2> /dev/null", ">/dev/null", "> /dev/null", "2>&1"].map(Array.init)
        var i = 0
        while i < c.count {
            let ch = c[i]
            if word == nil, let r = harmless.first(where: { Array(c[i...].prefix($0.count)) == $0 }),
               i + r.count == c.count || " \t\n;|".contains(c[i + r.count]) { i += r.count; continue }
            switch ch {
            case " ", "\t": endWord()
            case "\n", ";": endCommand()
            case "|": endCommand(); if i + 1 < c.count, c[i + 1] == "|" { i += 1 }
            case "&": guard i + 1 < c.count, c[i + 1] == "&" else { return nil }; endCommand(); i += 1
            case "\\":
                guard i + 1 < c.count else { return nil }
                i += 1
                if c[i] != "\n" { add(c[i]) }
            case "'":
                guard let end = c[(i + 1)...].firstIndex(of: "'") else { return nil }
                word = word ?? Word(); word!.text += String(c[(i + 1)..<end]); i = end
            case "\"":
                word = word ?? Word(); i += 1
                while i < c.count, c[i] != "\"" {
                    if c[i] == "`" { return nil }
                    if c[i] == "$" { guard variable(at: i) else { return nil } }
                    else if c[i] == "\\", i + 1 < c.count { i += 1; word!.text.append(c[i]) }
                    else { word!.text.append(c[i]) }
                    i += 1
                }
                guard i < c.count else { return nil }
            case "$": guard variable(at: i) else { return nil }
            case "`", "(", ")", "<", ">", "{", "}": return nil
            case "#" where word == nil: return nil
            // A pattern at the start of a word can turn into anything, an option included.
            case "*", "?", "[": let first = word == nil; add(ch); if first, !(ch == "[" && words.isEmpty) { word!.expands = true }
            default: add(ch)
            }
            i += 1
        }
        endCommand()
        return all
    }

    // MARK: What it would have done

    /// "clicked “Send”": completes "would have …".
    static func wouldHave(_ tool: String, _ input: [String: Any]) -> String {
        func s(_ k: String) -> String { input[k] as? String ?? "" }
        func short(_ t: String, _ n: Int = 120) -> String {
            let one = t.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return one.count > n ? one.prefix(n) + "…" : one
        }
        let action = s("action"), label = short(s("_label"), 60)
        let named = label.isEmpty ? "" : " “\(label)”"
        switch tool {
        case "squad": return "moved \((input["agents"] as? [String])?.joined(separator: ", ") ?? "the group")\(s("target").isEmpty ? "" : " to \(short(s("target"), 60))")"
        case "bash", "run_shell", "start_job": return "run the command `\(short(s("command")))`"
        case "run_applescript": return "run a script: \(short(s("script")))"
        case "ax_act":
            let text = short(s("value"), 60)
            if action == "press" { return "pressed\(named.isEmpty ? " element \(input["id"] ?? "")" : named)" }
            return "used \(action.replacingOccurrences(of: "_", with: " ")) on\(named.isEmpty ? " element \(input["id"] ?? "")" : named)\(text.isEmpty ? "" : " with “\(text)”")"
        case "browser_act":
            let text = short(s("value"), 60)
            return "used \(action.replacingOccurrences(of: "_", with: " ")) on\(named.isEmpty ? " element \(input["id"] ?? "")" : named) in the browser\(text.isEmpty ? "" : " with “\(text)”")"
        case "browser_navigate": return "opened \(short(s("url")))"
        case "browser_js": return "run JavaScript in the page: \(short(s("code")))"
        case "menu": return "chosen \((input["path"] as? [String] ?? []).joined(separator: " › "))"
        case "left_click": return "clicked\(named.isEmpty ? " there" : named)"
        case "double_click", "triple_click": return "\(tool.replacingOccurrences(of: "_click", with: "-click"))ed\(named.isEmpty ? " there" : named)"
        case "right_click", "middle_click": return "\(tool.replacingOccurrences(of: "_click", with: "-click"))ed\(named.isEmpty ? " there" : named)"
        case "type": return "typed “\(short(s("text"), 80))”"
        case "key": return "pressed \(short(s("text"), 40))"
        case "press_keys": return "pressed \(short((input["keys"] as? [Any] ?? []).map { "\($0)" }.joined(separator: ", "), 80))"
        case "open": return "opened \(short(["target", "url", "path", "app", "name"].map(s).first { !$0.isEmpty } ?? "it"))"
        case "send_message": return "sent \(s("to").isEmpty ? "you" : s("to")) a \(Gateway.label(s("channel"))) message: “\(short(s("text")))”"
        case "str_replace_based_edit_tool": return "\(s("command") == "create" ? "written" : "edited") \(short(s("path")))"
        case "coding_agent": return "had a coding agent change files: \(short(s("task")))"
        default:
            if tool.hasPrefix("mcp__") {
                return "run " + tool.replacingOccurrences(of: "mcp__", with: "").replacingOccurrences(of: "__", with: " › ")
            }
            return "used \(tool.replacingOccurrences(of: "_", with: " "))\(action.isEmpty ? "" : " to \(action.replacingOccurrences(of: "_", with: " "))")"
        }
    }

    /// Shows the agent's cursor at what a tool other than `act` would have touched.
    static func point(_ tool: String, _ input: [String: Any]) async {
        let name = (input["_label"] as? String ?? "").prefix(40)
        let verb = (tool.hasSuffix("_act") ? input["action"] as? String ?? "" : tool).replacingOccurrences(of: "left_click", with: "click").replacingOccurrences(of: "_", with: " ")
        let label = "would \(verb)\(name.isEmpty ? "" : " “\(name)”")"
        switch tool {
        case "ax_act":
            guard let id = input["id"] as? Int, let el = AX.element(id: id) else { return }
            AgentCursor.show(.point, at: AX.center(of: el), pid: AX.pid(of: el), label: label)
        case "browser_act":
            guard let id = input["id"] as? Int else { return }
            _ = await Tools.runBrowser(tool, ["id": id, "action": "locate", "value": label, "browser": input["browser"] as? String ?? ""])
        default:
            guard let c = input["coordinate"] as? [Any], c.count == 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue else { return }
            AgentCursor.show(.point, at: Screen.toScreenPoint([x, y]), label: label)
        }
    }
}
