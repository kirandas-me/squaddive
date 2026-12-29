import AppKit
import Testing
@testable import SquadDive

/// Commands with a slash, times, the dock's place, the agents' browser and what else on the desktop needs no window.
@Suite("Slash commands") @MainActor
struct SlashTests {
    private func read(_ t: String, group: Bool = false) -> Slash? { Slash.read(t, skills: ["Weekly-Report", "goal-setting"], group: group) }

    @Test func commandsAreRead() {
        #expect(read("/goal tidy up\nand report") == .goal("tidy up\nand report"))
        #expect(read("/GOAL\ttidy up") == .goal("tidy up"))
        #expect(read("/task Buy milk") == .task("Buy milk"))
        #expect(read("/every 30m look at the mail") == .repeated(.init(everyMinutes: 30), "look at the mail"))
        #expect(read("/new") == .new("") && read("/new about Rome") == .new("about Rome"))
        #expect(read("/undo") == .undo && read("/tasks") == .board)
        #expect(read("/weekly-report for May") == .skill(name: "Weekly-Report", rest: "for May"))
    }

    @Test("A time of day", arguments: [("/daily 9:30pm x", "21:30"), ("/daily 9:30 pm x", "21:30"), ("/daily 9pm x", "21:00"), ("/daily 12am x", "00:00"),
                                       ("/daily 12:15 PM x", "12:15"), ("/daily 07:05 x", "07:05"), ("/daily 9.30 x", "09:30"), ("/daily 8 a.m. x", "08:00")])
    func daily(_ text: String, _ at: String) { #expect(read(text) == .repeated(.init(dailyAt: at), "x")) }

    @Test("What can't be read says why", arguments: ["/daily 25:99 x", "/daily 9 x", "/daily 13pm x", "/daily 0pm x", "/daily 9:30", "/daily x", "/every 0m x", "/every -5m x", "/every 30m",
                                                    "/every soon x", "/every 99999999999999999h x", "/goal", "/task ", "/undo that", "/tasks buy milk"])
    func wrong(_ text: String) {
        guard case .wrong(let why)? = read(text) else { Issue.record("\(text) was taken"); return }
        #expect(!why.isEmpty && why.count < 80)
    }

    @Test func anythingElseIsOrdinaryText() {
        for t in ["/Users/me/notes.txt", "/tmp", "/what is this", "/", "/ goal x", "goal x", "/goal/x", "// note"] { #expect(read(t) == nil, "\(t)") }
    }

    @Test func aGroupHasNoCommandsForOneAgent() {
        for t in ["/goal x", "/every 5m x", "/daily 9:00 x", "/undo", "/new"] { if case .wrong? = read(t, group: true) {} else { Issue.record("\(t) in a group") } }
        #expect(read("/task x", group: true) == .task("x"))
        let words = Slash.hints(for: "/", in: .group, skills: []).map(\.word)
        #expect(words == ["task", "tasks", "dream"])
    }

    @Test func theListFollowsWhatIsTyped() {
        func words(_ t: String) -> [String] { Slash.hints(for: t, in: .chat, skills: [("tally", "Counts")]).map(\.word) }
        #expect(words("/").count == 6)
        #expect(words("/ta") == ["task", "tasks", "tally"])
        #expect(words("/tmp/x").isEmpty && words("/task ").isEmpty && words("task").isEmpty)
    }

    @Test func filesGoAlongWhereTheyCan() {
        #expect(read("/goal x")!.takesFiles && read("/weekly-report")!.takesFiles && read("/task x")!.takesFiles && !read("/undo")!.takesFiles)
    }

    @Test func intervals() {
        #expect(CommandRouter.parseInterval("2d") == 2880)
        for s in ["0m", "0", "-1", "9999999999h", "m", "3w"] { #expect(CommandRouter.parseInterval(s) == nil, "\(s)") }
    }

    @Test func whatAnAgentSchedulesIsReadTheSameWay() {
        var t = TaskItem(title: "x")
        #expect(TaskBoard.applySchedule(&t, ["daily_at": "9:30pm"]) == nil && t.recurrence?.dailyAt == "21:30")
        #expect(TaskBoard.applySchedule(&t, ["daily_at": "25:99"]) != nil && TaskBoard.applySchedule(&t, ["every_minutes": 0]) != nil)
        #expect(TaskBoard.parseWhen("25:99") == nil && TaskBoard.parseWhen("9:75") == nil)
        #expect(TaskBoard.parseWhen("9:30pm").map { Calendar.current.component(.hour, from: $0) } == 21)
        // One saved before with a time as it was typed.
        let next = TaskItem.Recurrence(dailyAt: "9:30pm").next(after: Date())
        #expect(Calendar.current.component(.hour, from: next) == 21)
    }
}

@Suite("Dock place")
struct DockPlaceTests {
    let one = NSRect(x: 0, y: 0, width: 1000, height: 800), two = NSRect(x: 1000, y: 0, width: 1000, height: 800)
    let size = NSSize(width: 90, height: 400)
    private func spot(_ e: DockController.Edge, tucked: Bool, on s: NSRect, others: [NSRect]) -> (frame: NSRect, unseen: Bool) {
        DockController.spot(e, anchor: CGPoint(x: 0.5, y: 0.5), size: size, tucked: tucked, on: s, visible: s.insetBy(dx: 0, dy: 20), others: others)
    }

    @Test func itSlidesOverAFreeEdge() {
        let r = spot(.left, tucked: true, on: one, others: [two])
        #expect(!r.unseen && r.frame.maxX == 7 && r.frame.size == size)
        #expect(spot(.right, tucked: true, on: two, others: [one]).frame.minX == 1993)
    }

    @Test func betweenTwoDisplaysItStaysOnItsOwn() {
        for (e, s, o) in [(DockController.Edge.right, one, two), (.left, two, one)] {
            let r = spot(e, tucked: true, on: s, others: [o])
            #expect(r.unseen && s.contains(r.frame) && r.frame.width == 7 && !o.intersects(r.frame))
            let out = spot(e, tucked: false, on: s, others: [o])
            #expect(!out.unseen && s.contains(out.frame) && out.frame.size == size)
        }
    }
}

@Suite("Desktop")
struct DesktopTests {
    @Test func aPlaceOnAPageIsTwoNumbers() {
        #expect(AgentBrowser.place("120, 48.5") == CGPoint(x: 120, y: 48.5))
        #expect(AgentBrowser.place("120") == nil && AgentBrowser.place("a,b") == nil && AgentBrowser.place("1,2,3") == nil && AgentBrowser.place("nan,2") == nil)
    }

    @Test func onlyTheBrowserOnOurPortAndProfileIsOurs() {
        let ours = ["/Applications/Chrome", "--remote-debugging-port=9333", "--user-data-dir=/a/b", "--headless=new"]
        #expect(AgentBrowser.isOwn(ours, port: 9333, profile: "/a/b") && AgentBrowser.isHidden(ours))
        #expect(!AgentBrowser.isOwn(ours, port: 933, profile: "/a/b"))
        #expect(!AgentBrowser.isOwn(ours, port: 9333, profile: "/a"))
        #expect(!AgentBrowser.isOwn(ours + ["--type=renderer"], port: 9333, profile: "/a/b"))
        #expect(!AgentBrowser.isOwn(["/Applications/Chrome"], port: 9333, profile: "/a/b") && !AgentBrowser.isHidden(["/Applications/Chrome"]))
    }

    @Test func whatAgentsDoIsNotTheUsersToShow() {
        #expect(Demonstration.isAgents(mark: Input.marker, from: 0, scripts: false))
        #expect(!Demonstration.isAgents(mark: 0, from: 0, scripts: true))
        #expect(!Demonstration.isAgents(mark: 0, from: Int64(getpid()), scripts: true))
    }

    @Test func aSkillCountsOnlyWhenItWasWritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)"), one = dir.appendingPathComponent("one")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!Demonstration.isWritten(about: "file-it", since: Date(), in: dir))
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try "Run `routine run file-it` first.".write(to: one.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        #expect(Demonstration.isWritten(about: "file-it", since: Date(), in: dir))
        #expect(!Demonstration.isWritten(about: "other", since: Date(), in: dir))
        #expect(!Demonstration.isWritten(about: "file-it", since: Date().addingTimeInterval(60), in: dir))
    }

    @Test @MainActor func anAgentFromAPluginHasAFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-\(UUID().uuidString)"), agents = dir.appendingPathComponent("agents")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try "---\nname: code-reader\n---\nReads.".write(to: agents.appendingPathComponent("reader.md"), atomically: true, encoding: .utf8)
        #expect(Crew.pluginFile(of: "plugin-code-reader", in: [dir])?.lastPathComponent == "reader.md")
        #expect(Crew.pluginFile(of: "plugin-reader", in: [dir]) == nil)
    }

    // MARK: The user's browser

    private let chrome = Browser.Target(bundleID: "com.google.Chrome", name: "Google Chrome", safari: false), safari = Browser.Target(bundleID: "com.apple.Safari", name: "Safari", safari: true)

    @Test @MainActor func everyWindowIsListed() {
        let f = "\u{1F}", r = "\u{1E}"
        let rows = Browser.parse(["7", "70", "true", "https://a.example/", "A"].joined(separator: f) + r + ["9", "90", "false", "missing value", ""].joined(separator: f) + r
                                 + ["9", "91", "true", "https://b.example/", "B"].joined(separator: f) + r + ["12", "", "false", "", ""].joined(separator: f) + r)
        #expect(rows.map(\.window) == [1, 2, 2, 3])
        #expect(rows.map(\.tab.count) == [1, 2, 2, 1] && rows[1].tab.url.isEmpty)
        #expect(rows.last?.tab.tab == "")
        // By their ids, so one that moves meanwhile isn't left out.
        for t in [chrome, safari] { #expect(Browser.listScript(t).contains("get id of every window")) }
    }

    @Test @MainActor func aDroppedAgentGetsThePageItIsOver() {
        let s = TargetDetector.pageScript(bundle: "com.google.Chrome", kind: "chromium", window: 5, rect: CGRect(x: 10, y: 20, width: 300, height: 200), url: "https://a.example/?q=\"x\"")
        #expect(s.contains("(item 1 of b) = 10 and (item 2 of b) = 20") && s.contains(#"https://a.example/?q=\"x\""#) && !s.contains("front window"))
        #expect(TargetDetector.pageScript(bundle: "com.apple.Safari", kind: "safari", window: 5, rect: .zero, url: nil).contains("window id 5"))
        if let dir = ProcessInfo.processInfo.environment["SCRIPTS_TO"] {
            for (n, x) in [("c1", Browser.listScript(chrome)), ("s1", Browser.listScript(safari)), ("c2", s), ("s2", TargetDetector.pageScript(bundle: "com.apple.Safari", kind: "safari", window: 5, rect: .zero, url: nil))] {
                try? x.write(toFile: dir + "/\(n).applescript", atomically: true, encoding: .utf8)
            }
        }
    }
}
