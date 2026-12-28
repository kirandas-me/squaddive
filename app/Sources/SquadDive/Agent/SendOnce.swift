import Foundation

/// Something that went out: a message, a form, a purchase.
struct Sent: Codable, Equatable {
    /// What it was, so the same thing can be recognised when it's about to go out again.
    var key: String
    /// "sent “See you at 8” in Messages": completes "you …".
    var what: String
    var at: Date
    /// The run or helper that did it.
    var by: String
}

/// Steps that send something must not run twice when a batch fails part-way and is written again, when a model request
/// drops after its first steps ran, or when a run resumes after a restart. Each one is noted before it runs (in the
/// ledger too, so it survives a crash) and forgotten once the agent has its result. While an interrupted one is in
/// doubt, a call that would send the same thing again is held back and says so.
@MainActor
enum SendOnce {
    /// The pieces of text a hand has typed since something last went out: what a Return or a click on Send would send.
    typealias Typed = [String]
    private static var typed: [String: Typed] = [:]
    /// Went out, and the agent may not know it.
    private static var doubtful: [String: [Sent]] = [:]
    /// The run in the ledger each hand works for: a helper's sends belong to the run that started it.
    private static var runs: [String: String] = [:]

    static let doubtLasts: TimeInterval = 600

    // MARK: Recognising

    private static let words = ["send", "pay", "buy", "purchase", "order", "checkout", "check out", "submit", "post", "publish", "transfer",
                                "confirm", "reply", "reply all", "forward", "tweet", "share", "invite", "accept", "book", "subscribe", "donate"]

    static func sends(label: String) -> Bool {
        let l = label.lowercased()
        return words.contains { l.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    /// What an `act` step would send, given what has been typed before it. `label` names what a click would press.
    nonisolated static func outward(_ step: [String: Any], typed: inout Typed, label: String?) -> [String]? {
        if let text = step["type"] as? String {
            if step["into"] != nil { typed = [] }
            guard let last = text.lastIndex(where: { $0 == "\n" }) else { typed.append(text); return nil }
            let out = clean(typed + [String(text[..<last])]), rest = String(text[text.index(after: last)...])
            typed = rest.isEmpty ? [] : [rest]
            return out.isEmpty ? nil : out
        }
        if let key = (step["key"] as? String)?.lowercased() {
            guard ["return", "enter", "kp_enter"].contains(key.split(separator: "+").last.map(String.init) ?? "") else { return nil }
            let out = clean(typed); typed = []
            // A Return with nothing typed before it confirms or opens something: there is nothing to know it again by.
            return out.isEmpty ? nil : out
        }
        guard let label else { return nil }
        let out = clean(typed); typed = []
        return out.isEmpty ? [label.lowercased()] : out
    }

    nonisolated private static func clean(_ t: Typed) -> [String] {
        t.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    nonisolated static func key(_ app: String?, _ pieces: [String]) -> String { (app ?? "screen").lowercased() + "|" + pieces.joined(separator: " ") }

    /// Whether sending `pieces` would send `s` again. Text left over from before can sit in front of it.
    nonisolated static func same(_ s: Sent, app: String?, _ pieces: [String]) -> Bool {
        pieces.indices.contains { key(app, Array(pieces[$0...])) == s.key }
    }

    private static func label(_ step: [String: Any], _ run: Act.Run) -> String? {
        guard let t = step["click"] ?? step["double_click"] else { return nil }
        let name = Act.locate(t, run)?.label ?? ""
        let l = name.isEmpty ? Act.label(of: t, appName: run.appName) : name
        return sends(label: l) ? l : nil
    }

    // MARK: act

    /// Notes what a step is about to send. The caller takes it back with `undo` when the step didn't happen.
    static func begin(_ step: [String: Any], _ run: Act.Run) -> Sent? {
        let hand = HeldWindows.hand
        guard let pieces = outward(step, typed: &typed[hand, default: []], label: label(step, run)) else { return nil }
        let text = pieces.joined(separator: " ").prefix(80)
        let what = (step["click"] ?? step["double_click"]) == nil ? "sent “\(text)”" : "pressed “\(label(step, run) ?? "")”\(pieces.count == 1 && sends(label: pieces[0]) ? "" : " with “\(text)”")"
        return note(Sent(key: key(run.appName, pieces), what: what + (run.appName.map { " in \($0)" } ?? ""), at: Date(), by: hand))
    }

    /// The first doubtful send this call would repeat.
    static func repeated(by steps: [[String: Any]], _ run: Act.Run) -> Sent? {
        let hand = HeldWindows.hand
        let open = pending(hand)
        guard !open.isEmpty else { return nil }
        var t = typed[hand] ?? []
        for step in steps {
            guard let pieces = outward(step, typed: &t, label: label(step, run)) else { continue }
            if let s = open.first(where: { same($0, app: run.appName, pieces) }) { return s }
        }
        return nil
    }

    // MARK: Other tools

    /// Notes a call to another tool that sends or changes something for good.
    static func begin(tool: String, key: String, what: String) -> Sent? {
        note(Sent(key: "tool|" + key, what: what, at: Date(), by: HeldWindows.hand))
    }

    /// Whether this very call went out just before an interruption. Says so once; asked again, it is meant.
    static func repeated(key: String) -> Sent? {
        let hand = HeldWindows.hand
        guard let i = pending(hand).firstIndex(where: { $0.key == "tool|" + key }) else { return nil }
        return doubtful[hand]?.remove(at: i)
    }

    // MARK: Keeping track

    private static func note(_ s: Sent) -> Sent {
        if let run = runs[s.by] { RunLedger.shared.sent(run, s) }
        return s
    }

    static func undo(_ s: Sent) { if let run = runs[s.by] { RunLedger.shared.unsent(run) { $0 == s } } }

    /// The agent has the results of everything it did so far.
    static func settled(hand: String) { if let run = runs[hand] { RunLedger.shared.unsent(run) { $0.by == hand } } }

    static func doubt(_ s: [Sent], hand: String? = nil) {
        let hand = hand ?? HeldWindows.hand
        if !s.isEmpty { doubtful[hand] = pending(hand) + s }
    }
    static func inDoubt(hand: String) -> Bool { !pending(hand).isEmpty }
    /// The agent went on to something else: what it does from here is on purpose.
    static func clear() { doubtful[HeldWindows.hand] = nil }

    private static func pending(_ hand: String) -> [Sent] {
        let fresh = (doubtful[hand] ?? []).filter { Date().timeIntervalSince($0.at) < doubtLasts }
        doubtful[hand] = fresh.isEmpty ? nil : fresh
        return fresh
    }

    /// A run starts: `ledger` is its entry, `resumed` what was in the air when a restart cut it off.
    static func began(hand: String, ledger: String?, resumed: [Sent] = []) {
        typed[hand] = nil
        if let ledger { runs[hand] = ledger }
        // The time since the restart doesn't count: the agent hasn't had a chance to look yet.
        doubt(resumed.map { var s = $0; s.at = Date(); return s }, hand: hand)
    }

    /// A helper's sends are part of the run that started it.
    static func helper(_ hand: String, of parent: String) { runs[hand] = runs[parent] }
    static func ended(hand: String) { runs[hand] = nil; typed[hand] = nil }
}
