import AppKit
import ApplicationServices

/// Keys pressed on the user's screen go to whatever has the keyboard at that moment. This remembers where an agent's
/// keys are meant to go (the window it last looked at, clicked or typed in) and checks before every key and every few
/// characters, so typing stops when another window comes to the front instead of going on in there.
@MainActor
enum KeyboardGuard {
    /// Who has the keyboard: the app in front, the app keys really go to (a launcher's panel can take them without
    /// coming to the front), and its window.
    struct Place: Equatable { var front: pid_t?; var focus: pid_t?; var window: CGWindowID? }

    private struct Target {
        var place: Place
        /// The app that was in front before the agent clicked in another: until the click lands, it still is.
        var was: pid_t?
        /// The agent's own click, Return or shortcut may open another window of the app, or switch apps, until then.
        var window = Date.distantPast, app = Date.distantPast
        var checked = Date()
    }
    private static var targets: [String: Target] = [:]

    private static var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private static func now() -> Place {
        // For a moment after a switch macOS still names the app that was in front before. The app itself knows better,
        // and "not known yet" is better than remembering the wrong one.
        var f = front
        if let pid = f {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.2)
            if let isFront: Bool = AX.attr(app, kAXFrontmostAttribute), !isFront { f = nil }
        }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.2)
        var focus: pid_t = 0
        if let app: AXUIElement = AX.attr(sys, kAXFocusedApplicationAttribute) { AXUIElementGetPid(app, &focus) }
        return Place(front: f, focus: focus == 0 ? nil : focus, window: f.flatMap { AppWindows.focused(pid: $0) })
    }

    // MARK: What the agent did

    /// A new run: what the last one was typing in says nothing about this one.
    static func begin(hand: String? = nil) { targets[hand ?? HeldWindows.hand] = nil }

    /// The agent has just seen the screen: its keys are meant for what is in front there.
    static func looked() { targets[HeldWindows.hand] = Target(place: now()) }

    /// The agent did something else that may bring another app forward (opened one, ran a script).
    static func loosen() {
        guard targets[HeldWindows.hand] != nil else { return }
        targets[HeldWindows.hand]?.app = Date().addingTimeInterval(2)
    }

    /// The agent clicked at a screen point: its keys now belong to the app there.
    static func clicked(at p: CGPoint) {
        let me = ProcessInfo.processInfo.processIdentifier
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let owner = info.first { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me, w[kCGWindowAlpha as String] as? Double ?? 1 > 0.05 else { return false }
            return AppWindows.rect(w)?.contains(p) == true
        }?[kCGWindowOwnerPID as String] as? pid_t
        // The Dock, the menu bar's extras and the like: what comes forward next is theirs to say.
        guard let owner, NSRunningApplication(processIdentifier: owner)?.activationPolicy == .regular else {
            targets[HeldWindows.hand] = Target(place: now(), app: Date().addingTimeInterval(2)); return
        }
        targets[HeldWindows.hand] = Target(place: Place(front: owner), was: front, window: Date().addingTimeInterval(3), checked: .distantPast)
    }

    /// The agent pressed a key combination. Plain characters never explain a change of window; Return, Escape and
    /// shortcuts can open or close one, and a few switch apps.
    static func pressed(_ combo: String) {
        guard targets[HeldWindows.hand] != nil else { return }
        switch reach(of: combo) {
        case .none: break
        case .window: targets[HeldWindows.hand]?.window = Date().addingTimeInterval(3)
        case .app: targets[HeldWindows.hand]?.app = Date().addingTimeInterval(2)
        }
    }

    enum Reach { case none, window, app }
    nonisolated static func reach(of combo: String) -> Reach {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return .none }
        let mods = Set(parts.dropLast()).subtracting(["shift", "fn"])
        if mods.isEmpty { return ["return", "enter", "kp_enter", "escape", "esc"].contains(key) ? .window : .none }
        if ["tab", "space"].contains(key) || !mods.isDisjoint(with: ["cmd", "command", "super", "meta", "win"]) && ["q", "h"].contains(key) { return .app }
        return .window
    }

    // MARK: Checking

    /// Why the next key would not go where the agent meant it, or nil.
    static func check() async -> String? {
        let hand = HeldWindows.hand
        // Another agent has the front for a moment: it hands it straight back.
        for _ in 0..<100 where Front.isLent { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard let t = targets[hand] else {
            // Started from SquadDive's own window: the user's app is on its way back to the front.
            let place = now(), mine = place.front == ProcessInfo.processInfo.processIdentifier
            targets[hand] = Target(place: place, app: mine ? Date().addingTimeInterval(1.5) : .distantPast)
            return nil
        }
        // The app in front costs nothing to ask for; the window is asked for a few times a second.
        if front == t.place.front, t.was == nil, Date().timeIntervalSince(t.checked) < 0.1 { return nil }
        var n = now()
        if t.was != nil {
            for _ in 0..<20 where n.front != t.place.front && n.front == t.was {
                try? await Task.sleep(nanoseconds: 20_000_000); n = now()
            }
        }
        if t.app < Date(), stolen(t.place, by: n, was: t.was, windowMayChange: t.window > Date()) { return message(t.place, n) }
        targets[hand]?.place = Place(front: n.front ?? t.place.front, focus: n.focus ?? t.place.focus, window: n.window ?? t.place.window)
        targets[hand]?.was = nil
        targets[hand]?.checked = Date()
        return nil
    }

    /// Whether the keyboard has gone to another window than the one meant. What macOS doesn't say counts as unchanged.
    nonisolated static func stolen(_ t: Place, by n: Place, was: pid_t? = nil, windowMayChange: Bool = false) -> Bool {
        func differs<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a != nil && b != nil && a != b }
        // The app now named as in front may have had the keyboard all along.
        if differs(t.front, n.front) { return n.front != was && n.front != t.focus }
        if windowMayChange { return false }
        return differs(t.focus, n.focus) || differs(t.window, n.window)
    }

    private static func message(_ t: Place, _ n: Place) -> String {
        func app(_ pid: pid_t?) -> String { pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "another app" }
        if t.front != n.front { return "\(app(n.front)) came to the front instead of \(app(t.front))" }
        if let f = n.focus, t.focus != f { return "\(app(f)) took the keyboard from \(app(t.front))" }
        return "another window of \(app(t.front)) came to the front"
    }

    // MARK: Keys

    /// Types on the user's screen. Returns why it stopped, and how much had gone in by then.
    static func type(_ text: String, halt: Halt? = nil) async -> String? {
        var done = 0
        for piece in pieces(text) {
            if Task.isCancelled || halt?.isSet == true { return "the user stopped it after \(done) of \(text.count) characters" }
            if let e = await check() {
                return "\(e), so \(done == 0 ? "nothing was typed" : "typing stopped after \(done) of \(text.count) characters")"
            }
            Input.type(piece)
            if piece == "\n" { pressed("return") }
            done += piece.count
            await Task.yield()
        }
        return nil
    }

    /// Runs of characters that go out as one event, with Return and Tab on their own.
    nonisolated static func pieces(_ text: String) -> [String] {
        var out: [String] = [], now = ""
        for ch in text {
            if ch == "\n" || ch == "\t" { if !now.isEmpty { out.append(now); now = "" }; out.append(String(ch)); continue }
            if now.utf16.count + String(ch).utf16.count > 18, !now.isEmpty { out.append(now); now = "" }
            now.append(ch)
        }
        if !now.isEmpty { out.append(now) }
        return out
    }
}
