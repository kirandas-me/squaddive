import AppKit

extension Probes {
    /// The Mac's own pointer and keyboard, for a film in which what the user does is itself the subject. Every event is a real one,
    /// so it is kept on a short lead: a click lands only on SquadDive's own panels or on the windows it was given, and keys stop
    /// for good the moment an app other than the ones it was given is in front.
    @MainActor final class RealHand {
        private let source = CGEventSource(stateID: .hidSystemState), me = ProcessInfo.processInfo.processIdentifier
        private(set) var at = CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)
        var windows: Set<CGWindowID>
        var apps: Set<pid_t>
        /// Set once a key would have gone to another app; `false` again only by whoever has put the right one back in front.
        var stray = false

        init(windows: Set<CGWindowID>, apps: Set<pid_t>) { self.windows = windows; self.apps = apps }

        private func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

        /// Whether a click there lands on one of SquadDive's own panels or on one of the windows, and on nothing of anybody else's.
        func lands(_ p: CGPoint) -> Bool {
            for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
                guard let b = (w[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }), b.contains(p),
                      (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
                let owner = w[kCGWindowOwnerName as String] as? String ?? ""
                if owner == "Dock" || owner == "Window Server" { continue }
                return (w[kCGWindowOwnerPID as String] as? pid_t) == me || windows.contains(w[kCGWindowNumber as String] as? CGWindowID ?? 0)
            }
            return false
        }

        func move(to p: CGPoint, _ seconds: Double = 0.5, dragging: Bool = false) async {
            let from = at, n = max(6, Int(seconds * 60))
            for i in 1...n {
                let t = Double(i) / Double(n), e = t * t * (3 - 2 * t)
                let q = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
                let m = CGEvent(mouseEventSource: source, mouseType: dragging ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: q, mouseButton: .left)
                m?.flags = []; m?.post(tap: .cghidEventTap)
                await wait(seconds / Double(n))
            }
            at = p
        }

        // Flags are set on every event: one made after ⌃⌘S otherwise still carries ⌃, and a click with it opens a menu.
        func button(_ down: Bool, clicks: Int64 = 1) {
            let e = CGEvent(mouseEventSource: source, mouseType: down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)
            e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: clicks); e?.post(tap: .cghidEventTap)
        }

        func click(_ p: CGPoint?, _ what: String, times: Int = 1) async -> Bool {
            guard let p else { check(false, "found \(what)"); return false }
            await move(to: p)
            guard lands(p) else { check(false, "\(what) is not under something else"); return false }
            await wait(0.15)
            for n in 1...times { button(true, clicks: Int64(n)); await wait(0.06); button(false, clicks: Int64(n)); await wait(0.06) }
            await wait(0.25)
            return true
        }

        /// Picks up what is at `from` and lets go of it at `to`.
        func drag(from: CGPoint, to: CGPoint, _ seconds: Double = 0.8) async -> Bool {
            await move(to: from, 0.5)
            guard lands(from), lands(to) else { return false }
            await wait(0.15); button(true); await wait(0.12)
            await move(to: CGPoint(x: from.x + 14, y: from.y + 4), 0.1, dragging: true)
            await move(to: to, seconds, dragging: true); await wait(0.45); button(false)
            return true
        }

        func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) async {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            if front != me && !apps.contains(front) { stray = true }
            guard !stray else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down); e?.flags = flags
                e?.post(tap: .cghidEventTap); await wait(0.035)
            }
        }

        // A US keyboard's keys.
        private static let keys: [Character: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
                                                           "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49]
        private static let marks: [Character: CGKeyCode] = ["0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, ".": 47, ",": 43, "-": 27]
        /// Letters, digits, spaces and a few marks.
        func type(_ s: String) async {
            for ch in s {
                if let c = Self.keys[Character(ch.lowercased())] { await key(c, ch.isUppercase ? .maskShift : []); await wait(0.04) }
                else if let c = Self.marks[ch] { await key(c); await wait(0.04) }
                else if ch == "$" { await key(21, .maskShift); await wait(0.04) }
            }
        }
    }
}
