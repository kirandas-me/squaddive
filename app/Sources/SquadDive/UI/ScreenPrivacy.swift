import AppKit
import SwiftUI

/// Visibility controls for SquadDive's own windows.
/// - Hide from screen sharing: every SquadDive window (main window, crew dock, HUD pills, canvas, overlays) is excluded
///   from screen sharing, recordings and screenshots, while staying visible to you. Toggle: the Agents menu, Settings, ⌃⌥H.
/// - Crew dock visibility: show or hide the floating dock. Toggle: SquadDive's icon by the clock, the View menu, Settings, the dock's ⋯ menu, ⌃⌥D.
@MainActor
final class ScreenPrivacy: ObservableObject {
    static let shared = ScreenPrivacy()

    @Published private(set) var hideFromCapture: Bool = UserDefaults.standard.bool(forKey: "hideFromScreenShare")
    @Published private(set) var dockVisible: Bool = !UserDefaults.standard.bool(forKey: "dock.hidden")

    /// Set by the app delegate: shows/hides the dock panel.
    var dockSetter: ((Bool) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    private init() {
        let nc = NotificationCenter.default
        // New windows and panels appear all the time (HUD pills, canvas, labels): re-apply whenever one shows up.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didChangeScreenNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScreenPrivacy.shared.apply() }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in ScreenPrivacy.shared.apply() }
        }
    }

    func start() { apply() }

    func setHideFromCapture(_ on: Bool) {
        hideFromCapture = on
        UserDefaults.standard.set(on, forKey: "hideFromScreenShare")
        apply()
    }

    func toggleHideFromCapture() { setHideFromCapture(!hideFromCapture) }

    func setDockVisible(_ on: Bool) {
        dockVisible = on
        dockSetter?(on)
    }

    func toggleDock() { setDockVisible(!dockVisible) }

    /// Called by the dock itself when it shows or hides by any route.
    func dockDidChange(visible: Bool) { if dockVisible != visible { dockVisible = visible } }

    func apply() {
        let want: NSWindow.SharingType = hideFromCapture ? .none : .readOnly
        for w in NSApp.windows where w.sharingType != want { w.sharingType = want }
    }
}
