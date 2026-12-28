import AppKit
import SwiftUI

/// Background mode: agents keep working, but nothing they do pops up — no HUD pills, no canvas or window jumping
/// forward, no agent-driven view switching. Results land in the chat, the dashboard and notifications instead.
/// What answers something you just did (push-to-talk, the command bar, "Hey SquadDive" feedback, alarms you set) still shows.
/// Toggle: crew dock (moon button), the Agents menu, Settings › Advanced › On screen, or ⌃⌥B.
@MainActor
final class BackgroundMode: ObservableObject {
    static let shared = BackgroundMode()
    @Published private(set) var isOn: Bool = UserDefaults.standard.bool(forKey: "backgroundMode")

    func set(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: "backgroundMode")
        if on { for s in Crew.shared.sessions where s.hudVisible && s.approval == nil { s.dismissHUD() } }
    }

    func toggle() { set(!isOn) }

    /// Whether an agent run may put something in front of the user right now.
    static func mayInterrupt(_ session: AgentSession?) -> Bool {
        if shared.isOn { return false }
        // Proactive/background runs (heartbeat, reminders, channels, webhooks) never grab the screen.
        if let s = session, !s.origin.isEmpty { return false }
        return true
    }
}
