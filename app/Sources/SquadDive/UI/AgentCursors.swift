import AppKit
import ApplicationServices
import SwiftUI

/// The agent whose hands are moving right now. Set around every tool call, so the code that clicks and types can say
/// who did it without passing an agent through every function.
struct Hand: Sendable, Equatable {
    /// One per run: the same agent working on two things at once has two cursors.
    let key: String
    let agentID: String
    let name: String
    let color: String

    @TaskLocal static var current: Hand?

    /// Does something short as this hand. It stays a function of its own: folded into async code, the optimizer frees the task's
    /// memory in the wrong order, and the app ends with "freed pointer was not the last allocation".
    @inline(never) @MainActor static func with<T>(_ hand: Hand, _ body: () -> T) -> T { $current.withValue(hand) { body() } }

    var isOutside: Bool { agentID.hasPrefix(AgentProfile.outsidePrefix) }
}

extension AgentSession {
    var hand: Hand { Hand(key: id.uuidString, agentID: agent.id, name: agent.name, color: agent.color) }
}

/// What a hand just did. Only names what the user could see on screen: typed text is never shown.
enum HandAction: Equatable, Sendable {
    case point, click, doubleClick, rightClick, drag(from: CGPoint), type, key(String), scroll(String), menu(String)

    var symbol: String {
        switch self {
        case .point: return "cursorarrow"
        case .click, .doubleClick: return "cursorarrow.click"
        case .rightClick: return "contextualmenu.and.cursorarrow"
        case .drag: return "hand.draw"
        case .type: return "character.cursor.ibeam"
        case .key: return "keyboard"
        case .scroll(let d): return d == "up" ? "arrow.up" : d == "left" ? "arrow.left" : d == "right" ? "arrow.right" : "arrow.down"
        case .menu: return "filemenu.and.selection"
        }
    }

    var presses: Bool {
        switch self { case .click, .doubleClick, .rightClick, .drag: return true; default: return false }
    }

    /// Goes where the text caret is.
    var writes: Bool { switch self { case .type, .key: return true; default: return false } }

    func text(label: String) -> String {
        switch self {
        case .type: return label.isEmpty ? "typing" : "typing in \(label)"
        case .key(let combo): return Self.pretty(combo)
        case .scroll: return "scrolling"
        case .menu(let path): return path
        case .drag: return "dragging"
        default: return label
        }
    }

    /// "cmd+shift+s" → "⇧⌘S". A lone character is part of something being typed, so it isn't named.
    static func pretty(_ combo: String) -> String {
        let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let key = parts.last else { return "typing" }
        var mods = ""
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command", "super", "meta", "win": mods += "⌘"
            case "ctrl", "control": mods = "⌃" + mods
            case "alt", "option", "opt": mods += "⌥"
            case "shift": mods += "⇧"
            default: break
            }
        }
        let named = ["return": "↩", "enter": "↩", "tab": "⇥", "escape": "esc", "esc": "esc", "backspace": "⌫", "delete": "⌫", "space": "space",
                     "up": "↑", "down": "↓", "left": "←", "right": "→", "page_up": "page up", "page_down": "page down"]
        if key.count == 1 { return mods.isEmpty || mods == "⇧" ? "typing" : mods + key.uppercased() }
        return mods + (named[key] ?? key)
    }
}

/// Call sites in the input code use this. Safe from any thread; does nothing when cursors are off.
enum AgentCursor {
    /// `at` is a global point, origin top-left. Without one the cursor goes to the text caret (typing) or stays put.
    static func show(_ action: HandAction, at p: CGPoint? = nil, pid: pid_t? = nil, label: String = "", by hand: Hand? = Hand.current) {
        DispatchQueue.main.async { AgentCursors.shared.act(hand, action, at: p, pid: pid, label: label) }
    }
}

/// A coloured, named cursor for every agent that is working in an app, including in the background. It leaves from the
/// agent's place in the dock, glides to what the agent touches, says what it's doing, and flies home when it's done.
///
/// The cursors only draw: the click has already gone to the app, so they never slow an agent down. When another window
/// covers the one being worked in, the cursor turns translucent and names the app, so it never seems to click on
/// something it isn't touching; when that window isn't on this Space, it isn't drawn at all.
@MainActor
final class AgentCursors: NSObject, ObservableObject {
    static let shared = AgentCursors()

    /// Where one agent's hands are.
    struct Place: Equatable {
        var hand: Hand
        var pid: pid_t?
        var appName = ""
        var windowID: CGWindowID?
        var frame: CGRect = .zero        // global, origin top-left
        var point: CGPoint?
        var action: HandAction = .point
        var text = ""
        var at = Date()
        /// The work is in the agents' own hidden browser; `point` is then inside `frame`, the page's viewport.
        var ownBrowser = false
    }
    @Published private(set) var places: [String: Place] = [:]

    @Published var enabled = UserDefaults.standard.object(forKey: "agentCursors") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "agentCursors"); if !enabled { for c in cursors.values { c.close() }; cursors = [:] } }
    }

    /// Screen position (Cocoa coordinates) of an agent's place in the dock, when the dock is showing.
    var homeOf: ((String) -> NSPoint?)?

    private(set) var cursors: [String: Cursor] = [:]
    private var link: CADisplayLink?
    private var timer: Timer?

    /// Element names often say the same thing twice ("Equals Equals", "7 Seven"): keep one.
    static func tidy(_ label: String) -> String {
        let words = label.replacingOccurrences(of: "\n", with: " ").split(separator: " ").map(String.init)
        if words.count > 1, words.count % 2 == 0 {
            let half = words.count / 2
            if words[..<half].map({ $0.lowercased() }) == words[half...].map({ $0.lowercased() }) { return words[..<half].joined(separator: " ") }
        }
        if words.count == 2, let n = Int(words[0]), n < 100 {
            let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: "en_US")
            if f.string(from: n as NSNumber)?.lowercased() == words[1].lowercased() { return words[0] }
        }
        return words.joined(separator: " ")
    }

    /// Where the cursor goes: the point itself, else where it already was if that's still inside the window being worked
    /// in. Typing into a window that doesn't say where its caret is shows near the top of it.
    nonisolated static func spot(_ point: CGPoint?, last: CGPoint?, in window: CGRect, writes: Bool) -> CGPoint? {
        if let point { return point }
        guard window != .zero else { return last }
        if let last, window.contains(last) { return last }
        return writes ? CGPoint(x: window.minX + window.width * 0.4, y: window.minY + window.height * 0.35) : nil
    }

    // MARK: Events

    /// Cursors that stand at something they show the user (see `PointMarks`): they keep their note and stay after the
    /// run has ended, until the mark goes.
    private var held: Set<String> = []
    private var ended: Set<String> = []

    func hold(_ hand: Hand, at p: CGPoint, pid: pid_t, label: String) {
        held.insert(hand.key)
        act(hand, .point, at: p, pid: pid, label: label, showing: true)
    }

    /// Follows the mark. The cursor may stand beside the window it points into, so what covers it there says nothing.
    func move(_ key: String, to p: CGPoint, hidden: Bool) {
        guard held.contains(key), let c = cursors[key], !c.flying else { return }
        if c.model.hidden != hidden { c.model.hidden = hidden }
        guard places[key]?.point != p else { return }
        places[key]?.point = p
        if let place = places[key] { places[key]?.frame = WindowSight.look(pid: place.pid, at: p, window: place.windowID).frame }
        c.jump(to: p)
    }

    func release(_ key: String) {
        guard held.remove(key) != nil else { return }
        cursors[key]?.model.text = ""
        if ended.remove(key) != nil { places[key] = nil; cursors[key]?.leaving = Date() }
        else if !enabled { cursors[key]?.leaving = Date() }
    }

    func act(_ who: Hand?, _ action: HandAction, at p: CGPoint?, pid: pid_t?, label: String, showing: Bool = false) {
        let hand = who ?? { let c = Crew.shared.chief; return Hand(key: "live", agentID: c.id, name: c.name, color: c.color) }()
        var place = places[hand.key] ?? Place(hand: hand)
        let moved = place.pid != pid && pid != nil
        place.hand = hand; place.action = action; place.at = Date(); place.ownBrowser = false
        // Going on to something else takes the mark away.
        if !showing { PointMarks.shared.clear(hand.key) }
        place.text = String(action.text(label: Self.tidy(label)).prefix(showing ? 40 : 34))
        if let pid { place.pid = pid }
        var point = p
        if point == nil, action.writes { point = Caret.point(pid: pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, window: pid.flatMap { HeldWindows.window(hand: hand.key, pid: $0) }) }
        // The window the agent is working in, not whichever one of the app's lies on top there.
        let target = WindowSight.look(pid: pid, at: point ?? (moved ? nil : place.point), window: pid.flatMap { HeldWindows.window(hand: hand.key, pid: $0) })
        if pid == nil { place.pid = target.pid }
        place.appName = place.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? ""
        place.windowID = target.window
        if target.frame != .zero { place.frame = target.frame }
        // No pointer or caret to show (a shortcut, a menu pick in an app it hasn't touched): no cursor is made up for it.
        place.point = Self.spot(point, last: moved ? nil : place.point, in: target.frame, writes: action.writes)
        places[hand.key] = place
        tickTimer()

        // Showing the user something is the point of it, so that cursor comes even when the others are turned off.
        guard enabled || showing, !BackgroundMode.shared.isOn else { return }
        guard let to = place.point else { cursors[hand.key]?.model.hidden = true; return }
        guard showing || target.onScreen && !target.behindSquadDive else { cursors[hand.key]?.model.hidden = true; return }
        let c = cursors[hand.key] ?? spawn(hand, near: to)
        c.model.hidden = false
        c.model.covered = target.covered && !showing
        c.model.appName = place.appName
        c.leaving = nil
        c.go(action, to: to, text: place.text)
        runLink()
    }

    /// Sends the agent's cursor ahead to where it is about to press, and says how long it takes to get there. Zero when
    /// nobody can see it: then nothing waits for it.
    func lead(_ hand: Hand?, to p: CGPoint, pid: pid_t) -> Double {
        guard enabled, !BackgroundMode.shared.isOn, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let hand else { return 0 }
        act(hand, .point, at: p, pid: pid, label: "")
        guard let c = cursors[hand.key], !c.model.hidden, !c.model.covered else { return 0 }
        return min(0.6, c.remaining)
    }

    /// Whether somebody can see the agent's cursor.
    func isOut(_ hand: Hand?) -> Bool { hand.flatMap { cursors[$0.key] }.map { !$0.model.hidden } ?? false }

    /// Work in the agents' own browser has no window to point at, so only its place is kept.
    func ownBrowser(_ who: Hand?, _ action: HandAction, at p: CGPoint?, viewport: CGSize, label: String) {
        guard let hand = who else { return }
        var place = places[hand.key] ?? Place(hand: hand)
        place.ownBrowser = true; place.action = action; place.at = Date(); place.appName = "Agent browser"
        place.pid = nil; place.windowID = nil; place.text = String(action.text(label: label).prefix(34))
        if viewport.width > 0 { place.frame = CGRect(origin: .zero, size: viewport) }
        if let p { place.point = p }
        places[hand.key] = place
        cursors[hand.key]?.model.hidden = true
        tickTimer()
    }

    /// Follows the run: dots while it thinks, a note when it waits for the user, home when it ends.
    func phase(_ key: String, _ phase: AgentSession.Phase) {
        let busy = phase == .thinking || phase == .acting || phase == .awaitingApproval
        if phase == .failed || phase == .idle { PointMarks.shared.clear(key) }
        if held.contains(key) {
            if busy { ended.remove(key) } else { ended.insert(key); cursors[key]?.model.needsYou = false; return }
        }
        if !busy, places[key] != nil { places[key] = nil }
        guard let c = cursors[key] else { return }
        c.model.needsYou = phase == .awaitingApproval
        if busy { c.leaving = nil; c.model.finished = false } else {
            // In Live mode the next request is often seconds away, so the cursor waits where it is.
            c.model.finished = phase == .done
            c.leaving = Date().addingTimeInterval(LiveMode.shared.isOn ? 8 : 1.5)
        }
        tickTimer()
    }

    // MARK: Motion

    private func spawn(_ hand: Hand, near p: CGPoint) -> Cursor {
        let home = homeOf?(hand.agentID).map(\.cgPoint)
        let c = Cursor(hand: hand, start: home ?? CGPoint(x: p.x - 46, y: p.y + 64))
        cursors[hand.key] = c
        return c
    }

    private func runLink() {
        guard link == nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let l = screen.displayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step() {
        var moving = false
        for (key, c) in cursors {
            if c.step() { moving = true }
            if c.gone { c.close(); cursors[key] = nil }
        }
        if !moving { link?.invalidate(); link = nil }
    }

    private func tickTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { _ in
            Task { @MainActor in AgentCursors.shared.tick() }
        }
    }

    /// A few times a second while cursors are out: keep them on their windows, notice when those get covered, and let
    /// the note about the last action fade.
    private func tick() {
        let now = Date()
        for (key, c) in cursors {
            if let leaving = c.leaving, now >= leaving, !c.flying {
                c.goHome(homeOf?(c.hand.agentID).map(\.cgPoint)); runLink(); continue
            }
            guard var place = places[key] else { continue }
            if held.contains(key) { continue }          // goes where its mark goes
            if now.timeIntervalSince(place.at) > 2.4, !c.model.text.isEmpty { c.model.text = "" }
            // Nothing done in an app for a while: the agent is busy elsewhere (reading, searching, writing files).
            if now.timeIntervalSince(place.at) > 40, c.leaving == nil { c.leaving = now; continue }
            guard !c.flying, let at = place.point, !place.ownBrowser else { continue }
            let seen = WindowSight.look(pid: place.pid, at: at, window: place.windowID)
            c.model.covered = seen.covered
            c.model.hidden = !seen.onScreen || seen.behindSquadDive
            // The window moved: the cursor goes with it.
            if seen.onScreen, seen.frame.size == place.frame.size, seen.frame.origin != place.frame.origin {
                let p = CGPoint(x: at.x + seen.frame.minX - place.frame.minX, y: at.y + seen.frame.minY - place.frame.minY)
                place.frame = seen.frame; place.point = p; places[key] = place
                c.jump(to: p)
            } else if case .type = place.action, now.timeIntervalSince(place.at) < 2.4, let pid = place.pid, pid != AgentBrowser.shared.shownPID {
                let window = place.windowID
                Task { @MainActor in
                    guard let caret = await OwnHands.aside({ Caret.point(pid: pid, window: window) }), var p = places[key], p.at == place.at, p.pid == pid,
                          let c = cursors[key], !c.flying, hypot(caret.x - at.x, caret.y - at.y) > 6 else { return }
                    p.point = caret; places[key] = p
                    c.go(.type, to: caret, text: p.text); runLink()
                }
            }
        }
        if cursors.isEmpty, places.isEmpty { timer?.invalidate(); timer = nil }
    }

    // MARK: One cursor

    @MainActor
    final class Cursor {
        let hand: Hand
        let model: CursorModel
        private let panel: HUDPanel
        private(set) var pos: CGPoint
        private var queue: [(action: HandAction, to: CGPoint, text: String)] = []
        private var flight: Flight?
        private var goingHome = false
        private(set) var gone = false
        /// When the cursor should fly home; nil while its agent works.
        var leaving: Date?
        var flying: Bool { flight != nil || !queue.isEmpty }

        /// Seconds until it has got where it was sent.
        var remaining: Double {
            let now = flight.map { max(0, $0.start + $0.duration - CACurrentMediaTime()) } ?? 0
            return now + Double(queue.count) * 0.12
        }

        static let size = NSSize(width: 560, height: 150)

        struct Flight { let from, control, to: CGPoint; let start: CFTimeInterval; let duration: Double; let action: HandAction; let text: String }

        init(hand: Hand, start: CGPoint) {
            self.hand = hand
            pos = start
            model = CursorModel(name: hand.name, tint: Color(nsColor: NSColor(Color(hex: hand.color) ?? Palette.cyan).deep))
            panel = PanelFactory.make(HUDPanel.self, root: CursorView(m: model), size: Self.size)
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.sharingType = ScreenPrivacy.shared.hideFromCapture ? .none : .readOnly
            panel.setAccessibilityElement(false)
            place()
            panel.orderFrontRegardless()
            DispatchQueue.main.async { self.model.shown = true }
        }

        func close() { panel.orderOut(nil); panel.contentView = nil }

        func go(_ action: HandAction, to p: CGPoint, text: String) {
            goingHome = false
            model.shown = true
            if case .drag(let from) = action { queue.append((.point, from, "")) }
            // Along with text being typed it only ever heads for the newest place, or it would trail behind.
            if action == .type {
                queue.removeAll { $0.action == .type }
                if let f = flight, f.action == .type { flight = nil }
            }
            queue.append((action, p, text))
            // An agent that acts faster than the eye: skip to its latest moves rather than falling behind.
            if queue.count > 5 { queue.removeFirst(queue.count - 5) }
            if flight == nil { next() }
        }

        func goHome(_ home: CGPoint?) {
            leaving = nil; goingHome = true
            queue = []
            model.text = ""
            model.shown = false
            let to = home ?? CGPoint(x: pos.x, y: pos.y + 26)
            flight = Flight(from: pos, control: Self.bend(pos, to), to: to, start: CACurrentMediaTime(), duration: home == nil ? 0.35 : 0.85, action: .point, text: "")
        }

        func jump(to p: CGPoint) { pos = p; place() }

        private func next() {
            guard !queue.isEmpty else { return }
            let m = queue.removeFirst()
            let d = hypot(m.to.x - pos.x, m.to.y - pos.y)
            var t = d < 3 ? 0 : min(0.52, 0.16 + d / 3000)
            if m.action == .type, d < 90 { t = min(t, 0.13) }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { t = 0 }
            t /= 1 + 0.7 * Double(queue.count)
            flight = Flight(from: pos, control: Self.bend(pos, m.to), to: m.to, start: CACurrentMediaTime(), duration: t, action: m.action, text: m.text)
        }

        /// Advances one frame. Returns whether there is more to draw.
        func step() -> Bool {
            guard let f = flight else { return false }
            let t = f.duration <= 0 ? 1 : min(1, (CACurrentMediaTime() - f.start) / f.duration)
            let e = Self.ease.value(at: t)          // away slowly, there softly: how a hand moves
            let u = 1 - e
            pos = CGPoint(x: u * u * f.from.x + 2 * u * e * f.control.x + e * e * f.to.x,
                          y: u * u * f.from.y + 2 * u * e * f.control.y + e * e * f.to.y)
            place()
            guard t >= 1 else { return true }
            flight = nil
            if goingHome { gone = true; return false }
            model.arrive(f.action, text: f.text)
            if f.action.presses, !model.covered { Ring.play(at: f.to.cocoa, tint: model.tint) }
            next()
            return flight != nil
        }

        private static let ease = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.45, y: 0.05), endControlPoint: UnitPoint(x: 0.2, y: 1))

        /// A slight arc, like a wrist turning, always to the same side.
        private static func bend(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let dx = b.x - a.x, dy = b.y - a.y, d = max(1, hypot(dx, dy))
            let off = min(70, d * 0.14)
            return CGPoint(x: (a.x + b.x) / 2 + dy / d * off, y: (a.y + b.y) / 2 - dx / d * off)
        }

        private func place() {
            let p = pos.cocoa
            if let s = NSScreen.screens.first(where: { $0.frame.contains(p) }) {
                let left = p.x > s.frame.maxX - 250, up = p.y < s.frame.minY + 60
                if model.left != left { model.left = left }
                if model.up != up { model.up = up }
            }
            panel.setFrameOrigin(NSPoint(x: p.x - Self.size.width / 2, y: p.y - Self.size.height / 2))
        }
    }
}

extension CGPoint {
    /// Global top-left point → Cocoa's bottom-left.
    var cocoa: NSPoint { NSPoint(x: x, y: (NSScreen.screens.first?.frame.height ?? 0) - y) }
}

// MARK: Looking at windows

/// Where an app's window is, and whether something is in front of it at a point.
enum WindowSight {
    struct Seen { var window: CGWindowID?; var pid: pid_t?; var frame: CGRect = .zero; var onScreen = false; var covered = false
        /// SquadDive's own window is in front there. The dashboard shows the agent live, so a second cursor on top would only confuse.
        var behindSquadDive = false }

    @MainActor
    static func look(pid: pid_t?, at p: CGPoint?, window: CGWindowID? = nil) -> Seen {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return Seen() }
        let me = ProcessInfo.processInfo.processIdentifier
        return pick(info, me: me, pid: pid, at: p, window: window)
    }

    /// `info` runs front to back.
    static func pick(_ info: [[String: Any]], me: pid_t, pid: pid_t?, at p: CGPoint?, window: CGWindowID?) -> Seen {
        var front: (pid: pid_t, id: CGWindowID, titled: Bool)?, first: Seen?, under: Seen?
        for w in info {
            guard let owner = w[kCGWindowOwnerPID as String] as? pid_t, (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID, let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width > 60, r.height > 40 else { continue }
            let hit = p.map { r.contains($0) } ?? false
            if hit, front == nil { front = (owner, id, !(w[kCGWindowName as String] as? String ?? "").isEmpty) }
            guard owner == (pid ?? owner), pid != nil || owner != me else { continue }
            let seen = Seen(window: id, pid: owner, frame: r, onScreen: true)
            if let window { if id == window { under = seen } } else if hit, under == nil { under = seen }
            if first == nil { first = seen }
        }
        // A known window that isn't here is closed, minimised or on another Space: another one won't do.
        guard var s = under ?? (window == nil ? first : nil) else { return Seen(pid: pid) }
        // The app's own pop-overs belong to the window; another of its documents on top covers it.
        s.covered = front.map { $0.id != s.window && ($0.pid != s.pid || $0.titled) } ?? false
        s.behindSquadDive = s.covered && front?.pid == me
        return s
    }
}

/// The text caret of an app's focused field, so the cursor writes where the words appear.
enum Caret {
    /// Safe from any thread; asks the app, so it takes as long as the app takes to answer.
    /// With `window`, the field an agent writes in there counts, whichever window of the app has the keyboard.
    static func point(pid: pid_t?, window: CGWindowID? = nil) -> CGPoint? {
        guard let pid, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        let own = WindowKeys.known(in: window)
        guard let el = own ?? AX.attr(app, kAXFocusedUIElementAttribute) else { return nil }
        // Another window of the app has the keyboard: that caret is somebody else's. A sheet or pop-over of this one isn't.
        if own == nil, let window, let id = AppWindows.id(of: el), id != window, let w: AXUIElement = AX.attr(el, kAXWindowAttribute),
           (AX.attr(w, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole { return nil }
        AXUIElementSetMessagingTimeout(el, 0.12)
        if let range: AXValue = AX.attr(el, kAXSelectedTextRangeAttribute) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, range, &out) == .success, let out {
                var r = CGRect.zero
                // swiftlint:disable:next force_cast
                AXValueGetValue(out as! AXValue, .cgRect, &r)
                if r.height > 4, r.height < 200, r.minX.isFinite, r.minX != 0 || r.minY != 0 { return CGPoint(x: r.maxX + 1, y: r.midY) }
            }
        }
        // No caret to read: the start of a field, never the middle of a whole page.
        guard let posV: AXValue = AX.attr(el, kAXPositionAttribute), let sizeV: AXValue = AX.attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(posV, .cgPoint, &p); AXValueGetValue(sizeV, .cgSize, &s)
        guard s.width > 4, s.height > 4, s.height < 120 else { return nil }
        return CGPoint(x: p.x + min(28, s.width / 2), y: p.y + s.height / 2)
    }
}

// MARK: Drawing

@MainActor
final class CursorModel: ObservableObject {
    let name: String
    let tint: Color
    @Published var text = ""
    @Published var symbol = "cursorarrow"
    @Published var appName = ""
    @Published var shown = false
    @Published var hidden = false
    @Published var covered = false
    @Published var pressed = false
    @Published var needsYou = false
    @Published var finished = false
    @Published var left = false
    @Published var up = false

    init(name: String, tint: Color) { self.name = name; self.tint = tint }

    func arrive(_ a: HandAction, text t: String) {
        if a != .point || !t.isEmpty { text = t; symbol = a.symbol }
        guard a.presses else { return }
        pressed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { self.pressed = false }
    }
}

/// The arrow and its name pill. The arrow's tip is the exact centre of the view.
struct CursorView: View {
    @ObservedObject var m: CursorModel
    private let w = AgentCursors.Cursor.size.width, h = AgentCursors.Cursor.size.height

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            CursorArrow()
                .fill(m.tint)
                .overlay(CursorArrow().stroke(.white, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round)))
                .frame(width: 22, height: 24)
                .shadow(color: .black.opacity(0.28), radius: 3, y: 3)
                .opacity(m.covered ? 0.5 : 1)
                .scaleEffect(m.pressed ? 0.72 : 1, anchor: .topLeading)
                .animation(.easeInOut(duration: 0.13), value: m.pressed)
                .offset(x: w / 2 - 2, y: h / 2 - 2)
            CursorPill(m: m)
                .frame(width: w / 2 - 20, alignment: m.left ? .trailing : .leading)
                .offset(x: m.left ? 8 : w / 2 + 13, y: m.up ? h / 2 - 30 : h / 2 + 15)
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: m.left)
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: m.up)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .opacity(m.hidden ? 0 : m.shown ? 1 : 0)
        .scaleEffect(m.shown ? 1 : 0.35)
        .animation(.easeOut(duration: 0.25), value: m.covered)
        .animation(.easeOut(duration: 0.2), value: m.hidden)
        .animation(.spring(response: 0.42, dampingFraction: 0.72), value: m.shown)
    }
}

/// "Maya  typing in Subject". The name stays; what it's doing opens beside it and closes again.
struct CursorPill: View {
    @ObservedObject var m: CursorModel

    private let ink = Color.white
    private var note: (symbol: String, text: String)? {
        if m.needsYou { return ("hand.raised.fill", "needs your OK") }
        if m.finished { return ("checkmark", "done") }
        if !m.text.isEmpty { return (m.symbol, m.covered && !m.appName.isEmpty ? "\(m.text) · \(m.appName)" : m.text) }
        if m.covered, !m.appName.isEmpty { return ("macwindow", "in \(m.appName)") }
        return nil
    }

    var body: some View {
        let shape = Self.shape(left: m.left, up: m.up)
        HStack(spacing: 6) {
            Text(m.name).font(.system(size: 12, weight: .semibold))
            if let note {
                HStack(spacing: 4) {
                    Image(systemName: note.symbol).font(.system(size: 9.5, weight: .bold))
                    Text(note.text).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                }
                .opacity(0.86)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
            } else {
                ThinkingDots(color: ink).transition(.opacity)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 10).padding(.top, 3).padding(.bottom, 4)
        .background { shape.fill(m.tint.opacity(m.covered ? 0.8 : 1)).shadow(color: .black.opacity(0.28), radius: 3, y: 3) }
        .fixedSize()
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: note?.text)
    }
}

extension CursorPill {
    /// Round, but for the corner next to the arrow.
    static func shape(left: Bool, up: Bool) -> UnevenRoundedRectangle {
        func r(_ l: Bool, _ u: Bool) -> CGFloat { l == left && u == up ? 4 : 12 }
        return UnevenRoundedRectangle(topLeadingRadius: r(false, false), bottomLeadingRadius: r(false, true),
                                      bottomTrailingRadius: r(true, true), topTrailingRadius: r(true, false), style: .continuous)
    }
}

/// Three dots that ripple while an agent works out its next move.
struct ThinkingDots: View {
    var color: Color
    var size: CGFloat = 3.5
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.75) {
                ForEach(0..<3, id: \.self) { i in
                    let v = still ? 0.6 : 0.5 + 0.5 * sin(t * 6.2 - Double(i) * 0.95)
                    Circle().fill(color).frame(width: size, height: size).opacity(0.35 + 0.65 * v).offset(y: -1.4 * v + 0.7)
                }
            }
        }
    }
}

/// The tip is 2 in from the top left of 22 × 24.
struct CursorArrow: Shape {
    func path(in r: CGRect) -> Path {
        let points: [(CGFloat, CGFloat)] = [(2, 2), (8, 20), (11.5, 12.5), (19, 9)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: r.minX + $0.0 * r.width / 22, y: r.minY + $0.1 * r.height / 24) })
        path.closeSubpath()
        return path
    }
}

/// The ring that opens where an agent clicks.
@MainActor
enum Ring {
    private static var pool: [HUDPanel] = []
    private static let size: CGFloat = 64

    static func play(at p: NSPoint, tint: Color) {
        let panel = pool.popLast() ?? {
            let n = PanelFactory.make(HUDPanel.self, root: EmptyView(), size: NSSize(width: size, height: size))
            n.ignoresMouseEvents = true
            n.level = .popUpMenu
            n.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            n.setAccessibilityElement(false)
            return n
        }()
        panel.sharingType = ScreenPrivacy.shared.hideFromCapture ? .none : .readOnly
        panel.contentView = NSHostingView(rootView: RingView(size: size, tint: tint))
        panel.setFrame(NSRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size), display: false)
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            panel.orderOut(nil); panel.contentView = nil
            if pool.count < 6 { pool.append(panel) }
        }
    }
}

private struct RingView: View {
    let size: CGFloat
    let tint: Color
    @State private var on = false
    var body: some View {
        ZStack {
            Circle().stroke(tint, lineWidth: 2.5).scaleEffect(on ? 0.95 : 0.2).opacity(on ? 0 : 0.95)
            Circle().fill(tint.opacity(0.35)).frame(width: size * 0.3, height: size * 0.3).scaleEffect(on ? 1.5 : 0.8).opacity(on ? 0 : 1)
        }
        .frame(width: size, height: size)
        .onAppear { withAnimation(.easeOut(duration: 0.5)) { on = true } }
    }
}
