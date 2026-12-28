import AppKit
import ApplicationServices

/// An app's windows, by the window server's ids. Titles repeat and the front window changes; an id stays with one
/// window for as long as it exists, so that's what agents hold on to.
@MainActor
enum AppWindows {
    struct Window: Equatable { let id: CGWindowID; let title: String; let frame: CGRect; let onScreen: Bool }

    /// The app's normal windows: the visible ones front to back, then the ones that aren't on screen.
    static func list(pid: pid_t) -> [Window] {
        // Only the on-screen list runs front to back; the full one adds the rest.
        parse([CGWindowListOption.optionOnScreenOnly, .optionAll].flatMap {
            CGWindowListCopyWindowInfo([$0, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        }, pid: pid)
    }

    /// The same without named windows that have been closed. Real windows without a title (template choosers, welcome
    /// screens) get a stand-in one, so agents hear about them and can name them.
    static func open(pid: pid_t) -> [Window] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let all = list(pid: pid)
        var real = Set<CGWindowID>()
        if all.contains(where: { $0.title.isEmpty && $0.onScreen }) {
            for w in AX.attr(app, kAXWindowsAttribute) as [AXUIElement]? ?? [] {
                guard let r: String = AX.attr(w, kAXSubroleAttribute), [kAXStandardWindowSubrole, kAXDialogSubrole].contains(r), let id = id(of: w) else { continue }
                real.insert(id)
            }
        }
        return named(all.filter { $0.title.isEmpty || isOpen($0, pid: pid) }, real: real)
    }

    nonisolated static let noTitle = "(no title)"

    /// Stand-in titles for the visible untitled windows in `real`, numbered when there are several.
    nonisolated static func named(_ windows: [Window], real: Set<CGWindowID>) -> [Window] {
        var n = 0
        return windows.map { w in
            guard w.title.isEmpty, w.onScreen, real.contains(w.id) else { return w }
            n += 1
            return Window(id: w.id, title: n == 1 ? noTitle : "\(noTitle) \(n)", frame: w.frame, onScreen: true)
        }
    }

    nonisolated static func parse(_ info: [[String: Any]], pid: pid_t) -> [Window] {
        var seen = Set<CGWindowID>(), shown: [Window] = [], hidden: [Window] = []
        for w in info {
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID, let r = rect(w), r.width > 80, r.height > 60,
                  seen.insert(id).inserted else { continue }
            let on = w[kCGWindowIsOnscreen as String] as? Bool ?? false
            let win = Window(id: id, title: w[kCGWindowName as String] as? String ?? "", frame: r, onScreen: on)
            if on { shown.append(win) } else { hidden.append(win) }
        }
        // Apps keep untitled helper windows around that are never shown, so of the hidden ones the titled come first.
        return shown + hidden.filter { !$0.title.isEmpty } + hidden.filter(\.title.isEmpty)
            .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
    }

    nonisolated static func rect(_ w: [String: Any]) -> CGRect? {
        guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }

    /// On the main thread only: from any other, macOS can hold this and the drawing of SquadDive's own windows up against each
    /// other for half a second.
    static func frame(of id: CGWindowID) -> CGRect? {
        (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first.flatMap(rect)
    }

    // MARK: Accessibility

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    /// The only exact link between an accessibility element and its window. Not public, so everything copes without it.
    nonisolated private static let getWindow: GetWindow? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: GetWindow.self) }

    /// The window an element belongs to.
    nonisolated static func id(of el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(el, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func element(_ id: CGWindowID, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return (AX.attr(app, kAXWindowsAttribute) as [AXUIElement]? ?? []).first { self.id(of: $0) == id }
    }

    static func focused(pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let w: AXUIElement? = AX.attr(app, kAXFocusedWindowAttribute) ?? AX.attr(app, kAXMainWindowAttribute)
        return w.flatMap { id(of: $0) }
    }

    private typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias Connection = @convention(c) () -> Int32
    private static let spaces = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCopySpacesForWindows").map { unsafeBitCast($0, to: Spaces.self) }
    private static let connection = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSMainConnectionID").map { unsafeBitCast($0, to: Connection.self) }

    /// Whether the window is still open: visible, minimised or on another Space. Apps often keep a closed window's id
    /// around, and then it's on no Space at all.
    static func isOpen(_ id: CGWindowID, pid: pid_t) -> Bool {
        guard let w = list(pid: pid).first(where: { $0.id == id }) else { return false }
        return isOpen(w, pid: pid)
    }

    private static func isOpen(_ w: Window, pid: pid_t) -> Bool {
        let id = w.id
        if w.onScreen || element(id, pid: pid) != nil { return true }
        guard let spaces, let connection else { return true }
        return ((spaces(connection(), 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [Any])?.count ?? 0) > 0
    }

    // MARK: What a window shows

    /// The page or document a window shows: a browser's address, or an open file. nil when the app doesn't say.
    static func page(_ id: CGWindowID, pid: pid_t) -> String? {
        if let w = element(id, pid: pid), let d: String = AX.attr(w, kAXDocumentAttribute), !d.isEmpty { return d }
        // Safari doesn't put its address on the window, but its scripting ids are the window server's.
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.Safari" else { return nil }
        let r = ScriptRunner.run("with timeout of 2 seconds\ntell application id \"com.apple.Safari\" to get URL of current tab of window id \(id)\nend timeout", language: .appleScript)
        return r.ok && !r.output.isEmpty && r.output != "missing value" ? r.output : nil
    }

    /// Whether two addresses are the same page. Pages rewrite their own query and fragment all the time; moving to
    /// another path or site is a different page.
    nonisolated static func samePage(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return true }
        if a == b { return true }
        guard let x = URLComponents(string: a), let y = URLComponents(string: b), x.scheme?.hasPrefix("http") == true, y.scheme?.hasPrefix("http") == true else { return false }
        func path(_ c: URLComponents) -> String { c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path }
        return x.host?.lowercased() == y.host?.lowercased() && path(x) == path(y)
    }

    /// Whether an open file only got another name: the old one is gone and the new one is beside it. Apps that save as you
    /// go name a new document after what's typed in it.
    nonisolated static func renamed(_ a: String?, to b: String?) -> Bool {
        guard let x = a.flatMap(URL.init(string:)), let y = b.flatMap(URL.init(string:)), x.isFileURL, y.isFileURL else { return false }
        return x.pathExtension == y.pathExtension && x.deletingLastPathComponent().path == y.deletingLastPathComponent().path
            && !FileManager.default.fileExists(atPath: x.path) && FileManager.default.fileExists(atPath: y.path)
    }

    nonisolated static func shortPage(_ p: String) -> String {
        guard let c = URLComponents(string: p), let host = c.host, !host.isEmpty else { return (p.removingPercentEncoding ?? p).components(separatedBy: "/").last ?? p }
        return String((host + (c.path == "/" ? "" : c.path)).prefix(80))
    }

    /// The window a title (or page address) names: an exact title first, then one containing it.
    nonisolated static func match(_ want: String, in windows: [Window], prefer: CGWindowID? = nil) -> Window? {
        let q = want.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let exact = windows.filter { $0.title.lowercased() == q }
        let hits = exact.isEmpty ? windows.filter { $0.title.lowercased().contains(q) } : exact
        return hits.first { $0.id == prefer } ?? hits.first
    }

    /// The app's named windows as a short list, for a message to an agent.
    nonisolated static func names(_ windows: [Window], except: CGWindowID? = nil) -> String {
        let t = windows.filter { !$0.title.isEmpty && $0.id != except }.map { "“\($0.title.prefix(70))”" }
        return t.prefix(8).joined(separator: ", ") + (t.count > 8 ? " and \(t.count - 8) more" : "")
    }
}

/// The window each agent is working in, in each app, and what it last saw there. Agents keep their window until it
/// closes or they name another one, whichever window the user or another agent has in front in the meantime.
@MainActor
enum HeldWindows {
    struct Held {
        let id: CGWindowID
        var title: String
        /// What the window showed when the agent last looked.
        var page: String?
        /// How the last picture maps to the screen, and where the window was when it was taken.
        var picture: (origin: CGPoint, scale: CGFloat, window: CGRect)?
        /// The window this one was opened from, to go back to when it closes.
        var back: CGWindowID?
    }

    private static var held: [String: [pid_t: Held]] = [:]
    static var hand: String { Hand.current?.key ?? "-" }

    static func get(_ pid: pid_t) -> Held? { held[hand]?[pid] }
    static func window(hand: String, pid: pid_t) -> CGWindowID? { held[hand]?[pid]?.id }
    static func set(_ pid: pid_t, _ h: Held?) { held[hand, default: [:]][pid] = h }

    /// What windows were called before. Apps rename a new document once there's something in it, and the agent in it still
    /// knows it by the first name. Not kept for browsers: there another title is another page.
    private static var former: [CGWindowID: Set<String>] = [:]

    static func find(_ want: String, in all: [AppWindows.Window], pid: pid_t) -> AppWindows.Window? {
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        if id != "com.apple.Safari", Browser.chromium[id] == nil {
            if former.count > 400 { former = former.filter { k, _ in all.contains { $0.id == k } } }
            for w in all where !w.title.isEmpty { former[w.id, default: []].insert(w.title.lowercased()) }
        }
        return AppWindows.match(want, in: all, prefer: get(pid)?.id) ?? renamed(want, in: all, former: former, prefer: get(pid)?.id)
    }

    nonisolated static func renamed(_ want: String, in all: [AppWindows.Window], former: [CGWindowID: Set<String>], prefer: CGWindowID?) -> AppWindows.Window? {
        let q = want.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hits = all.filter { former[$0.id]?.contains(q) == true }
        // Two windows that once had the same name can't be told apart by it.
        return hits.first { $0.id == prefer } ?? (hits.count == 1 ? hits.first : nil)
    }

    /// A new request from the user is about what they have in front of them now.
    static func letGo(hand: String) { held[hand] = nil }

    /// A picture's pixel as a point on screen. The window may have moved since: the point moves with it.
    nonisolated static func point(_ px: CGPoint, origin: CGPoint, scale: CGFloat, then: CGRect, now: CGRect) -> CGPoint {
        CGPoint(x: origin.x + px.x / scale + now.minX - then.minX, y: origin.y + px.y / scale + now.minY - then.minY)
    }

    nonisolated static func resized(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.width - b.width) > 2 || abs(a.height - b.height) > 2 }
}

/// What was where on the user's screen when an agent last looked, for actions on the screen itself.
@MainActor
enum SeenScreen {
    struct Window: Equatable { let id: CGWindowID; let pid: pid_t; let app: String; let title: String; let frame: CGRect }
    struct Seen { let front: pid_t?; let windows: [Window] }
    private static var seen: [String: Seen] = [:]

    private static func now() -> Seen {
        let me = ProcessInfo.processInfo.processIdentifier
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Seen(front: Act.frontPID(), windows: info.compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = w[kCGWindowNumber as String] as? CGWindowID, let r = AppWindows.rect(w), w[kCGWindowAlpha as String] as? Double ?? 1 > 0.05 else { return nil }
            let hidden = PrivateApps.hides(pid: pid)
            return Window(id: id, pid: pid, app: hidden ? "a private app" : w[kCGWindowOwnerName as String] as? String ?? "",
                          title: hidden ? "" : w[kCGWindowName as String] as? String ?? "", frame: r)
        })
    }

    static func looked() { seen[HeldWindows.hand] = now(); KeyboardGuard.looked() }
    /// After an agent's own action, whatever changes next may be its doing.
    static func acted() { seen[HeldWindows.hand] = nil }

    /// Why a click at `p` (or, without one, a keystroke) would no longer land where the agent saw it, or nil.
    static func changed(at p: CGPoint?) -> String? {
        guard let then = seen[HeldWindows.hand] else { return nil }
        return changed(from: then, to: now(), at: p)
    }

    nonisolated static func changed(from a: Seen, to b: Seen, at p: CGPoint?) -> String? {
        func name(_ w: Window?) -> String { w.map { $0.title.isEmpty ? $0.app : "\($0.app) “\($0.title.prefix(60))”" } ?? "the desktop" }
        if let p {
            let x = a.windows.first { $0.frame.contains(p) }, y = b.windows.first { $0.frame.contains(p) }
            return x?.id == y?.id ? nil : "\(name(y)) is at that spot now, not \(name(x)), so nothing was clicked"
        }
        guard let f = a.front, let g = b.front, f != g else { return nil }
        let app = { (pid: pid_t) in (b.windows + a.windows).first { $0.pid == pid }?.app ?? "another app" }
        return "\(app(g)) is in front now, not \(app(f)), so nothing was typed"
    }
}
