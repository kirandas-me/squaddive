import AppKit

/// An agent that works on the screen gets a picture of it without SquadDive's own windows, so it can't know that a pill, the
/// dock or a chat lies where it presses. While its pointer is at work, those let everything through to what it sees there:
/// a press must not open SquadDive, end Live, or answer what only the user may answer.
@MainActor
enum OwnWindows {
    private static let aside = NSHashTable<NSWindow>.weakObjects()
    private static var back: DispatchWorkItem?
    static var areAside: Bool { back != nil }

    /// Before an agent uses the real pointer. macOS takes a moment to let presses through a window, and a press before that
    /// would still land on it, so this waits whenever something had to move.
    static func clear() async {
        guard stepAside() else { return }
        try? await Task.sleep(nanoseconds: 50_000_000)
        stepAside()
    }

    /// Called again with every move, press and scroll. A moment after the last one, the windows are back.
    @discardableResult
    static func stepAside(for seconds: TimeInterval = 0.6) -> Bool {
        guard NSApp != nil else { return false }   // unit tests have no app
        return stepAside(NSApp.windows, for: seconds)
    }

    /// Whether any of them was in the way.
    @discardableResult
    static func stepAside(_ windows: [NSWindow], for seconds: TimeInterval) -> Bool {
        let inTheWay = windows.filter { $0.isVisible && !$0.ignoresMouseEvents }
        for w in inTheWay {
            if let p = w as? HUDPanel { p.steppedAside = true } else { w.ignoresMouseEvents = true }
            aside.add(w)
        }
        back?.cancel()
        let b = DispatchWorkItem { MainActor.assumeIsolated { comeBack() } }
        back = b
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: b)
        return !inTheWay.isEmpty
    }

    static func comeBack() {
        back?.cancel(); back = nil
        for w in aside.allObjects { if let p = w as? HUDPanel { p.steppedAside = false } else { w.ignoresMouseEvents = false } }
        aside.removeAllObjects()
    }
}
