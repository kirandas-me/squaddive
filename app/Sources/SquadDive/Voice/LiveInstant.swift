import AppKit

/// Plain direct commands said in Live mode that need no model: scrolling, a key or shortcut, switching tabs, going
/// back, zooming, the clipboard, opening an app by its exact name. They become `act` steps and run in milliseconds.
/// Anything that doesn't match the grammar exactly goes to the agent as usual.
@MainActor
enum LiveInstant {
    /// The last instant scroll, so "again" / "more" can repeat it.
    private static var lastScroll: (step: [String: Any], at: Date)?

    static func steps(for spoken: String) -> [[String: Any]]? {
        var t = spoken.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}+ ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        for lead in ["squaddive ", "squad dive ", "please ", "now ", "ok ", "okay ", "and ", "then "] where t.hasPrefix(lead) { t = String(t.dropFirst(lead.count)) }
        for tail in [" please", " now", " for me"] where t.hasSuffix(tail) { t = String(t.dropLast(tail.count)) }
        guard !t.isEmpty, t.split(separator: " ").count <= 6 else { return nil }

        if ["again", "more", "a little more", "a bit more", "keep going", "once more"].contains(t),
           let last = lastScroll, Date().timeIntervalSince(last.at) < 15 {
            lastScroll = (last.step, Date())
            return [last.step]
        }
        if let m = t.firstMatch(of: #/^scroll (up|down|left|right)(?: (a bit|a little|a lot|more|(\d+)(?: times| lines)?))?$/#) {
            let dir = String(m.1)
            var amount = 5
            switch m.2.map(String.init) {
            case "a bit", "a little": amount = 2
            case "a lot", "more": amount = 12
            default: if let n = m.3.flatMap({ Int($0) }) { amount = min(n, 50) }
            }
            let step: [String: Any] = ["scroll": dir, "amount": amount]
            lastScroll = (step, Date())
            return [step]
        }
        let fixed: [String: String] = [
            "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "new tab": "cmd+t", "reopen tab": "cmd+shift+t",
            "go back": "cmd+[", "back": "cmd+[", "go forward": "cmd+]", "forward": "cmd+]", "reload": "cmd+r", "refresh": "cmd+r",
            "zoom in": "cmd+=", "zoom out": "cmd+minus", "actual size": "cmd+0", "select all": "cmd+a", "copy": "cmd+c", "copy that": "cmd+c",
            "paste": "cmd+v", "paste it": "cmd+v", "undo": "cmd+z", "undo that": "cmd+z", "redo": "cmd+shift+z", "find": "cmd+f",
            "new window": "cmd+n", "full screen": "ctrl+cmd+f", "page down": "page_down", "page up": "page_up",
            "go to top": "cmd+up", "go to the top": "cmd+up", "go to bottom": "cmd+down", "go to the bottom": "cmd+down",
        ]
        if let k = fixed[t] { return [["key": k]] }
        if let m = t.firstMatch(of: #/^(?:press|hit|tap) (.+)$/#), let combo = keyCombo(String(m.1)) { return [["key": combo]] }
        if let m = t.firstMatch(of: #/^(?:open|launch|switch to|go to) (?:the )?(.+?)(?: app)?$/#), let name = exactApp(String(m.1)) {
            return [["open": name]]
        }
        return nil
    }

    /// "command shift t" → "cmd+shift+t", "return" → "return". Nil unless every word is a known key.
    static func keyCombo(_ words: String) -> String? {
        let mods: [String: String] = ["command": "cmd", "cmd": "cmd", "control": "ctrl", "ctrl": "ctrl", "option": "alt", "alt": "alt", "shift": "shift"]
        let names: [String: String] = ["enter": "return", "return": "return", "escape": "escape", "esc": "escape", "space": "space",
                                       "spacebar": "space", "tab": "tab", "delete": "delete", "backspace": "delete", "up": "up", "down": "down",
                                       "left": "left", "right": "right", "home": "home", "end": "end", "plus": "=", "minus": "minus"]
        let filler: Set<String> = ["key", "arrow", "the"]
        var parts: [String] = words.split(separator: " ").map { String($0) }.filter { !filler.contains($0) }
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        let last = parts.removeLast()
        var combo: [String] = []
        for p in parts { guard let m = mods[p] else { return nil }; combo.append(m) }
        let key = names[last] ?? (last.count == 1 ? last : nil)
        guard let key, Input.keyCode(key) != nil else { return nil }
        return (combo + [key]).joined(separator: "+")
    }

    /// An app named exactly this, running or installed in the usual places.
    private static func exactApp(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        if let a = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == n }) {
            return a.localizedName
        }
        let fm = FileManager.default
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            if let hit = items.first(where: { $0.lowercased() == n + ".app" }) { return String(hit.dropLast(4)) }
        }
        return nil
    }
}
