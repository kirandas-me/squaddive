import Foundation
import Testing
@testable import SquadDive

/// Real sessions against a stand-in model on this Mac: what happens to words, approvals and waits when a run doesn't go as planned.
@Suite("Runs that don't go as planned", .serialized) @MainActor
struct EngineTests {
    init() { TestEnv.loadCrew() }

    /// An agent of its own on the stand-in model, gone again afterwards.
    func with(_ trust: TrustMode = .autonomous, _ body: (StandInModel, AgentSession) async throws -> Void) async throws {
        let model = StandInModel()
        model.delay = 0.02; model.toolTurns = 0
        try #require(await model.connect())
        defer { model.stop() }
        var a = AgentProfile(id: "e" + UUID().uuidString.prefix(6).lowercased(), name: "Tester", color: "", icon: "", role: "", model: "custom/stand-in", trust: trust.rawValue)
        a.isChief = false
        Crew.shared.save(a); Crew.shared.load()
        let s = Crew.shared.session(for: a)
        defer {
            s.cancel()
            try? FileManager.default.removeItem(at: Crew.shared.dir.appendingPathComponent(a.id))
            Crew.shared.load()
        }
        try await body(model, s)
    }

    func start(_ s: AgentSession, _ text: String, keepThread: Bool = true) {
        s.run(text, context: "test", keepThread: keepThread, moment: Task { ScreenMoment(world: "") })
    }

    func until(_ seconds: Double = 10, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(nanoseconds: 10_000_000) }
        return done()
    }

    // MARK: Words that arrive during a run

    @Test func historiesAreMendedForTheNextTurn() {
        let call: [String: Any] = ["type": "tool_use", "id": "t1", "name": "bash", "input": [String: Any]()]
        let asked: [String: Any] = ["role": "user", "content": [["type": "text", "text": "Go"]]]
        let out = AgentSession.settled([asked, ["role": "assistant", "content": [call]]], unread: ["<user_steer>\nblue\n</user_steer>"])
        let last = out.last?["content"] as? [[String: Any]] ?? []
        #expect(out.count == 3 && last.map { $0["type"] as? String } == ["tool_result", "text"] && last[0]["tool_use_id"] as? String == "t1")
        // Two turns by the user in a row become one, and an empty answer isn't sent back.
        #expect(AgentSession.settled([asked], unread: ["more"]).count == 1)
        let refused = AgentSession.settled([asked, ["role": "assistant", "content": [[String: Any]]()]], unread: [])
        #expect(refused.count == 2 && (refused[1]["content"] as? [[String: Any]])?.count == 1)
    }

    /// The model counts a finished answer as said, so the user has to get it even when something came in just then.
    @Test func anAnswerIsKeptWhenMoreComesInMeanwhile() async throws {
        try await with { model, s in
            model.delay = 0.3
            model.reply = { $0.contains("Maya's part") ? "Both parts are done, the summary is above." : "Two lines for Priya." }
            start(s, "Write two lines for Priya")
            #expect(await until { !model.requests.isEmpty })
            s.deliver("<team_message>Maya's part: no gaps.</team_message>", display: "Maya", conversationID: s.conversationID)
            #expect(await until { s.phase == .done })
            #expect(s.finalText == "Two lines for Priya.\n\nBoth parts are done, the summary is above.")
            #expect(s.transcript.last?.text == s.finalText && s.transcript.last?.steps.contains { $0.kind == "text" } == false)
            // The next run starts clean.
            model.delay = 0.02
            start(s, "Again")
            #expect(await until { s.phase == .done && s.finalText == "Two lines for Priya." })
        }
    }

    @Test func wordsAreKeptWhenTheRunIsStopped() async throws {
        try await with { model, s in
            model.toolTurns = 5; model.delay = 0.3
            start(s, "Sort the shelf")
            #expect(await until { !model.requests.isEmpty })
            s.steer("Only the red ones, on the shelf page", display: "Only the red ones")
            #expect(s.transcript.last?.text == "Only the red ones")
            s.deliver("<subagent_result>The list is ready.</subagent_result>", display: "Helper", conversationID: s.conversationID)
            s.cancel()
            #expect(s.phase == .failed && !s.hasPendingMessages)
            model.toolTurns = 0; model.forget()
            start(s, "Carry on")
            #expect(await until { s.phase == .done })
            let sent = try #require(model.requests.last).all
            for words in ["Sort the shelf", "Only the red ones, on the shelf page", "The list is ready.", "Carry on"] { #expect(sent.contains(words)) }
        }
    }

    @Test func wordsAreKeptWhenTheModelFails() async throws {
        try await with { model, s in
            model.delay = 0.3; model.fails = (1, 401, "no")
            start(s, "Sort the shelf")
            #expect(await until { !model.requests.isEmpty })
            s.steer("Only the red ones")
            #expect(await until { s.phase == .failed })
            start(s, "Carry on")
            #expect(await until { s.phase == .done })
            #expect(model.requests.last?.all.contains("Only the red ones") == true)
        }
    }

    // MARK: Approvals

    @Test func aMessageAnswersAnOpenApproval() async throws {
        try await with(.askFirst) { model, s in
            let file = TestEnv.dataDir.appendingPathComponent("keep-\(UUID().uuidString.prefix(6)).txt")
            try Data("x".utf8).write(to: file)
            let path = file.path
            model.toolTurns = 1
            model.tool = { _, _ in ("bash", ["command": "rm -rf '\(path)'"]) }
            start(s, "Tidy up")
            #expect(await until { s.phase == .awaitingApproval })
            // An agent has no say in it, and a plain yes is left to the button.
            s.steer("Leave it", byUser: false)
            s.steer("Yes")
            #expect(s.phase == .awaitingApproval && s.approval != nil)
            model.toolTurns = 0
            s.steer("No, keep that file and tell me its size")
            #expect(s.approval == nil)
            s.resolveApproval(true)   // too late
            #expect(await until { s.phase == .done })
            #expect(FileManager.default.fileExists(atPath: path))
            let sent = try #require(model.requests.last).all
            #expect(sent.contains("keep that file and tell me its size") && sent.contains("said something else instead"))
        }
    }

    // MARK: Waits, helpers and replies across a restart

    @Test func aTeammatesReplyIsKeptWhenItMayNotWakeAnyMore() async throws {
        try await with { model, s in
            let other = Crew.shared.create(name: "Pal\(UUID().uuidString.prefix(4))", role: "", color: "", icon: "", model: "custom/stand-in")
            defer { Crew.shared.remove(other.id) }
            let o = Crew.shared.session(for: other)
            start(s, "Hello")
            #expect(await until { s.phase == .done })
            for n in 0..<6 {
                CrewLink.shared.expectReply(from: other.id, to: s, asked: "Count to \(n)")
                model.reply = { $0.contains("Count \(n)") ? "answer-\(n)" : nil }
                start(o, "Count \(n)")
                #expect(await until { o.phase == .done && !s.isBusy })
            }
            // Four of them woke it; the other two are there when it is spoken to.
            #expect(model.requests.filter { $0.agent.contains("Tester") }.count == 5)
            start(s, "And?")
            #expect(await until { s.phase == .done })
            let sent = try #require(model.requests.last).all
            #expect((0..<6).allSatisfy { sent.contains("answer-\($0)") })
            #expect(await until { !Expectations.shared.open.contains { $0.seat.agentID == s.agent.id } })
        }
    }

    @Test func aWaitGoesOnAfterARestartAndFiresOnce() async throws {
        try await with { model, s in
            start(s, "Tell me when it's time")
            #expect(await until { s.phase == .done })
            let w = Waiters.shared.add(kind: "time", target: "1", condition: "", session: s, timeout: 60)
            let kept = try #require(Waiters.shared.saved.first { $0.id == w.id })
            #expect(kept.due != nil && kept.seat.conversationID == s.conversationID)
            Waiters.shared.reload()
            #expect(Waiters.shared.active.isEmpty && Waiters.shared.saved.contains { $0.id == w.id && $0.seat == kept.seat })
            Waiters.shared.rearm(); Waiters.shared.rearm()
            #expect(Waiters.shared.active.filter { $0.id == w.id }.count == 1)
            #expect(await until { model.requests.contains { $0.user.contains("wait_fired") } && s.phase == .done })
            #expect(await until { !Waiters.shared.saved.contains { $0.id == w.id } })
            Waiters.shared.reload(); Waiters.shared.rearm()
            #expect(!Waiters.shared.active.contains { $0.id == w.id })
            #expect(model.requests.filter { $0.user.contains(w.id) }.count == 1)
        }
    }

    @Test func aHelperThatWasCutOffIsReportedOnce() async throws {
        try await with { model, s in
            start(s, "Hello")
            #expect(await until { s.phase == .done })
            let seat = try #require(Seat(s))
            Expectations.shared.add(Expected(id: "sa-cut", kind: "helper", seat: seat, from: "scout", asked: "Find the blue folder"))
            Expectations.shared.add(Expected(id: "sa-told", kind: "helper", seat: seat, from: "clerk", asked: "Add it up", answer: "<subagent_result>It is 12.</subagent_result>"))
            Expectations.shared.reload()
            model.forget()
            Expectations.shared.settleAfterRestart()
            #expect(await until { s.phase == .done && !Expectations.shared.open.contains { $0.id.hasPrefix("sa-") } })
            // (The run is also gone over on the side, by nobody in particular, which can come later.)
            let sent = try #require(model.requests.last { $0.agent == "Tester" }).all
            #expect(sent.contains("Find the blue folder") && sent.contains("cut_off") && sent.contains("It is 12."))
            let n = model.requests.filter { $0.agent == "Tester" }.count
            Expectations.shared.reload(); Expectations.shared.settleAfterRestart()
            try await Task.sleep(nanoseconds: 200_000_000)
            #expect(model.requests.filter { $0.agent == "Tester" }.count == n)
        }
    }

    @Test func aPartThatNeverStartedIsLeftToTheUser() async throws {
        try await with { model, s in
            Expectations.shared.add(Expected(id: "part>\(s.agent.id)", kind: "part", seat: try #require(Seat(s)), from: "Maya", asked: "Send the invites"))
            Expectations.shared.reload(); Expectations.shared.settleAfterRestart()
            #expect(!s.isBusy && model.requests.isEmpty)
            #expect(s.transcript.last?.text.contains("Send the invites") == true)
        }
    }

    // MARK: One chat, across a restart

    /// The session an agent would have after the app was started again.
    private func relaunched(_ s: AgentSession) -> AgentSession {
        ConversationStore.shared.flush()
        let n = AgentSession(agent: s.agent)
        return n
    }

    @Test func aFollowUpAfterARestartKnowsWhatItIsAbout() async throws {
        try await with { model, s in
            model.reply = { _ in "The otter poem has nine lines." }
            start(s, "Write an otter poem")
            #expect(await until { s.phase == .done })
            // A short talk is opened again, from the bar as well as from the chat.
            for keep in [true, false] {
                let n = relaunched(s)
                start(n, "Make it shorter", keepThread: keep)
                #expect(await until { n.phase == .done })
                #expect(n.conversationID == s.conversationID)
                #expect(model.requests.last?.all.contains("nine lines") == true)
            }
            // A long one isn't sent again; its end is.
            start(s, "Read this: " + String(repeating: "blah ", count: 12_000))
            #expect(await until { s.phase == .done })
            model.reply = { _ in "Now it has four lines." }
            start(s, "Shorten the poem")
            #expect(await until { s.phase == .done })
            let n = relaunched(s)
            start(n, "Shorter still")
            #expect(await until { n.phase == .done })
            let sent = try #require(model.requests.last).all
            #expect(n.conversationID != s.conversationID && sent.contains("four lines") && sent.contains("Shorten the poem") && sent.count < 20_000)
        }
    }

    @Test func aNewConversationThatWasAskedForStartsEmpty() async throws {
        try await with { model, s in
            start(s, "My colour is teal")
            #expect(await until { s.phase == .done })
            s.reset()
            start(s, "Hello again")
            #expect(await until { s.phase == .done })
            #expect(model.requests.last?.all.contains("<earlier_conversation>") == false)
        }
    }

    // MARK: Limits and sleep

    @Test func aRunWaitsForTheLimitToReset() async throws {
        try await with { _, s in
            let t0 = Date()
            #expect(await s.waitForLimit(until: Date().addingTimeInterval(-4.6), model: "custom/stand-in"))
            #expect(Date().timeIntervalSince(t0) < 3 && s.limitedUntil == nil)
            // Another model doesn't have to wait.
            #expect(await s.waitForLimit(until: Date().addingTimeInterval(3600), model: "codex/x"))
            let waiting = Task { await s.waitForLimit(until: Date().addingTimeInterval(3600), model: "custom/stand-in") }
            #expect(await until { s.limitedUntil != nil })
            waiting.cancel()
            #expect(await waiting.value == false)
        }
    }

    @Test func onlyWorkNobodyWatchesWaitsForTheLimit() async throws {
        try await with { model, s in
            let limit = CodexPlanClient.PlanError.usageLimit(resets: Date().addingTimeInterval(-4))
            s.trouble = [limit]
            start(s, "Hello")
            #expect(await until { s.phase == .failed })
            #expect(s.finalText.contains("limit is used up") && s.finalText.contains("resets") && model.requests.isEmpty)
            let helper = Crew.shared.subtaskSession(for: s.agent)
            helper.trouble = [limit]
            _ = await helper.runAndWait("Sort the shelf", origin: "Task · Shelf")
            #expect(helper.phase == .done && model.requests.last?.all.contains("Sort the shelf") == true)
            // Once: a limit that is still used up after its reset is reported.
            let again = Crew.shared.subtaskSession(for: s.agent)
            again.trouble = [limit, limit]
            _ = await again.runAndWait("Sort the shelf", origin: "Task · Shelf")
            #expect(again.phase == .failed)
        }
    }

    @Test func aRunGoesOnAfterTheMacSlept() async throws {
        try await with { model, s in
            defer { SleepWatch.shared.woke(.distantPast) }
            s.trouble = [URLError(.networkConnectionLost), URLError(.notConnectedToInternet)]
            SleepWatch.shared.woke(Date().addingTimeInterval(1))
            start(s, "Read the page")
            #expect(await until(20) { s.phase == .done || s.phase == .failed })
            #expect(s.phase == .done && model.requests.count { $0.agent == "Tester" } == 1)
        }
    }

    @Test func aWakeIsAReasonToTryAgain() {
        let w = SleepWatch.shared, start = Date()
        #expect(!w.justWoke(since: start))
        w.woke(start.addingTimeInterval(60))
        #expect(w.justWoke(since: start, now: start.addingTimeInterval(70)))
        #expect(!w.justWoke(since: start.addingTimeInterval(65), now: start.addingTimeInterval(70)))
        #expect(!w.justWoke(since: start, now: start.addingTimeInterval(400)))
        w.woke(.distantPast)
        #expect(AnthropicClient.lost(URLError(.notConnectedToInternet)) && AnthropicClient.lost(URLError(.networkConnectionLost)))
        #expect(!AnthropicClient.lost(URLError(.badURL)) && !AnthropicClient.lost(CancellationError()))
    }

    // MARK: Tasks and notifications

    @Test func aTimeGivenWhileItRunsIsKept() async throws {
        try await with { model, s in
            let t = TaskItem(title: "Sum it up", agentID: s.agent.id), b = TaskBoard(), later = Date().addingTimeInterval(7200)
            model.delay = 0.3
            b.persist = false; b.add(t)
            #expect(b.run(t.id) == nil)
            var now = try #require(b.task(t.id))
            now.runAt = later; now.status = .scheduled
            b.update(now)
            #expect(b.task(t.id)?.status == .running)
            #expect(await until { b.live[t.id] == nil })
            #expect(b.task(t.id)?.status == .scheduled && b.task(t.id)?.nextRun == later && b.task(t.id)?.history.count == 1)
        }
    }

    @Test func stoppingDuringTheFirstCheckStopsTheTask() async throws {
        try await with { model, s in
            var t = TaskItem(title: "Watch the shop", agentID: s.agent.id)
            t.checkScript = "sleep 1; echo ready"
            let b = TaskBoard()
            b.persist = false; b.add(t)
            b.run(t.id)
            try await Task.sleep(for: .milliseconds(300))
            b.stop(t.id)
            #expect(b.live[t.id] == nil && b.task(t.id)?.status == .failed)
            try await Task.sleep(for: .milliseconds(1500))
            #expect(model.requests.isEmpty && b.task(t.id)?.history.count == 1)
        }
    }

    /// Clicking a notification reaches the agent it came from, and waits its turn when they are busy.
    @Test func aClickedNotificationIsNeverLost() async throws {
        try await with { model, s in
            let p = Proactive()
            model.delay = 0.3
            start(s, "Sort the shelf")
            #expect(await until { !model.requests.isEmpty })
            let n = Proactive.Nudge(kind: "agent", title: "Report", body: "It's in", prompt: "Read the new report", agent: s.agent.id, delivered: "banner")
            p.injectForProbe(n)
            #expect(p.open(n.id)?.id == s.agent.id)
            #expect(await until { model.requests.contains { $0.all.contains("Read the new report") } })
            #expect(p.nudges.first { $0.id == n.id }?.outcome == "acted")
        }
    }

    // MARK: Removing an agent

    @Test func whatARemovedAgentLookedAfterGoesToTheLead() async throws {
        try await with { model, s in
            model.delay = 0.5
            let id = s.agent.id, lead = Crew.shared.chief.id
            var t = TaskItem(title: "Weekly tidy-up", agentID: id)
            t.recurrence = .init(everyMinutes: 600)
            TaskBoard.shared.add(t)
            let task = try #require(TaskBoard.shared.tasks.last)
            let w = Dashboard.shared.add(DashWidget(id: "", title: "Prices", kind: "list", owner: id, actions: [DashAction(label: "Buy", prompt: "Buy it", agent: s.agent.name)]))
            defer { TaskBoard.shared.remove(task.id); Dashboard.shared.remove(w.id) }
            start(s, "Work on this")
            let wait = Waiters.shared.add(kind: "time", target: "3600", condition: "", session: s, timeout: 60)
            #expect(await until { !model.requests.isEmpty })
            s.deliver("Something else", display: "Later", conversationID: "c-elsewhere")
            Crew.shared.remove(id)
            #expect(!s.isBusy && !Crew.shared.sessions.contains { $0 === s })
            #expect(!Waiters.shared.active.contains { $0.id == wait.id } && !Waiters.shared.saved.contains { $0.id == wait.id })
            #expect(TaskBoard.shared.task(task.id)?.agentID == lead)
            #expect(Dashboard.shared.widget(w.id)?.owner == lead && Dashboard.shared.widget(w.id)?.actions?.first?.agent == nil)
            try await Task.sleep(nanoseconds: 700_000_000)
            #expect(!s.isBusy && model.requests.count == 1)
            #expect(!FileManager.default.fileExists(atPath: Crew.shared.dir.appendingPathComponent(id).path))
        }
    }
}

/// The board keeps good data when a refresh goes wrong, and what the user did meanwhile when it goes right.
@Suite("Board refresh", .serialized) @MainActor
struct BoardRefreshTests {
    init() { TestEnv.loadCrew() }

    @Test func onlyDataThatCanBeDrawnReplacesATile() {
        #expect(Dashboard.shows(["items": [Any]()], kind: "events"))
        #expect(!Dashboard.shows([:], kind: "events") && !Dashboard.shows(["text": "Sorry"], kind: "list"))
        #expect(!Dashboard.shows(["series": [Any]()], kind: "chart") && Dashboard.shows(["series": [1, 2]], kind: "chart"))
        #expect(!Dashboard.shows(["value": " "], kind: "metric") && Dashboard.shows(["value": 0], kind: "metric"))
        #expect(!Dashboard.shows(["text": ""], kind: "markdown"))
    }

    @Test func aBadRefreshKeepsTheOldDataAndIsTriedAgainSoon() async {
        let d = Dashboard.shared
        let w = d.add(DashWidget(id: "", title: "Rows", kind: "kv", data: #"{"rows":[{"key":"a","value":"1"}]}"#))
        defer { d.remove(w.id) }
        d.update(w.id) { $0.source = DashSource(type: "script", script: "echo", every: 3600); $0.lastRefresh = .distantPast }
        #expect(await d.refresh(w.id).contains("failed"))
        let now = d.widget(w.id)
        #expect(now?.data == w.data && now?.error != nil && now?.lastRefresh == .distantPast)
        #expect((d.retryAt[w.id]?.timeIntervalSinceNow ?? 0) < 61)
        d.update(w.id) { $0.source?.script = #"echo '{"rows":[]}'"# }
        #expect(await d.refresh(w.id).hasPrefix("Refreshed"))
        #expect(d.widget(w.id)?.error == nil && d.retryAt[w.id] == nil)
    }

    @Test func triesGetFurtherApart() {
        #expect((1...4).map { Dashboard.retryDelay($0, every: 900, agent: false) } == [60, 120, 240, 480])
        #expect(Dashboard.retryDelay(9, every: 900, agent: false) == 900)
        #expect((1...3).map { Dashboard.retryDelay($0, every: 1800, agent: true) } == [300, 1800, 1800])
        #expect(Dashboard.retryDelay(1, every: 1800, agent: true, needsUser: true) == 1800)
    }

    @Test func ticksMadeDuringARefreshStay() async {
        let d = Dashboard.shared
        let w = d.add(DashWidget(id: "", title: "List", kind: "checklist", data: #"{"items":[{"text":"Milk","done":false},{"text":"Eggs","done":true}]}"#))
        defer { d.remove(w.id) }
        d.update(w.id) { $0.source = DashSource(type: "script", script: #"sleep 0.6; echo '{"items":[{"text":"Milk","done":false},{"text":"Eggs","done":false},{"text":"Tea","done":false}]}'"#) }
        let going = Task { await d.refresh(w.id) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        d.patchData(w.id, ["items": [["text": "Milk", "done": true], ["text": "Eggs", "done": true], ["text": "Bread", "done": false]]])
        _ = await going.value
        let items = (d.widget(w.id)?.dataObject["items"] as? [[String: Any]] ?? []).map { "\($0["text"] ?? "")\($0["done"] as? Bool == true ? "+" : "")" }
        // Milk was ticked and Bread added meanwhile; Eggs wasn't touched, so the fresh data has the say.
        #expect(items == ["Milk+", "Eggs", "Tea", "Bread"])
    }
}
