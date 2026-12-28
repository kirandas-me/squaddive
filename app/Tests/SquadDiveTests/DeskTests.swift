import AppKit
import Testing
@testable import SquadDive

private func agent(_ name: String) -> AgentProfile { AgentProfile(id: name.lowercased(), name: name, color: "#5CADFF", icon: "sparkles", role: "") }
private let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)

@Suite("Carrying agents") @MainActor struct CarryTests {
    @Test func theHintSaysWhatLettingGoDoes() {
        #expect(DragHint.text(grouping: false, name: "Maya", tray: []) == "Hold to bring more than one")
        #expect(DragHint.text(grouping: true, name: "Maya", tray: []) == "Let go here, then bring another")
        #expect(DragHint.text(grouping: true, name: "Maya", tray: ["Juno"]) == "Let go to add Maya to Juno")
        #expect(DragHint.text(grouping: true, name: "Maya", tray: ["Juno", "Maya"]) == "Maya is already here")
    }

    @Test func theTraySaysWhatToDoNext() {
        #expect(BasketView.next(1) == "Hold ⇧ and bring another")
        #expect(BasketView.next(2) == "Drop on a folder, file or window")
    }

    @Test func theTipSaysWhatAnAgentDoesNow() {
        #expect(DockLine.text(waiting: nil, jobs: 0, doing: "") == "Ready when you are")
        #expect(DockLine.text(waiting: nil, jobs: 1, doing: "Sorting invoices\nstep 2") == "Sorting invoices")
        #expect(DockLine.text(waiting: nil, jobs: 3, doing: "x") == "Doing 3 things")
        #expect(DockLine.text(waiting: "Send email", jobs: 2, doing: "x") == "Needs your OK: Send email")
        #expect(DockLine.text(waiting: nil, jobs: 1, doing: String(repeating: "a", count: 90)).count <= 46)
    }

    @Test func aTeamsBoxOpensBesideTheWindow() {
        let window = NSRect(x: 620, y: 300, width: 540, height: 424)
        let team = DropBubbleController.corner(at: NSPoint(x: 900, y: 500), team: true, window: window, in: screen)
        #expect(team == NSPoint(x: 216, y: 574))
        // Never off the left or the bottom, and one agent's box is next to the pointer.
        let low = DropBubbleController.corner(at: NSPoint(x: 100, y: 40), team: true, window: NSRect(x: 60, y: 0, width: 300, height: 200), in: screen)
        #expect(low.x >= screen.minX + 108 && low.y >= screen.minY + 330)
        #expect(DropBubbleController.corner(at: NSPoint(x: 500, y: 600), team: false, window: window, in: screen) == NSPoint(x: 518, y: 574))
        #expect(DropBubbleController.corner(at: NSPoint(x: 1430, y: 600), team: false, window: nil, in: screen).x <= screen.maxX - 440)
    }

    @Test func badgesSitOnTheFileOrInTheTitleBar() {
        #expect(WorkBadges.spot(on: CGRect(x: 100, y: 100, width: 100, height: 96), faces: 1) == CGPoint(x: 162, y: 104))
        #expect(WorkBadges.spot(on: CGRect(x: 600, y: 100, width: 540, height: 424), faces: 2) == CGPoint(x: 1081, y: 107))
    }
}

@Suite("A team's work") @MainActor struct CrewJobTests {
    let team = [agent("Juno"), agent("Maya")]

    @Test func everyoneHearsWhichPartIsTheirs() {
        let parts = WorkSplit.parts("Add up the totals. Chart November.", members: [["juno"], ["maya"]])
        #expect(WorkSplit.request("Add up the totals. Chart November.", parts: parts, names: ["Juno", "Maya"]) == "@Juno Add up the totals.\n@Maya Chart November.")
        #expect(WorkSplit.request("Add up the totals", parts: Array(parts.prefix(1)), names: ["Juno", "Maya"]) == "Add up the totals")
        // Handed to Maya, a part no longer starts with Juno's name.
        let text = "Juno, add up the totals. Chart November.", moved = [0: 1]
        let handed = WorkSplit.request(text, parts: WorkSplit.parts(text, members: [["juno"], ["maya"]], moved: moved), names: ["Juno", "Maya"], moved: moved)
        #expect(handed.hasPrefix("@Maya Add up the totals."))
    }

    @Test func oneRowForEachAgent() {
        let parts = WorkSplit.parts("Add up the totals. Chart November. Write a summary.", members: [["juno"], ["maya"]])
        #expect(CrewJob.rows(team, parts: parts, request: "").map(\.text) == ["Add up the totals. Write a summary", "Chart November"])
        #expect(CrewJob.rows(team, parts: [], request: "Compare these.").map(\.text) == ["Compare these", "Compare these"])
    }

    @Test func theHeadlineFollowsTheWork() {
        #expect(CrewJob.headline(["Juno", "Maya"], [.done, .working]) == "Juno and Maya")
        #expect(CrewJob.headline(["Juno", "Maya"], [.done, .done]) == "Both are done")
        #expect(CrewJob.headline(["Juno", "Maya", "Atlas"], [.done, .done, .done]) == "All three are done")
        #expect(CrewJob.headline(["Juno", "Maya"], [.done, .stopped]) == "1 of 2 are done")
    }

    @Test func aRowFollowsTheRealRun() {
        #expect(CrewJob.state(after: .starting, nil, busy: false, begun: false) == .starting)
        #expect(CrewJob.state(after: .starting, .thinking, busy: true, begun: false) == .starting)
        #expect(CrewJob.state(after: .starting, .acting, busy: true, begun: true) == .working)
        #expect(CrewJob.state(after: .working, .awaitingApproval, busy: true, begun: true) == .waiting)
        #expect(CrewJob.state(after: .working, .done, busy: false, begun: true) == .done)
        #expect(CrewJob.state(after: .working, .failed, busy: false, begun: true) == .stopped)
        #expect(CrewJob.state(after: .starting, .idle, busy: false, begun: false) == .starting)
    }
}

@Suite("The voice bar") struct VoiceSceneTests {
    typealias Sources = VoiceScene.Sources

    @Test func nothingToShowNoBar() { #expect(VoiceScene.of(Sources()) == nil) }

    @Test func liveShowsYourWordsAsTheyCome() {
        var s = Sources(); s.live = .listening
        #expect(VoiceScene.of(s) == .idle("Listening", "Say a name, or point at something"))
        s.caption = "Juno, open"
        #expect(VoiceScene.of(s) == .you("Juno, open", pace: 0))
        // What was heard stays a moment, longer while someone is on it.
        s.caption = ""; s.lastHeard = "Juno, open the budget"; s.heardAgo = 2
        #expect(VoiceScene.of(s) == .you("Juno, open the budget", pace: 0))
        s.heardAgo = 8
        #expect(VoiceScene.of(s) == .idle("Listening", "Say a name, or point at something"))
        s.onIt = true
        #expect(VoiceScene.of(s) == .you("Juno, open the budget", pace: 0))
    }

    @Test func youComeBeforeAnAgent() {
        var s = Sources(); s.live = .listening; s.saying = ("juno", "The total is 7,940."); s.answer = ("maya", "Done.")
        #expect(VoiceScene.of(s) == .them(agent: "juno", "The total is 7,940."))
        s.saying = nil
        #expect(VoiceScene.of(s) == .them(agent: "maya", "Done."))
        s.caption = "wait"
        #expect(VoiceScene.of(s) == .you("wait", pace: 0))
    }

    @Test func holdingTheKeyToTalk() {
        var s = Sources(); s.talk = .listening
        #expect(VoiceScene.of(s) == .idle("Listening", "Let go when you’re done"))
        s.held = false
        #expect(VoiceScene.of(s) == .idle("Listening", "Click Talk again when you’re done"))
        s.talk = .idle; s.transcript = "what is this"; s.transcribedAgo = 0.5
        #expect(VoiceScene.of(s) == .you("what is this", pace: VoiceScene.yours))
        s.transcribedAgo = 5
        #expect(VoiceScene.of(s) == nil)
    }

    @Test func problemsAreSaid() {
        var s = Sources(); s.live = .failed("No microphone")
        #expect(VoiceScene.of(s) == .problem("No microphone"))
        s = Sources(); s.talk = .listening; s.talkProblem = "Can't hear you"
        #expect(VoiceScene.of(s) == .problem("Can't hear you"))
    }

    @Test func onlyShortPlainAnswersFit() {
        #expect(VoiceScene.fits("Northwind went down 70."))
        #expect(!VoiceScene.fits("") && !VoiceScene.fits("One.\n\nTwo.") && !VoiceScene.fits("See [the file](x)") && !VoiceScene.fits(String(repeating: "word ", count: 60)))
    }

    @Test func saysWhatThisIs() {
        let window = DropTarget(kind: .app, title: "Q4 budget", appName: "Numbers", bundleID: "", frame: .zero)
        #expect(PointedAt.line("Juno, what’s going on in these?", window) == "“These” is Q4 budget")
        let file = DropTarget(kind: .file, title: "November.pdf", appName: "Finder", bundleID: "", path: "/Users/Shared/Suppliers/November.pdf", frame: .zero)
        #expect(PointedAt.line("read this", file) == "“This” is November.pdf, in Suppliers")
    }
}

@Suite("Learning by watching") struct LearnTests {
    @Test func aLearnedTaskGetsANameOfItsOwn() {
        #expect(Teach.suggestedName(goal: "log this invoice", apps: [], taken: []) == "Log this invoice")
        #expect(Teach.suggestedName(goal: "", apps: ["Finder", "Numbers", "Numbers"], taken: []) == "Do the Numbers steps")
        #expect(Teach.suggestedName(goal: "Log this invoice", apps: [], taken: [Routine.slug("Log this invoice")]) == "Log this invoice 2")
        #expect(Teach.spoken("Log this invoice") == "log this invoice" && Teach.spoken("PDF export") == "PDF export")
    }

    @Test func stepsReadAsWords() {
        func step(_ kind: String, text: String = "", window: String = "", combo: String? = nil) -> String {
            Teach.line(Demonstration.Step(t: 0, kind: kind, app: "Preview", window: window, text: text, combo: combo)).text
        }
        #expect(step("app", window: "November.pdf") == "Opened November.pdf")
        #expect(step("key", combo: "cmd+c") == "Copied from Preview")
        #expect(step("key", window: "Q4 budget", combo: "cmd+v") == "Pasted it into Q4 budget")
        #expect(step("type", text: "•••") == "Typed something private")
    }

    @Test func thePanelOpensBesideItsButton() {
        let size = NSSize(width: 372, height: 200)
        #expect(Teach.spot(size, beside: NSRect(x: 30, y: 200, width: 32, height: 32), across: false, in: screen).origin == NSPoint(x: 152, y: 197))
        #expect(Teach.spot(size, beside: NSRect(x: 1380, y: 200, width: 32, height: 32), across: false, in: screen).maxX == 1290)
        #expect(screen.contains(Teach.spot(size, beside: nil, across: false, in: screen)))
    }
}

@Suite("Agent colours") struct DeepColourTests {
    @Test(arguments: ["#5CADFF", "#3BE0A6", "#C39BFF", "#FF9B3D", "#5FDCEC", "#FF8FB0", "#FFC04D"])
    func smallWhiteTextReadsOnThem(_ hex: String) throws {
        var a = agent("A"); a.color = hex
        let c = try #require(a.nsTint.deep.usingColorSpace(.sRGB))
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        #expect(1.05 / (l + 0.05) >= 4.5)
    }
}
