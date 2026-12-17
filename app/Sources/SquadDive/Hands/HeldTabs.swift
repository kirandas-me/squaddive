import Foundation

/// The browser tab each agent is working in, so reading, clicking and scripting a page stay in that tab when the user
/// (or another agent) switches to a different one.
@MainActor
enum HeldTabs {
    struct Tab: Equatable {
        /// The browser's own ids. Safari numbers tabs by position instead, so there the address and tab count vouch for it.
        let window: String, tab: String
        var url: String
        var count = 0
    }

    private static var held: [String: [String: Tab]] = [:]
    /// What the numbers in an agent's last tab list stand for.
    private static var listed: [String: [String: [Tab]]] = [:]

    static func get(_ browser: String) -> Tab? { held[HeldWindows.hand]?[browser] }
    static func set(_ browser: String, _ t: Tab?) { held[HeldWindows.hand, default: [:]][browser] = t }
    static func list(_ browser: String) -> [Tab] { listed[HeldWindows.hand]?[browser] ?? [] }
    static func setList(_ browser: String, _ t: [Tab]) { listed[HeldWindows.hand, default: [:]][browser] = t }
    static func letGo(hand: String) { held[hand] = nil; listed[hand] = nil }

    /// Which tab an agent means: the one it holds if that's still open, or where it went. nil: it's gone.
    nonisolated static func find(_ t: Tab, in tabs: [Tab], stableIDs: Bool) -> Tab? {
        if stableIDs { return tabs.first { $0.tab == t.tab } }
        if let same = tabs.first(where: { $0.window == t.window && $0.tab == t.tab }), same.url == t.url || same.count == t.count { return same }
        return tabs.first { $0.window == t.window && $0.url == t.url } ?? tabs.first { $0.url == t.url }
    }
}
