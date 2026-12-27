import AppKit

/// When the Mac last woke. A request that was open when it went to sleep is dead by then and the network takes a while to come
/// back, so work that fails right after a wake is tried again instead of given up.
@MainActor
final class SleepWatch {
    static let shared = SleepWatch()

    private(set) var lastWake = Date.distantPast
    /// Run a little after a wake, when the network has had time to come back.
    var onWake: [() -> Void] = []
    private var watching: [NSObjectProtocol] = []

    func start() {
        guard watching.isEmpty else { return }
        watching.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                SleepWatch.shared.woke()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                SleepWatch.shared.onWake.forEach { $0() }
            }
        })
    }

    func woke(_ at: Date = Date()) { lastWake = at }

    /// Whether the Mac slept at some point after `start` and has been awake for less than three minutes.
    func justWoke(since start: Date, now: Date = Date()) -> Bool { lastWake > start && now.timeIntervalSince(lastWake) < 180 }
}
