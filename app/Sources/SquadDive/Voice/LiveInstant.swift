import AppKit
import os

/// Plain direct commands that need no model and no key: scrolling, a key or shortcut, switching tabs and windows,
/// clicking where the pointer is, typing a few words, opening an app, a folder or a website. However they arrive (Live
/// mode, push to talk, the wake word, the command bar) they become `act` steps and run in milliseconds, through the
/// same checks as an agent's. Anything that doesn't match the grammar exactly goes to the agent as usual.
@MainActor
enum LiveInstant {
    struct Command {
        var steps: [[String: Any]]
        /// What it did, for the notice.
        var done: String
    }

    /// The last instant scroll, so "again" / "a little more" can repeat it.
    private static var lastScroll: (direction: String, amount: Int, at: Date)?

    // MARK: Whether to run it

    /// The command to run right away for something said or typed to `session`, or nil when the agent should have it.
    static func command(for said: String, to session: AgentSession, spoken: Bool) -> Command? {
        // An answer to the agent's question, the end of a demonstration or a name for it belongs to that conversation.
        guard !session.isBusy, !session.awaitsAnswer, Teach.shared.command(in: said) == nil,
              let c = command(for: said, spoken: spoken) else { return nil }
        // Right after a reply or a change to files, "that" is the agent's own work, not something in the app.
        let t = normal(said)
        if t.hasPrefix("undo"), session.canUndo { return nil }
        if t == "copy that", session.justReplied { return nil }
        // In "ask first", what an agent would have to ask about goes to the agent, which asks.
        let trust = session.trust
        guard case .allow = Policy.check(tool: "act", input: ["steps": c.steps], trust: trust) else { return nil }
        return c
    }

    /// Runs it on the app the user is in. Returns why it didn't work, in words for the user.
    static func run(_ c: Command) async -> String? {
        let opens = c.steps.allSatisfy { $0["open"] != nil }
        if !opens {
            guard ControlPermission.scope != .none else {
                return "\(Brand.appName) can't use the mouse and keyboard yet. Allow it in System Settings › Privacy & Security › \(ControlPermission.name())."
            }
            if let e = await handBack() { return e }
        }
        // The key or click that sent the command isn't the user taking over.
        Takeover.shared.handOver()
        Takeover.shared.agentInput(false, begin: true)
        defer { Takeover.shared.agentInput(false, begin: false) }
        let chief = Crew.shared.chief
        // A hand of its own: what an agent last saw on the screen says nothing about what the user means now.
        let run = Act.Run(app: nil, appName: nil)
        KeyboardGuard.begin(hand: "instant")
        await Hand.$current.withValue(Hand(key: "instant", agentID: chief.id, name: chief.name, color: chief.color)) {
            for step in c.steps { if !(await Act.perform(step, run)) { break } }
        }
        if let dir = c.steps.first?["scroll"] as? String, run.failed == nil {
            lastScroll = (dir, c.steps.first?["amount"] as? Int ?? 5, Date())
        }
        return run.failed.map(explain)
    }

    /// The keyboard goes back from SquadDive's own windows to the app the user was in.
    private static func handBack() async -> String? {
        if let bar = NSApp.keyWindow as? KeyPanel {
            bar.orderOut(nil)
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let me = ProcessInfo.processInfo.processIdentifier
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == me else { return nil }
        _ = WorldState.shared.reactivateUserApp()
        for _ in 0..<60 where NSWorkspace.shared.frontmostApplication?.processIdentifier == me { try? await Task.sleep(nanoseconds: 10_000_000) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != me else {
            return "Couldn't get back to \(WorldState.shared.lastUserApp?.localizedName ?? "your app"). Click it and try again."
        }
        return nil
    }

    static func explain(_ error: String) -> String {
        switch error {
        case OffLimits.promptError: return "That's a macOS prompt. Only you can answer it."
        case OffLimits.passwordError: return "That's a password field, so nothing was typed."
        case PrivateApps.coveredError: return "That window belongs to an app you keep private, so nothing was done."
        case let e where e.hasPrefix("the user keeps "):
            return "You keep \(e.dropFirst("the user keeps ".count).components(separatedBy: " private").first ?? "that app") private, so nothing was done. Change that in Settings › Mac permissions."
        default: return error.prefix(1).uppercased() + error.dropFirst() + "."
        }
    }

    // MARK: Stop

    enum Stop { case one, all }

    static func stop(in said: String) -> Stop? {
        switch normal(said) {
        case "stop everything": return .all
        case "stop", "stop it", "stop working", "cancel", "cancel that", "abort": return .one
        default: return nil
        }
    }

    // MARK: Grammar

    static func steps(for said: String) -> [[String: Any]]? { command(for: said, spoken: true)?.steps }

    /// `spoken`: transcribed speech, which ends in a full stop nobody said.
    static func command(for said: String, spoken: Bool, pointer: CGPoint = Input.cursor) -> Command? {
        // "Open Safari, actually open Notes": only the last thing they settled on.
        if let c = Correction.split(said), said.range(of: #"(?i)^\W*(please )?type\b"#, options: .regularExpression) == nil,
           command(for: c.before, spoken: spoken, pointer: pointer) != nil {
            return command(for: c.after, spoken: spoken, pointer: pointer)
                ?? (c.before.lowercased().hasPrefix("open ") ? command(for: "open " + c.after, spoken: spoken, pointer: pointer) : nil)
        }
        // What's typed and opened keeps its capitals and punctuation; everything else is matched on plain words.
        let raw = withoutLead(said.trimmingCharacters(in: .whitespacesAndNewlines))
        if let m = raw.wholeMatch(of: #/(?i)type:? +(.+)/#.dotMatchesNewlines()) { return typing(String(m.1), spoken: spoken) }
        if let m = raw.wholeMatch(of: #/(?i)(press|hit|tap) +(.+)/#) { return keyCombo(String(m.2)).map(pressing) }
        if let m = raw.wholeMatch(of: #/(?i)(open|launch|visit|switch to|go to) +(.+)/#), let t = InstantTarget.find(withoutTail(String(m.2)), verb: m.1.lowercased()) {
            return Command(steps: [["open": t.target]], done: "Opened \(t.name)")
        }

        let t = normal(said)
        guard !t.isEmpty, t.split(separator: " ").count <= 6 else { return nil }
        if let last = lastScroll, Date().timeIntervalSince(last.at) < 15 {
            if ["again", "more", "keep going", "once more"].contains(t) { return scrolling(last.direction, last.amount) }
            if ["a little more", "a bit more"].contains(t) { return scrolling(last.direction, max(1, last.amount / 2)) }
        }
        if let m = t.wholeMatch(of: #/scroll (up|down|left|right)(?: (a bit|a little|a lot|more|(\d{1,4})(?: times| lines)?))?/#) {
            let amount = switch m.2.map(String.init) {
            case nil: 5
            case "a bit", "a little": 2
            case "a lot", "more": 12
            default: m.3.flatMap { Int($0) }.map { max(1, min($0, 50)) } ?? 5
            }
            return scrolling(String(m.1), amount)
        }
        if let k = shortcut(t) { return pressing(k) }
        // A place on the screen rather than a description, so the pointer can go on moving.
        switch t.replacingOccurrences(of: #" (here|at the pointer)$"#, with: "", options: .regularExpression) {
        case "click", "left click": return Command(steps: [["click": pointer]], done: "Clicked")
        case "double click": return Command(steps: [["double_click": pointer]], done: "Double-clicked")
        case "right click": return Command(steps: [["right_click": pointer]], done: "Right-clicked")
        default: return nil
        }
    }

    private static func scrolling(_ dir: String, _ amount: Int) -> Command {
        Command(steps: [["scroll": dir, "amount": amount]], done: "Scrolled \(dir)")
    }

    private static func pressing(_ combo: String) -> Command {
        let shown = HandAction.pretty(combo)
        return Command(steps: [["key": combo]], done: "Pressed \(shown == "typing" ? combo.uppercased() : shown)")
    }

    private static func shortcut(_ t: String) -> String? {
        let fixed: [String: String] = [
            "reopen tab": "cmd+shift+t",
            "go back": "cmd+[", "back": "cmd+[", "go forward": "cmd+]", "forward": "cmd+]", "reload": "cmd+r", "refresh": "cmd+r",
            "zoom in": "cmd+=", "zoom out": "cmd+minus", "actual size": "cmd+0", "select all": "cmd+a", "copy": "cmd+c", "copy that": "cmd+c",
            "paste": "cmd+v", "paste it": "cmd+v", "undo": "cmd+z", "undo that": "cmd+z", "redo": "cmd+shift+z", "find": "cmd+f",
            "full screen": "ctrl+cmd+f", "exit full screen": "ctrl+cmd+f", "page down": "page_down", "page up": "page_up",
            "minimise": "cmd+m", "minimize": "cmd+m", "hide": "cmd+h",
        ]
        if let k = fixed[t] { return k }
        if let m = t.wholeMatch(of: #/(?:go|scroll) to (?:the )?(top|bottom)/#) { return m.1 == "top" ? "cmd+up" : "cmd+down" }
        if let m = t.wholeMatch(of: #/(?:(?:go|switch) to )?(?:the )?(next|previous) (tab|window)/#) {
            let back = m.1 == "previous"
            return m.2 == "tab" ? (back ? "ctrl+shift+tab" : "ctrl+tab") : (back ? "cmd+shift+`" : "cmd+`")
        }
        if let m = t.wholeMatch(of: #/(?:open )?(?:a )?new (tab|window)/#) { return m.1 == "tab" ? "cmd+t" : "cmd+n" }
        if t.wholeMatch(of: #/close (?:the |this )?tab/#) != nil { return "cmd+w" }
        if t.wholeMatch(of: #/minimi[sz]e (?:this|(?:the |this )?window)/#) != nil { return "cmd+m" }
        if t.wholeMatch(of: #/hide (?:this|(?:the |this )?app)/#) != nil { return "cmd+h" }
        return nil
    }

    /// "command shift t" or "cmd+shift+t" → "cmd+shift+t", "return" → "return". Nil unless every word is a known key.
    static func keyCombo(_ said: String) -> String? {
        let mods: [String: String] = ["command": "cmd", "cmd": "cmd", "control": "ctrl", "ctrl": "ctrl", "option": "alt", "alt": "alt", "shift": "shift"]
        let names: [String: String] = ["enter": "return", "return": "return", "escape": "escape", "esc": "escape", "space": "space",
                                       "spacebar": "space", "tab": "tab", "delete": "delete", "backspace": "delete", "up": "up", "down": "down",
                                       "left": "left", "right": "right", "home": "home", "end": "end", "plus": "=", "minus": "minus",
                                       "page_up": "page_up", "page_down": "page_down"]
        let filler: Set<String> = ["key", "arrow", "the"]
        var s = withoutTail(said).lowercased()
        for (symbol, key) in ["⌘": "cmd+", "⇧": "shift+", "⌥": "alt+", "⌃": "ctrl+", "page up": "page_up", "page down": "page_down"] {
            s = s.replacingOccurrences(of: symbol, with: key)
        }
        // The full stop or comma of a sentence, but not a named one: "cmd+." and "cmd+," are keys.
        s = s.replacingOccurrences(of: #"(?<=[\p{L}\p{N}])[.,!]$"#, with: "", options: .regularExpression)
        var parts = s.split(whereSeparator: { " +-".contains($0) }).map(String.init).filter { !filler.contains($0) }
        if let sign = s.last, "+-".contains(sign), !parts.isEmpty { parts.append(sign == "+" ? "plus" : "minus") }
        guard !parts.isEmpty, parts.count <= 5 else { return nil }
        let last = parts.removeLast()
        var combo: [String] = []
        for p in parts { guard let m = mods[p], !combo.contains(m) else { return nil }; combo.append(m) }
        guard let key = names[last] ?? (last.count == 1 || last.wholeMatch(of: #/f\d{1,2}/#) != nil ? last : nil), Input.keyCode(key) != nil else { return nil }
        return (combo + [key]).joined(separator: "+")
    }

    // MARK: Typing

    /// Quoted text is typed as it stands. Without quotes, only words that can't be about what to type ("my address",
    /// "a reply to Sam", "hello and send it") are taken as the text itself.
    private static func typing(_ said: String, spoken: Bool) -> Command? {
        var text = said
        if let m = said.wholeMatch(of: #/["“„«](.+)["”“»](?:,? *please)?[.!]?/#) {
            text = String(m.1)
            guard !text.contains(where: { "\"“”„«»".contains($0) }) else { return nil }
        } else {
            guard !said.contains(where: { "\"“”„«»".contains($0) }), dictates(said) else { return nil }
            if spoken, text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
        }
        // A line break or tab would press Return or Tab, which can send a message or move on.
        guard !text.isEmpty, text.count <= 500, !text.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
        return Command(steps: [["type": text]], done: "Typed it")
    }

    static func dictates(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"'’".contains($0) }).map(String.init)
        guard let first = words.first, words.count <= 12 else { return false }
        // "the date", "my email", "something nice", "up my notes", "out what I said"
        let points: Set<String> = ["a", "an", "the", "my", "your", "his", "her", "its", "our", "their", "this", "that", "these", "those", "it", "them",
                                   "some", "something", "any", "anything", "another", "every", "everything", "all", "each", "both", "what", "whatever", "which",
                                   "up", "out", "in", "into", "on", "over", "down", "as", "for", "to", "with", "from", "using", "like", "again", "faster",
                                   "slower", "slowly", "one", "two", "three", "random", "text", "password", "username"]
        if points.contains(first) { return false }
        // Where, how or how often to type it, or what to do next.
        let more: Set<String> = ["then", "into", "inside", "in", "below", "above", "underneath", "saying", "asking", "telling", "about", "times", "twice",
                                 "password", "quote", "unquote", "field", "box", "instead"]
        if words.dropFirst().contains(where: more.contains) { return false }
        let does: Set<String> = ["press", "hit", "click", "tap", "send", "submit", "enter", "save", "search", "open", "close", "go", "run", "select", "copy",
                                 "paste", "delete", "scroll", "add", "make", "post", "wait"]
        return !zip(words, words.dropFirst()).contains { ($0 == "and" || $0 == "to" || $0 == "or") && does.contains($1) }
    }

    // MARK: Words around a command

    private static let leads = ["squaddive", "squad dive", "please", "now", "ok", "okay", "and", "then", "hey", "hello"]
    /// What the agent that hears Live is called, in lower case.
    static let names = OSAllocatedUnfairLock(initialState: [String]())

    private static func withoutLead(_ s: String) -> String {
        for lead in names.withLock({ $0 }) + leads where s.lowercased().hasPrefix(lead) {
            let rest = s.dropFirst(lead.count)
            guard let next = rest.first, !next.isLetter, !next.isNumber else { continue }
            return withoutLead(String(rest.drop { !$0.isLetter && !$0.isNumber }))
        }
        return s
    }

    private static func withoutTail(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i),? +(please|now|for me)[.!]?$"#, with: "", options: .regularExpression)
    }

    /// Lower-case words only, without politeness around them.
    private static func normal(_ s: String) -> String {
        withoutTail(withoutLead(s.trimmingCharacters(in: .whitespacesAndNewlines))).lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N} ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    // MARK: Timing

    /// How long commands take, with no model, no network and nothing sent to the user's apps: from the words to the
    /// steps, and from the words until the resulting events reach SquadDive's own process. Speech isn't included.
    static func benchmark(runs: Int = 40) async -> String {
        func row(_ name: String, _ ms: [Double]) -> String {
            guard !ms.isEmpty else { return name + "nothing measured" }
            let s = ms.sorted()
            func at(_ q: Double) -> Double { s[min(s.count - 1, Int((Double(s.count) * q).rounded(.up)) - 1)] }
            return name + String(format: "median %.2f ms, p95 %.2f ms, slowest %.2f ms (%d runs)", at(0.5), at(0.95), s[s.count - 1], s.count)
        }
        func ms(since t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000 }

        _ = command(for: "open calculator", spoken: true)      // the first one reads the installed apps
        var out: [String] = []
        for said in ["Scroll down.", "Next tab.", "Press command shift T.", "Type hello there.", "Open Calculator.", "Open example.com.",
                     "Summarize the document in front and send it to Sam."] {
            var took: [Double] = []
            for _ in 0..<runs {
                let t = DispatchTime.now().uptimeNanoseconds
                _ = command(for: said, spoken: true)
                took.append(ms(since: t))
            }
            out.append(row("understand  “\(said)”  ", took))
        }

        var arrived: UInt64?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
            if arrived == nil { arrived = DispatchTime.now().uptimeNanoseconds }
            return nil
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        for said in ["Next tab.", "Type hello there."] {
            var took: [Double] = [], problem: String?
            for _ in 0..<runs {
                arrived = nil
                let t = DispatchTime.now().uptimeNanoseconds
                guard let c = command(for: said, spoken: true) else { break }
                let run = Act.Run(app: .current, appName: Brand.appName)
                for step in c.steps { _ = await Act.perform(step, run) }
                problem = problem ?? run.failed
                for _ in 0..<500 where arrived == nil { try? await Task.sleep(nanoseconds: 1_000_000) }
                if let a = arrived { took.append(Double(a - t) / 1_000_000) }
                try? await Task.sleep(nanoseconds: UInt64(Input.keyGap * 2_000_000_000))
            }
            out.append(row("to the event  “\(said)”  ", took) + (problem.map { " · \($0)" } ?? ""))
        }
        return out.joined(separator: "\n")
    }
}
