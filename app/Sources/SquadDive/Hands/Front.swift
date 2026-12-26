import AppKit

/// Lends the front of the screen to an app for a moment and gives it back to the app the user is in. Agents take turns,
/// so the user's app is always the one that comes back, and nobody borrows while the user is typing or clicking.
@MainActor
enum Front {
    private static var lent = false
    static var isLent: Bool { lent }
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// Runs `body` with the app in front. Returns false, without running it, when macOS wouldn't bring the app forward.
    @discardableResult
    static func borrow(_ app: NSRunningApplication, _ body: () -> Void) async -> Bool {
        if lent { await withCheckedContinuation { waiting.append($0) } } else { lent = true }
        defer { if waiting.isEmpty { lent = false } else { waiting.removeFirst().resume() } }
        _ = await Takeover.shared.yield()
        let user = NSWorkspace.shared.frontmostApplication
        guard !app.isActive else { body(); return true }
        let came = await bring(app)
        actLog.info("front: \(app.localizedName ?? "", privacy: .public) \(came ? "forward" : "stayed back", privacy: .public)")
        if came {
            body()
            // Long enough for the app to take the press while it's in front.
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        if let user, user.processIdentifier != app.processIdentifier, !user.isTerminated { await bring(user) }
        return came
    }

    /// macOS may turn down a request from an app that isn't in front itself; accessibility is allowed to insist.
    @discardableResult
    private static func bring(_ app: NSRunningApplication) async -> Bool {
        app.activate()
        if await wait(6, { app.isActive }) { return true }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return await wait(20, { app.isActive })
    }

    private static func wait(_ tries: Int, _ done: () -> Bool) async -> Bool {
        for _ in 0..<tries where !done() { try? await Task.sleep(nanoseconds: 15_000_000) }
        return done()
    }
}
