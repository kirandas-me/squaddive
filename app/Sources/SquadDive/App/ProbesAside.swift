import AppKit
import SwiftUI

extension Probes {
    private final class Ground: NSView {
        var presses = 0
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { presses += 1; print("press"); fflush(stdout) }
    }

    /// `--aside-probe`: the real pointer presses where an agent's pill lies over another program's window: that program gets the
    /// press, and the pill doesn't open SquadDive. The program is this one again, with `ground` and its place on the screen.
    /// Waits until nobody has used the Mac for a moment, and puts the pointer back.
    @MainActor static func aside() async {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let place = NSRect(x: vf.midX - 330, y: vf.minY + 20, width: 660, height: 260)
        if CommandLine.arguments.contains("ground") {
            let p = PanelFactory.make(HUDPanel.self, root: EmptyView(), size: place.size)
            p.contentView = Ground(); p.backgroundColor = .darkGray; p.level = .floating
            p.setFrame(place, display: true); p.orderFrontRegardless()
            await pause(25); return
        }
        print("— Presses go through SquadDive's own windows —")
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "✓" : "✗") \(what)"); fflush(stdout) }
        guard AXIsProcessTrusted() else { print("· Accessibility isn't allowed here: skipping"); return }
        let quiet = { [CGEventType.mouseMoved, .leftMouseDown, .keyDown, .scrollWheel].allSatisfy { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) > 8 } }
        for _ in 0..<60 where !quiet() { await pause(0.5) }
        guard quiet() else { print("· somebody is using the Mac: skipping"); return }

        let ground = Process(), out = Pipe()
        ground.executableURL = Bundle.main.executableURL; ground.arguments = ["--aside-probe", "ground"]; ground.standardOutput = out
        var heard = ""
        out.fileHandleForReading.readabilityHandler = { h in let t = String(decoding: h.availableData, as: UTF8.self); DispatchQueue.main.async { heard += t } }
        do { try ground.run() } catch { check(false, "the other program starts: \(error.localizedDescription)"); return }
        defer { ground.terminate() }
        func through() -> Int { heard.components(separatedBy: "press").count - 1 }

        Crew.shared.load()
        var opened = 0
        let session = AgentSession(agent: Crew.shared.chief)
        let pill = PanelFactory.make(HUDPanel.self, root: SessionPill(session: session) { opened += 1 }.padding(20), size: NSSize(width: 300, height: 90))
        let fit = pill.contentView?.fittingSize ?? pill.frame.size
        pill.setFrame(NSRect(x: place.midX - fit.width / 2, y: place.midY - fit.height / 2, width: fit.width, height: fit.height), display: true)
        pill.orderFrontRegardless()
        await pause(1.5)
        let top = NSScreen.screens[0].frame.maxY, home = Input.cursor
        let spot = CGPoint(x: pill.frame.midX, y: top - pill.frame.midY)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // As a user presses it, which is also how it went before.
        for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: spot, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        await pause(0.6)
        check(opened == 1 && through() == 0, "the user's own press opens it (opened \(opened), through \(through()))")

        opened = 0; heard = ""
        for i in 0..<7 { await OwnWindows.clear(); Input.click(at: CGPoint(x: spot.x + CGFloat(i * 3), y: spot.y)); await pause(0.03) }
        check(OwnWindows.areAside, "the pill is out of the way while an agent presses")
        await pause(1)
        check(opened == 0 && through() == 7, "an agent's 7 presses go to the other program (opened \(opened), through \(through()))")
        check(!OwnWindows.areAside && !pill.ignoresMouseEvents, "and then it can be pressed again")

        opened = 0; heard = ""
        for _ in 0..<8 { OwnWindows.comeBack(); await pause(0.15); await OwnWindows.clear(); Input.click(at: spot) }
        await pause(1)
        check(opened == 0 && through() == 8, "so does the first press, 8 times over (opened \(opened), through \(through()))")

        opened = 0; heard = ""
        for t in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: spot, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        await pause(0.6)
        check(opened == 1 && through() == 0, "the user's next press opens it (opened \(opened), through \(through()))")
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "the front app stayed the same")
        CGWarpMouseCursorPosition(home)
        pill.orderOut(nil)
    }
}
