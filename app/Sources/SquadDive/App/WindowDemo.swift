import AppKit
import SwiftUI

extension UIDemo {
    /// Films a demo when SQUADDIVE_DEMO_FILM names a file: only SquadDive's own windows, over a plain ground.
    static func filming(_ scenes: () async -> Void) async {
        guard let path = ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_FILM"] else { return await scenes() }
        // The camera only knows an app that has a window.
        let ground = showBackdrop(); defer { ground.close() }
        try? await Task.sleep(for: .seconds(0.8))
        let camera = Probes.Camera()
        await camera.start(to: URL(fileURLWithPath: path), bundles: [], without: [], only: [])
        if let p = camera.problem { print("film: \(p)") }
        await scenes()
        await camera.stop()
        print("film \(path)")
    }

    /// `SquadDive --demo-window` (scratch SQUADDIVE_DATA_DIR only): the window in the moments of its design, for comparing the two.
    static func window() async {
        let env = ProcessInfo.processInfo.environment
        guard env["SQUADDIVE_DATA_DIR"] != nil else { print("needs SQUADDIVE_DATA_DIR"); return }
        let only = (env["SQUADDIVE_DEMO_ONLY"] ?? "").split(separator: ",").map(String.init)
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/window", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let backdrop = showBackdrop()
        defer { backdrop.close() }
        seedWindow()
        let chat = ChatWindowController.shared
        chat.show(agent: Crew.shared.agents.first { $0.name == "Maya" })
        chat.place(NSRect(x: 200, y: 140, width: 1240, height: 820))
        func shot(_ name: String, after s: Double = 1) async {
            guard only.isEmpty || only.contains(where: name.contains) else { return }
            try? await Task.sleep(for: .seconds(s))
            guard let f = chat.frame else { return }
            do { try await capture(f, to: dir.appendingPathComponent(name + ".png")); print("saved \(name)") } catch { print("\(name): \(error.localizedDescription)") }
        }
        func id(_ n: String) -> String { Crew.shared.agents.first { $0.name == n }!.id }
        for mode in (env["SQUADDIVE_DEMO_MODES"] ?? "light,dark").split(separator: ",").map(String.init) {
            Settings.shared.appearance = mode
            chat.look(at: id("Maya")); await shot("\(mode)-chat", after: 1.6)
            chat.toggle(.details); await shot("\(mode)-sheet")
            chat.closeOver()
            chat.look(at: id("Juno")); await shot("\(mode)-juno")
            chat.look(at: id("Iris")); await shot("\(mode)-iris")
            chat.toggle(.background); await shot("\(mode)-tasks")
            chat.closeOver()
            chat.look(at: id("Atlas")); await shot("\(mode)-atlas")
            chat.go(.settings); await shot("\(mode)-settings")
            for t in SettingsTab.allCases where t != .general { chat.go(.settings, settingsTab: t); await shot("\(mode)-set-\(t)", after: 0.7) }
            func wants(_ n: String) -> Bool { only.isEmpty || only.contains { n.contains($0) || $0.contains(n) } }
            if wants("group") { await BoardDemo.group(mode) { await shot(String($0.dropLast(4)), after: 0.1) } }
            if wants("board") { await BoardDemo.board(mode) { await shot(String($0.dropLast(4)), after: 0.01) } }
            if wants("motion") { await BoardDemo.motion(mode) { await shot(String($0.dropLast(4)), after: 0.01) } }
            if wants("connectors") {
                let nav = ExtensionsNav.shared
                MCPHub.shared.sync()
                chat.go(.connectors); await shot("\(mode)-connectors", after: 2)
                nav.tab = .skills; await shot("\(mode)-connectors-skills", after: 1.6)
                nav.tab = .connectors; nav.query = "mail"; await shot("\(mode)-connectors-search", after: 2.2)
                nav.query = ""
            }
            chat.go(.tasks); await shot("\(mode)-page-tasks")
            chat.go(.memory); await shot("\(mode)-page-memory")
            chat.go(.activity); await shot("\(mode)-page-activity")
            let nova = Crew.shared.add("Nova")
            chat.look(at: nova.id); await shot("\(mode)-empty")
            chat.look(at: id("Maya")); Crew.shared.remove(nova.id)
        }
        chat.close()
        print("dir \(dir.path)")
    }

    /// The people and talks of the design, as real sessions, helpers and tasks. Nothing here calls a model.
    static func seedWindow() {
        Spend.shared.samplesOnly = true
        Personality.shared.callMe = "Alex"
        AboutYou.shared.set { $0.age = 34; $0.place = "Lisbon, Portugal" }
        Crew.shared.load()
        let looks = ["Juno": ("Keeps an eye on your day", "#5CADFF"), "Maya": ("Looks after invoices and contracts", "#C39BFF"), "Iris": ("Writes and answers email", "#FF9B3D"), "Atlas": ("Looks after your code", "#3BE0A6")]
        for var a in Crew.shared.agents { if let l = looks[a.name] { a.role = l.0; a.color = l.1; Crew.shared.save(a) } }
        Crew.shared.load()
        func a(_ n: String) -> AgentProfile { Crew.shared.agents.first { $0.name == n } ?? Crew.shared.chief }
        Crew.shared.reorder(["Maya", "Iris", "Atlas"].map { a($0).id })
        for r in ["Write only when something needs you", "Credit notes come off the total"] { _ = Crew.shared.addRule(a("Maya").id, r) }
        Crew.shared.load()
        let cal = Calendar.current
        func at(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date() }
        func talk(_ n: String, _ items: [ChatItem]) -> AgentSession { let s = Crew.shared.session(for: a(n)); s.transcript = items; return s }

        let maya = talk("Maya", [
            ChatItem(role: .assistant, text: "I got something wrong yesterday. I told you Northwind’s November total was ~~$4,180~~, but I had missed a credit note on page 2. It’s **$3,640**, and I’ve fixed the summary.", at: at(9, 2)),
            ChatItem(role: .user, text: "Thanks. Does their contract cap price increases? Also, find somewhere quiet for lunch with Priya on Thursday.", at: at(9, 3)),
            ChatItem(role: .assistant, text: "On both. Keep talking to me while they run.", at: at(9, 3)),
        ])
        func helper(_ name: String, _ doing: String, _ of: AgentSession, _ ago: Double) -> SubagentHub.Child {
            let s = Crew.shared.subtaskSession(for: of.agent)
            s.phase = .acting; s.steps = [Step(icon: "doc", title: doing, state: .running, kind: .tool)]
            return SubagentHub.Child(id: "sa-" + name, name: name, brief: name, session: s, parent: of, parentConversation: of.conversationID, started: Date().addingTimeInterval(-ago))
        }
        let atlas = talk("Atlas", [
            ChatItem(role: .user, text: "The CSV export drops the last row.", at: at(8, 55)),
            ChatItem(role: .assistant, text: "Fixed. The loop stopped one row early. I added a test for it, and all tests pass.", at: at(8, 58)),
        ])
        SubagentHub.shared.pose([helper("Northwind’s price cap", "Reading the contract, page 4 of 11", maya, 41), helper("Lunch with Priya", "Comparing 3 places near her office", maya, 38),
                                 helper("Launch page", "7 of 9 parts", atlas, 192)])
        let ask = "{\"action\":\"tell\",\"agent\":\"Atlas\",\"message\":\"Is the export safe to send? It was missing a row.\"}"
        _ = talk("Juno", [
            ChatItem(role: .assistant, text: "Good morning. Iris needs your OK on one email, and Maya corrected yesterday’s invoice total. Nothing else needs you before 11.", at: at(8, 0)),
            ChatItem(role: .user, text: "Can the export go to our accountant?", at: at(8, 56)),
            ChatItem(role: .assistant, text: "Yes. Atlas fixed the missing row this morning, so it’s complete.", at: at(8, 57),
                     steps: [.init(icon: "person.2", title: "Asked Atlas", ok: true, tool: "crew", input: ask, output: "<crew_reply from=\"Atlas\">\nYes, since 8:55. The last row is back, and I added a test.\n</crew_reply>")]),
        ])
        let iris = talk("Iris", [ChatItem(role: .user, text: "Tell Jake we’d like to renew, and ask for net-45.", at: at(9, 40))])
        iris.lastCommand = "Send the renewal email to Jake"
        iris.liveText = "The email is ready. Should I send it?"
        iris.approval = Approval(title: "Send the renewal email to Jake", detail: "Hi Jake, we’d like to renew. Could we move payment to net-45?")
        iris.phase = .awaitingApproval
        if TaskBoard.shared.tasks.isEmpty {
            func every(_ t: String, _ who: String, _ time: String, _ days: [Int]?) {
                var i = TaskItem(title: t, agentID: a(who).id)
                i.recurrence = .init(dailyAt: time, weekdays: days); i.nextRun = i.recurrence?.next(after: Date()); i.status = .scheduled
                TaskBoard.shared.add(i)
            }
            every("Check the supplier invoices", "Maya", "09:00", [2, 3, 4, 5, 6]); every("Morning summary", "Juno", "08:00", nil)
        }
        if GroupChats.shared.rooms.isEmpty { GroupChats.shared.start(members: ["Juno", "Atlas", "Iris"].map(a), target: nil, request: nil).title = "Launch" }
    }
}
