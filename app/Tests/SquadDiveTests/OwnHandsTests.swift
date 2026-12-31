import AppKit
import Testing
@testable import SquadDive

@Suite("Every agent's own hands")
struct OwnHandsTests {
    /// An agent's press once landed on its own pill, which opened SquadDive in the middle of its work.
    @MainActor @Test func ownWindowsLetAnAgentsPressThrough() async {
        func panel() -> HUDPanel {
            let p = HUDPanel(contentRect: NSRect(x: -4000, y: -4000, width: 20, height: 20), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.orderFrontRegardless(); return p
        }
        let pill = panel(), dock = panel(), cursor = panel()
        defer { [pill, dock, cursor].forEach { $0.orderOut(nil) } }
        cursor.ignoresMouseEvents = true
        #expect(OwnWindows.stepAside([pill, dock, cursor], for: 60))
        #expect(pill.ignoresMouseEvents && dock.ignoresMouseEvents && OwnWindows.areAside)
        // What is asked of a window meanwhile holds afterwards, and not before.
        dock.ignoresMouseEvents = true
        pill.ignoresMouseEvents = false
        #expect(pill.ignoresMouseEvents)
        #expect(!OwnWindows.stepAside([pill, dock, cursor], for: 60))
        OwnWindows.comeBack()
        #expect(!pill.ignoresMouseEvents && dock.ignoresMouseEvents && cursor.ignoresMouseEvents && !OwnWindows.areAside)
    }

    @Test func typingIsWatchableAndNeverSlow() {
        #expect(OwnHands.gap(10) == 0.024)
        #expect(OwnHands.gap(1000) * 1000 < 3.3)
        #expect(OwnHands.gap(100_000) == 0.002)
        #expect(OwnHands.gap(0) > 0)
    }

    @Test func theCursorGoesWhereTextWasJustDrawn() {
        let w = 60, h = 30
        let blank = [UInt8](repeating: 255, count: w * h)
        #expect(OwnHands.changed(from: blank, to: blank, width: w) == nil)
        // A line further up, then new letters on the next one: the end of the lowest line counts.
        var page = blank
        for y in 4..<9 { for x in 5..<50 where x % 3 == 0 { page[y * w + x] = 0 } }
        for y in 14..<19 { for x in 5..<21 where x % 3 == 0 { page[y * w + x] = 0 } }
        #expect(OwnHands.changed(from: blank, to: page, width: w) == CGPoint(x: 19, y: 16))
        // The whole page moved: that isn't typing.
        #expect(OwnHands.changed(from: blank, to: [UInt8](repeating: 0, count: w * h), width: w) == nil)
        #expect(OwnHands.changed(from: blank, to: [0, 1], width: w) == nil)
    }

    @Test func aRenamedDocumentIsStillFoundByItsFirstName() {
        func w(_ id: CGWindowID, _ t: String) -> AppWindows.Window { .init(id: id, title: t, frame: .zero, onScreen: true) }
        let now = [w(1, "Office Move Inventory"), w(2, "Goals")]
        let former: [CGWindowID: Set<String>] = [1: ["office move", "office move inventory"], 2: ["goals", "untitled"], 3: ["untitled"]]
        #expect(HeldWindows.renamed("Office move", in: now, former: former, prefer: nil)?.id == 1)
        #expect(HeldWindows.renamed("Budget", in: now, former: former, prefer: nil) == nil)
        let both: [CGWindowID: Set<String>] = [1: ["untitled"], 2: ["untitled"]]
        #expect(HeldWindows.renamed("Untitled", in: now, former: both, prefer: nil) == nil, "two that had the same name can't be told apart")
        #expect(HeldWindows.renamed("Untitled", in: now, former: both, prefer: 2)?.id == 2)
    }

    @Test func onlyAClickLeavesAWidget() {
        let page = URL(string: "https://example.com/a")!
        #expect(WebPage.leaves(page, clicked: true, newWindow: false, widget: true) == page)
        #expect(WebPage.leaves(page, clicked: false, newWindow: true, widget: true) == nil)
        #expect(WebPage.leaves(URL(string: "file:///etc/hosts")!, clicked: true, newWindow: true, widget: true) == nil)
    }

    @Test @MainActor func aScriptMayOnlyBringForwardWhatItNames() {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        #expect(Front.named(in: #"tell application "Finder" to activate"#, shell: false)(finder))
        #expect(!Front.named(in: #"tell application "Notes" to activate"#, shell: false)(finder))
        #expect(Front.named(in: "cd ~ && open report.pdf", shell: true)(finder))
        #expect(!Front.named(in: "echo reopen", shell: true)(finder))
    }

    @Test func anAgentSlipsInBetweenKeysButNeverIntoAClickAShortcutOrAPassword() {
        func ok(press: Double = 9, move: Double = 9, button: Bool = false, modifier: Bool = false, secret: Bool = false, composing: Bool = false) -> Bool {
            Takeover.canSlipIn(press: press, move: move, button: button, modifier: modifier, secret: secret, composing: composing)
        }
        #expect(ok())
        #expect(!ok(press: 0.4))
        #expect(!ok(move: 0.1))
        #expect(!ok(button: true))
        #expect(!ok(modifier: true))
        #expect(!ok(secret: true))
        #expect(!ok(composing: true))
    }

    @Test @MainActor func theFrontIsTheUsersOnlyAfterTheyWentOnWorking() {
        #expect(!Front.isTheirs)
        Front.$asked.withValue(Date().addingTimeInterval(3600)) { #expect(!Front.isTheirs) }
    }
}
