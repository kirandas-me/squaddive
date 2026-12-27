import Foundation

extension RunLedger.Entry: Kept {
    static var blank: Self { .init(id: "", agentID: "", conversationID: "", command: "", origin: "", startedAt: Date(), updatedAt: .distantPast) }
    static var needs: [String] { ["id", "agentID", "conversationID", "command"] }
}

/// Records every agent run that is in progress, so work interrupted by a crash, a quit or a reboot can resume on
/// the next launch. An entry is written when a run starts and removed when it finishes or the user stops it; whatever
/// is still listed at launch was interrupted. (Board tasks are tracked by their own status; see TaskBoard.start.)
@MainActor
final class RunLedger {
    static let shared = RunLedger()

    struct Entry: Codable, Equatable {
        var id: String               // the run's undo group id
        var agentID: String
        var conversationID: String
        var command: String
        var goalObjective: String?
        var origin: String
        var startedAt: Date
        var updatedAt: Date
        var resumes = 0              // how many times it was already resumed (resume at most twice)
        var dryRun: Bool?            // it was a dry run, and stays one when it resumes
        var place: String?           // where the talk is, as in `Seat`; nil in the agent's own chat
        var sent: [Sent]?            // what went out since the agent last got its results (see SendOnce)
    }

    /// Interrupted runs older than this are not resumed (the world has moved on).
    static let maxAge: TimeInterval = 6 * 3600

    private(set) var entries: [Entry] = []
    private var file: URL { Brand.dataDir.appendingPathComponent("runs.json") }
    private var loaded = false

    private func load() {
        guard !loaded else { return }
        loaded = true
        entries = SafeStore.list(file)
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        SafeStore.write(try? enc.encode(entries), to: file)
    }

    func begin(_ e: Entry) {
        load()
        entries.removeAll { $0.id == e.id || $0.conversationID == e.conversationID }
        entries.append(e)
        save()
    }

    func touch(_ id: String) {
        load()
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].updatedAt = Date()
        save()
    }

    /// The user made it a goal while it ran.
    func goal(_ id: String, _ objective: String) {
        load()
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].goalObjective = objective
        save()
    }

    func sent(_ id: String, _ s: Sent) {
        load()
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].sent = (entries[i].sent ?? []) + [s]
        save()
    }

    func unsent(_ id: String, _ gone: (Sent) -> Bool) {
        load()
        guard let i = entries.firstIndex(where: { $0.id == id }), let s = entries[i].sent, s.contains(where: gone) else { return }
        let left = s.filter { !gone($0) }
        entries[i].sent = left.isEmpty ? nil : left
        save()
    }

    func end(_ id: String) {
        load()
        guard entries.contains(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        save()
    }

    /// Called once at launch: returns the interrupted runs worth resuming and clears the ledger.
    func takeInterrupted() -> [Entry] {
        load()
        let now = Date()
        let fresh = entries.filter { now.timeIntervalSince($0.updatedAt) < Self.maxAge && $0.resumes < 2 }
        entries = []
        save()
        return fresh
    }

    /// Takes interrupted runs up again, each in the talk it was in. One whose agent is busy there waits its turn, and stays listed
    /// until it starts. Returns the sessions they go on in.
    @discardableResult
    func resume(_ list: [Entry]) -> [AgentSession] {
        list.compactMap { e in
            guard let s = Seat(agentID: e.agentID.hasPrefix("guest-") ? String(e.agentID.dropFirst(6)) : e.agentID, conversationID: e.conversationID, place: e.place ?? "chat").session() else { return nil }
            begin(e)
            takeUp(e, in: s)
            return s
        }
    }

    private func takeUp(_ e: Entry, in s: AgentSession) {
        // Not listed any more: the user went on with that talk themselves.
        guard entries.contains(where: { $0.id == e.id }) else { return }
        if s.isBusy { Task { _ = await s.outcome(); self.takeUp(e, in: s) }; return }
        guard s.resume(e) else { end(e.id); return }
        GroupChats.shared.room(for: s)?.goOn(e.agentID)
        if s.isChannel { Task { await Gateway.shared.pass(await s.outcome(), from: s) } }
    }

    func holds(command: String) -> Bool { load(); return entries.contains { $0.command == command } }

    /// What an interrupted run is told when it resumes (wording after OpenClaw's restart-recovery prompt).
    static func resumeNote(for e: Entry, at: Date = Date()) -> String {
        let when = e.updatedAt.formatted(date: .omitted, time: .shortened)
        var s = "SquadDive restarted while you were working on this (last activity \(when)). Resume the unfinished work from where it stopped — " +
                "do not start over or replay steps that already completed. Actions that were in flight at the restart may or may not have " +
                "happened: check their effects before doing them again, and report anything you can't confirm instead of blindly retrying."
        if let sent = e.sent, !sent.isEmpty {
            s += "\n\nJust before the restart you or a helper:\n" + sent.map { "- \($0.what) (\($0.at.formatted(date: .omitted, time: .shortened)))" }.joined(separator: "\n") +
                 "\nLook whether that went through, and don't do it a second time if it did."
        }
        if let g = e.goalObjective { s += "\n\n<goal>\n\(g)\n</goal>\nKeep working until the goal is achieved and verified, then call complete_goal." }
        else { s += "\n\nThe original request was:\n\(e.command)" }
        return s
    }
}
