import AppKit
import SwiftUI

/// You always outrank the agent. Watches for *your* mouse and keyboard (Friday's own synthetic events carry
/// `Input.marker`): while you're using them, screen actions wait, and they resume ~0.7 s after you stop.
/// Esc pressed twice within a second stops every running agent and leaves Live mode.
@MainActor
final class Takeover {
    static let shared = Takeover()

    private var monitors: [Any] = []
    private(set) var lastUserInput = Date.distantPast
    private var lastEsc = Date.distantPast

    /// True while you're moving the mouse or typing.
    var userActive: Bool { Date().timeIntervalSince(lastUserInput) < 0.7 }

    func install() {
        guard monitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.saw(e) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.saw(e); return e }) { monitors.append(m) }
    }

    /// Screen tools running now. While one runs, keystrokes are the agent's; while a script drives the screen
    /// (System Events keystrokes and clicks carry no tag), every event is.
    private var agentTools = 0
    private var agentScripts = 0
    func agentInput(_ script: Bool, begin: Bool) {
        let d = begin ? 1 : -1
        agentTools = max(0, agentTools + d)
        if script { agentScripts = max(0, agentScripts + d) }
    }

    private func saw(_ e: NSEvent) {
        if let cg = e.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == Input.marker { return }
        if agentScripts > 0 { return }
        if agentTools > 0, e.type == .keyDown, e.keyCode != 53 { return }
        // Our own cursor moves land here too when the tag doesn't survive; ignore events right after we posted.
        if e.type == .mouseMoved, Date().timeIntervalSince(Input.lastPost) < 0.25 { return }
        if e.type == .keyDown, e.keyCode == 53 {
            let now = Date()
            if now.timeIntervalSince(lastEsc) < 1.0, somethingRunning {
                lastEsc = .distantPast
                LiveMode.shared.stopEverything()
                return
            }
            lastEsc = now
        }
        lastUserInput = Date()
        if LiveMode.shared.isOn, anyDriving, !LiveMode.shared.userHasControl {
            LiveMode.shared.userHasControl = true
            clearWhenIdle()
        }
    }

    /// "You have control" goes away once you've let go.
    private func clearWhenIdle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            if self.userActive { self.clearWhenIdle() } else { LiveMode.shared.userHasControl = false }
        }
    }

    private var somethingRunning: Bool { LiveMode.shared.isOn || Crew.shared.sessions.contains { $0.isBusy && $0.origin.isEmpty } }
    private var anyDriving: Bool { Crew.shared.sessions.contains { $0.phase == .acting } }

    /// Called before an action that drives the screen: waits while you're using the mouse or keyboard.
    /// Returns how long it waited.
    func yield() async -> TimeInterval {
        let t0 = Date()
        guard userActive else { return 0 }
        if LiveMode.shared.isOn { LiveMode.shared.userHasControl = true; clearWhenIdle() }
        while userActive, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        LiveMode.shared.userHasControl = false
        return Date().timeIntervalSince(t0)
    }
}

/// A brief ring where the agent clicks, so you can follow what it's doing at full speed. Hidden from screen capture,
/// so the agent's own screenshots never see it.
@MainActor
enum AgentCursor {
    private static var pool: [NSPanel] = []

    nonisolated static func pulse(at p: CGPoint) {
        DispatchQueue.main.async { show(at: p) }
    }

    private static func show(at p: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let size: CGFloat = 56
        // Input points are top-left global; AppKit windows are bottom-left.
        let frame = NSRect(x: p.x - size / 2, y: primary.frame.maxY - p.y - size / 2, width: size, height: size)
        let panel = pool.popLast() ?? make(size)
        panel.setFrame(frame, display: false)
        panel.contentView = NSHostingView(rootView: ClickRing(size: size))
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            panel.orderOut(nil)
            if pool.count < 6 { pool.append(panel) }
        }
    }

    private static func make(_ size: CGFloat) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.sharingType = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }
}

private struct ClickRing: View {
    let size: CGFloat
    @State private var on = false
    var body: some View {
        ZStack {
            Circle().stroke(Palette.cyan, lineWidth: 2.5)
                .scaleEffect(on ? 1 : 0.25).opacity(on ? 0 : 0.95)
            Circle().fill(Palette.cyan.opacity(0.35))
                .frame(width: size * 0.28, height: size * 0.28)
                .scaleEffect(on ? 0.6 : 1).opacity(on ? 0 : 1)
        }
        .frame(width: size, height: size)
        .shadow(color: Palette.cyan.opacity(0.8), radius: 6)
        .onAppear { withAnimation(.easeOut(duration: 0.5)) { on = true } }
    }
}
