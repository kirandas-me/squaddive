import Foundation
import Testing
@testable import SquadDive

/// Points SquadDive's data folder at a throwaway directory so tests never read or write ~/.squaddive.
enum TestEnv {
    static let dataDir: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        setenv("SQUADDIVE_DATA_DIR", url.path, 1)
        if getenv("SQUADDIVE_TEST_HOME") == nil { setenv("SQUADDIVE_TEST_HOME", url.path + "-home", 1) }   // nor anyone's keys
        setenv("SQUADDIVE_KEYCHAIN", "memory", 1)   // sign-ins made by tests never reach the real Keychain
        return url
    }()

    /// Who a brand-new user starts with, before the tests add the sample crew.
    @MainActor private(set) static var starters: [String] = []

    @MainActor static func loadCrew() {
        _ = dataDir
        guard Crew.shared.agents.isEmpty else { return }
        Crew.shared.load()
        starters = Crew.shared.agents.map(\.name)
        for a in [Crew.sampleChief] + Crew.samples { Crew.shared.save(a) }
        Crew.shared.load()
    }
}

@Suite("Agents", .serialized) @MainActor
struct AgentTests {
    init() { TestEnv.loadCrew() }

    // MARK: Crew

    /// Nobody is made up for a new user: they name the first agent themselves.
    @Test func newUsersStartWithNobody() {
        #expect(TestEnv.starters.isEmpty)
        #expect(Crew.shared.chief.name == "Juno")
        #expect(Brand.dataDir.path.hasPrefix(TestEnv.dataDir.path))
    }

    @Test func theUserNamesNewAgentsAndCanRenameThem() throws {
        let crew = Crew.shared
        crew.hire(Crew.roles[0], name: "Mary Ann")
        var a = try #require(crew.agent(named: "mary ann"))
        defer { try? FileManager.default.removeItem(at: crew.dir.appendingPathComponent(a.id)); crew.load() }
        #expect(a.soul.hasPrefix("# Mary Ann — Web Operator") && a.role == Crew.roles[0].does)
        #expect(crew.route("Mary Ann, open the site") == (a, "open the site"))
        #expect(crew.route("hey Mary, open the site") == (a, "open the site"))
        crew.rename(a.id, to: "Rhea")
        a = try #require(crew.agent(named: "Rhea"))
        #expect(a.soul.hasPrefix("# Rhea — Web Operator") && a.id == "maryann" && crew.agent(named: "Mary") == nil)
        // The first agent is the user's to name too.
        crew.rename(crew.chief.id, to: "Bob")
        #expect(crew.chief.name == "Bob" && crew.chief.id == "juno")
        crew.rename(crew.chief.id, to: "Juno")
    }

    @Test("Names nobody could be called by, or that are taken, are refused", arguments: ["", "  ", "42", "maya", "Maya Lee", "Juno", "SquadDive", "A name that goes on and on and on"])
    func badNames(_ name: String) { #expect(Crew.shared.problem(withName: name) != nil) }

    @Test func goodNames() {
        #expect(["Nova", "Zoë", "अर्जुन", "R2"].allSatisfy { Crew.shared.problem(withName: $0) == nil })
        #expect(Crew.shared.problem(withName: "maya", for: "maya") == nil)
        #expect(Crew.shared.problem(withName: "Nova", besides: ["nova"]) != nil)
    }

    @Test func aChiefWithTheAppsNameBecomesFriday() throws {
        let crew = Crew.shared, before = crew.chief
        defer { crew.save(before); crew.load() }
        var old = before
        old.name = "SquadDive"; old.soul = "# SquadDive, Chief of Staff\nMine (Fred: web, Maya: files & research, Atlas: code & terminal)."
        crew.save(old); crew.load()
        #expect(crew.chief.id == before.id && crew.chief.name == "Friday" && crew.chief.soul == "# Friday, Chief of Staff\nMine.")
    }

    @Test("Spoken requests route to the named agent", arguments: [
        ("Maya, find the pricing terms", "Maya", "find the pricing terms"),
        ("hey Atlas run the tests", "Atlas", "run the tests"),
        ("Irris: open the site", "Iris", "open the site"),
        ("what's on my calendar", "Juno", "what's on my calendar"),
    ])
    func routing(_ said: String, _ agent: String, _ rest: String) {
        let (a, r) = Crew.shared.route(said)
        #expect(a.name == agent)
        #expect(r == rest)
    }

    @Test("A request to several members goes to the chief whole, so all of them start", arguments: [
        "Maya, add up the figures. Atlas, make the slide. Iris, write the memo.",
        "Maya, add up the figures, Atlas, make the slide, and Iris, write the memo",
        "Maya add up the figures while Atlas makes the slide",
        "Maya and Iris, compare these two plans",
        "Maya, Iris and Atlas: each take one city",
    ])
    func routingToSeveral(_ said: String) {
        let (a, r) = Crew.shared.route(said)
        #expect(a.isChief)
        #expect(r == said)
    }

    @Test("Mentioning another member still reaches the one addressed", arguments: [
        "Maya, ask Iris about the pricing page",
        "Maya, compare notes with Atlas and Iris",
        "Maya, email Atlas, Iris and Bob the notes",
        "Maya, finish what you and Atlas were doing",
    ])
    func routingWithMentions(_ said: String) { #expect(Crew.shared.route(said).0.name == "Maya") }

    @Test func waitingSaysWhoFor() {
        func title(_ names: [String]) -> String { AgentSession.pendingTitle("wait_for", ["kind": "subagents", "target": "all"], working: names) }
        #expect(title(["Maya", "Atlas", "Iris", "Maya"]).hasPrefix("Waiting for Maya, Atlas"))
        #expect(title([]) == "Waiting for helpers…")
        #expect(AgentSession.pendingTitle("wait_for", ["kind": "file"]) == "Waiting for a file…")
        #expect(AgentSession.pendingTitle("wait_for", ["kind": "list"]) == "Wait For")
    }

    @Test func workHandedToMembersIsOnTheBoard() {
        let link = CrewLink.shared, crew = Crew.shared
        let maya = crew.subtaskSession(for: crew.agent(named: "Maya")!), atlas = crew.subtaskSession(for: crew.agent(named: "Atlas")!)
        defer { crew.dropSubtask(maya); crew.dropSubtask(atlas) }
        link.began(maya, task: "add up the figures"); link.began(atlas, task: "make the slide")
        let chief = link.board(for: crew.chief.id) ?? ""
        #expect(chief.contains("Maya (on a piece handed to them): working") && chief.contains("make the slide"))
        let mine = link.board(for: CrewLink.key(maya), canMessage: false) ?? ""
        #expect(!mine.contains("add up the figures") && mine.contains("make the slide") && !mine.contains("crew tool"))
        _ = link.acted(CrewLink.key(maya), app: "Numbers")
        #expect(link.acted(CrewLink.key(atlas), app: "Numbers") == ["Maya"])
        link.ended(maya, ok: true); link.ended(atlas, ok: true)
        #expect(link.board(for: crew.chief.id)?.contains("Maya (on a piece handed to them): finished") == true)
    }

    // MARK: Pages

    @Test("Names people use open the right page", arguments: [
        ("dashboard", "Board"), ("board", "Board"), ("task board", "Tasks"), ("goals", "Tasks"), ("people", "People"), ("files", "Files"), ("audit", "Runs"),
        ("extensions", "Connectors"), ("channels", "Messages from other apps"), ("vault", "Passwords and secrets"), ("access", "Mac permissions"), ("usage", "Usage"), ("crew", "Agents"),
    ])
    func destinations(_ said: String, _ label: String) { #expect(Destination.named(said)?.label == label) }

    @Test func unknownPagesAreRefused() { #expect(Destination.named("no such page") == nil) }

    // MARK: Defaults that cost money

    @Test func agentWidgetsRefreshOnlyWhenAsked() {
        func widget(_ source: DashSource) -> DashWidget { DashWidget(id: "t", title: "t", kind: "text", source: source) }
        #expect(!Dashboard.shared.repeats(widget(DashSource(type: "agent", prompt: "x"))))
        #expect(Dashboard.shared.repeats(widget(DashSource(type: "agent", prompt: "x", every: 60))))
        #expect(Dashboard.shared.repeats(widget(DashSource(type: "url", url: "https://example.com"))))
    }

    // MARK: Channels

    @Test func removedChannelsAreDroppedFromOldSettings() throws {
        let saved = """
        {"enabled":["slack","whatsapp"],"pending":[],"webhooks":[],"port":8765,"publicURL":"","contacts":[
          {"channel":"slack","handle":"U1","name":"A","owner":true,"paired":"2026-01-01T00:00:00Z"},
          {"channel":"telegram","handle":"42","name":"B","owner":true,"paired":"2026-01-01T00:00:00Z"}]}
        """
        try Data(saved.utf8).write(to: TestEnv.dataDir.appendingPathComponent("gateway.json"))
        // One of its own: the shared one is what other tests are signing in through at the same time.
        let gateway = Gateway()
        gateway.load()
        #expect(gateway.enabled.isEmpty)
        #expect(gateway.contacts.map(\.channel) == ["telegram"])
    }

    // MARK: Prompts and tools

    @Test func everyAgentHasUniqueToolNames() {
        for agent in Crew.shared.agents {
            let ctx = ToolContext(agent: agent, isSubtask: false)
            let names = Tools.definitions(for: ctx, screenshots: true).compactMap { $0["name"] as? String }
            #expect(Set(names).count == names.count, "\(agent.name) has duplicate tools")
            #expect(names.contains("act"))
        }
    }

    @Test func toolDefinitionsAreWellFormed() {
        let ctx = ToolContext(agent: Crew.shared.chief, isSubtask: false)
        for t in Tools.definitions(for: ctx, screenshots: true) where t["input_schema"] != nil {
            let name = t["name"] as? String ?? "?"
            #expect(!(t["description"] as? String ?? "").isEmpty, "\(name) has no description")
            #expect(JSONSerialization.isValidJSONObject(t), "\(name) isn't valid JSON")
        }
    }

    @Test func crewToolIsOnlyForMainSessions() {
        let main = Tools.definitions(for: ToolContext(agent: Crew.shared.chief, isSubtask: false), screenshots: true).compactMap { $0["name"] as? String }
        let sub = Tools.definitions(for: ToolContext(agent: Crew.shared.chief, isSubtask: true), screenshots: true).compactMap { $0["name"] as? String }
        #expect(main.contains("crew"))
        #expect(!sub.contains("crew"))
    }

    @Test func systemPromptHasNoSecrets() {
        for agent in Crew.shared.agents {
            let system = Prompt.system(for: agent, isSubtask: false, goalMode: false)
            #expect(!system.isEmpty)
            #expect(!WorldState.looksSecret(system), "\(agent.name)'s prompt looks like it holds a secret")
        }
    }

    // MARK: Crew board

    @Test func crewBoardShowsOthersWork() throws {
        let chief = Crew.shared.chief
        let other = try #require(Crew.shared.agents.first { !$0.isChief })
        let chiefS = Crew.shared.session(for: chief), otherS = Crew.shared.session(for: other)
        CrewLink.shared.began(otherS, task: "work out 123 × 4 in Calculator")
        CrewLink.shared.step(otherS, "Act in Calculator · 4 steps")
        _ = CrewLink.shared.acted(other.id, app: "Calculator")
        let board = CrewLink.shared.board(for: chief.id) ?? ""
        #expect(board.contains(other.name) && board.contains("Calculator") && board.contains("123"))
        #expect(!(CrewLink.shared.board(for: other.id) ?? "").contains("- \(other.name):"))

        CrewLink.shared.began(chiefS, task: "test")
        #expect(CrewLink.shared.acted(chief.id, app: "Calculator") == [other.name])
        CrewLink.shared.ended(otherS, ok: true)
        CrewLink.shared.ended(chiefS, ok: true)
        #expect((CrewLink.shared.board(for: chief.id) ?? "").contains("finished"))
    }

    // MARK: Live mode

    @Test("Spoken replies that promise more work keep the turn going", arguments: [
        ("I'll open Safari and look that up.", true),
        ("Let me check your calendar.", true),
        ("Opening it now — I'm going to sort the files next.", true),
        ("Atlas worked it out in Calculator: 123 times 4 is 492.", false),
        ("It's 5:20 PM.", false),
        ("You have three meetings today.", false),
    ])
    func announcesWork(_ reply: String, _ expected: Bool) {
        #expect(AgentSession.announcesWork(reply) == expected)
    }

    @Test("Plain spoken commands run without a model", arguments: [
        ("Scroll down a bit.", "scroll"),
        ("next tab", "key"),
        ("press command shift t", "key"),
        ("open Calculator", "open"),
    ])
    func instantCommands(_ said: String, _ stepKind: String) throws {
        let steps = try #require(LiveInstant.steps(for: said))
        #expect(steps.first?.keys.contains(stepKind) == true)
    }

    @Test("Anything else goes to the agent", arguments: ["open my last email from Sam", "type a reply to Sam", "what time is it in Tokyo right now please"])
    func notInstant(_ said: String) {
        #expect(LiveInstant.steps(for: said) == nil)
    }

    // MARK: act streaming

    @Test func stepsStreamOutAsTheyClose() {
        var ss = StepStream()
        let json = #"{"app":"TextEdit","steps":[{"key":"cmd+a"},{"type":"hi \"x\" {y} ]"},{"click":[10,20]}],"look":false}"#
        var got: [[String: Any]] = []
        var appWhenFirst: String?
        var i = json.startIndex
        while i < json.endIndex {
            let j = json.index(i, offsetBy: 3, limitedBy: json.endIndex) ?? json.endIndex
            let new = ss.feed(String(json[i..<j]))
            if appWhenFirst == nil, !new.isEmpty { appWhenFirst = ss.app }
            got += new
            i = j
        }
        #expect(got.count == 3)
        #expect(appWhenFirst == "TextEdit")
        #expect(got.count > 1 && got[1]["type"] as? String == "hi \"x\" {y} ]")
    }

    @Test func speechIsSplitIntoSentencesWithoutCode() {
        var chunker = VoiceConversation.SentenceChunker()
        var out = chunker.feed("First sentence here. Second one")
        out += chunker.feed(" ends here!\n```swift\nlet code = 1\n```\nAll done now.")
        out += chunker.flush()
        #expect(out.first == "First sentence here.")
        #expect(!out.joined().contains("let code"))
        #expect(out.last == "All done now.")
    }
}

@Suite struct ToolResultTests {
    /// A failed step that comes back with a picture must not end the run: the API rejects the error flag on pictures.
    @Test func picturesNeverCarryTheErrorFlag() {
        let picture: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": ""]]
        let history: [[String: Any]] = [
            ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "a", "is_error": true, "content": [["type": "text", "text": "Error at step 1"], picture]],
                ["type": "tool_result", "tool_use_id": "b", "is_error": true, "content": "no such app"],
            ] as [[String: Any]]],
            ["role": "user", "content": "hello"],
        ]
        let out = AnthropicClient.withoutPictureErrors(history)
        let blocks = out[0]["content"] as? [[String: Any]] ?? []
        #expect(blocks[0]["is_error"] == nil)
        #expect((blocks[0]["content"] as? [[String: Any]])?.count == 2)
        #expect(blocks[1]["is_error"] as? Bool == true)
        #expect(out[1]["content"] as? String == "hello")
    }
}

@Suite("Spoken requests and scripts")
struct SpokenAndScriptTests {
    @Test("A request cut at a breath keeps its meaning")
    func theRestOfASentenceIsNotANewRequest() {
        let t = Date()
        #expect(LiveMode.silence(before: "Scripts.", endedAt: t.addingTimeInterval(1.2), since: t) < LiveMode.sameBreath)
        #expect(LiveMode.silence(before: "Now make it blue", endedAt: t.addingTimeInterval(9), since: t) > LiveMode.sameBreath)
        #expect(LiveMode.silence(before: "Hello", endedAt: t, since: .distantPast) > LiveMode.sameBreath)
        let s = LiveMode.continued("All by clicking and typing in the apps, no", with: "scripts.")
        #expect(s.hasPrefix("…All by clicking and typing in the apps, no scripts.") && s.contains("not a new one"))
        // The note is for the agent; the user reads their own words.
        #expect(LiveMode.withoutNote(s) == "…All by clicking and typing in the apps, no scripts." && LiveMode.withoutNote("Plain (words)") == "Plain (words)")
    }

    @Test func findsTheAppsAScriptControls() {
        #expect(ScriptRunner.apps(in: "tell application \"Numbers\" to get name of document 1\ntell application id \"com.apple.iWork.Pages\" to activate\ntell application \"numbers\" to quit") == ["Numbers", "com.apple.iWork.Pages"])
        #expect(ScriptRunner.apps(in: "Application('Keynote').documents().length") == ["Keynote"])
        #expect(ScriptRunner.apps(in: "return 6 * 7").isEmpty)
    }

    @Test func aScriptThatNeverAnsweredIsAnError() {
        let ok = ScriptRunner.parse(Data(#"{"ok":true,"output":"42"}"#.utf8), ms: 80, timeout: 120)
        #expect(ok.ok && ok.output == "42")
        let late = ScriptRunner.parse(Data(), ms: 120_050, timeout: 120)
        #expect(!late.ok && late.output.contains("120 s") && late.output.contains("permission"))
        #expect(!ScriptRunner.parse(Data(), ms: 900, timeout: 120).ok)
    }

    /// Here the program asked to run the script is the test runner, which quits without reading it:
    /// more than a pipe holds, so the write meets a closed pipe. That must come back as an error, not end this process.
    @Test func aScriptWhoseRunnerQuitIsAnError() async {
        let r = await ScriptRunner.runApart(String(repeating: "-- nothing\n", count: 30_000) + "return 1", language: .appleScript, timeout: 20)
        #expect(!r.ok)
    }
}
