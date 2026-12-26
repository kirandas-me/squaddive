import AppKit
import Testing
@testable import SquadDive

/// Agents outside the app: the MCP protocol they speak, and what the app does with what they ask.
@Suite("Outside agents", .serialized) @MainActor
struct OutsideTests {
    private func receive(_ json: String) -> MCPServer.Incoming { MCPServer.receive(json, act: Act.definition["input_schema"] as? [String: Any] ?? [:]) }

    private func answer(_ json: String) -> [String: Any]? {
        if case .answer(let o) = receive(json) { return o }
        return nil
    }

    // MARK: Protocol

    @Test func initializeNamesTheRealVersionAndAProtocolItKnows() throws {
        let r = try #require(answer(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"claude-code","version":"2"}}}"#)?["result"] as? [String: Any])
        #expect(r["protocolVersion"] as? String == "2025-06-18")
        #expect((r["serverInfo"] as? [String: Any])?["version"] as? String == Brand.version)
        #expect((r["instructions"] as? String)?.contains("task_start") == true)
        #expect(MCPServer.clientName == "claude-code")
        let future = answer(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#)
        #expect((future?["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.versions[0])
        #expect(future?["id"] as? String == "a")
    }

    @Test func everyToolIsListedOnceWithASchema() throws {
        let tools = try #require((answer(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        #expect(Set(names).count == names.count)
        #expect(Set(names).isSuperset(of: ["agents_list", "task_start", "task_status", "tasks_list", "task_stop", "look", "act", "dashboard_list", "reminder_add", "notify"]))
        #expect(tools.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" && !($0["description"] as? String ?? "").isEmpty })
        let act = try #require(tools.first { $0["name"] as? String == "act" }?["inputSchema"] as? [String: Any])
        #expect((act["properties"] as? [String: Any])?["steps"] != nil)
        #expect(JSONSerialization.isValidJSONObject(["tools": tools]))
    }

    @Test func aToolCallIsHandedOnWithItsArguments() {
        guard case .call(let id, let name, let args) = receive(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"task_start","arguments":{"text":"hi"}}}"#) else { Issue.record("not a call"); return }
        #expect(id as? Int == 7 && name == "task_start" && args["text"] as? String == "hi")
    }

    @Test("Mistakes get the protocol's error codes", arguments: [
        ("{oops", -32700), ("[1]", -32600), (#"{"jsonrpc":"2.0","id":1,"method":"nope"}"#, -32601),
        (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"rm"}}"#, -32602),
    ])
    func errors(_ line: String, _ code: Int) {
        #expect((answer(line)?["error"] as? [String: Any])?["code"] as? Int == code)
    }

    @Test func notificationsAreNotAnswered() {
        if case .nothing = receive(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) {} else { Issue.record("answered") }
        if case .cancelled(let id) = receive(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#) { #expect(id == "7") } else { Issue.record("not a cancel") }
    }

    @Test func takingBackACallOnlyStopsThatOne() {
        let c = MCPServer.HandCalls()
        #expect(c.begin("1"))
        #expect(!c.cancel("2"))        // waiting its turn: skipped, and call 1 goes on
        #expect(c.cancel("1"))
        c.end()
        #expect(!c.begin("2"))
        #expect(c.begin("3"))
    }

    @Test func picturesBecomeImageContent() throws {
        let a = MCPServer.answer(Data(#"{"ok":true,"text":"Ran 1 of 1 steps.","image":"QUJD","mimeType":"image/jpeg"}"#.utf8), status: 200)
        let content = try #require(a.result["content"] as? [[String: Any]])
        #expect(content.count == 2 && content[1]["type"] as? String == "image" && content[1]["data"] as? String == "QUJD" && content[1]["mimeType"] as? String == "image/jpeg")
        #expect(a.result["isError"] as? Bool == false)
        #expect(MCPServer.answer(Data(#"{"ok":false,"text":"no"}"#.utf8), status: 200).isError)
        let e = MCPServer.answer(Data(#"{"error":"no task x"}"#.utf8), status: 404)
        #expect(e.isError && e.text.contains("no task x"))
    }

    // MARK: Who is calling

    @Test func namesAreShortAndOnOneLine() {
        #expect(Outside.displayName("claude-code") == "Claude Code")
        #expect(Outside.displayName("Codex CLI") == "Codex CLI")
        #expect(Outside.displayName("") == "Outside agent")
        #expect(!Outside.displayName("a\nb\u{7}c").contains { $0.isNewline || $0 == "\u{7}" })
        #expect(Outside.displayName(String(repeating: "x", count: 200)).count == 32)
    }

    @Test func twoCopiesOfOneAgentAreToldApart() {
        let a = Outside.Caller.from(["x-squaddive-client": "claude%2Dcode", "x-squaddive-session": "one"])
        let b = Outside.Caller.from(["x-squaddive-client": "claude%2Dcode", "x-squaddive-session": "two"])
        #expect(a.name == "Claude Code" && a.name == b.name && a.key != b.key && a.origin == "MCP")
        #expect(Outside.Caller.from([:]).origin == "API")
    }

    // MARK: Elements

    @Test func elementsAreListedWithTheirPlaceInThePicture() {
        let all: [(role: String, label: String, frame: CGRect)] = [
            ("AXButton", "Save", CGRect(x: 300, y: 240, width: 40, height: 20)),
            ("AXTextField", "", CGRect(x: 120, y: 120, width: 100, height: 20)),
            ("AXButton", "Off the picture", CGRect(x: 5000, y: 240, width: 40, height: 20)),
            ("AXPopUpButton", "Two\n lines", CGRect(x: 100, y: 240, width: 40, height: 20)),
        ]
        #expect(Outside.elementLines(all, origin: CGPoint(x: 100, y: 100), scale: 0.5, size: CGSize(width: 400, height: 300))
                == ["text field [35, 15]", "pop up button “Two lines” [10, 75]", "button “Save” [110, 75]"])
        #expect(Outside.elementLines(all, origin: nil, scale: 1, size: .zero).count == 4)
        let many = (0..<20).map { (role: "AXButton", label: "b\($0)", frame: CGRect(x: 0, y: $0 * 20, width: 10, height: 10)) }
        #expect(Outside.elementLines(many, origin: nil, scale: 1, size: .zero, limit: 5).last == "and 15 more")
    }

    // MARK: Guards

    @Test func onlyTheUserApproves() {
        for k in ["alt+return", "option+enter", "opt+escape", "cmd+alt+return"] { #expect(OffLimits.isApprovalKey(k), "\(k)") }
        for k in ["return", "cmd+return", "alt+left", "escape"] { #expect(!OffLimits.isApprovalKey(k), "\(k)") }
    }

    @Test func theAppItselfIsLeftToTheUser() {
        let outside = Hand(key: "k", agentID: AgentProfile.outsidePrefix + "x", name: "X", color: "#fff"), own = Hand(key: "k", agentID: "maya", name: "Maya", color: "#fff")
        #expect(Hand.$current.withValue(outside) { OffLimits.outsideError(bundleID: Brand.bundleID) } != nil)
        #expect(Hand.$current.withValue(outside) { OffLimits.outsideError(bundleID: "com.apple.finder") } == nil)
        #expect(Hand.$current.withValue(own) { OffLimits.outsideError(bundleID: Brand.bundleID) } == nil)
    }

    @Test func outsideAgentsAreMarkedAsSuch() {
        let p = AgentProfile(id: AgentProfile.outsidePrefix + "x", name: "X", color: "#fff", icon: "x", role: "")
        #expect(p.isOutside && AgentSession(agent: p, isSubtask: true).hand.isOutside)
        #expect(!Crew.chiefProfile.isOutside)
    }

    // MARK: The local API

    private func api(_ method: String, _ path: String, _ body: [String: Any] = [:]) async -> (Int, [String: Any]) {
        let r = await Outside.shared.api(path.split(separator: "/").map(String.init), method: method, body: body, headers: [:], query: [:])
        return (r?.status ?? 0, r.flatMap { (try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any] } ?? [:])
    }

    @Test func badRequestsSayWhatIsWrong() async {
        #expect(await api("POST", "tasks").0 == 400)
        #expect(await api("POST", "tasks", ["text": "x", "agent": "nobody-by-this-name"]).0 == 404)
        #expect(await api("GET", "tasks/t-none").0 == 404)
        #expect(await api("POST", "tasks/t-none/stop").0 == 404)
        #expect(await api("POST", "act", ["app": "Finder"]).0 == 400)
        #expect(await api("GET", "elsewhere").0 == 0)
    }
}
