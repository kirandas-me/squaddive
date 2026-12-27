import Foundation

/// Where a session is found again after a restart: an agent's chat, its seat in a group, or a piece of work on the side.
struct Seat: Codable, Equatable {
    var agentID: String
    var conversationID: String
    var place: String        // "chat", "side", "to:" and a contact in another app, or the id of a group
    var dry = false          // it was a dry run, and stays one

    /// Nil for a helper made for one job: nobody can take its place later.
    @MainActor init?(_ s: AgentSession) {
        let id = s.isChannel ? s.agent.parentID ?? s.agent.id : s.agent.id
        guard Crew.shared.agents.contains(where: { $0.id == id }) else { return nil }
        self.init(agentID: id, conversationID: s.conversationID, place: Self.place(of: s), dry: s.inheritsDryRun)
    }

    @MainActor static func place(of s: AgentSession) -> String {
        s.groupID ?? Gateway.shared.contact(of: s).map { "to:" + $0.id } ?? (s.isMain ? "chat" : "side")
    }

    init(agentID: String, conversationID: String, place: String = "chat", dry: Bool = false) {
        self.agentID = agentID; self.conversationID = conversationID; self.place = place; self.dry = dry
    }

    /// Whether this piece of work was itself in the middle of a run when the app quit. Whoever gave it out (the board, or the
    /// agent it helps) starts it again or is told, so nobody goes back to this conversation.
    @MainActor var cutShort: Bool {
        place == "side" && ConversationStore.shared.load(conversationID, agentID: agentID)?.transcript.last?.role == .user
    }

    /// The session that has this conversation, opened again if need be.
    @MainActor func session() -> AgentSession? {
        let crew = Crew.shared
        guard let agent = crew.agents.first(where: { $0.id == agentID }) else { return nil }
        switch place {
        case "chat": return crew.session(for: agent)
        case _ where place.hasPrefix("to:"): return Gateway.shared.session(contact: String(place.dropFirst(3)), conversation: conversationID)
        case "side":
            if let s = crew.sessions.first(where: { $0.conversationID == conversationID && !$0.isMain }) { return s }
            let s = crew.subtaskSession(for: agent)
            s.open(conversationID)
            guard s.conversationID == conversationID else { crew.dropSubtask(s); return nil }
            s.inheritsDryRun = dry
            return s
        default: return GroupChats.shared.room(place).flatMap { GroupChats.shared.session($0, agentID) }
        }
    }
}

/// Answers somebody is waiting for: from a helper, from a teammate, or from the agents whose part comes first. They are kept on
/// disk from the moment they are asked for until the answer is saved in the conversation it belongs to, so a restart in between
/// ends in one note saying so and not in silence.
struct Expected: Codable, Equatable {
    var id: String
    var kind: String             // helper, reply or part
    var seat: Seat               // who hears of it
    var from: String             // who it comes from: a helper's name, a teammate's id, or the names of those who go first
    var asked: String
    var own: String = ""         // the helper's own conversation
    var answer: String = ""      // the answer, when it is there but not handed over yet
    var at = Date()
}

extension Expected: Kept {
    static var blank: Self { .init(id: "", kind: "", seat: Seat(agentID: "", conversationID: ""), from: "", asked: "") }
    static var needs: [String] { ["id", "kind", "seat"] }
}

@MainActor
final class Expectations {
    static let shared = Expectations()

    private(set) var open: [Expected] = []
    /// Those that were already open when the app started.
    private var before: Set<String> = []
    private var loaded = false
    private var file: URL { Brand.dataDir.appendingPathComponent("expected.json") }

    func load() {
        guard !loaded else { return }
        loaded = true
        open = SafeStore.list(file)
        before = Set(open.map(\.id))
    }

    /// Reads the file again, as after a restart (tests).
    func reload() { loaded = false; load() }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        SafeStore.write(try? enc.encode(open), to: file)
    }

    func add(_ e: Expected) { load(); before.remove(e.id); open.removeAll { $0.id == e.id }; open.append(e); save() }

    /// The answer is there; until it is saved where it belongs, it is kept here.
    func answered(_ id: String, _ text: String) {
        load()
        guard let i = open.firstIndex(where: { $0.id == id }) else { return }
        open[i].answer = String(text.prefix(30_000)); save()
    }

    func settle(_ id: String) { settle { $0.id == id } }

    func settle(where done: (Expected) -> Bool) {
        load()
        guard open.contains(where: done) else { return }
        open.removeAll(where: done); save()
    }

    static func replyID(from agentID: String, to s: Seat) -> String { "\(agentID)>\(s.agentID)" }

    /// Called once at launch, after interrupted runs were picked up. Everything still open is from before: what has an answer is
    /// handed over, and whoever waits for the rest is told, once, that it was cut off. Returns the conversations of those helpers.
    @discardableResult
    func settleAfterRestart() -> Set<String> {
        load()
        let old = open.filter { before.contains($0.id) }, crew = Crew.shared
        before = []
        for e in old {
            // A teammate whose own work was picked up again answers after all.
            if e.kind == "reply", e.answer.isEmpty, let s = crew.mainSession(of: e.from), s.isBusy {
                CrewLink.shared.expectReply(from: e.from, to: e.seat, asked: e.asked); continue
            }
            guard !e.seat.cutShort, let s = e.seat.session() else { settle(e.id); continue }
            let id = e.id, name = e.kind == "reply" ? crew.agents.first { $0.id == e.from }?.name ?? e.from : e.from
            let done = { Expectations.shared.settle(id) }
            let asked = e.asked.trimmingCharacters(in: .whitespacesAndNewlines)
            if e.kind == "part" {
                // The user gave out these parts, so it is theirs to say whether this one still starts.
                s.leave("<cut_off>\nSquadDive restarted while you were waiting for \(name) before starting on this: \(asked.prefix(4000))\nYou have not started. The user has been told and will say if they still want it.\n</cut_off>",
                        shown: "SquadDive restarted while I was waiting for \(name), so I haven’t started on “\(Self.short(asked))”. Say go ahead if you still want it.",
                        conversationID: e.seat.conversationID, saved: done)
                continue
            }
            let text = !e.answer.isEmpty ? e.answer : """
            <cut_off from="\(name)">
            SquadDive restarted before \(name) finished, so \(e.kind == "reply" ? "no reply" : "no result") will come. They were asked:
            \(asked.prefix(4000).description.ifEmpty("(not recorded)"))
            Some of it may have been done. Check before asking again, and don't have finished work repeated.
            </cut_off>
            """
            let shown = e.answer.isEmpty ? "\(name) was cut off by a restart" : "\(name) reported back"
            // A group shows what was going as stopped, so its members aren't set to work again either.
            if Settings.shared.resumeInterrupted, !e.answer.isEmpty || s.groupID == nil { s.deliver(text, display: shown, conversationID: e.seat.conversationID, saved: done) }
            else { s.leave(text, shown: shown + ".", conversationID: e.seat.conversationID, saved: done) }
        }
        return Set(old.map(\.own).filter { !$0.isEmpty })
    }

    private static func short(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ")
        return t.count > 120 ? t.prefix(119) + "…" : t
    }
}
