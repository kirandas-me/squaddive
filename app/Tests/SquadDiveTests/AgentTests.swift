import Foundation
import Testing
@testable import SquadDive

/// Points SquadDive's data folder at a throwaway directory so tests never read or write ~/.squaddive.
enum TestEnv {
    static let dataDir: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        setenv("SQUADDIVE_DATA_DIR", url.path, 1)
        return url
    }()

    /// Who a brand-new user starts with, before the tests add the specialists.
    @MainActor private(set) static var starters: [String] = []

    @MainActor static func loadCrew() {
        _ = dataDir
        guard Crew.shared.agents.isEmpty else { return }
        Crew.shared.load()
        starters = Crew.shared.agents.map(\.name)
        Crew.shared.available.forEach { Crew.shared.add($0) }
    }
}

@Suite("Agents", .serialized) @MainActor
struct AgentTests {
    init() { TestEnv.loadCrew() }

    // MARK: Crew

    @Test func newUsersStartWithSquadDiveAlone() {
        #expect(TestEnv.starters == ["SquadDive"])
        #expect(Crew.shared.chief.name == "SquadDive")
        #expect(Brand.dataDir.path.hasPrefix(TestEnv.dataDir.path))
    }

    @Test func specialistsCanBeAdded() {
        let names = Crew.shared.agents.map(\.name)
        for n in ["SquadDive", "Fred", "Maya", "Atlas"] { #expect(names.filter { $0 == n }.count == 1) }
        #expect(Crew.shared.available.isEmpty)
    }

    @Test("Spoken requests route to the named agent", arguments: [
        ("Maya, find the pricing terms", "Maya", "find the pricing terms"),
        ("hey Atlas run the tests", "Atlas", "run the tests"),
        ("Fredd: open the site", "Fred", "open the site"),
        ("what's on my calendar", "SquadDive", "what's on my calendar"),
    ])
    func routing(_ said: String, _ agent: String, _ rest: String) {
        let (a, r) = Crew.shared.route(said)
        #expect(a.name == agent)
        #expect(r == rest)
    }

    // MARK: Pages

    @Test("Names people use open the right page", arguments: [
        ("dashboard", "Dashboard"), ("board", "Tasks"), ("goals", "Tasks"), ("people", "People"), ("files", "Files"), ("audit", "Runs"),
        ("extensions", "Extensions"), ("channels", "Channels"), ("vault", "Vault"), ("usage", "Usage"), ("crew", "Agents"),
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
        Gateway.shared.load()
        #expect(Gateway.shared.enabled.isEmpty)
        #expect(Gateway.shared.contacts.map(\.channel) == ["telegram"])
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

    @Test("Anything else goes to the agent", arguments: ["open my last email from Sam", "type hello", "what time is it in Tokyo right now please"])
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
