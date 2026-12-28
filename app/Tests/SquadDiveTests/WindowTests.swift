import CoreGraphics
import Foundation
import Testing
@testable import SquadDive

/// Which window, page and tab an agent is in, and when what it saw no longer holds.
@Suite("Windows") @MainActor
struct WindowTests {
    private func window(_ id: Int, pid: Int32 = 7, title: String = "", on: Bool = true, layer: Int = 0, size: CGSize = CGSize(width: 800, height: 600)) -> [String: Any] {
        [kCGWindowNumber as String: CGWindowID(id), kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowName as String: title,
         kCGWindowIsOnscreen as String: on, kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": size.width, "Height": size.height] as [String: CGFloat]]
    }

    @Test func listsAnAppsWindowsFrontToBackWithHiddenOnesLast() {
        let info = [window(1, title: "Hidden", on: false), window(2, title: "Front"), window(3, pid: 8, title: "Other app"), window(4, title: "Menu", layer: 101),
                    window(5, size: CGSize(width: 20, height: 20)), window(6, title: "Back"), window(2, title: "Front"), window(7, on: false)]
        #expect(AppWindows.parse(info, pid: 7).map(\.id) == [2, 6, 1, 7])
    }

    @Test func findsAWindowByTitle() {
        let w = [window(1, title: "Report draft"), window(2, title: "Report"), window(3, title: "Notes")].flatMap { AppWindows.parse([$0], pid: 7) }
        #expect(AppWindows.match("report", in: w)?.id == 2, "an exact title wins over one that contains it")
        #expect(AppWindows.match("repo", in: w, prefer: 2)?.id == 2, "the window already in hand wins a tie")
        #expect(AppWindows.match("draft", in: w)?.id == 1)
        #expect(AppWindows.match("budget", in: w) == nil && AppWindows.match(" ", in: w) == nil)
    }

    @Test func knowsWhenThePageIsADifferentOne() {
        #expect(AppWindows.samePage("https://a.com/x?step=1", "https://a.com/x/?step=2#top"))
        #expect(!AppWindows.samePage("https://a.com/x", "https://a.com/y"))
        #expect(!AppWindows.samePage("https://a.com/", "https://b.com/"))
        #expect(!AppWindows.samePage("file:///a.txt", "file:///b.txt"))
        #expect(AppWindows.samePage(nil, "https://a.com"), "an app that doesn't say can't be held to it")
    }

    @Test("Only a document an app draws itself may get a press twice, never a control")
    func pressesAreOnlyRepeatedOnDrawnDocuments() {
        #expect(Act.isDrawn(role: "AXScrollArea") && Act.isDrawn(role: "AXLayoutArea"))
        for r in ["AXButton", "AXWebArea", "AXGroup", "AXCell", "AXImage", "AXLink", nil] { #expect(!Act.isDrawn(role: r)) }
    }

    @Test func windowsWithoutATitleCanBeNamed() {
        let info = [window(1), window(2, title: "Memo"), window(3), window(4), window(5, on: false)]
        // 4 is a helper the app doesn't count as a window, 5 isn't shown.
        let w = AppWindows.named(AppWindows.parse(info, pid: 7), real: [1, 2, 3, 5])
        #expect(w.map(\.title) == ["(no title)", "Memo", "(no title) 2", "", ""])
        #expect(AppWindows.match("(no title)", in: w)?.id == 1 && AppWindows.match("(no title) 2", in: w)?.id == 3)
        #expect(AppWindows.names(w, except: 2) == "“(no title)”, “(no title) 2”")
    }

    @Test func aDocumentThatRenamesItselfIsStillTheSameOne() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("Untitled.numbers"), new = dir.appendingPathComponent("Monthly Revenue.numbers")
        try Data().write(to: new)
        #expect(AppWindows.renamed(old.absoluteString, to: new.absoluteString))
        #expect(!AppWindows.renamed(old.absoluteString, to: dir.appendingPathComponent("x/Monthly Revenue.numbers").absoluteString))
        try Data().write(to: old)
        #expect(!AppWindows.renamed(old.absoluteString, to: new.absoluteString), "both files exist, so another one was opened")
        #expect(!AppWindows.renamed("https://a.com/x", to: "https://a.com/y"))
    }

    @Test func coordinatesFollowAWindowThatMoved() {
        let then = CGRect(x: 100, y: 100, width: 800, height: 600), now = then.offsetBy(dx: 50, dy: -20)
        // A pop-over made the picture start left of the window; it was taken at half size.
        let p = HeldWindows.point(CGPoint(x: 60, y: 40), origin: CGPoint(x: 80, y: 100), scale: 0.5, then: then, now: now)
        #expect(p == CGPoint(x: 250, y: 160))
        #expect(!HeldWindows.resized(then, now))
        #expect(HeldWindows.resized(then, CGRect(x: 100, y: 100, width: 700, height: 600)))
    }

    @Test func noticesWhenTheScreenIsNoLongerWhatWasSeen() {
        func w(_ id: CGWindowID, _ pid: pid_t, _ app: String, _ x: CGFloat) -> SeenScreen.Window { .init(id: id, pid: pid, app: app, title: "", frame: CGRect(x: x, y: 0, width: 100, height: 100)) }
        let a = SeenScreen.Seen(front: 1, windows: [w(1, 1, "Mail", 0), w(2, 2, "Notes", 200)])
        let b = SeenScreen.Seen(front: 3, windows: [w(3, 3, "Chat", 0), w(1, 1, "Mail", 0), w(2, 2, "Notes", 200)])
        #expect(SeenScreen.changed(from: a, to: b, at: CGPoint(x: 50, y: 50))?.contains("Chat is at that spot now, not Mail") == true)
        #expect(SeenScreen.changed(from: a, to: b, at: CGPoint(x: 250, y: 50)) == nil, "nothing changed where it clicks")
        #expect(SeenScreen.changed(from: a, to: b, at: nil)?.contains("Chat is in front now") == true)
        #expect(SeenScreen.changed(from: a, to: a, at: nil) == nil)
    }

    @Test func followsItsTab() {
        func t(_ w: String, _ id: String, _ url: String, _ n: Int) -> HeldTabs.Tab { .init(window: w, tab: id, url: url, count: n) }
        // Chromium: the id says it all, even in another window.
        #expect(HeldTabs.find(t("1", "10", "a", 2), in: [t("2", "10", "b", 1)], stableIDs: true)?.window == "2")
        #expect(HeldTabs.find(t("1", "10", "a", 2), in: [t("1", "11", "a", 2)], stableIDs: true) == nil)
        // Safari numbers tabs by position: an earlier one closed, so ours moved up.
        #expect(HeldTabs.find(t("1", "3", "c", 3), in: [t("1", "1", "a", 2), t("1", "2", "c", 2)], stableIDs: false)?.tab == "2")
        #expect(HeldTabs.find(t("1", "2", "b", 3), in: [t("1", "1", "a", 2), t("1", "2", "c", 2)], stableIDs: false) == nil)
    }

    @Test func readsTheTabList() {
        let f = "\u{1F}", r = "\u{1E}"
        let l = Browser.parse(["5\(f)50\(f)true\(f)https://a.com\(f)A", "5\(f)51\(f)false\(f)missing value\(f)New tab", "6\(f)60\(f)true\(f)https://b.com\(f)B"].joined(separator: r) + r)
        #expect(l.map(\.window) == [1, 1, 2] && l.map(\.active) == [true, false, true])
        #expect(l[1].tab.url.isEmpty && l[0].tab.count == 2)
    }

    @Test func theStreamKnowsTheWindowBeforeTheFirstStep() {
        var s = StepStream()
        #expect(s.feed(#"{"app":"Chrome","window":"Report \"A\"","steps":[{"click":"#).isEmpty)
        #expect(s.app == "Chrome" && s.window == "Report \"A\"" && s.appKnown)
        #expect(s.feed(#""OK"}]}"#).count == 1)
    }

    /// Numbers from an older read, or another agent's, must never name something else.
    @Test func pageElementNumbersAreNeverReused() {
        func first(_ s: String) -> Int { Int(s.components(separatedBy: "var id=i+").last!.prefix { $0.isNumber }) ?? 0 }
        let a = first(Browser.readScript(maxChars: 100)), b = first(Browser.readScript(maxChars: 100))
        #expect(b - a >= 200)
    }
}

@MainActor @Suite struct TypingTests {
    @Test func halfASentenceKeepsItsPlace() {
        let now = Date()
        #expect(Typing.isBusy(text: "Chart what each", since: now.addingTimeInterval(-2), now: now))
        #expect(!Typing.isBusy(text: "", since: now, now: now))
        #expect(!Typing.isBusy(text: nil, since: now, now: now))
        #expect(!Typing.isBusy(text: "left behind", since: now.addingTimeInterval(-60), now: now))
    }
}

@Suite struct BrowserWordsTests {
    @Test func stepsOnAPageReadLikeWords() {
        #expect(Browser.did("click", "Go") == "Clicked Go")
        #expect(Browser.did("fill", "From") == "Filled in From")
        #expect(Browser.did("scroll_to", "US dollar") == "Scrolled to US dollar")
        #expect(Browser.did("click", "") == "Clicked something on the page")
        #expect(Browser.site("https://www.openstreetmap.org/directions?from=a") == "openstreetmap.org")
        #expect(Browser.site("not an address") == "not an address")
    }
    @Test @MainActor func aTeammateIsNamedInTheStep() {
        #expect(AgentSession.pendingTitle("crew", ["action": "tell", "agent": "Maya"]) == "Telling Maya…")
        #expect(AgentSession.pendingTitle("crew", ["action": "tell", "agent": "Maya", "wait": true]) == "Asking Maya…")
        #expect(AgentSession.pendingTitle("crew", ["action": "status"]) == "Checking on the others…")
        #expect(AgentSession.pendingTitle("browser_navigate", ["url": "https://www.ecb.europa.eu/x"]) == "Opening ecb.europa.eu…")
    }
}

@Suite struct CaretTests {
    let text = "We make time for it. See you soon!\nThe Toronto team\n" as NSString
    @Test func aClickLandsBeforeOrAfterTheCharacterUnderIt() {
        let s = CFRange(location: 21, length: 1), box = CGRect(x: 100, y: 0, width: 8, height: 16)
        #expect(Act.caret(char: s, box: box, click: CGPoint(x: 101, y: 8), in: text) == 21)
        #expect(Act.caret(char: s, box: box, click: CGPoint(x: 107, y: 8), in: text) == 22)
    }
    @Test func aClickPastTheEndStaysOnItsLine() {
        let end = CFRange(location: 34, length: 1)
        #expect(Act.caret(char: end, box: CGRect(x: 200, y: 0, width: 4, height: 16), click: CGPoint(x: 400, y: 8), in: text) == 34)
        #expect(Act.caret(char: CFRange(location: text.length, length: 0), box: .zero, click: .zero, in: text) == text.length)
    }
    @Test func theAgentIsToldWhereTheCursorIs() {
        #expect(Act.whereabouts(21, in: text) == "between “We make time for it. ” and “See you soon!”")
        #expect(Act.whereabouts(34, in: text) == "at the end of the line, after “me for it. See you soon!”")
        #expect(Act.whereabouts(35, in: text) == "at the start of the line, before “The Toronto team”")
        #expect(Act.whereabouts(text.length, in: text) == "on an empty line")
    }
}
