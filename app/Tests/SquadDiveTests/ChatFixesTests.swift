import Foundation
import PDFKit
import Testing
@testable import SquadDive

/// Groups, talks and runs that show in the chat window.
@Suite(.serialized) @MainActor
struct ChatFixesTests {
    init() { TestEnv.loadCrew() }

    private func room(_ id: String) -> GroupChat { GroupChat(id: id, title: "Launch", memberIDs: ["juno", "atlas", "iris"], target: nil) }
    private var iris: AgentProfile { Crew.shared.agents.first { $0.id == "iris" }! }

    // MARK: Groups

    @Test func aDeletedGroupIsNotWrittenBack() {
        let chats = GroupChats(), g = room("g-gone")
        chats.delete(g)
        chats.save(g)
        #expect(!FileManager.default.fileExists(atPath: chats.dir.appendingPathComponent("g-gone.json").path))
    }

    @Test func somebodyWhoLeavesIsStillCalledByName() throws {
        let first = GroupChats(), g = room("g-leave")
        g.messages = [GroupMessage(from: "iris", kind: .reply, text: "Sent.")]
        first.save(g)
        defer { try? FileManager.default.removeItem(at: first.dir.appendingPathComponent("g-leave.json")) }
        let chats = GroupChats()
        chats.load()
        chats.leave(iris)
        let back = try #require(GroupChats().room("g-leave"))
        #expect(back.memberIDs == ["juno", "atlas"])
        #expect(back.messages.last?.text == "\(iris.name) left." && back.messages.last?.kind == .notice)
        #expect(back.name("nobody") == "Someone who left")
        back.memberIDs = []
        #expect(back.name("iris") == iris.name)
    }

    @Test func offersStayUnderTheReplyTheyBelongTo() throws {
        let chats = GroupChats(), g = room("g-offer"), o = Offer(title: "Connect the calendar", actions: [.init(label: "Connect", kind: "sign_in")])
        var m = GroupMessage(from: "iris", kind: .reply, text: "I need the calendar for that."); m.offers = [o]
        g.messages = [m, GroupMessage(from: "atlas", kind: .reply, text: "Done.")]
        chats.save(g)
        defer { try? FileManager.default.removeItem(at: chats.dir.appendingPathComponent("g-offer.json")) }
        let later = GroupChats()
        #expect(later.room("g-offer")?.messages.first?.offers == [o])
        later.resolved(o.id, with: "Connect", in: "g-offer")
        #expect(GroupChats().room("g-offer")?.messages.first?.offers?.first?.resolved == "Connect")
    }

    // MARK: Who said it

    @Test func onlyWhatAnAgentSentShowsAsTheirNote() {
        let me = Crew.shared.chief
        var i = ChatItem(role: .user, text: "\(iris.name): is this how you write it?")
        #expect(SquadNote.received(i, by: me)?.from == iris.name)     // from before it was noted who said it
        i.from = "you"
        #expect(SquadNote.received(i, by: me) == nil)
        i.from = "removed"; i.text = "Rhea: the numbers are in."
        #expect(SquadNote.received(i, by: me)?.from == "Rhea" && SquadNote.received(i, by: me)?.text == "the numbers are in.")
    }

    // MARK: Runs

    @Test func theKeysAnswerWhatIsInView() {
        let a = AgentSession(agent: iris), b = AgentSession(agent: iris), c = AgentSession(agent: iris)
        #expect(ApprovalKeys.pick(front: [a], pills: [b, c]) == nil)
        c.approval = Approval(title: "Send", detail: "")
        #expect(ApprovalKeys.pick(front: [a], pills: [b, c]) === c)
        b.approval = Approval(title: "Send", detail: "")
        #expect(ApprovalKeys.pick(front: [a], pills: [b, c]) === b)
        a.approval = Approval(title: "Send", detail: "")
        #expect(ApprovalKeys.pick(front: [a], pills: [b, c]) === a)
    }

    @Test func aWidgetsRunIsCalledAfterTheWidget() {
        #expect(Background.widget("Dashboard · Sales today") == "Sales today")
        #expect(Background.widget("Dashboard") == nil && Background.widget("Morning") == nil && Background.widget(nil) == nil)
        let s = AgentSession(agent: iris, isSubtask: true)
        s.lastCommand = "Fetch the data and answer with JSON only"; s.origin = "Dashboard · Sales today"
        #expect(Background.title(of: s) == "Sales today")
    }

    @Test func aSavedRunIsCalledByItsOwnTitle() {
        let s = AgentSession(agent: iris, isSubtask: true)
        s.origin = "Morning report"; s.title = "Morning report · Collect the numbers"
        #expect(Background.title(of: s) == "Collect the numbers")
    }

    @Test func aRunApartFromTheChatShowsOnlyItself() async {
        ConversationStore.shared.save(id: "c-before", agentID: "iris", title: "Before", created: Date(), origin: "", transcript: [ChatItem(role: .user, text: "Hi"), ChatItem(role: .assistant, text: "Hello")], messages: [])
        let s = AgentSession(agent: iris, isSubtask: true), thread = ChatThread()
        await thread.follow(s)
        #expect(thread.ready && thread.earlier.isEmpty && !thread.more)
        ConversationStore.shared.delete("c-before", agentID: "iris")
    }

    @Test func startingFreshLeavesTheOldTalkAndSaysSo() {
        let s = AgentSession(agent: iris)
        s.startFresh()
        #expect(s.transcript.isEmpty || ConversationStore.shared.lastChat(iris.id) != nil)
        s.transcript = [ChatItem(role: .user, text: "Hi"), ChatItem(role: .assistant, text: "Hello")]
        let before = s.conversationID
        s.startFresh()
        #expect(s.conversationID != before && s.transcript.map(\.role) == [.notice])
        let after = s.conversationID
        s.startFresh()
        #expect(s.conversationID == after)
    }

    // MARK: Saved talks

    @Test func whatIsSavedWhileTheIndexIsReadIsKept() {
        func meta(_ id: String, _ t: Double, _ title: String) -> ConversationStore.Meta {
            .init(id: id, agentID: "iris", title: title, created: Date(timeIntervalSince1970: 0), updated: Date(timeIntervalSince1970: t), preview: "", turns: 1, origin: "")
        }
        let out = ConversationStore.merged(["iris": [meta("a", 1, "old"), meta("b", 2, "b")], "juno": [meta("j", 1, "j")]], with: ["iris": [meta("a", 5, "new")]])
        #expect(out["iris"]?.map(\.title) == ["new", "b"] && out["juno"]?.count == 1)
    }

    // MARK: What agents remember

    @Test func forgettingOneRuleLeavesTheOthers() throws {
        let text = "\n- Sign off\n- Sign off with Best\n- Never sign off with Best, Kiran\n"
        #expect(try Crew.edited(text, old: "- Sign off", new: nil).get() == "\n- Sign off with Best\n- Never sign off with Best, Kiran\n")
        #expect(try Crew.edited(text, old: "Sign off with Best", new: "Sign off warmly").get().contains("\n- Sign off warmly\n"))
        #expect(throws: Crew.EditFailure.several) { try Crew.edited(text, old: "ign off", new: "x").get() }
        #expect(throws: Crew.EditFailure.missing) { try Crew.edited(text, old: "Regards", new: nil).get() }
        #expect(try Crew.edited(text, old: "Never sign", new: "Do not sign").get().contains("- Do not sign off with Best, Kiran"))
    }

    @Test func rulesAreEditedInTheirOwnPart() {
        let crew = Crew.shared
        _ = crew.addRule("iris", "Short answers"); _ = crew.addRule("iris", "Short answers in the morning")
        #expect(crew.editMemory("iris", target: "rules", op: "remove", old: "- Short answers", new: "").hasPrefix("Updated"))
        #expect(crew.learnedRules("iris").contains("Short answers in the morning") && !crew.learnedRules("iris").contains("Short answers"))
        _ = crew.editMemory("iris", target: "rules", op: "remove", old: "- Short answers in the morning", new: "")
    }
}

/// Taking back what a run did.
@Suite(.serialized) @MainActor
struct UndoRunTests {
    private let dir = TestEnv.dataDir.appendingPathComponent("undo-run-\(UUID().uuidString)")
    private let journal = UndoJournal()
    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: journal.dir, withIntermediateDirectories: true)
    }
    private func path(_ n: String) -> String { dir.appendingPathComponent(n).path }
    private func write(_ t: String, _ n: String) throws { try t.write(toFile: path(n), atomically: true, encoding: .utf8) }
    private func read(_ n: String) -> String? { try? String(contentsOfFile: path(n), encoding: .utf8) }

    /// A run that turns every named file from "before" to "after".
    private func run(_ id: String, _ files: [String]) throws {
        journal.begin(id, agent: "Iris", title: "Edit")
        for f in files {
            try write("before", f + ".kept"); try write("after", f)
            journal.record(id, UndoOp(kind: .modified, path: path(f), backup: path(f + ".kept")))
        }
        #expect(journal.finish(id))
    }

    @Test func whatChangedSinceIsLeftAlone() throws {
        try run("one", ["a.txt", "b.txt"])
        try write("mine", "b.txt")
        let said = journal.undo("one")
        #expect(read("a.txt") == "before" && read("b.txt") == "mine")
        #expect(said.contains("Undid 1 change") && said.contains("b.txt") && said.contains("changed since"))
        #expect(journal.canUndo("one"))
    }

    @Test func anUndoThatCouldNotFinishCanBeTriedAgain() throws {
        try run("two", ["a.txt", "b.txt"])
        try FileManager.default.moveItem(atPath: path("b.txt.kept"), toPath: path("away"))
        #expect(journal.undo("two").contains("Couldn't restore b.txt"))
        #expect(journal.canUndo("two"))
        try write("mine again", "a.txt")
        try FileManager.default.moveItem(atPath: path("away"), toPath: path("b.txt.kept"))
        #expect(journal.undo("two").hasPrefix("Undid Iris's 1 change"))
        #expect(read("b.txt") == "before" && read("a.txt") == "mine again" && !journal.canUndo("two"))
        #expect(journal.undo("two") == "Nothing to undo.")
    }

    @Test func aFileARunMadeStaysOnceSomebodyWroteInIt() throws {
        journal.begin("three", agent: "Iris", title: "New")
        try write("draft", "new.txt")
        journal.record("three", UndoOp(kind: .created, path: path("new.txt")))
        journal.finish("three")
        try write("draft and more", "new.txt")
        #expect(journal.undo("three").hasPrefix("Nothing was undone."))
        #expect(read("new.txt") == "draft and more")
    }

    @Test func twoEditsOfOneFileGoBackToTheFirst() throws {
        journal.begin("four", agent: "Iris", title: "Twice")
        try write("first", "k1"); try write("second", "k2"); try write("third", "a.txt")
        journal.record("four", UndoOp(kind: .modified, path: path("a.txt"), backup: path("k1")))
        journal.record("four", UndoOp(kind: .modified, path: path("a.txt"), backup: path("k2")))
        journal.finish("four")
        #expect(journal.undo("four").hasPrefix("Undid Iris's 2 changes"))
        #expect(read("a.txt") == "first" && !journal.canUndo("four"))
    }
}

/// What the canvas opens and how it reads it.
@Suite struct CanvasTests {
    private let dir: URL
    init() throws {
        dir = TestEnv.dataDir.appendingPathComponent("canvas \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    private func file(_ n: String, _ t: String = "x") throws -> String {
        let u = dir.appendingPathComponent(n)
        try t.write(to: u, atomically: true, encoding: .utf8)
        return u.path
    }

    @MainActor @Test func filesWithSpacesInTheirNamesAreFound() throws {
        // Paths are only looked for where people keep files, and the tests' folder is under /var.
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("squad files \(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func make(_ n: String) throws -> String { let p = home.appendingPathComponent(n).path; try "x".write(toFile: p, atomically: true, encoding: .utf8); return p }
        let a = try make("Q3 report, final.pdf"), b = try make("notes.txt")
        #expect(PathFinder.find(in: "I saved it as `\(a)`.") == [a])
        #expect(PathFinder.find(in: "Both are ready: \(a) and \(b).") == [a, b])
        #expect(PathFinder.find(in: "See (\(b)), and \(home.path)/missing file.pdf") == [b])
        #expect(PathFinder.find(in: "Open \(a.replacingOccurrences(of: " ", with: "\\ "))") == [a])
        #expect(PathFinder.find(in: "Nothing at /private/tmp/ here").isEmpty)
    }

    @MainActor @Test func openingAChangedFileAgainReadsItAgain() throws {
        let p = try file("a.md", "one"), m = CanvasModel()
        m.open(p)
        let first = try #require(m.current)
        m.open(p)
        #expect(m.current?.version == first.version && m.opened == 2)
        try "one and two".write(toFile: p, atomically: true, encoding: .utf8)
        m.open(p)
        #expect(m.items.count == 1 && m.current?.id == first.id && m.current?.version != first.version)
        #expect(m.open(dir.appendingPathComponent("gone.md").path).hasPrefix("Error"))
    }

    @Test func aHugeFileIsReadOnlyToItsLimit() throws {
        let u = URL(fileURLWithPath: try file("long.txt", String(repeating: "é", count: 100)))
        let t = try #require(TextFile.read(u, cap: 51))
        #expect(t.cut && t.text == String(repeating: "é", count: 25))
        #expect(TextFile.read(u, cap: 200)?.cut == false)
        #expect(TextFile.read(u, cap: 200)?.text.count == 100)
    }

    @Test func linesAreCountedOnce() {
        let s = CodeText.lineStarts("ab\ncd\r\n\nlast" as NSString)
        #expect(s == [0, 3, 7, 8])
        #expect([0, 2, 3, 7, 8, 11].map { LineNumberRuler.line(at: $0, in: s) } == [1, 1, 2, 3, 4, 4])
        #expect(CodeText.lineStarts("" as NSString) == [0] && CodeText.lineStarts("a\n" as NSString) == [0, 2])
    }

    @Test func spreadsheetDatesReadAsDates() {
        let styles = Data(##"<styleSheet><numFmts><numFmt numFmtId="164" formatCode="[$-409]d\ mmm\ yyyy;@"/><numFmt numFmtId="165" formatCode="#,##0.00&quot; days&quot;"/><numFmt numFmtId="166" formatCode="[h]:mm"/></numFmts><cellStyleXfs><xf numFmtId="14"/></cellStyleXfs><cellXfs><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="22"/><xf numFmtId="20"/><xf numFmtId="166"/></cellXfs></styleSheet>"##.utf8)
        let sheet = Data(#"<worksheet><sheetData><row r="1"><c r="A1" s="1"><v>45730</v></c><c r="B1" s="2"><v>45730</v></c><c r="C1" s="3"><v>12.5</v></c><c r="D1" s="4"><v>45730.75</v></c><c r="E1" s="5"><v>0.375</v></c><c r="F1" s="6"><v>1.25</v></c><c r="G1"><v>45730</v></c></row></sheetData></worksheet>"#.utf8)
        let s = XLSX.DateStyles.parse(styles)
        #expect(XLSX.SheetCells.parse(sheet, strings: [], dates: s) == [["2025-03-14", "2025-03-14", "12.5", "2025-03-14 18:00", "09:00", "30:00", "45730"]])
        #expect(s.text(1, style: 1) == "1900-01-01" && s.text(61, style: 1) == "1900-03-01")
        s.from1904 = true
        #expect(s.text(0, style: 1) == "1904-01-01")
        #expect(XLSX.DateStyles.shape("0.00E+00") == nil && XLSX.DateStyles.shape("General") == nil && XLSX.DateStyles.shape("mmm-yy") == .date)
    }

    @MainActor @Test func aNewSearchInAPDFStartsOver() throws {
        let text = NSAttributedString(string: "alpha beta alpha gamma", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        text.draw(at: NSPoint(x: 20, y: 100))
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        let doc = try #require(PDFDocument(data: data as Data)), state = PDFState()
        state.find("alpha", in: doc); #expect(state.matches.count == 2 && state.matchIndex == 0)
        state.find("alpha", in: doc); #expect(state.matchIndex == 1)
        state.find("alph", in: doc); #expect(state.matches.count == 2 && state.matchIndex == 0)
        state.find("omega", in: doc); #expect(state.matches.isEmpty && state.searched == "omega")
        state.clear(); #expect(state.searched == nil)
    }

    @MainActor @Test func aDownloadNeverTakesTheNameOfAnotherFile() throws {
        _ = try file("report.pdf"); _ = try file("report 2.pdf"); _ = try file("LICENSE")
        #expect(WebPage.free("report.pdf", in: dir).lastPathComponent == "report 3.pdf")
        #expect(WebPage.free("LICENSE", in: dir).lastPathComponent == "LICENSE 2")
        #expect(WebPage.free("../../new.txt", in: dir).path == dir.appendingPathComponent("new.txt").path)
        #expect(WebPage.free("", in: dir).lastPathComponent == "Download")
    }
}
