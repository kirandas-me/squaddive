import AppKit
import Carbon
import SwiftUI

/// You always outrank the agent. Watches for *your* mouse and keyboard (SquadDive's own synthetic events carry
/// `Input.marker`): while you're using them, screen actions wait, and they resume ~0.7 s after you stop.
/// Esc pressed twice within a second stops every running agent and leaves Live mode.
@MainActor
final class Takeover {
    static let shared = Takeover()

    private var monitors: [Any] = []
    private(set) var lastUserInput = Date.distantPast
    /// The last key, click or scroll in another app, or key in SquadDive: moving the mouse or clicking about in SquadDive isn't work an agent could get in the way of.
    private(set) var lastWork = Date.distantPast
    /// The last click or shortcut: what comes to the front right after it was the user's choice.
    private(set) var lastSwitch = Date.distantPast
    /// The last click, drag or scroll, and the last time the mouse only moved.
    private var lastPress = Date.distantPast, lastMove = Date.distantPast
    private var lastEsc = Date.distantPast

    /// True while you're moving the mouse or typing.
    var userActive: Bool { Date().timeIntervalSince(lastUserInput) < 0.7 }

    /// The user's last key or click asked for this action, so it isn't them taking control back.
    func handOver() { lastUserInput = .distantPast }

    /// Keys of the user's that were held back and are passed on now.
    func typed() { lastUserInput = Date(); lastWork = lastUserInput }

    func install() {
        guard monitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.saw(e, elsewhere: true) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.saw(e, elsewhere: false); return e }) { monitors.append(m) }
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

    private func saw(_ e: NSEvent, elsewhere: Bool) {
        if let cg = e.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == Input.marker { return }
        // Esc from a real keyboard is the user's even then: no process has sent it.
        let real = e.type == .keyDown && e.keyCode == 53 && e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0
        if agentScripts > 0, !real { return }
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
        if e.type == .mouseMoved { lastMove = lastUserInput } else if e.type != .keyDown { lastPress = lastUserInput }
        if e.type == .keyDown || elsewhere && e.type != .mouseMoved { lastWork = lastUserInput }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type) || e.type == .keyDown && !e.modifierFlags.isDisjoint(with: [.command, .control]) { lastSwitch = lastUserInput }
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

    private var somethingRunning: Bool { LiveMode.shared.isOn || Crew.shared.anythingToStop }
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

    /// Shorter in the checks, to have many of these moments.
    var patience: TimeInterval = 1.2

    /// Called before the front is borrowed for a moment. A pause of the user's is best, but somebody who types on and on doesn't
    /// make one, and their keys are held and passed on meanwhile: after `patience` a moment between two keys will do.
    func opening() async {
        let t0 = Date()
        while userActive, !Task.isCancelled {
            if Date().timeIntervalSince(t0) > patience, betweenKeys { return }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private var betweenKeys: Bool {
        Self.canSlipIn(press: Date().timeIntervalSince(lastPress), move: Date().timeIntervalSince(lastMove), button: NSEvent.pressedMouseButtons != 0,
                       modifier: !NSEvent.modifierFlags.isDisjoint(with: [.command, .control, .option]), secret: IsSecureEventInputEnabled(), composing: Self.composes)
            && KeyHold.shared.works
    }

    /// Not while they are at something with the mouse or in the middle of a shortcut, and not where keys can't be held: a password
    /// field keeps them to itself, and an input method would lose the word it is putting together.
    nonisolated static func canSlipIn(press: TimeInterval, move: TimeInterval, button: Bool, modifier: Bool, secret: Bool, composing: Bool) -> Bool {
        press > 1 && move > 0.2 && !button && !modifier && !secret && !composing
    }

    /// Whether words are put together from several keys, as for Chinese or Japanese.
    private static var composes: Bool {
        guard let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p = TISGetInputSourceProperty(s, kTISPropertyInputSourceType) else { return false }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String != kTISTypeKeyboardLayout as String
    }

    /// Before an action with the real mouse and keyboard while the user is working with them too: a short pause isn't an
    /// invitation. Returns false when they keep at it for longer than `limit`.
    func letGo(for pause: TimeInterval = 2.5, limit: TimeInterval = 10) async -> Bool {
        let t0 = Date()
        while Date().timeIntervalSince(lastUserInput) < pause {
            if Task.isCancelled || Date().timeIntervalSince(t0) > limit { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }
}
