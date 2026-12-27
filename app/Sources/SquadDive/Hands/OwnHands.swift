import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Every agent has hands of its own: a pointer that is only drawn, and keys that go straight to the app it works in. What
/// takes time (reading an app's controls, waiting for a press to be answered, typing) runs beside the main thread, so one
/// agent never waits for another's app, and all of them can move and type at the same moment.
enum OwnHands {
    /// Calls to other apps block until those answer. Swift's own threads are too few to be held up like that.
    private static let queue = DispatchQueue(label: "squaddive.hands", qos: .userInteractive, attributes: .concurrent)

    /// Something that is only handed from one thread to another, never used by two at once.
    struct Carry<T>: @unchecked Sendable { let it: T }

    static func aside<T>(_ work: @escaping () -> T) async -> T {
        let w = Carry(it: work)
        return await withCheckedContinuation { (c: CheckedContinuation<Carry<T>, Never>) in
            queue.async { c.resume(returning: Carry(it: w.it())) }
        }.it
    }

    /// Waits until the app answers, at most `limit`. A busy app then only holds up the agent working in it.
    static func answered(_ pid: pid_t, limit: Float = 2) async {
        await aside {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, limit)
            let _: AXUIElement? = AX.attr(app, kAXFocusedWindowAttribute)
        }
    }

    // MARK: Typing

    /// Who is typing at this moment, by run.
    static var typing: Set<String> { lock.withLock { writers } }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var writers: Set<String> = []

    static func writes(_ hand: Hand?, _ on: Bool) { lock.withLock { if on { writers.insert(hand?.key ?? "") } else { writers.remove(hand?.key ?? "") } } }

    /// Seconds between two characters: quick for a sentence yet slow enough to watch, and never longer than a long text needs.
    static func gap(_ count: Int) -> Double { min(0.024, max(0.002, 3.2 / Double(max(1, count)))) }

    /// Types into an app's process with a keyboard of its own, so a Shift or Command the user holds down doesn't get into it.
    /// The agent's cursor moves along with the text. Returns how many characters went in: fewer when `halt` was set meanwhile.
    @discardableResult
    static func type(_ text: String, pid: pid_t, window: CGWindowID? = nil, hand: Hand?, halt: Halt? = nil) async -> Int {
        let key = hand?.key ?? ""
        return await aside {
            _ = lock.withLock { writers.insert(key) }
            defer { _ = lock.withLock { writers.remove(key) } }
            let keys = CGEventSource(stateID: .privateState)
            keys?.userData = Input.marker
            keys?.localEventsSuppressionInterval = 0
            let gap = useconds_t(gap(text.count) * 1_000_000)
            var looked = Date(), done = 0
            // One character per event: apps that read keys themselves (calculators, games, terminals) take only the
            // first character of a multi-character event.
            for ch in text {
                if halt?.isSet == true { break }
                done += 1
                if ch == "\n" { Input.press(combo: "Return", toPid: pid) }
                else if ch == "\t" { Input.press(combo: "Tab", toPid: pid) }
                else { Input.send(Array(String(ch).utf16), from: keys, toPid: pid) }
                usleep(gap)
                if Date().timeIntervalSince(looked) > 0.11 {
                    looked = Date()
                    if let p = Caret.point(pid: pid, window: window) { AgentCursor.show(.type, at: p, pid: pid, by: hand) }
                }
            }
            return done
        }
    }

    /// Puts a text into a field a few characters at a time, so it can be seen being written. The characters go in as text,
    /// not as keys: a line break never sends anything. False when the field doesn't end up with all of it.
    static func write(_ text: String, into el: AXUIElement, pid: pid_t, window: CGWindowID? = nil, hand: Hand?, halt: Halt? = nil) async -> Bool {
        let key = hand?.key ?? ""
        let el = Carry(it: el)
        return await aside {
            func length() -> Int? { (AX.attr(el.it, kAXValueAttribute) as String?).map { ($0 as NSString).length } }
            guard let before = length() else { return false }
            let over = (AX.attr(el.it, kAXSelectedTextAttribute) as String?).map { ($0 as NSString).length } ?? 0
            _ = lock.withLock { writers.insert(key) }
            defer { _ = lock.withLock { writers.remove(key) } }
            let all = Array(text), step = max(1, all.count / 90)
            var looked = Date()
            for i in stride(from: 0, to: all.count, by: step) {
                if halt?.isSet == true { return false }
                let piece = String(all[i..<min(all.count, i + step)])
                guard AXUIElementSetAttributeValue(el.it, kAXSelectedTextAttribute as CFString, piece as CFString) == .success else { return false }
                usleep(useconds_t(gap(all.count) * Double(step) * 1_000_000))
                if Date().timeIntervalSince(looked) > 0.11 {
                    looked = Date()
                    if let p = Caret.point(pid: pid, window: window) { AgentCursor.show(.type, at: p, pid: pid, by: hand) }
                }
            }
            return length() == before - over + (text as NSString).length
        }
    }

    static let longText = 20

    /// Whether a text is worth showing as it's written: a longer one, in a field for running text, with somebody's cursor out.
    @MainActor static func shows(_ text: String, in el: AXUIElement, hand: Hand?) -> Bool {
        text.count >= longText && AgentCursors.shared.isOut(hand) && (AX.attr(el, kAXRoleAttribute) as String?) == kAXTextAreaRole
    }

    // MARK: Following text that an app draws itself

    /// Some apps draw their page themselves and never say where the text goes in. There the cursor goes to where the
    /// picture has just changed: the end of what was typed. Runs until cancelled.
    @MainActor static func follow(pid: pid_t, window: CGWindowID, hand: Hand?) async {
        let place = await aside { () -> CGRect? in
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let el: AXUIElement = AX.attr(app, kAXFocusedUIElementAttribute), Act.isDrawn(role: AX.attr(el, kAXRoleAttribute)) else { return nil }
            guard let p: AXValue = AX.attr(el, kAXPositionAttribute), let s: AXValue = AX.attr(el, kAXSizeAttribute) else { return nil }
            var r = CGRect.zero
            AXValueGetValue(p, .cgPoint, &r.origin); AXValueGetValue(s, .cgSize, &r.size)
            return r
        }
        // The cursor comes out as the typing starts; without one there is nothing to move.
        guard AgentCursors.shared.isOut(hand), let place, let frame = AppWindows.frame(of: window) else { return }
        // Without the scroll bars at its edges.
        let page = place.intersection(frame).insetBy(dx: 18, dy: 18)
        guard page.width > 60, page.height > 40, let filter = await Act.tinyFilter(pid: pid, window: window) else { return }
        let w = Int(page.width / 2), h = Int(page.height / 2)
        let cfg = SCStreamConfiguration()
        // The whole window at half size; macOS won't take a part of one here.
        cfg.width = Int(frame.width / 2); cfg.height = Int(frame.height / 2); cfg.showsCursor = false
        let part = CGRect(x: ((page.minX - frame.minX) / 2).rounded(), y: ((page.minY - frame.minY) / 2).rounded(), width: CGFloat(w), height: CGFloat(h))
        var last: [UInt8]?
        while !Task.isCancelled {
            guard let shot = try? await Sight.picture(filter, cfg).cropping(to: part) else { return }
            let now = await aside { [last] () -> ([UInt8], CGPoint?) in
                let g = Act.grid(shot, w, h)
                return (g, last.flatMap { changed(from: $0, to: g, width: w) })
            }
            last = now.0
            if let p = now.1, !Task.isCancelled { AgentCursor.show(.type, at: CGPoint(x: page.minX + p.x * 2, y: page.minY + p.y * 2), pid: pid, by: hand) }
            try? await Task.sleep(nanoseconds: 110_000_000)
        }
    }

    /// Where the newest text ends: the right edge of the lowest line that changed. Nil when nothing did, or when so much
    /// did that the page moved.
    static func changed(from a: [UInt8], to b: [UInt8], width: Int) -> CGPoint? {
        guard a.count == b.count, width > 0, !a.isEmpty else { return nil }
        let height = a.count / width
        var right = [Int](repeating: -1, count: height), total = 0
        for y in 0..<height {
            for x in 0..<width where abs(Int(a[y * width + x]) - Int(b[y * width + x])) > 36 { right[y] = x; total += 1 }
        }
        guard total > 1, total < a.count / 6, let bottom = right.lastIndex(where: { $0 >= 0 }) else { return nil }
        // One line of text: up to where the rows above it are untouched.
        var top = bottom, edge = right[bottom]
        while top > 0, bottom - top < 14, right[top - 1] >= 0 { top -= 1; edge = max(edge, right[top]) }
        return CGPoint(x: edge + 1, y: (top + bottom) / 2)
    }
}
