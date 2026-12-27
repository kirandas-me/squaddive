import Foundation
import Testing
@testable import SquadDive

/// What a restart cut off goes on in the talk it belongs to, and what comes back later finds that talk too.
extension EngineTests {
    /// A run as a restart leaves it: its conversation on disk with the request last, and no session that has it.
    private func leftBehind(_ s: AgentSession, _ text: String, _ model: StandInModel) async throws -> RunLedger.Entry {
        model.delay = 5
        start(s, text)
        #expect(await until { !model.requests.isEmpty })
        let e = try #require(RunLedger.shared.entries.first { $0.conversationID == s.conversationID })
        s.cancel()
        model.delay = 0.02; model.forget()
        ConversationStore.shared.flush()
        return e
    }

    @Test func aRunCutOffInAGroupGoesOnThere() async throws {
        try await with { model, s in
            model.delay = 5
            let g = GroupChats.shared.start(members: [s.agent], target: nil, request: nil)
            defer { GroupChats.shared.delete(g) }
            let seat = try #require(GroupChats.shared.session(g, s.agent.id))
            let e = try await leftBehind(seat, "Count the invoices", model)
            #expect(e.place == g.id)
            #expect(RunLedger.shared.resume([e]).first === seat && !s.isBusy)
            #expect(await until { seat.phase == .done && g.messages.last?.kind == .reply })
            #expect(model.requests.first?.all.contains("Count the invoices") == true && !RunLedger.shared.entries.contains { $0.conversationID == e.conversationID })
        }
    }

    @Test func aRunCutOffOnThePhoneAnswersThere() async throws {
        try await with { model, s in
            let g = Gateway.shared
            g.approve(PairingRequest(channel: "nowhere", handle: "7", name: "Sam", code: "", text: ""), owner: true)
            var c = try #require(g.contact("nowhere", "7"))
            defer { g.remove(c) }
            c.agentID = s.agent.id; g.update(c)
            let before = g.session(for: c)
            let e = try await leftBehind(before, "Is the shop open?", model)
            #expect(e.place == "to:nowhere:7")
            g.update(c)   // forgets the session, as a restart does
            let after = try #require(RunLedger.shared.resume([e]).first)
            #expect(after !== before && after.isChannel && after.conversationID == e.conversationID && !s.isBusy)
            // Nothing can be sent there, so it says so instead of keeping the answer to itself.
            #expect(await until { after.showsNotice })
            #expect(after.finalText.contains("Couldn't send the answer to Sam"))
            // A follow-up to that talk comes back to it as well.
            let seat = try #require(Seat(after))
            #expect(seat.place == "to:nowhere:7" && seat.session() === after)
        }
    }

    @Test func theSecondRunOfAnAgentWaitsForTheFirst() async throws {
        try await with { model, s in
            let e = try await leftBehind(s, "Sort the photos", model)
            model.delay = 0.3
            start(s, "What's the time?", keepThread: false)
            s.steer("And the date")
            var other = e; other.id = "u-other"; other.conversationID = "c-gone"
            #expect(RunLedger.shared.resume([other]).first === s)
            // Its conversation isn't there, so it ends quietly once its turn comes.
            #expect(RunLedger.shared.entries.contains { $0.id == "u-other" })
            #expect(await until { !RunLedger.shared.entries.contains { $0.id == "u-other" } })
            #expect(await until { !s.isBusy })
        }
    }

    @Test func aTaskGoesOnInItsConversation() async throws {
        try await with { model, s in
            let side = Crew.shared.subtaskSession(for: s.agent)
            model.delay = 5
            start(side, "Task: count the blue folders")
            #expect(await until { !model.requests.isEmpty })
            side.cancel(); ConversationStore.shared.flush()
            model.delay = 0.02; model.forget()
            var t = TaskItem(title: "Count the blue folders", agentID: s.agent.id)
            t.thread = side.conversationID
            TaskBoard.shared.add(t)
            defer { TaskBoard.shared.remove(t.id) }
            #expect(TaskBoard.shared.run(t.id, resumed: true) == nil)
            #expect(await until { TaskBoard.shared.task(t.id)?.status == .done })
            let sent = try #require(model.requests.first).all
            #expect(sent.contains("do not start over") && sent.contains("Task: count the blue folders"))
            #expect(TaskBoard.shared.task(t.id)?.thread == nil && TaskBoard.shared.task(t.id)?.resumes == nil)
        }
    }

    @Test func aTaskThatDoesNotGoOnNeverStartsOverByItself() throws {
        let now = Date()
        var once = TaskItem(title: "Pay the bill", agentID: "maya"); once.status = .running; once.runAt = now.addingTimeInterval(-60); once.nextRun = once.runAt
        #expect(TaskBoard.cutOff(once, seen: now, resume: true, now: now) == nil)
        for t in [TaskBoard.cutOff(once, seen: now, resume: false, now: now), TaskBoard.cutOff(once, seen: now.addingTimeInterval(-7 * 3600), resume: true, now: now)] {
            let t = try #require(t)
            #expect(t.status == .failed && t.nextRun == nil && t.runAt == nil && t.lastResult?.contains("before this was finished") == true)
        }
        var often = once; often.recurrence = .init(everyMinutes: 60); often.resumes = 2
        let t = try #require(TaskBoard.cutOff(often, seen: now, resume: true, now: now))
        #expect(t.status == .scheduled && t.nextRun == now.addingTimeInterval(3600) && t.resumes == nil)
    }

    // MARK: Waiting

    @Test func helpersThatAreWaitedForReportOnce() async throws {
        try await with { model, s in
            start(s, "Hello")
            #expect(await until { s.phase == .done })
            model.delay = 0.2
            let hub = SubagentHub.shared
            let kids = ["part one", "part two"].map { hub.start(name: "helper", session: Crew.shared.subtaskSession(for: s.agent), brief: $0, parent: s) }
            let w = Waiters.shared.add(kind: "subagents", target: "all", condition: "", session: s, timeout: 60)
            #expect(await until { kids.allSatisfy(\.delivered) && s.phase == .done && !Waiters.shared.active.contains { $0.id == w.id } })
            try await Task.sleep(nanoseconds: 300_000_000)
            let woken = model.requests.filter { $0.user.contains("<subagent_result") }
            #expect(woken.count == 1 && kids.allSatisfy { woken.first?.user.contains("<subagent_result id=\"\($0.id)\"") == true })
            // Nothing is left, so another wait has nothing to say, and wakes nobody.
            let again = Waiters.shared.add(kind: "subagents", target: "all", condition: "", session: s, timeout: 60)
            #expect(await until { !Waiters.shared.active.contains { $0.id == again.id } })
            #expect(!s.isBusy)
            // A wait that is called off leaves the result to report by itself.
            let kid = hub.start(name: "helper", session: Crew.shared.subtaskSession(for: s.agent), brief: "part one", parent: s)
            let off = Waiters.shared.add(kind: "subagents", target: kid.id, condition: "", session: s, timeout: 60)
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(Waiters.shared.cancel(off.id))
            #expect(await until { kid.delivered && s.phase == .done })
        }
    }

    @Test func timesAreTheMacsOwn() throws {
        let cal = Calendar.current
        let now = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 14, minute: 0)))
        func at(_ s: String) -> DateComponents? { Waiters.timeTarget(s, now: now).map { cal.dateComponents([.day, .hour, .minute], from: $0) } }
        #expect(at("90") == DateComponents(day: 27, hour: 14, minute: 1))
        #expect(at("5pm") == DateComponents(day: 27, hour: 17, minute: 0) && at("5:30 pm") == DateComponents(day: 27, hour: 17, minute: 30))
        #expect(at("2026-12-28T09:15") == DateComponents(day: 28, hour: 9, minute: 15) && at("2026-12-28 09:15:00") == DateComponents(day: 28, hour: 9, minute: 15))
        #expect(at("13:30") == DateComponents(day: 28, hour: 13, minute: 30))
        #expect(Waiters.timeTarget("2026-12-28T09:15:00Z") == ISO8601DateFormatter().date(from: "2026-12-28T09:15:00Z"))
        for s in ["", "whenever", "2026-12-28T27:99", "soon:00"] { #expect(Waiters.timeTarget(s, now: now) == nil, "\(s)") }
    }

    // MARK: Memory

    @Test func whatMemoryCouldNotSaveIsTriedAgain() async throws {
        try await with { model, s in
            let d = UserDefaults.standard, mem = MemoryStore.shared
            d.set("custom/stand-in", forKey: "extractModel"); defer { d.removeObject(forKey: "extractModel") }
            // What other tests left goes first.
            let nothing = #"{"entities":[],"relations":[],"ended":[]}"#
            model.reply = { $0.contains("Extract durable") ? nothing : nil }
            while !mem.pendingTurns.isEmpty { _ = await mem.extractPending() }
            model.reply = { $0.contains("Extract durable") ? "Sorry, no idea." : nil }
            mem.queueExtraction(agent: s.agent, text: "User: Priya moved to Pune.")
            let mine = { mem.pendingTurns.filter { $0.text.contains("Priya moved") } }
            #expect(mine().count == 1)
            _ = await mem.extractPending()
            #expect(mine().map(\.tries) == [1])
            // Out of reach doesn't count against it.
            model.fails = (20, 400, "no")
            _ = await mem.extractPending()
            #expect(mine().map(\.tries) == [1])
            model.fails = (0, 500, "")
            model.reply = { $0.contains("Extract durable") ? nothing : nil }
            _ = await mem.extractPending()
            #expect(mine().isEmpty)
        }
        #expect(MemoryStore.pause(after: 1) == 600 && MemoryStore.pause(after: 2) == 1200 && MemoryStore.pause(after: 50) == 6 * 3600)
    }

    @Test func memoryStopsAtTheBudget() async throws {
        try await with { model, s in
            let spend = Spend.shared, was = (spend.dailyBudget, spend.hardStop)
            defer { spend.dailyBudget = was.0; spend.hardStop = was.1 }
            spend.record(["usage": ["input_tokens": 1, "output_tokens": 1, "cost_usd": 0.02]], model: "custom/stand-in", agentID: "test")
            spend.dailyBudget = 0.01; spend.hardStop = true
            MemoryStore.shared.queueExtraction(agent: s.agent, text: "User: Sam likes tea.")
            #expect(await MemoryStore.shared.extractPending().contains("budget"))
            #expect(MemoryStore.shared.pendingTurns.contains { $0.text.contains("Sam likes tea") })
            #expect(await MemoryStore.shared.dream().contains("budget"))
            #expect(model.requests.isEmpty)
        }
    }

    // MARK: Goals

    @Test func aGoalNobodyCheckedSaysSo() {
        #expect(AgentSession.verdict(#"{"verdict":"done","missing":""}"#) == .done && AgentSession.unverified(.done) == nil)
        #expect(AgentSession.verdict(#"{"verdict":"continue","missing":"the file"}"#) == .missing("the file"))
        for s in ["", "It looks done.", "{}", #"{"verdict":"maybe"}"#] {
            guard case .unchecked = AgentSession.verdict(s) else { Issue.record("\(s)"); continue }
            #expect(AgentSession.unverified(AgentSession.verdict(s))?.hasPrefix("Not verified") == true)
        }
    }

    // MARK: Long chats with OpenAI

    @Test func aLongChatIsCutWithoutTearingPairsApart() {
        let big = String(repeating: "x", count: 4000)
        func user(_ s: String) -> [String: Any] { ["role": "user", "content": [["type": "input_text", "text": s]]] }
        func step(_ n: Int, _ out: String) -> [[String: Any]] {
            [["type": "reasoning", "id": "r\(n)", "encrypted_content": "e"], ["type": "function_call", "call_id": "c\(n)", "name": "bash", "arguments": big],
             ["type": "function_call_output", "call_id": "c\(n)", "output": out]]
        }
        let said: [String: Any] = ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "ok"]]]
        let items = [user("Summary of the earlier conversation:\nold")] + [user("first")] + (0..<6).flatMap { step($0, big) } + [said, user("second")] + (6..<14).flatMap { step($0, big) }
        func whole(_ m: [[String: Any]]) -> Bool {
            let calls = m.filter { $0["type"] as? String == "function_call" }.compactMap { $0["call_id"] as? String }
            let outs = m.filter { $0["type"] as? String == "function_call_output" }.compactMap { $0["call_id"] as? String }
            return calls == outs && m.filter { $0["type"] as? String == "reasoning" }.count == calls.count
        }
        let all = CompatibleClient.tokens(items)
        #expect(OpenAIClient.shorten(items, to: all).count == items.count)
        var last = all
        for part in [0.7, 0.4, 0.15] {
            let m = OpenAIClient.shorten(items, to: Int(Double(all) * part)), n = CompatibleClient.tokens(m), text = "\(m)"
            #expect(whole(m) && n <= Int(Double(all) * part) && n < last, "\(part): \(n) of \(all)")
            #expect(text.contains("earlier conversation") && text.contains("second") && (m.last?["call_id"] as? String) == "c13")
            last = n
        }
        #expect(OpenAIClient.isTooLong("Your input exceeds the context window of this model.") && OpenAIClient.isTooLong("context_length_exceeded: x") && !OpenAIClient.isTooLong("Invalid 'include'"))
    }
}
