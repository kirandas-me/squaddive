import Foundation
import Testing
@testable import SquadDive

@Suite(.serialized) @MainActor
struct GroupTests {
    init() { TestEnv.loadCrew() }

    private let juno = AgentProfile(id: "juno", name: "Juno", color: "#fff", icon: "x", role: ""),
                iris = AgentProfile(id: "iris", name: "Iris", color: "#fff", icon: "x", role: "")

    private func room() -> GroupChat { GroupChat(id: "g-test", title: "Launch", memberIDs: ["juno", "atlas", "iris"], target: nil) }

    @Test func newPartsComeFirstAndFinishedOnesLeave() {
        let g = room()
        g.give([.init(agentID: "juno", text: "Launch text."), .init(agentID: "iris", text: "Beta invites")])
        #expect(g.parts.map(\.title) == ["Launch text", "Beta invites"])
        g.close("juno", stopped: false)
        #expect(g.parts.map(\.state) == [.done, .going])
        g.give([.init(agentID: "iris", text: "Record a demo!")])
        #expect(g.parts.map(\.title) == ["Record a demo", "Beta invites"])
        g.close("iris", stopped: true)
        #expect(g.parts.allSatisfy { $0.state == .stopped })
        g.give([])
        #expect(g.parts.count == 2)
    }

    @Test func aPartSaysWhereItIs() {
        let g = room()
        g.give([.init(agentID: "iris", text: "Invites")])
        #expect(g.line(for: g.parts[0], phase: .thinking, begun: false) == "Starting")
        #expect(g.line(for: g.parts[0], phase: .acting, begun: true) == "Working on it")
        g.sources["iris"] = "atlas"
        #expect(g.line(for: g.parts[0], phase: .acting, begun: true) == "Using what \(g.name("atlas")) sent")
        g.parts[0].note = "7 of 9 sent"
        #expect(g.line(for: g.parts[0], phase: .acting, begun: true) == "7 of 9 sent")
        g.waitingFor["iris"] = ["atlas"]
        #expect(g.line(for: g.parts[0], phase: .acting, begun: true) == "Waiting for \(g.name("atlas"))")
        g.waitingFor["iris"] = []
        #expect(g.line(for: g.parts[0], phase: .acting, begun: true) == "Waiting for the others")
        #expect(g.line(for: g.parts[0], phase: .awaitingApproval, begun: true) == "Needs your OK")
        g.close("iris", stopped: false)
        #expect(g.line(for: g.parts[0], phase: .idle, begun: true) == "Done")
        #expect(g.parts[0].note == nil)
    }

    @Test func everyoneGetsTheWholeAndTheirOwnPart() {
        let g = room(), shares = [GroupShare(agentID: "juno", text: "Write it."), GroupShare(agentID: "iris", text: "Send it.")]
        let b = g.brief("Write it. Send it.", shares: shares, for: "iris")
        #expect(b.hasPrefix("Write it. Send it."))
        #expect(b.contains("\(g.name("juno")): Write it."))
        #expect(b.contains("\(g.name("iris")) (you): Send it."))
    }

    @Test func aSplitAnAgentWritesIsReadByName() {
        let raw: [[String: Any]] = [["agent": "Juno", "part": " The text "], ["agent": "@iris", "part": "The invites"], ["agent": "Nobody", "part": "x"], ["agent": "Iris", "part": ""]]
        #expect(GroupChats.shares(raw, among: [juno, iris]) == [.init(agentID: "juno", text: "The text"), .init(agentID: "iris", text: "The invites")])
        #expect(GroupChats.shares(nil, among: [juno]).isEmpty)
    }

    @Test(arguments: [("@Iris, take the PDFs", "Take the PDFs"), ("Iris: send it", "Send it"), ("Send Iris the file", "Send Iris the file"), ("@Iris", "@Iris")])
    func thePartLeavesOutTheName(said: String, part: String) {
        #expect(GroupChats.unaddressed(said, by: [juno, iris]) == part)
    }

    @Test func partsAreKeptAndStopWithTheApp() throws {
        let chats = GroupChats(), g = room()
        g.messages = [GroupMessage(from: "iris", kind: .post, text: "Hi", to: ["juno"])]
        g.give([.init(agentID: "juno", text: "A"), .init(agentID: "iris", text: "B")])
        g.close("juno", stopped: false)
        chats.save(g)
        defer { try? FileManager.default.removeItem(at: chats.dir.appendingPathComponent("g-test.json")) }
        let back = try #require(GroupChats().room("g-test"))
        #expect(back.parts.map(\.state) == [.done, .stopped])
        #expect(back.messages.first?.to == ["juno"])
    }

    @Test func groupsFromBeforePartsStillOpen() throws {
        let chats = GroupChats(), file = chats.dir.appendingPathComponent("g-old.json")
        try FileManager.default.createDirectory(at: chats.dir, withIntermediateDirectories: true)
        try Data(#"{"id":"g-old","title":"Old","memberIDs":["juno"],"created":"2026-01-01T00:00:00Z","updated":"2026-01-01T00:00:00Z","conversations":{},"messages":[{"id":"1","from":"you","kind":"user","text":"Hi","at":"2026-01-01T00:00:00Z","attachments":[]}]}"#.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let g = try #require(chats.room("g-old"))
        #expect(g.parts.isEmpty && g.messages.first?.shares == nil && g.messages.count == 1)
    }
}
