import Foundation
import Testing
@testable import SquadDive

/// What was set up once and is relied on later: tasks, reminders, watches, briefings, and the ways in from other apps.
@Suite("Follow-through", .serialized) @MainActor
struct FollowThroughTests {
    init() { TestEnv.loadCrew() }

    private func board(_ t: TaskItem...) -> TaskBoard {
        let b = TaskBoard()
        b.persist = false
        t.forEach(b.add)
        return b
    }

    // MARK: Tasks

    @Test func aRepeatingTaskCanBeDone() throws {
        var t = TaskItem(title: "Water the plants", agentID: Crew.shared.chief.id)
        t.recurrence = .init(everyMinutes: 60)
        let b = board(t)
        t = try #require(b.task(t.id))
        #expect(t.status == .scheduled)
        t.status = .done
        b.update(t)
        #expect(b.task(t.id)?.status == .done && b.task(t.id)?.enabled == false)
        b.reopen(t.id)
        #expect(b.task(t.id)?.status == .scheduled && b.task(t.id)?.enabled == true)
    }

    @Test func aTaskSwitchedOnAgainWaitsForItsNextTime() throws {
        var t = TaskItem(title: "Look at prices", agentID: Crew.shared.chief.id)
        t.recurrence = .init(everyMinutes: 60); t.nextRun = Date().addingTimeInterval(-7200); t.enabled = false
        let b = board(t)
        t = try #require(b.task(t.id))
        t.enabled = true
        b.update(t)
        #expect(try #require(b.task(t.id)?.nextRun) > Date())
    }

    @Test func aReopenedToDoStaysTheUsers() {
        var t = TaskItem(title: "Call the bank")
        t.status = .done
        let b = board(t)
        b.reopen(t.id)
        #expect(b.task(t.id)?.status == .inbox && b.task(t.id)?.agentID == nil)
    }

    @Test func aTaskForNobodyIsAnError() throws {
        let ctx = ToolContext(agent: Crew.shared.chief, isSubtask: false), before = TaskBoard.shared.tasks.count
        let r = try #require(Tools.runAutomation("create_task", ["title": "Sort it", "agent": "Nobody Known"], ctx: ctx))
        #expect(r.isError && (r.content as? String)?.contains("Nobody Known") == true && TaskBoard.shared.tasks.count == before)
    }

    // MARK: Reminders

    @Test("Times from now, in the unit that was said", arguments: [
        ("in 2 weeks", 14 * 86_400.0), ("in 20m", 1200), ("in 1h 30m", 5400), ("in 1 hour and 5 minutes", 3900), ("in 45 seconds", 45), ("in 3 days", 259_200),
    ])
    func timeFromNow(_ s: String, _ seconds: Double) throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try #require(Alarms.parseWhen(s, now: now)).timeIntervalSince(now) == seconds)
    }

    @Test func anUnknownUnitIsNotMinutes() {
        #expect(Alarms.parseWhen("in 2 fortnights") == nil && Alarms.parseWhen("in a bit") == nil)
    }

    @Test func snoozingARepeatingOneLeavesItsOwnTimes() throws {
        let al = Alarms(), due = Date().addingTimeInterval(-30)
        let a = al.add(Alarm(title: "Stand-up", due: due, repeatRule: "daily"))
        al.snooze(a.id, minutes: 10)
        let s = try #require(al.alarms.first)
        #expect(abs(s.at.timeIntervalSinceNow - 600) < 5)
        #expect(s.due == Calendar.current.date(byAdding: .day, value: 1, to: due))
        al.tick(now: s.at.addingTimeInterval(1))
        #expect(al.alarms.first?.at == s.due && al.alarms.first?.enabled == true)
    }

    @Test func aMissedOneIsMovedOnOrEnded() {
        let al = Alarms(), now = Date()
        al.add(Alarm(title: "Once", due: now.addingTimeInterval(-7200)))
        al.add(Alarm(title: "Daily", due: now.addingTimeInterval(-7200), repeatRule: "daily"))
        al.tick(now: now)
        #expect(al.alarms.first { $0.title == "Once" }?.enabled == false)
        #expect((al.alarms.first { $0.title == "Daily" }?.due ?? .distantPast) > now)
    }

    @Test func aReminderKeepsItsAgentThroughANewName() throws {
        let crew = Crew.shared, al = Alarms.shared
        let who = try #require(crew.agents.first { !$0.isChief }), old = who.name
        defer { crew.rename(who.id, to: old); al.alarms.filter { $0.title == "Zq check" }.forEach { al.remove($0.id) } }
        #expect(!Tools.runRemindersAction(["action": "add", "title": "Zq check", "at": "in 3 days", "agent": old], agent: nil).isError)
        crew.rename(who.id, to: "Zelda")
        #expect(al.alarms.first { $0.title == "Zq check" }?.agent == who.id)
        #expect(Tools.runRemindersAction(["action": "add", "title": "Zq check", "at": "in 3 days", "agent": "Nobody Known"], agent: nil).isError)
    }

    // MARK: Watches, notifications and briefings

    @Test func aWatchGoesByItsName() async {
        let p = Proactive()
        _ = await p.runTool(["action": "watch_add", "name": "Zq price", "command": "echo 5", "condition": "> 9"])
        #expect(p.watches.contains { $0.name == "Zq price" })
        #expect(await p.runTool(["action": "watch_remove", "name": "Something else"]).isError)
        #expect(await p.runTool(["action": "watch_remove", "name": "zq price"]).isError == false)
        #expect(!p.watches.contains { $0.name == "Zq price" })
    }

    @Test("Times of day, however they are written", arguments: [("8am", "08:00"), ("08:00", "08:00"), ("6:30pm", "18:30"), ("7", "07:00")])
    func timeOfDay(_ s: String, _ clock: String) { #expect(Proactive.clock(s) == clock) }

    @Test func theMorningBriefingWaitsForTheUser() {
        #expect(Proactive.clock("whenever") == nil)
        #expect(Proactive.waits("morning", late: 600, away: true, phone: false))
        #expect(!Proactive.waits("morning", late: 600, away: false, phone: false))
        #expect(!Proactive.waits("morning", late: 600, away: true, phone: true))
        #expect(!Proactive.waits("morning", late: 3 * 3600, away: true, phone: false))
        #expect(!Proactive.waits("evening", late: 600, away: true, phone: false))
    }

    // MARK: Away

    @Test func iAmOutEndsWhenTheUserIsBack() async {
        let away = AwayMode()
        var gone = false, used = Date()
        away.isAwayNow = { gone }; away.lastUsed = { used }
        away.manualAway = true
        await away.tick()
        #expect(away.manualAway && away.away)   // still putting their coat on
        gone = true
        await away.tick()
        gone = false   // an agent moved the mouse
        await away.tick()
        #expect(away.manualAway)
        used = Date().addingTimeInterval(1)
        await away.tick()
        #expect(!away.manualAway && !away.away)
    }

    // MARK: Messages from other apps

    @Test func aPortThatCannotBeIsNotKept() throws {
        #expect(Gateway.isPort(1) && Gateway.isPort(65_535) && !Gateway.isPort(65_536) && !Gateway.isPort(0))
        let file = TestEnv.dataDir.appendingPathComponent("gateway.json"), was = try? Data(contentsOf: file)
        defer { if let was { try? was.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try Data(#"{"enabled":[],"pending":[],"webhooks":[],"port":70000,"publicURL":"https://old-words.trycloudflare.com","contacts":[]}"#.utf8).write(to: file)
        let g = Gateway(); g.load()
        #expect(g.port == 8765 && g.publicURL.isEmpty)
        #expect(g.addWebhook(name: "Zq door", agentID: nil, instructions: "", runAgent: false) == nil)
        #expect(g.addWebhook(name: "Zq door", agentID: nil, instructions: "", runAgent: false) != nil && g.webhooks.count == 1)
    }

    @Test func telegramTriesAgainUnlessTheTokenIsWrong() {
        #expect(Gateway.telegramTrouble(["ok": true, "result": []]) == nil)
        #expect(Gateway.telegramTrouble(nil)?.retry == 5)
        #expect(Gateway.telegramTrouble(["ok": false, "error_code": 401])?.retry == nil && Gateway.telegramTrouble(["ok": false, "error_code": 401]) != nil)
        #expect(Gateway.telegramTrouble(["ok": false, "error_code": 409])?.retry == 10)
        #expect(Gateway.telegramTrouble(["ok": false, "error_code": 429, "parameters": ["retry_after": 30.0]])?.retry == 30)
        #expect(Gateway.telegramTrouble(["ok": false, "error_code": 502, "description": "Bad Gateway"])?.retry == 5)
    }

    // MARK: Setup, people and the index

    @Test func setupComesBackWhereItWasLeft() {
        func missing(agent: Bool = false, name: Bool = false, about: Bool = false, model: Bool = false, finished: Bool = false) -> [Welcome.Step] {
            Welcome.missing(hasAgent: agent, hasName: name, hasAbout: about, hasModel: model, allowed: true, finished: finished)
        }
        #expect(missing() == [.name, .about, .agent, .call, .brain, .access])
        #expect(missing(name: true) == [.about, .agent, .call, .brain, .access])
        #expect(missing(name: true, about: true) == [.agent, .call, .brain, .access])
        #expect(missing(agent: true, name: true, about: true, model: true, finished: true).isEmpty)
    }

    @Test func aDeletedPersonIsForgotten() {
        let people = People(), memory = MemoryStore.shared
        var p = people.upsert(Person(name: "Zq Priya"))
        _ = memory.upsert(entities: [["name": "Zq Priya", "type": "person", "summary": "A friend"], ["name": "Zq Lisbon", "type": "place", "summary": "A city"]],
                          relations: [["from": "Zq Priya", "relation": "lives in", "to": "Zq Lisbon"]], by: Crew.shared.chief)
        p.name = "Zq Priya Rao"
        p = people.upsert(p)
        #expect(memory.nodes.contains { $0.name == "Zq Priya Rao" } && !memory.nodes.contains { $0.name == "Zq Priya" })
        people.remove(p.id)
        #expect(!memory.nodes.contains { $0.name.hasPrefix("Zq Priya") } && !memory.edges.contains { $0.from.hasPrefix("zq priya") })
        memory.forget("Zq Lisbon")
    }

    @Test func anIndexSwitchedOffIsNotOffered() async {
        let d = UserDefaults.standard, was = d.object(forKey: "personalIndex")
        defer { d.set(was, forKey: "personalIndex") }
        d.set(false, forKey: "personalIndex")
        let names = Tools.definitions(for: ToolContext(agent: Crew.shared.chief, isSubtask: false), screenshots: true).compactMap { $0["name"] as? String }
        #expect(!names.contains("search_personal"))
    }
}
