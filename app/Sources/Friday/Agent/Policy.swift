import AppKit
import ApplicationServices

/// Deterministic, out-of-band safety gate. The model never decides whether its own action is allowed.
/// - Hard-deny: a short list that holds in every trust mode (credentials, system security, wiping disks).
/// - Ask: irreversible or outward actions, only in `askFirst` mode. One keystroke approves.
enum Policy {
    enum Decision { case allow, ask(String), deny(String) }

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
    ]

    private static let readOnlyCommands: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "find", "mdfind", "mdls", "grep", "rg", "egrep", "awk", "sed", "sort", "uniq",
        "cut", "tr", "jq", "file", "stat", "du", "df", "pwd", "echo", "printf", "date", "cal", "whoami", "uname", "sw_vers",
        "which", "ps", "top", "pgrep", "lsof", "defaults", "pbpaste", "plutil", "sysctl", "system_profiler", "open",
        "shortcuts", "networksetup", "scutil", "pmset", "ioreg", "diff", "md5", "shasum", "basename", "dirname",
        "realpath", "readlink", "tree", "less", "more", "python3", "node", "git", "curl", "ping", "dig", "host", "say",
        "osascript", "mdutil", "xattr", "pbcopy", "column", "xargs", "true", "test", "[",
    ]

    static func check(tool: String, input: [String: Any], trust: TrustMode) -> Decision {
        switch tool {
        case "run_shell":
            let cmd = input["command"] as? String ?? ""
            for pat in hardDenyShell where cmd.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return .deny("Blocked: this command touches credentials or system security. Run it yourself if you really mean it.")
            }
            if trust == .autonomous { return .allow }
            return shellIsReadOnly(cmd) ? .allow : .ask("Run shell command")

        case "run_applescript":
            let s = (input["script"] as? String ?? "").lowercased()
            if s.contains("administrator privileges") || s.contains("keychain") || s.contains("password") {
                return .deny("Blocked: scripts that request admin rights or touch passwords must be run by you.")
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

        case "menu":
            if trust == .autonomous { return .allow }
            let last = ((input["path"] as? [String])?.last ?? "").lowercased()
            return isRisky(last) ? .ask("Choose menu item “\(last)”") : .allow

        case "left_click", "double_click", "triple_click", "right_click", "middle_click":
            if trust == .autonomous { return .allow }
            let label = (input["_label"] as? String ?? "").lowercased()
            return isRisky(label) ? .ask("Click “\(input["_label"] as? String ?? "")”") : .allow

        case "key":
            if trust == .autonomous { return .allow }
            let k = (input["text"] as? String ?? "").lowercased().replacingOccurrences(of: "super", with: "cmd")
            if k == "cmd+delete" || k == "cmd+backspace" || k.hasPrefix("cmd+shift+delete") || k.hasPrefix("cmd+shift+backspace") {
                return .ask("Press \(k) (moves to Trash / deletes)")
            }
            return .allow

        default:
            return .allow
        }
    }

    static func isRisky(_ label: String) -> Bool {
        let l = label.lowercased()
        return riskyWords.contains { l.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    private static func shellIsReadOnly(_ cmd: String) -> Bool {
        if cmd.range(of: #"(^|[^0-9&])>{1,2}(?!\s*/dev/null|&)"#, options: .regularExpression) != nil { return false }
        if cmd.contains("-delete") || cmd.contains("-exec") || cmd.contains("--force") { return false }
        let segments = cmd.components(separatedBy: CharacterSet(charactersIn: "|;&\n")).map { $0.trimmingCharacters(in: .whitespaces) }
        for seg in segments where !seg.isEmpty {
            let first = seg.split(separator: " ").first.map(String.init) ?? ""
            let name = (first as NSString).lastPathComponent
            if name.contains("=") { continue } // VAR=value prefix
            guard readOnlyCommands.contains(name) else { return false }
            if name == "git", seg.range(of: #"git\s+(push|reset|clean|checkout|rebase|commit|rm)"#, options: .regularExpression) != nil { return false }
            if name == "curl", seg.range(of: #"(-X\s*(POST|PUT|DELETE|PATCH)|--data|-d\s|-F\s|--upload)"#, options: .regularExpression) != nil { return false }
            if name == "defaults", seg.contains("write") || seg.contains("delete") { return false }
            if (name == "python3" || name == "node" || name == "osascript"), seg.split(separator: " ").count > 1 { return false }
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
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return "" }
        let parts: [String?] = [AX.attr(el, kAXTitleAttribute), AX.attr(el, kAXDescriptionAttribute), AX.attr(el, kAXValueAttribute) as String?]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ").prefix(80).description
    }
}
