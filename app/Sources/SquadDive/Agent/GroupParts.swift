import Foundation

/// One thing a member of a group is doing: what "Who's on what" shows.
struct GroupPart: Codable, Identifiable, Equatable {
    enum State: String, Codable { case going, done, stopped }
    var id = UUID().uuidString
    var agentID: String
    /// The part, as it was given.
    var text: String
    var state = State.going
    /// Where the member says it is ("7 of 9 sections"), in a few words.
    var note: String?

    /// The part as a heading: without the full stop, or the name it was addressed to.
    var title: String { GroupPart.heading(text) }

    static func heading(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, ".!。！".contains(last) { t.removeLast() }
        return t
    }
}

/// Who an assignment in a message went to, kept with the message.
struct GroupShare: Codable, Equatable {
    var agentID: String
    var text: String
}

@MainActor
extension GroupChat {
    /// Puts new parts first. What was finished before leaves the list, so it always shows what is going on now.
    func give(_ shares: [GroupShare]) {
        guard !shares.isEmpty else { return }
        parts = shares.map { GroupPart(agentID: $0.agentID, text: $0.text) } + parts.filter { $0.state == .going }
        for id in Set(shares.map(\.agentID)) { sources[id] = nil }
    }

    /// A restart cut this member's part off, and they went on with it.
    func goOn(_ agentID: String) {
        if let i = parts.firstIndex(where: { $0.agentID == agentID }), parts[i].state == .stopped { parts[i].state = .going }
    }

    /// A member's run ended: so did what it was doing.
    func close(_ agentID: String, stopped: Bool) {
        for i in parts.indices where parts[i].agentID == agentID && parts[i].state == .going {
            parts[i].state = stopped ? .stopped : .done
            parts[i].note = nil
        }
        sources[agentID] = nil
    }

    /// What stands under a part.
    func line(for part: GroupPart, phase: AgentSession.Phase, begun: Bool) -> String {
        switch part.state {
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .going: break
        }
        if phase == .awaitingApproval { return "Needs your OK" }
        if let who = waitingFor[part.agentID] {
            return who.isEmpty || who.count >= memberIDs.count - 1 && who.count > 1 ? "Waiting for the others" : "Waiting for \(GroupChats.list(who.map(name)))"
        }
        if let n = part.note, !n.isEmpty { return n }
        if let s = sources[part.agentID] { return "Using what \(name(s)) sent" }
        return begun ? "Working on it" : "Starting"
    }

    /// The whole message and who does which part of it, as one member receives it.
    func brief(_ whole: String, shares: [GroupShare], for agentID: String) -> String {
        """
        \(whole)

        <who_does_what>
        \(shares.map { "- \(name($0.agentID))\($0.agentID == agentID ? " (you)" : ""): \($0.text)" }.joined(separator: "\n"))
        </who_does_what>
        The user gave each part to the member named. Do yours, and message a teammate with `team` when one of you needs something from the other.
        """
    }

    /// The parts still going, for the members themselves.
    var partsReport: [String] {
        parts.filter { $0.state == .going }.map { p in
            "- \(name(p.agentID)): \(p.text)" + (waitingFor[p.agentID].map { $0.isEmpty ? " · waiting" : " · waiting for \(GroupChats.list($0.map(name)))" } ?? p.note.map { " · \($0)" } ?? "")
        }
    }
}
