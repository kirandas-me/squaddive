import SwiftUI

/// Pictures of the board, the group chat and the connectors page with sample content, for `--demo-gallery` in a scratch folder.
/// Names: board, group.
@MainActor
enum BoardDemo {
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func board(_ mode: String, shot: (String) async -> Void) async {
        let dash = Dashboard.shared, desk = BoardDesk.shared, chat = ChatWindowController.shared, kept = dash.widgets
        kept.forEach { dash.remove($0.id) }
        chat.go(.chat); await wait(0.9)
        chat.go(.dashboard); await wait(1.4)
        await shot("\(mode)-board-empty.png")
        fill(); chat.go(.chat); await wait(0.9)
        chat.go(.dashboard); await wait(1.6)
        await shot("\(mode)-board.png")
        desk.sample(.init(agentID: "maya", text: "Signups")); await wait(1.4)
        await shot("\(mode)-board-making.png")
        dash.add(widget("signups", "Signups", "metric", "maya", ["value": 212, "delta": "18% more than last week", "style": "bar", "trend": [20, 31, 26, 38, 34, 44, 52]]), at: 0)
        desk.sampleTaken(by: "signups"); await wait(0.22)
        await shot("\(mode)-board-reveal.png")
        await wait(1.2)
        dash.patchData("jake", ["needsYou": false, "outcome": "Sent to Jake"]); await wait(1.2)
        await shot("\(mode)-board-made.png")
        dash.widgets.forEach { dash.remove($0.id) }
        kept.forEach { dash.add($0) }
        desk.clear()
    }

    /// The connectors page, in a window of its own until the main window has a place for it.
    static func connectors(_ mode: String, capture: (NSWindow, String) async -> Void) async {
        let nav = ExtensionsNav.shared
        nav.tab = .connectors; nav.place = .list; nav.query = ""
        MCPHub.shared.sync()
        let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1116, height: 740), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.titlebarAppearsTransparent = true
        w.contentView = NSHostingView(rootView: ConnectorsPage().background(DS.page))
        w.orderFront(nil); await wait(1.6)
        await capture(w, "\(mode)-connectors.png")
        nav.tab = .skills; await wait(1.6)
        await capture(w, "\(mode)-connectors-skills.png")
        nav.tab = .connectors; await wait(0.4); nav.query = "mail"; await wait(2.2)
        await capture(w, "\(mode)-connectors-search.png")
        nav.query = ""; w.close()
    }

    private static func pose(_ room: GroupChat, _ id: String, _ phase: AgentSession.Phase, writing: String = "") {
        guard let s = GroupChats.shared.session(room, id) else { return }
        s.liveText = writing; s.phase = phase; s.hudVisible = false
    }

    static func group(_ mode: String, shot: (String) async -> Void) async {
        let chat = ChatWindowController.shared, crew = Crew.shared
        guard let atlas = crew.agent(named: "atlas"), let iris = crew.agent(named: "iris") else { return }
        let juno = crew.chief, room = GroupChats.shared.start(members: [juno, atlas, iris], target: nil, request: nil)
        room.title = "Launch"
        chat.showGroup(room.id); await wait(1.4)
        await shot("\(mode)-group-empty.png")
        let file = Brand.dataDir.appendingPathComponent("Launch text.md")
        try? Data("# Launch".utf8).write(to: file)
        room.messages += [
            GroupMessage(from: "you", kind: .user, text: "Get the launch ready for Monday: the text, the page and the beta invites."),
            GroupMessage(from: juno.id, kind: .post, text: "I’ll write the text. You’ll have the headline first, Atlas.", to: [atlas.id]),
            GroupMessage(from: atlas.id, kind: .post, text: "Good. I’ll leave room for three sections.", to: [juno.id]),
            GroupMessage(from: juno.id, kind: .post, text: "Headline and all three sections are in.", attachments: [file.path], to: [atlas.id]),
            GroupMessage(from: iris.id, kind: .post, text: "Atlas, tell me when the page is up. The invites link to it.", to: [atlas.id]),
        ]
        var text = GroupPart(agentID: juno.id, text: "Launch text."), page = GroupPart(agentID: atlas.id, text: "Launch page.")
        text.state = .done; page.note = "Building, 7 of 9 parts"
        room.parts = [text, page, GroupPart(agentID: iris.id, text: "Beta invites.")]
        room.waitingFor = [iris.id: [atlas.id]]
        pose(room, atlas.id, .acting)
        await wait(1.4)
        await shot("\(mode)-group.png")
        chat.draft = "Write the launch post. Record a short demo. Invite the beta list."; await wait(1.0)
        await shot("\(mode)-group-assign.png")
        chat.draft = ""
        let shares = [GroupShare(agentID: juno.id, text: "Write the launch post."), GroupShare(agentID: iris.id, text: "Record a short demo."), GroupShare(agentID: iris.id, text: "Invite the beta list.")]
        room.messages.append(GroupMessage(from: "you", kind: .user, text: shares.map(\.text).joined(separator: " "), shares: shares))
        room.give(shares)
        pose(room, juno.id, .thinking, writing: "On it")
        pose(room, iris.id, .thinking)
        await wait(1.4)
        await shot("\(mode)-group-talk.png")
        room.close(juno.id, stopped: false); room.waitingFor = [:]; room.close(atlas.id, stopped: false); room.close(iris.id, stopped: false)
        for m in room.members { pose(room, m.id, .idle) }
        await wait(1.0)
        await shot("\(mode)-group-done.png")
        GroupChats.shared.delete(room); chat.groupID = nil
    }

    private static func widget(_ id: String, _ title: String, _ kind: String, _ owner: String, _ data: [String: Any], cols: Int = 1, rows: Int = 1, actions: [DashAction]? = nil) -> DashWidget {
        var w = DashWidget(id: id, title: title, kind: kind, owner: owner, data: Dashboard.json(data))
        w.cols = cols; w.rows = rows; w.actions = actions; w.lastRefresh = Date()
        return w
    }

    private static func fill() {
        let day = Calendar.current.startOfDay(for: Date()), iso = ISO8601DateFormatter()
        func at(_ h: Double) -> String { iso.string(from: day.addingTimeInterval(h * 3600)) }
        let now = Double(Calendar.current.component(.hour, from: Date()))
        let hours = (0..<8).map { String(format: "2026-01-01T%02d:00", 12 + $0) }
        let all = [
            widget("cloud", "Cloud bill", "chart", "atlas", ["series": [420, 455, 430, 510, 560, 620], "labels": ["Jun", "Jul", "Aug", "Sep", "Oct", "Nov"], "unit": "$"], cols: 2),
            widget("today", "Today", "events", Crew.shared.chief.id, ["items": [
                ["title": "Standup", "start": at(now), "location": "10 minutes"], ["title": "Jake, renewal", "start": at(now + 1.5), "note": "He wants two years"],
                ["title": "Lunch with Dana", "start": at(now + 3), "location": "Gail’s"], ["title": "Design review", "start": at(now + 5), "note": "Maya has the board"]]], rows: 2),
            widget("fare", "Lisbon to New York", "metric", Crew.shared.chief.id, ["value": 418, "unit": "$", "delta": "Down $64 since Monday", "trend": [482, 482, 470, 470, 445, 418]]),
            widget("jake", "Jake", "markdown", "iris", ["needsYou": true, "text": "Jake asks for **two years at $80 a seat**. That’s 5% under your floor."], cols: 2,
                   actions: [DashAction(label: "Offer $84", prompt: "Offer $84"), DashAction(label: "Accept", prompt: "Accept")]),
            widget("sky", "Weather", "weather", Crew.shared.chief.id, ["location": "Lisbon", "place": "Lisbon, PT", "current": ["temperature_2m": 18.2, "apparent_temperature": 17.6, "weather_code": 3, "time": "2026-01-01T12:15"],
                                                            "hourly": ["time": hours, "precipitation_probability": [6, 8, 14, 24, 58, 88, 96, 72], "temperature_2m": [18, 18, 17, 17, 16, 15, 15, 14]]]),
            widget("tests", "Nightly tests", "metric", "atlas", ["value": 212, "unit": "passing", "note": "Two were slow", "marks": (0..<28).map { [9, 22].contains($0) ? "slow" : "ok" }]),
            widget("launch", "Launch", "counter", "maya", ["value": 7, "goal": 9, "unit": "done", "reset": "never"]),
            widget("mail", "Waiting for you", "list", "iris", ["items": [["title": "Jake Moreno", "subtitle": "Renewal terms"], ["title": "Northwind", "subtitle": "Invoice 2041"], ["title": "Dana", "subtitle": "Thursday"]]], cols: 2),
        ]
        all.forEach { Dashboard.shared.add($0) }
    }
}
