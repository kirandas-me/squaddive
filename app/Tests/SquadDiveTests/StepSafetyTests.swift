import CoreGraphics
import Foundation
import Testing
@testable import SquadDive

/// Steps that must not go wrong quietly: sending twice, typing into another window, pressing what doesn't react.
@Suite("Step safety") @MainActor
struct StepSafetyTests {
    // MARK: Sending once

    private func outward(_ steps: [[String: Any]], label: String? = nil) -> [[String]] {
        var typed: SendOnce.Typed = []
        return steps.compactMap { SendOnce.outward($0, typed: &typed, label: $0["click"] == nil ? nil : label) }
    }

    @Test func aReturnAfterTextSendsThatText() {
        #expect(outward([["type": "hello"], ["key": "return"]]) == [["hello"]])
        #expect(outward([["type": "hello\n"]]) == [["hello"]])
        #expect(outward([["type": "hel"], ["type": "lo"], ["key": "cmd+Return"]]) == [["hel", "lo"]])
        #expect(outward([["type": "hello"], ["click": "Send"]], label: "Send") == [["hello"]])
        #expect(outward([["type": "old"], ["type": "new", "into": "Message"], ["key": "enter"]]) == [["new"]])
    }

    @Test func otherStepsSendNothing() {
        #expect(outward([["key": "return"], ["type": "draft"], ["key": "tab"], ["scroll": "down"], ["click": "Next"]]).isEmpty)
        #expect(outward([["type": "a\n"], ["key": "return"]]) == [["a"]])
        #expect(outward([["click": "Pay now"]], label: "Pay now") == [["pay now"]])
        #expect(SendOnce.sends(label: "Place order") && SendOnce.sends(label: "Send button") && !SendOnce.sends(label: "Sender") && !SendOnce.sends(label: "Cancel"))
    }

    @Test func theSameThingIsRecognisedHoweverItIsSent() {
        let s = Sent(key: SendOnce.key("Messages", ["hello"]), what: "sent “hello”", at: Date(), by: "a")
        #expect(SendOnce.same(s, app: "messages", ["hello"]) && SendOnce.same(s, app: "Messages", ["left over", "hello"]))
        #expect(!SendOnce.same(s, app: "Mail", ["hello"]) && !SendOnce.same(s, app: "Messages", ["hello", "you"]))
    }

    @Test func anInterruptedCallIsHeldBackOnce() {
        let hand = Hand(key: "test-send", agentID: "a", name: "A", color: "#fff")
        Hand.$current.withValue(hand) {
            SendOnce.doubt([Sent(key: "tool|x", what: "sent it", at: Date(), by: hand.key)])
            #expect(SendOnce.inDoubt(hand: hand.key))
            #expect(SendOnce.repeated(key: "y") == nil && SendOnce.repeated(key: "x")?.what == "sent it" && SendOnce.repeated(key: "x") == nil)
            SendOnce.doubt([Sent(key: "tool|x", what: "sent it", at: Date().addingTimeInterval(-SendOnce.doubtLasts - 1), by: hand.key)])
            #expect(!SendOnce.inDoubt(hand: hand.key))
        }
    }

    @Test func aRestartKnowsWhatWentOut() throws {
        var e = RunLedger.Entry(id: "u-1", agentID: "a", conversationID: "c-1", command: "write to them", goalObjective: nil, origin: "", startedAt: Date(), updatedAt: Date())
        #expect(!RunLedger.resumeNote(for: e).contains("Just before the restart"))
        e.sent = [Sent(key: "messages|hello", what: "sent “hello” in Messages", at: Date(), by: "x")]
        e.dryRun = true
        #expect(RunLedger.resumeNote(for: e).contains("- sent “hello” in Messages ("))
        let enc = JSONEncoder(), dec = JSONDecoder()
        #expect(try dec.decode(RunLedger.Entry.self, from: enc.encode(e)) == e)
        // Entries written by earlier versions have neither field.
        var old = try #require(try JSONSerialization.jsonObject(with: enc.encode(e)) as? [String: Any])
        old["sent"] = nil; old["dryRun"] = nil
        let read = try dec.decode(RunLedger.Entry.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(read.sent == nil && read.dryRun == nil && read.command == "write to them")
    }

    // MARK: A turn that broke off

    @Test func aBrokenTurnKeepsWhatRan() throws {
        let exec = AgentSession.ExecState()
        exec.blocks = [["type": "text", "text": "On it."], ["type": "server_tool_use", "id": "s1"], ["type": "tool_use", "id": "t1", "name": "bash", "input": ["command": "ls"]],
                       ["type": "tool_use", "id": "t2", "name": "open", "input": [:] as [String: Any]], ["type": "tool_use", "id": "t3", "name": "open", "input": [:] as [String: Any]]]
        exec.results["t1"] = ["type": "tool_result", "tool_use_id": "t1", "content": "a.txt"]
        exec.started = ["t1", "t2"]
        let a = AgentSession.ActStream()
        let run = Act.Run(app: nil, appName: nil); run.done = 1; run.ran = [["type": "hi\n"]]
        run.sent = [Sent(key: "screen|hi", what: "sent “hi”", at: Date(), by: "x")]
        a.run = run
        exec.acts = ["t4": a, "t5": AgentSession.ActStream()]
        let t = try #require(AgentSession.partialTurn(exec, "Dropped."))
        #expect(t.said.compactMap { $0["id"] as? String } == ["t1", "t2", "t3", "t4"])
        #expect(t.results.compactMap { $0["tool_use_id"] as? String } == ["t1", "t2", "t3", "t4"])
        let said = t.results.compactMap { $0["content"] as? String }
        #expect(said[0] == "a.txt" && said[1].contains("may or may not have happened") && said[2] == "Dropped. This was not run." && said[3].contains("You sent “hi”."))
        #expect(((t.said.last?["input"] as? [String: Any])?["steps"] as? [[String: Any]])?.count == 1)
    }

    @Test func aTurnThatDidNothingLeavesNothing() {
        let exec = AgentSession.ExecState()
        exec.blocks = [["type": "thinking", "thinking": "hm"], ["type": "text", "text": "Let me"]]
        exec.acts = ["t1": AgentSession.ActStream()]
        #expect(AgentSession.partialTurn(exec, "Dropped.") == nil)
    }

    // MARK: The keyboard

    @Test func aStolenKeyboardIsNoticed() {
        let mine = KeyboardGuard.Place(front: 1, focus: 1, window: 10)
        #expect(!KeyboardGuard.stolen(mine, by: mine))
        #expect(KeyboardGuard.stolen(mine, by: .init(front: 2, focus: 2, window: 20)))
        #expect(KeyboardGuard.stolen(mine, by: .init(front: 2, focus: 2, window: 20), windowMayChange: true))
        #expect(KeyboardGuard.stolen(mine, by: .init(front: 1, focus: 1, window: 11)))
        #expect(!KeyboardGuard.stolen(mine, by: .init(front: 1, focus: 1, window: 11), windowMayChange: true))
        #expect(KeyboardGuard.stolen(mine, by: .init(front: 1, focus: 3, window: 10)))
        // macOS doesn't always answer, and a click may not have brought its app forward yet.
        #expect(!KeyboardGuard.stolen(mine, by: .init(front: 1, focus: nil, window: nil)))
        #expect(!KeyboardGuard.stolen(.init(front: 2), by: mine, was: 1))
        // Right after a switch the app before can still be named as the one in front.
        #expect(!KeyboardGuard.stolen(.init(front: 2, focus: 1, window: 20), by: mine))
        #expect(!KeyboardGuard.stolen(.init(front: nil, focus: nil, window: nil), by: mine))
    }

    @Test func onlySomeKeysMayMoveTheKeyboard() {
        for k in ["a", "x", "shift+a", "tab", "space", "down"] { #expect(KeyboardGuard.reach(of: k) == .none, "\(k)") }
        for k in ["return", "Escape", "cmd+t", "cmd+n", "ctrl+c"] { #expect(KeyboardGuard.reach(of: k) == .window, "\(k)") }
        for k in ["cmd+tab", "cmd+space", "alt+space", "cmd+shift+tab", "cmd+q"] { #expect(KeyboardGuard.reach(of: k) == .app, "\(k)") }
    }

    @Test func textGoesOutInSmallPieces() {
        let text = "Dear all,\nthis is a longer line with 👩‍👩‍👧‍👦 in it\tend\n"
        let p = KeyboardGuard.pieces(text)
        #expect(p.joined() == text && p.allSatisfy { $0.utf16.count <= 18 } && p.filter { $0 == "\n" }.count == 2)
    }

    // MARK: Nothing changes

    @Test func onlyActingOnAStillPictureCounts() {
        var g = StillGuard()
        for _ in 1..<StillGuard.warn { #expect(g.note("act", changed: false) == nil) }
        #expect(g.note("act", changed: nil) == nil && g.note("bash", changed: nil) == nil)
        #expect(g.note("act", changed: false)?.contains("changed nothing visible") == true)
        for _ in StillGuard.warn..<StillGuard.limit { _ = g.note("act", changed: false) }
        #expect(g.stuck)
        #expect(g.refuse().contains("last 8 actions") && !g.stuck)
        #expect(g.note("act", changed: true) == nil && g.count == 0)
        // Looking again and again without doing anything is waiting.
        for _ in 0..<20 { _ = g.note("screenshot", changed: false) }
        #expect(g.count == 0)
        _ = g.note("left_click", changed: nil); _ = g.note("screenshot", changed: false)
        #expect(g.count == 1)
        #expect(StillGuard.counts([["click": "a"]]) && !StillGuard.counts([["wait": 100]]) && !StillGuard.counts([["click": "Refresh"], ["wait": 2000]]))
    }

    @Test @MainActor func aWindowThatOnlyStopsBeingActiveHasNotChanged() {
        let active = StillGuard.Look(cells: [UInt8](repeating: 200, count: StillGuard.columns * StillGuard.rows))
        let dimmed = StillGuard.Look(cells: [UInt8](repeating: 160, count: StillGuard.columns * StillGuard.rows))
        let w: CGWindowID = 4_000_000_001
        #expect(Act.noteChange(w, active, active: true) == nil)
        #expect(Act.noteChange(w, dimmed, active: false) == nil)
        #expect(Act.noteChange(w, dimmed, active: false) == false)
        #expect(Act.noteChange(w, active, active: false) == true)
    }

    @Test func aCaretAndThePointerAreNoChange() {
        let blank = StillGuard.Look(cells: [UInt8](repeating: 0, count: StillGuard.columns * StillGuard.rows))
        func with(_ xs: Range<Int>, _ ys: Range<Int>, pointer: CGPoint? = nil) -> StillGuard.Look {
            var l = blank; l.pointer = pointer
            for y in ys { for x in xs { l.cells[y * StillGuard.columns + x] = 255 } }
            return l
        }
        #expect(!StillGuard.differs(blank, blank))
        #expect(!StillGuard.differs(blank, with(100..<102, 50..<60)))
        #expect(StillGuard.differs(blank, with(100..<104, 50..<53)))
        // In a small window the same caret covers more columns.
        var small = with(100..<104, 50..<60); small.caret = 6
        #expect(!StillGuard.differs(blank, small))
        #expect(!StillGuard.differs(blank, with(236..<244, 146..<154, pointer: CGPoint(x: 0.5, y: 0.5))))
    }
}
