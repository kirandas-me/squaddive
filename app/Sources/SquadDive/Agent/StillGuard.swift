import AppKit

/// Notices a run whose clicks and keys keep changing nothing: buttons that don't react, a window that ignores input.
/// Repeating a step is fine as long as something moves (a game, a long list), and so is waiting for something; only
/// acting again and again on a picture that stays the same counts. Any visible change starts the count over.
struct StillGuard {
    /// Calls in a row without a visible change before the agent is told, and before the next one isn't run.
    static let warn = 4, limit = 8

    private(set) var count = 0
    /// Something was pressed or typed since the last picture (for tools that act and look in separate calls).
    private var acted = false

    var stuck: Bool { count >= Self.limit }

    /// Takes in a finished call. Returns what to tell the agent, if anything.
    @MainActor mutating func note(_ tool: String, changed: Bool?) -> String? {
        if AgentSession.inputActions.contains(tool) { if tool != "wait" { acted = true }; return nil }
        guard tool == "act" || tool == "screenshot", let changed else { return nil }
        defer { acted = false }
        if changed { count = 0; return nil }
        guard tool == "act" || acted else { return nil }
        count += 1
        return count >= Self.warn ? "[SquadDive note: your last \(count) actions changed nothing visible. Try another way: a different element, a menu or a key, another tool, or ask the user.]" : nil
    }

    /// The call that would have been one too many. A few more tries are allowed after it.
    mutating func refuse() -> String {
        defer { count = Self.limit - 3 }
        return "Not run: the last \(count) actions changed nothing visible, so another one like them won't either. Look at what is really there (ax_snapshot, a fresh picture), use another way in, or tell the user what is stuck."
    }

    /// Whether a batch should have changed something: it did more than wait.
    static func counts(_ steps: [[String: Any]]) -> Bool {
        let waited = steps.reduce(0) { $0 + (($1["wait"] as? NSNumber)?.intValue ?? 0) }
        return waited < 1000 && steps.contains { $0["wait"] == nil }
    }

    // MARK: Comparing pictures

    static let columns = 480, rows = 300

    /// A picture small enough to compare, where the mouse pointer was in it (0 to 1), when it shows one, and how many
    /// columns wide a text caret can be: more in a small window, which is drawn larger here.
    struct Look { var cells: [UInt8]; var pointer: CGPoint?; var caret = 2 }

    static func look(_ cg: CGImage, pointer: CGPoint? = nil) -> Look {
        var out = [UInt8](repeating: 0, count: columns * rows)
        if let ctx = CGContext(data: &out, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }
        return Look(cells: out, pointer: pointer, caret: max(2, 4 * columns / max(1, cg.width)))
    }

    /// Whether anything but a blinking caret or the pointer itself changed.
    static func differs(_ a: Look, _ b: Look) -> Bool {
        guard a.cells.count == b.cells.count else { return true }
        let pointers = [a.pointer, b.pointer].compactMap { $0 }.map { (Int($0.x * CGFloat(columns)), Int($0.y * CGFloat(rows))) }
        var first = Int.max, last = -1
        for i in a.cells.indices where abs(Int(a.cells[i]) - Int(b.cells[i])) > 10 {
            let x = i % columns, y = i / columns
            if pointers.contains(where: { abs($0.0 - x) <= 9 && abs($0.1 - y) <= 9 }) { continue }
            first = min(first, x); last = max(last, x)
            if last - first >= max(a.caret, b.caret) { return true }
        }
        return false
    }
}
