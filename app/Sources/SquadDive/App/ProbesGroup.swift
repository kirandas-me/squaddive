import AppKit

extension Probes {
    /// `--group-probe`: one message to a group with a part for each of three members, against the stand-in model. One of them waits
    /// for another, who sends a file. Checks who receives what, and what "Who's on what" says along the way.
    /// Free: no model, no key. Run with a scratch SQUADDIVE_DATA_DIR.
    static func group() async {
        line("— A group with several parts (stand-in model on this Mac) —")
        let model = StandInModel()
        guard await model.install() else { check(false, "every model call goes to the stand-in"); return }
        defer { model.stop() }
        let crew = Crew.shared
        crew.load()
        for a in [Crew.sampleChief] + Crew.samples { crew.save(a) }
        crew.load()
        guard let juno = crew.agent(named: "Juno"), let iris = crew.agent(named: "Iris"), let atlas = crew.agent(named: "Atlas") else { check(false, "the sample crew"); return }
        let file = Brand.dataDir.appendingPathComponent("Launch text.md")
        try? Data("# Launch".utf8).write(to: file)
        model.tool = { user, turn in
            if user.contains("- Juno (you)") {
                return turn == 0 ? ("bash", ["command": "sleep 0.8"]) : turn == 1 ? ("team", ["action": "progress", "message": "2 of 3 sections"])
                    : ("team", ["action": "post", "message": "The text is in.", "to": ["Iris"], "paths": [file.path]])
            }
            if user.contains("- Iris (you)"), turn == 0 { return ("team", ["action": "wait", "for": ["Juno"], "timeout_seconds": 20]) }
            return ("bash", ["command": "sleep 0.2"])
        }
        let chats = GroupChats.shared, room = chats.start(members: [juno, atlas, iris], target: nil, request: nil)
        defer { chats.delete(room) }
        let said = "Write the launch post. Iris, invite the beta list."
        let shares = WorkSplit.parts(said, among: room.members).map { GroupShare(agentID: room.members[$0.member].id, text: $0.text) }
        check(shares.map(\.agentID) == [juno.id, iris.id], "each sentence goes to one member, by name or in turn")
        chats.post(said, to: room, shares: shares)
        check(room.parts.map(\.title) == ["Write the launch post", "Iris, invite the beta list"], "the parts are listed at once")
        var lines: [String: [String]] = [:]
        func follow() async {
            let until = Date().addingTimeInterval(40)
            while Date() < until, room.busy || room.parts.contains(where: { $0.state == .going }) {
                for p in room.parts {
                    let s = room.liveSession(p.agentID), l = room.line(for: p, phase: s?.phase ?? .idle, begun: s.map { !$0.steps.isEmpty } ?? false)
                    if lines[p.agentID]?.last != l { lines[p.agentID, default: []].append(l) }
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        await follow()
        for m in room.members { line("\(m.name): \(lines[m.id, default: ["not asked"]].joined(separator: " → "))") }
        let asked = model.requests
        check(asked.contains { $0.agent.hasPrefix("Juno") && $0.user.contains(said) && $0.user.contains("- Iris: Iris, invite") }, "a member receives the whole message and who does what")
        check(!asked.contains { $0.agent.hasPrefix("Atlas") }, "a member with no part isn't started")
        check(lines[juno.id]?.contains("2 of 3 sections") == true, "a member's own progress shows")
        check(lines[iris.id]?.contains("Waiting for Juno") == true, "waiting says who for")
        check(lines[iris.id]?.contains("Using what Juno sent") == true, "then what it is using")
        let post = room.messages.first { $0.kind == .post }
        check(post?.to == [iris.id] && post?.attachments == [file.path], "a message between two members says who it is to, with its file")
        check(room.parts.allSatisfy { $0.state == .done }, "every part ends as done")
        chats.post("@Atlas, record a short demo.", to: room)
        check(room.parts.map(\.title) == ["Record a short demo"] && room.parts.first?.agentID == atlas.id, "a new part takes the place of the finished ones")
        await follow()
        chats.post("Write it again. Send it again.", to: room, shares: [.init(agentID: juno.id, text: "Write it again."), .init(agentID: iris.id, text: "Send it again.")])
        try? await Task.sleep(nanoseconds: 300_000_000)
        chats.stop(room)
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(!room.busy && room.parts.filter { $0.state == .stopped }.count == 2 && room.waitingFor.isEmpty, "Stop everyone stops every part")
    }
}
