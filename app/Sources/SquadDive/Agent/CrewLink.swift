import Foundation

/// Lets crew members working at the same time see each other and work together: a live board of what each one
/// is doing and has just finished, messages from one agent to another (answered by the receiver's final reply),
/// and a note when two agents are working in the same app.
@MainActor
final class CrewLink {
    static let shared = CrewLink()

    struct Entry {
        let key: String
        let agentID: String
        var name: String
        var task = ""
        var working = false
        var ok = true
        var started = Date()
        var updated = Date()
        var now = ""
        var result = ""
        var apps: [String: Date] = [:]
    }

    /// By `key(_:)`: one per agent for its main session, and one per piece of work handed to a member.
    private(set) var entries: [String: Entry] = [:]
    /// Agent id → who should hear that agent's reply when its current run ends (with the conversation to report into).
    private var replyTo: [String: [Seat]] = [:]
    /// Agent id → the agent it is blocked waiting on (a crew `tell` with wait).
    private var waitingOn: [String: String] = [:]
    /// Recent wakes caused by crew replies, per agent (a guard against two agents waking each other forever).
    private var wakes: [String: [Date]] = [:]

    /// An agent's main session and the pieces of work handed to it are on the board; group seats and channel threads aren't.
    func tracks(_ s: AgentSession) -> Bool { s.isSubtask || Crew.shared.mainSession(of: s.agent.id) === s }

    static func key(_ s: AgentSession) -> String { s.isSubtask ? "\(s.agent.id)#\(ObjectIdentifier(s).hashValue)" : s.agent.id }

    /// Agents told to start once others are done: agent id → its part, and who it waits for.
    var waits: [String: (task: String, after: String)] = [:]

    // MARK: Feed

    func began(_ s: AgentSession, task: String) {
        guard tracks(s) else { return }
        entries = entries.filter { !$0.key.contains("#") || $0.value.working || Date().timeIntervalSince($0.value.updated) < 900 }
        let key = Self.key(s)
        var e = entries[key] ?? Entry(key: key, agentID: s.agent.id, name: s.agent.name)
        e.name = s.agent.name
        e.task = Self.clip(task, 160); e.working = true; e.started = Date(); e.updated = Date(); e.now = ""
        entries[key] = e
    }

    func step(_ s: AgentSession, _ title: String) {
        let key = Self.key(s)
        guard entries[key]?.working == true, tracks(s) else { return }
        entries[key]?.now = Self.clip(title, 90)
        entries[key]?.updated = Date()
    }

    func ended(_ s: AgentSession, ok: Bool) {
        guard tracks(s), var e = entries[Self.key(s)], e.working else { return }
        e.working = false; e.ok = ok; e.updated = Date(); e.now = ""
        e.result = Self.clip(s.finalText, 600)
        entries[Self.key(s)] = e
        // A handed-over piece reports to whoever handed it over; messages to the agent are answered by its main session.
        if s.isSubtask { return }
        let listeners = replyTo.removeValue(forKey: s.agent.id) ?? []
        for l in listeners {
            let id = Expectations.replyID(from: s.agent.id, to: l), settled = { Expectations.shared.settle(id) }
            guard let to = l.place == "chat" ? Crew.shared.mainSession(of: l.agentID) : l.session() else { settled(); continue }
            // A sender blocked waiting for this reply gets it as its tool result instead.
            if waitingOn[l.agentID] == s.agent.id { settled(); continue }
            let text = "<crew_update from=\"\(s.agent.name)\" status=\"\(ok ? "done" : "stopped")\">\n\(s.finalText.prefix(8000))\n</crew_update>"
            Expectations.shared.answered(id, text)
            if s.stopped || to.stopped, !to.isBusy {
                // A Stop gets nobody going again.
                to.leave(text, shown: "\(s.agent.name) \(s.stopped ? "was stopped" : "replied. I’ll read it when you next write to me").", conversationID: l.conversationID, saved: settled)
            } else if to.isBusy || mayWake(l.agentID) {
                to.deliver(text, display: "\(s.agent.name) replied", conversationID: l.conversationID, saved: settled)
            } else {
                // Woken too often lately, perhaps by two agents answering each other: this waits for its next turn.
                to.leave(text, shown: "\(s.agent.name) replied. I’ll read it when you next write to me.", conversationID: l.conversationID, saved: settled)
            }
        }
    }

    /// An agent was stopped, and so is every member that works on nothing but what this one asked for.
    func stopped(_ s: AgentSession) {
        for (id, listeners) in replyTo where !listeners.isEmpty && listeners.allSatisfy({ $0.agentID == s.agent.id && $0.conversationID == s.conversationID }) {
            guard let m = Crew.shared.mainSession(of: id), m.isBusy, m.origin == "Crew", m.askedAt == .distantPast else { continue }
            m.cancel()
        }
    }

    /// Records that an agent acted in an app (nil = on the screen) and names others who did in the last moments.
    func acted(_ me: String, app: String?) -> [String] {
        let key = app?.lowercased() ?? "the screen"
        entries[me]?.apps[key] = Date()
        return entries.values.filter { $0.key != me && $0.working && ($0.apps[key].map { Date().timeIntervalSince($0) < 20 } ?? false) }
            .map(\.name).sorted()
    }

    /// One line about the last thing an agent finished, e.g. "Tidy Downloads · 12 min ago"; nil when it hasn't done anything yet.
    func lastDone(_ agentID: String) -> String? {
        guard let e = entries[agentID], !e.working, !e.task.isEmpty else { return nil }
        return "\(e.task.prefix(40)) · \(Self.ago(e.updated)) ago"
    }

    /// Whether a crew member this agent messaged hasn't replied yet.
    func awaitingReplies(for agentID: String) -> Bool {
        replyTo.contains { target, listeners in
            listeners.contains { $0.agentID == agentID } && (Crew.shared.mainSession(of: target)?.isBusy ?? false)
        }
    }

    /// The user or another agent expects to hear back from `agentID` when its current or next run ends.
    func expectReply(from agentID: String, to listener: AgentSession, asked: String = "") {
        guard let seat = Seat(listener) else { return }
        expectReply(from: agentID, to: seat, asked: asked.ifEmpty(entries[agentID]?.task ?? ""))
    }

    func expectReply(from agentID: String, to seat: Seat, asked: String) {
        guard seat.agentID != agentID else { return }
        if replyTo[agentID]?.contains(where: { $0.agentID == seat.agentID }) != true { replyTo[agentID, default: []].append(seat) }
        let id = Expectations.replyID(from: agentID, to: seat), before = Expectations.shared.open.first { $0.id == id }?.asked ?? ""
        Expectations.shared.add(Expected(id: id, kind: "reply", seat: replyTo[agentID]?.first { $0.agentID == seat.agentID } ?? seat, from: agentID,
                                         asked: before.isEmpty || before == asked ? asked : before + "\n" + asked))
    }

    /// An agent that left the crew expects nothing and holds nobody up.
    func forget(_ agentID: String) {
        replyTo[agentID] = nil
        for k in replyTo.keys { replyTo[k]?.removeAll { $0.agentID == agentID } }
        entries = entries.filter { $0.value.agentID != agentID }
        waitingOn[agentID] = nil; waits[agentID] = nil; wakes[agentID] = nil
    }

    private func mayWake(_ agentID: String) -> Bool {
        let recent = (wakes[agentID] ?? []).filter { Date().timeIntervalSince($0) < 300 }
        guard recent.count < 4 else { wakes[agentID] = recent; return false }
        wakes[agentID] = recent + [Date()]
        return true
    }

    // MARK: Read

    /// What the rest of the crew is doing, for an agent's context; nil when nobody else is active.
    func board(for me: String, canMessage: Bool = true) -> String? {
        let lines = lines(excluding: me)
        guard !lines.isEmpty else { return nil }
        return (["<crew_now>", "What the rest of the crew is doing\(canMessage ? " (message them with the crew tool)" : ""):"] + lines + ["</crew_now>"])
            .joined(separator: "\n")
    }

    private func lines(excluding me: String?) -> [String] {
        waits.filter { $0.key != me }.sorted { $0.key < $1.key }.compactMap { id, w in
            Crew.shared.agents.first { $0.id == id }.map { "- \($0.name): starts on “\(Self.clip(w.task, 160))” when \(w.after) is done" }
        } +
        entries.values
            .filter { $0.key != me && ($0.working || Date().timeIntervalSince($0.updated) < 900) }
            .sorted { $0.updated > $1.updated }
            .prefix(6)
            .map { e in
                let apps = e.apps.filter { Date().timeIntervalSince($0.value) < 60 }.keys.sorted()
                var l = "- \(e.name)\(e.key == e.agentID ? "" : " (on a piece handed to them)"): "
                if e.working {
                    l += "working \(Self.ago(e.started)) on “\(e.task)”"
                    if !e.now.isEmpty { l += " · now: \(e.now)" }
                    if !apps.isEmpty { l += " · in \(apps.joined(separator: ", "))" }
                } else {
                    l += "\(e.ok ? "finished" : "stopped") \(Self.ago(e.updated)) ago “\(e.task)”"
                    if !e.result.isEmpty { l += " → \(e.result.replacingOccurrences(of: "\n", with: " ").prefix(300))" }
                }
                return l
            }
    }

    // MARK: Tool

    static func definition(for ctx: ToolContext) -> [String: Any]? {
        guard !ctx.isSubtask, ctx.session?.groupID == nil else { return nil }
        let others = Crew.shared.agents.filter { $0.id != ctx.agent.id && !$0.id.hasPrefix("plugin-") }.map(\.name)
        guard !others.isEmpty else { return nil }
        return Tools.tool("crew",
            "Work with the other crew members, who may be busy on their own tasks at the same time. status: what each is working on right now, which apps they are in, and their latest results. tell: send one of them a message in their own ongoing session, where they have their own memory and skills; it joins what they are doing, or starts them on it if they are free. Their final reply comes back to you as a <crew_update> (waking you if you have finished); when you need their answer before you can go on, set wait=true to get it as this tool's result instead.",
            ["action": ["type": "string", "enum": ["status", "tell"]],
             "agent": ["type": "string", "enum": others],
             "message": ["type": "string", "description": "complete on its own: they don't see your conversation"],
             "wait": ["type": "boolean"],
             "timeout_seconds": ["type": "integer", "description": "with wait, default 120"]],
            required: ["action"])
    }

    func run(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        let me = ctx.agent
        switch input["action"] as? String ?? "status" {
        case "tell":
            guard let name = input["agent"] as? String, let a = Crew.shared.agent(named: name), a.id != me.id else {
                return Tools.Outcome(content: "Name another crew member in agent.", isError: true, summary: "Crew · no such member")
            }
            let message = (input["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return Tools.Outcome(content: "message is empty.", isError: true, summary: "Crew · empty message") }
            guard let from = ctx.session else { return Tools.Outcome(content: "No session to reply to.", isError: true, summary: "Crew") }
            let s = Crew.shared.session(for: a)
            var wait = input["wait"] as? Bool ?? false
            var note = ""
            // Two agents each blocked on the other would sit until both time out.
            if wait, waitingOn[a.id] == me.id {
                wait = false
                note = " \(a.name) is waiting on you, so this didn't block; answer what they asked first."
            }
            let text = "<crew_message from=\"\(me.name)\">\n\(message)\n</crew_message>"
            let wasBusy = s.isBusy
            expectReply(from: a.id, to: from, asked: message)
            if wasBusy {
                s.deliver(text, display: "Message from \(me.name)", conversationID: s.conversationID)
            } else {
                s.run(text, context: Self.messageContext(from: me.name), origin: "Crew", keepThread: true,
                      display: "\(me.name): \(message)", from: me.id)
            }
            guard wait else {
                let what = wasBusy ? "It joins what \(a.name) is working on" : "\(a.name) has started on it"
                return Tools.Outcome(content: "Sent. \(what); their reply will come back to you as a <crew_update>.\(note)",
                                     isError: false, summary: "Crew · told \(a.name)")
            }
            waitingOn[me.id] = a.id
            defer { waitingOn[me.id] = nil }
            let timeout = TimeInterval(min(max(input["timeout_seconds"] as? Int ?? 120, 5), 900))
            let deadline = Date().addingTimeInterval(timeout)
            // A busy receiver handles the message within its current run, so its next finish carries the reply.
            try? await Task.sleep(nanoseconds: 150_000_000)
            while s.isBusy, Date() < deadline, !Task.isCancelled { try? await Task.sleep(nanoseconds: 300_000_000) }
            if s.isBusy {
                return Tools.Outcome(content: "\(a.name) is still working after \(Int(timeout)) s; their reply will come back to you as a <crew_update>.",
                                     isError: false, summary: "Crew · \(a.name) still working")
            }
            replyTo[a.id]?.removeAll { $0.agentID == me.id }
            Expectations.shared.settle { $0.kind == "reply" && $0.from == a.id && $0.seat.agentID == me.id }
            return Tools.Outcome(content: "<crew_reply from=\"\(a.name)\">\n\(s.finalText.prefix(20_000))\n</crew_reply>",
                                 isError: false, summary: "Crew · \(a.name) replied")
        default:
            let l = lines(excluding: me.id)
            return Tools.Outcome(content: l.isEmpty ? "Nobody else in the crew is working or has finished anything in the last 15 minutes." : l.joined(separator: "\n"),
                                 isError: false, summary: "Crew · status")
        }
    }

    static func messageContext(from name: String) -> String {
        "\(name), a fellow crew member, sent you this. Do it in your own session; your final reply goes back to \(name), so make it the complete answer or result they need."
    }

    // MARK: Helpers

    private static func clip(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }

    private static func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min" : "\(s / 3600) h"
    }
}
