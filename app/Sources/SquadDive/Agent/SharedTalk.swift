import Foundation

/// What the user has just been saying to the squad, whoever they said it to: the words, what they were about, and what came
/// of it. Each run gets the part its agent hasn't seen, so "do the same for the other one" and "now you, Maya" mean something
/// to an agent the first half was never said to. Kept in memory only, short, and for half an hour.
@MainActor
final class SharedTalk {
    static let shared = SharedTalk()

    struct Entry: Identifiable {
        let id = UUID()
        var at = Date()
        var changed = Date()
        let said: String
        /// Agent ids.
        let to: [String]
        /// The conversations that already hold these words.
        var conversations: Set<String>
        /// What it was dropped on or pointed at.
        var about: String?
        /// Agent id → the short of its answer.
        var results: [String: String] = [:]
    }

    static let limit = 8
    static let keep: TimeInterval = 1800
    static let maxChars = 2400
    private(set) var entries: [Entry] = []

    // MARK: Taking note

    @discardableResult
    func note(_ said: String, to agents: [String], conversations: Set<String>, about: String? = nil) -> UUID {
        let e = Entry(said: Self.clip(said, 280), to: agents, conversations: conversations, about: about.map { Self.clip($0, 300) })
        entries = (entries.filter { Date().timeIntervalSince($0.at) < Self.keep } + [e]).suffix(Self.limit).map { $0 }
        return e.id
    }

    func about(_ id: UUID?, _ what: String?) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].about == nil, let what else { return }
        entries[i].about = Self.clip(what, 300)
    }

    func result(_ id: UUID?, from agent: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = entries.firstIndex(where: { $0.id == id }), !t.isEmpty else { return }
        entries[i].results[agent] = Self.clip(t, 240)
        entries[i].changed = Date()
    }

    func forget() { entries = [] }

    // MARK: Giving it on

    /// What was said lately outside `conversation`, for `viewer`, newest last; nil when there is nothing new since `since`.
    /// What was said to an agent whose memory is private stays with that agent.
    func block(for viewer: AgentProfile, conversation: String, since: Date = .distantPast, now: Date = Date()) -> String? {
        let crew = Crew.shared.agents, me = viewer.parentID ?? viewer.id
        func agent(_ id: String) -> AgentProfile? { crew.first { $0.id == id } }
        let seen = entries.filter { e in
            now.timeIntervalSince(e.at) < Self.keep && e.changed > since && !e.conversations.contains(conversation)
                && (e.to.contains(me) || !e.to.contains { agent($0)?.privateMemory == true })
        }
        guard !seen.isEmpty else { return nil }
        var lines: [String] = [], room = Self.maxChars
        // The newest matter most, so they get the room first.
        for e in seen.reversed() {
            let who = GroupChats.list(e.to.compactMap { id in id == me ? "you" : agent(id)?.name })
            var l = "- \(Self.ago(now.timeIntervalSince(e.at))), to \(who.ifEmpty("an agent")): “\(e.said)”"
            if let a = e.about { l += " · about: \(a)" }
            for id in e.to {
                if let r = e.results[id] { l += "\n  \(id == me ? "you" : agent(id)?.name ?? "agent") → \(r)" }
            }
            guard l.count <= room else { break }
            room -= l.count
            lines.append(l)
        }
        return "<said_to_the_squad>\n" + lines.reversed().joined(separator: "\n") + "\n</said_to_the_squad>"
    }

    /// Words that only mean something with what was said before.
    nonisolated static func leansBack(_ text: String) -> Bool {
        text.contains(#/(?i)\b(same|other|others|too|also|again|instead|that|those|it|them|you|continue|more|another|one)\b/#)
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return t.count > n ? t.prefix(n) + "…" : t
    }

    private static func ago(_ s: TimeInterval) -> String { s < 60 ? "just now" : "\(Int(s / 60)) min ago" }
}
