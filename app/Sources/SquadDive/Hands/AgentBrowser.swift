import AppKit
import Foundation

/// SquadDive's own browser: a separate Chrome (or other Chromium) instance with its own profile in ~/.squaddive/browser-profile,
/// driven over the Chrome DevTools Protocol. It works in the background without touching the user's tabs, keeps its own
/// logins between runs, and supports things AppleScript can't: real mouse/keyboard input, screenshots and PDF export.
@MainActor
final class AgentBrowser {
    static let shared = AgentBrowser()

    /// A check brings its own, so that it never ends up in the browser of a SquadDive that is running.
    let port = ProcessInfo.processInfo.environment["SQUADDIVE_BROWSER_PORT"].flatMap(Int.init) ?? 9333
    private(set) var headless = true
    /// The tab each agent is in, when it last used it, and what its last tab list's numbers stand for.
    private var targets: [String: (id: String, used: Date)] = [:]
    private var listed: [String: [String]] = [:]
    private var conns: [String: CDPConnection] = [:]
    private var currentTarget: String? {
        get { targets[HeldWindows.hand]?.id }
        set { targets[HeldWindows.hand] = newValue.map { ($0, Date()) } }
    }
    private var process: Process?

    static var profileDir: URL { Brand.dataDir.appendingPathComponent("browser-profile", isDirectory: true) }

    static let candidates = [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
        "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
    ]

    /// Apps the agent browser can be a second copy of.
    nonisolated static let bundleIDs: Set<String> = ["com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac", "com.google.Chrome.canary"]

    // MARK: Lifecycle

    private func http(_ path: String, method: String = "GET") async -> Any? {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) ?? String(decoding: data, as: UTF8.self)
    }

    var isRunning: Bool { get async { await http("/json/version") != nil } }

    /// Starting, showing and hiding it, one after another: whoever needs it meanwhile waits.
    private var changing: Task<Void, Error>?

    /// Starts the agent browser if needed. `visible` relaunches it with a window (e.g. so the user can sign in).
    func ensureRunning(visible: Bool? = nil) async throws {
        // Everybody waits for the one before. Looking again until nobody was left never gave the app a turn when two came at once.
        let before = changing
        let t = Task { _ = try? await before?.value; try await bringUp(visible: visible) }
        changing = t
        try await t.value
    }

    private func bringUp(visible: Bool?) async throws {
        var open: [(url: String, hands: [String])] = []
        if await isRunning {
            // One from before a restart of SquadDive runs the way it was started then.
            if process?.isRunning != true, let p = own() { headless = Self.isHidden(UserApps.arguments(of: p)) }
            guard let v = visible, v == headless else { return }
            // Mode change: a restart on the same profile, with everybody's pages open again.
            open = await pages().filter { $0.url != "about:blank" }.map { p in (p.url, targets.filter { $0.value.id == p.id }.map(\.key)) }
            await shutdown()
            if await isRunning { throw NSError(domain: "AgentBrowser", code: 5, userInfo: [NSLocalizedDescriptionKey: "The agent browser didn't close, so it stays as it was."]) }
        }
        if let v = visible { headless = !v }
        guard let bin = Self.candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw NSError(domain: "AgentBrowser", code: 1, userInfo: [NSLocalizedDescriptionKey: "No Chromium browser found (install Google Chrome)."])
        }
        try? FileManager.default.createDirectory(at: Self.profileDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        var args = ["--remote-debugging-port=\(port)", "--remote-allow-origins=http://127.0.0.1:\(port)",
                    "--user-data-dir=\(Self.profileDir.path)", "--no-first-run", "--no-default-browser-check",
                    "--disable-background-timer-throttling", "--window-size=1280,900", "about:blank"]
        if headless { args.insert("--headless=new", at: 0) }
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 150_000_000)
            guard await isRunning else { continue }
            for page in open {
                guard let id = await newPage(page.url, window: !headless) else { continue }
                for h in page.hands { targets[h] = (id, Date()) }
            }
            return
        }
        throw NSError(domain: "AgentBrowser", code: 2, userInfo: [NSLocalizedDescriptionKey: "The agent browser didn't start (port \(port) busy?)."])
    }

    func shutdown() async {
        if let c = conns.values.first(where: \.isOpen) { _ = try? await c.send("Browser.close") }
        conns.values.forEach { $0.close() }
        conns = [:]; targets = [:]; listed = [:]
        // One it took over after a restart has no connection to close it by.
        let mine = own()
        if let mine { kill(mine, SIGTERM) }
        process = nil; shownPID = nil
        for _ in 0..<30 {
            guard await isRunning || mine.map({ kill($0, 0) == 0 }) == true else { break }
            await whole { try? await Task.sleep(nanoseconds: 150_000_000) }
        }
    }

    /// SquadDive is quitting: nobody is left to use the hidden one. One in sight is the user's to close.
    func quit() {
        guard let p = own(), Self.isHidden(UserApps.arguments(of: p)) else { return }
        kill(p, SIGTERM)
    }

    /// The process of this browser, started now or before a restart: on this port and with this profile, and never another.
    private func own() -> pid_t? {
        if let process, process.isRunning { return process.processIdentifier }
        return Process.Running.all().first { Self.isOwn(UserApps.arguments(of: $0.pid), port: port, profile: Self.profileDir.path) }?.pid
    }

    /// Chrome's helpers carry the profile too, but have a type.
    nonisolated static func isOwn(_ arguments: [String], port: Int, profile: String) -> Bool {
        arguments.contains("--remote-debugging-port=\(port)") && arguments.contains("--user-data-dir=\(profile)") && !arguments.contains { $0.hasPrefix("--type=") }
    }
    nonisolated static func isHidden(_ arguments: [String]) -> Bool { arguments.contains { $0.hasPrefix("--headless") } }

    // MARK: Targets (tabs)

    struct Page { let id: String; let title: String; let url: String; let ws: String }

    func pages() async -> [Page] {
        guard let list = await http("/json/list") as? [[String: Any]] else { return [] }
        return list.filter { $0["type"] as? String == "page" }.compactMap {
            guard let id = $0["id"] as? String, let ws = $0["webSocketDebuggerUrl"] as? String else { return nil }
            return Page(id: id, title: $0["title"] as? String ?? "", url: $0["url"] as? String ?? "", ws: ws)
        }
    }

    private func current() async throws -> CDPConnection {
        try await ensureRunning()
        var ps = await pages()
        var target = ps.first(where: { $0.id == currentTarget })
        if target == nil, let gone = currentTarget {
            currentTarget = nil; conns.removeValue(forKey: gone)?.close()
            throw NSError(domain: "AgentBrowser", code: 4, userInfo: [NSLocalizedDescriptionKey: "Your tab was closed, so nothing was done. Open the page again with browser_navigate."])
        }
        if target == nil {
            // A tab no other agent is using, or a new one.
            let hand = HeldWindows.hand
            let busy = Set(targets.filter { $0.key != hand && Date().timeIntervalSince($0.value.used) < 1800 }.map(\.value.id))
            target = ps.first { !busy.contains($0.id) }
            // In sight, everybody has a window of their own.
            if target == nil, !headless, let id = await newPage("about:blank", window: true) { ps = await pages(); target = ps.first { $0.id == id } }
            if target == nil, let made = await http("/json/new?about:blank", method: "PUT") as? [String: Any], let id = made["id"] as? String {
                ps = await pages(); target = ps.first { $0.id == id }
            }
        }
        guard let target else { throw NSError(domain: "AgentBrowser", code: 3, userInfo: [NSLocalizedDescriptionKey: "No page open in the agent browser."]) }
        currentTarget = target.id
        if let c = conns[target.id], c.isOpen { return c }
        for (id, c) in conns where !ps.contains(where: { $0.id == id }) { c.close(); conns[id] = nil }
        let c = CDPConnection(url: URL(string: target.ws)!)
        c.open()
        conns[target.id] = c
        _ = try? await c.send("Page.enable")
        // Every page takes keys as if it were the one in front, so agents in several of them can type at the same moment.
        _ = try? await c.send("Emulation.setFocusEmulationEnabled", ["enabled": true])
        return c
    }

    /// Through the protocol, which takes an address as it is; as part of another address, what follows a # would be lost.
    private func newPage(_ url: String, window: Bool) async -> String? {
        guard let v = await http("/json/version") as? [String: Any], let ws = (v["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:)) else { return nil }
        let c = CDPConnection(url: ws)
        c.open(); defer { c.close() }
        return try? await c.send("Target.createTarget", ["url": url, "newWindow": window, "background": true])["targetId"] as? String
    }

    // MARK: In sight

    private var pid: pid_t? {
        if let process, process.isRunning { return process.processIdentifier }
        return own() ?? NSWorkspace.shared.runningApplications.first { a in
            Self.bundleIDs.contains(a.bundleIdentifier ?? "") && UserApps.arguments(of: a.processIdentifier).contains("--remote-debugging-port=\(port)")
        }?.processIdentifier
    }

    /// Its process while it is in sight. Its pages know better than the app where somebody is typing.
    private(set) var shownPID: pid_t?

    /// The window this agent's page is in, and where the page begins on the screen.
    func window() async -> (pid: pid_t, id: CGWindowID, page: CGPoint)? {
        guard !headless, let pid = shownPID ?? pid else { shownPID = nil; return nil }
        shownPID = pid
        let (out, ok) = await js("return [screenX,screenY,outerWidth,outerHeight,innerWidth,innerHeight]")
        guard ok, let v = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [Double], v.count == 6 else { return nil }
        let frame = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
        let near = AppWindows.list(pid: pid).compactMap { w in AppWindows.frame(of: w.id).map { (w.id, abs($0.minX - frame.minX) + abs($0.minY - frame.minY) + abs($0.width - frame.width)) } }.min { $0.1 < $1.1 }
        guard let near, near.1 < 12 else { return nil }
        return (pid, near.0, CGPoint(x: v[0] + (v[2] - v[4]) / 2, y: v[1] + v[3] - v[5]))
    }

    /// The agent's cursor goes to a place on its page: on the window itself when that is in sight.
    private func lead(_ action: HandAction, to p: CGPoint, viewport: CGSize, label: String) async -> CGPoint? {
        guard let w = await window() else { AgentCursors.shared.ownBrowser(Hand.current, action, at: p, viewport: viewport, label: label); return nil }
        let at = CGPoint(x: w.page.x + p.x, y: w.page.y + p.y)
        HeldWindows.set(w.pid, .init(id: w.id, title: ""))
        let t = AgentCursors.shared.lead(Hand.current, to: at, pid: w.pid)
        if t > 0 { try? await Task.sleep(nanoseconds: UInt64(t * 1e9)) }
        AgentCursor.show(action, at: at, pid: w.pid, label: label)
        return at
    }

    func tabs(action: String, index: Int?, url: String?) async -> (String, Bool) {
        do { try await ensureRunning() } catch { return (error.localizedDescription, false) }
        let ps = await pages()
        switch action {
        case "open":
            let u = url ?? "about:blank"
            // A tab of its own window; the browser would put it into whichever was used last.
            if !headless, let mine = currentTarget, ps.contains(where: { $0.id == mine }), let c = try? await current() {
                let quoted = String(decoding: (try? JSONSerialization.data(withJSONObject: [u])) ?? Data("[\"about:blank\"]".utf8), as: UTF8.self)
                _ = try? await c.send("Runtime.evaluate", ["expression": "window.open(\(quoted)[0], '_blank', 'noopener')", "userGesture": true])
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard let new = await pages().first(where: { p in !ps.contains { $0.id == p.id } && !targets.values.contains { $0.id == p.id } }) else { continue }
                    currentTarget = new.id
                    await waitForLoad()
                    return ("Opened \(u) in a new agent-browser tab.", true)
                }
            }
            guard let id = await newPage(u, window: false) else { return ("Couldn't open a tab.", false) }
            currentTarget = id
            // The blank page it begins with counts as loaded.
            for _ in 0..<30 where u != "about:blank" && !Task.isCancelled {
                guard await js("return location.href").0 == "about:blank" else { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            await waitForLoad()
            return ("Opened \(u) in a new agent-browser tab.", true)
        case "activate", "close":
            // Numbers are from this agent's last list: the browser's own order changes whenever a tab is used.
            let ids = listed[HeldWindows.hand] ?? ps.map(\.id)
            guard let i = index, ids.indices.contains(i - 1), let p = ps.first(where: { $0.id == ids[i - 1] }) else { return ("Error: no tab \(index ?? 0). List the tabs again.", false) }
            if action == "close" {
                _ = await http("/json/close/\(p.id)")
                if currentTarget == p.id { currentTarget = nil }
                return ("Closed tab \(i).", true)
            }
            currentTarget = p.id
            _ = await http("/json/activate/\(p.id)")
            return ("Switched to tab \(i): \(p.title)", true)
        case "show":
            do { try await ensureRunning(visible: true) } catch { return (error.localizedDescription, false) }
            return ("The agent browser is now visible (same profile). The user can sign in there; logins persist.", true)
        case "hide":
            do { try await ensureRunning(visible: false) } catch { return (error.localizedDescription, false) }
            return ("The agent browser runs headless again.", true)
        default:
            if ps.isEmpty { return ("No tabs.", true) }
            listed[HeldWindows.hand] = ps.map(\.id)
            let active = currentTarget
            return (ps.enumerated().map { "\($0.element.id == active ? "▶ " : "  ")tab \($0.offset + 1): \($0.element.title) — \($0.element.url)" }
                .joined(separator: "\n") + "\n(agent browser, \(headless ? "headless" : "visible"))", true)
        }
    }

    // MARK: Page operations

    func js(_ code: String, wrap: Bool = true) async -> (String, Bool) {
        let expr = wrap
            ? "(async function(){try{var __r=await (async function(){\(code)})();return typeof __r==='string'?__r:JSON.stringify(__r);}catch(e){return 'JS error: '+e.message;}})()"
            : code
        do {
            let c = try await current()
            let r = try await c.send("Runtime.evaluate", ["expression": expr, "returnByValue": true, "awaitPromise": true], timeout: 30)
            if let ex = r["exceptionDetails"] as? [String: Any] {
                return ("JS error: \((ex["exception"] as? [String: Any])?["description"] as? String ?? ex["text"] as? String ?? "exception")", false)
            }
            let v = (r["result"] as? [String: Any])?["value"]
            let s = v as? String ?? (v.map { "\($0)" } ?? "undefined")
            return (s, !s.hasPrefix("JS error"))
        } catch { return (error.localizedDescription, false) }
    }

    func navigate(_ url: String) async -> (String, Bool) {
        do {
            let c = try await current()
            if headless { AgentCursors.shared.ownBrowser(Hand.current, .point, at: nil, viewport: .zero, label: url) }
            let r = try await c.send("Page.navigate", ["url": url], timeout: 30)
            if let err = r["errorText"] as? String, !err.isEmpty { return ("Navigation failed: \(err)", false) }
            await waitForLoad()
            return ("Loaded \(url) in the agent browser.", true)
        } catch { return (error.localizedDescription, false) }
    }

    func waitForLoad(timeout: Double = 15) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(nanoseconds: 300_000_000)
        while Date() < deadline, !Task.isCancelled {
            let (state, ok) = await js("return document.readyState")
            if !ok || state == "complete" { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    func read(maxChars: Int) async -> (String, Bool) {
        let r = await js(Browser.readScript(maxChars: maxChars))
        if r.1 { Browser.recordLabels(r.0) }
        return r
    }

    /// Acts on an element from the last read. Clicks and typing use real input events (trusted by pages).
    func act(id: Int, action: String, value: String?) async -> (String, Bool) {
        if action == "click_at" { return await clickAt(value ?? "") }
        if action == "click" || action == "type" || action == "locate" {
            // In a tab of its own the page goes to the element. In a shared one it stays put while the element is in sight.
            let go = action == "locate" ? "" : "var q=e.getBoundingClientRect(); if(!\(isShared)||q.top<0||q.left<0||q.bottom>innerHeight||q.right>innerWidth) e.scrollIntoView({block:'center'});"
            let place = "var e=document.querySelector('[data-squaddive-id=\"\(id)\"]'); if(!e) return 'JS error: element [\(id)] not found — call browser_read again'; \(go) var r=e.getBoundingClientRect(); if(\(action == "type" && !isShared)) e.focus(); return JSON.stringify([r.left+r.width/2, r.top+r.height/2, innerWidth, innerHeight]);"
            func find() async -> ([Double]?, String) {
                let (rect, ok) = await js(place)
                guard ok, let v = (try? JSONSerialization.jsonObject(with: Data(rect.utf8))) as? [Double], v.count == 4 else { return (nil, rect) }
                return (v, rect)
            }
            var (at, said) = await find()
            guard var pt = at else { return (said, false) }
            let seen = await lead(action == "locate" ? .point : action == "type" ? .type : .click, to: CGPoint(x: pt[0], y: pt[1]),
                                  viewport: CGSize(width: pt[2], height: pt[3]), label: action == "locate" ? value ?? "" : Browser.cursorLabel(id))
            if action == "locate" { return ("found", true) }
            do {
                let c = try await current()
                let tab = currentTarget ?? ""
                if action == "click" {
                    try await inTurn(tab) {
                        if isShared { _ = await js(Self.leaving); (at, said) = await find(); pt = at ?? pt }
                        for type in ["mouseMoved", "mousePressed", "mouseReleased"] {
                            var p: [String: Any] = ["type": type, "x": pt[0], "y": pt[1], "button": "left"]
                            if type != "mouseMoved" { p["clickCount"] = 1 }
                            _ = try await c.send("Input.dispatchMouseEvent", p)
                        }
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    return ("clicked", true)
                }
                let me = HeldWindows.hand
                // Somebody else may be writing in this very field: their text is finished first.
                var pressed = false
                for _ in 0..<120 where !pressed && !Task.isCancelled {
                    try await inTurn(tab) {
                        if isShared {
                            guard await js(Self.isTaken(id, by: me)).0 != "taken" else { return }
                            _ = await js(Self.leaving); (at, said) = await find(); pt = at ?? pt
                        }
                        _ = try await c.send("Input.dispatchMouseEvent", ["type": "mousePressed", "x": pt[0], "y": pt[1], "button": "left", "clickCount": 1])
                        _ = try await c.send("Input.dispatchMouseEvent", ["type": "mouseReleased", "x": pt[0], "y": pt[1], "button": "left", "clickCount": 1])
                        await settleField(for: me)
                        pressed = true
                    }
                    if !pressed { try? await Task.sleep(nanoseconds: 100_000_000) }
                }
                guard pressed else { return ("Error: another agent is still writing in this field, so nothing was typed.", false) }
                let text = value ?? "", slowly = seen != nil && AgentCursors.shared.isOut(Hand.current)
                var lost = false
                func put(_ s: String) async throws {
                    try await inTurn(tab) {
                        if isShared, await js(Self.back(to: me)).0 != "ok" { lost = true; return }
                        _ = try await c.send("Input.insertText", ["text": s])
                    }
                }
                if slowly {
                    // Somebody can watch it being written.
                    let hand = Hand.current, gap = OwnHands.gap(text.count) * 1.6
                    OwnHands.writes(hand, true); defer { OwnHands.writes(hand, false) }
                    let ends = await textEnds(id, text)
                    for (i, ch) in text.enumerated() {
                        try await put(String(ch))
                        if lost { break }
                        // The cursor goes along with the words.
                        if i % 3 == 2 || i == text.count - 1, ends.indices.contains(i), let seen, let pid = shownPID {
                            AgentCursor.show(.type, at: CGPoint(x: seen.x - pt[0] + ends[i], y: seen.y), pid: pid, label: Browser.cursorLabel(id), by: hand)
                        }
                        try? await Task.sleep(nanoseconds: UInt64(gap * 1e9))
                    }
                } else { try await put(text) }
                _ = await js(Self.finished(me))
                return lost ? ("Error: the field went away while typing, so the text may be incomplete. Read the page again.", false) : ("typed", true)
            } catch { return (error.localizedDescription, false) }
        }
        if action == "press_enter" {
            do {
                let c = try await current()
                try await inTurn(currentTarget ?? "") {
                    if isShared { _ = await js(Self.leaving) }
                    _ = await js("var e=document.querySelector('[data-squaddive-id=\"\(id)\"]'); if(e) e.focus(); return 'ok';")
                    for type in ["keyDown", "keyUp"] {
                        _ = try await c.send("Input.dispatchKeyEvent", ["type": type, "key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13, "text": type == "keyDown" ? "\r" : ""])
                    }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
                return ("pressed enter", true)
            } catch { return (error.localizedDescription, false) }
        }
        guard let code = Browser.actScript(id: id, action: action, value: value) else { return ("Error: unknown action \(action)", false) }
        return await js(code)
    }

    /// A place on the page that is no element of its own: a square of a board, a spot on a map or a drawing.
    private func clickAt(_ value: String) async -> (String, Bool) {
        guard let p = Self.place(value) else { return ("Error: click_at needs value \"x,y\".", false) }
        let (size, ok) = await js("return [innerWidth, innerHeight]")
        guard ok, let v = (try? JSONSerialization.jsonObject(with: Data(size.utf8))) as? [Double], v.count == 2 else { return (size, false) }
        guard p.x >= 0, p.y >= 0, p.x < v[0], p.y < v[1] else { return ("Error: \(value) is outside the page in view, which is \(Int(v[0])) by \(Int(v[1])).", false) }
        _ = await lead(.click, to: p, viewport: CGSize(width: v[0], height: v[1]), label: "")
        do {
            let c = try await current()
            try await inTurn(currentTarget ?? "") {
                if isShared { _ = await js(Self.leaving) }
                for type in ["mouseMoved", "mousePressed", "mouseReleased"] {
                    var m: [String: Any] = ["type": type, "x": p.x, "y": p.y, "button": "left"]
                    if type != "mouseMoved" { m["clickCount"] = 1 }
                    _ = try await c.send("Input.dispatchMouseEvent", m)
                }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            return ("clicked at \(value)", true)
        } catch { return (error.localizedDescription, false) }
    }

    nonisolated static func place(_ value: String) -> CGPoint? {
        let v = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return v.count == 2 && v.allSatisfy(\.isFinite) ? CGPoint(x: v[0], y: v[1]) : nil
    }

    // MARK: Two agents in one tab

    /// Whether another agent works in this agent's tab too.
    private var isShared: Bool {
        let hand = HeldWindows.hand
        guard let mine = targets[hand]?.id else { return false }
        return targets.contains { $0.key != hand && $0.value.id == mine && Date().timeIntervalSince($0.value.used) < 1800 }
    }

    /// A page has one place where keys go. What depends on it goes in turn, by tab: a press together with the field it opens,
    /// and each character together with its field. That is short enough for two agents to write at the same time.
    private var turns: [String: [CheckedContinuation<Void, Never>]] = [:]
    private func inTurn(_ tab: String, _ body: () async throws -> Void) async rethrows {
        if turns[tab] == nil { turns[tab] = [] } else { await withCheckedContinuation { turns[tab]?.append($0) } }
        defer {
            if turns[tab]?.isEmpty == false { turns[tab]?.removeFirst().resume() } else { turns[tab] = nil }
        }
        try await body()
    }

    // Each agent's field is kept in the page: `e` the field, `on` while it is written in, `r` the place in a text that isn't a plain field.
    private nonisolated static func quoted(_ s: String) -> String { "'" + s.filter { $0.isLetter || $0.isNumber || $0 == "-" } + "'" }

    /// Before the keys go elsewhere: where the one who has them was.
    nonisolated static let leaving = """
    var k=window.__squaddiveKeys||{},a=document.activeElement,s=getSelection();
    for(var o in k) if(k[o].on&&k[o].e===a&&a.isContentEditable&&s.rangeCount) k[o].r=s.getRangeAt(0).cloneRange();
    return 'ok';
    """
    /// The keys go back to this agent's field, at the place it had got to.
    nonisolated static func back(to hand: String) -> String {
        """
        var k=window.__squaddiveKeys||{},m=k[\(quoted(hand))],a=document.activeElement,s=getSelection();
        if(!m||!m.e||!m.e.isConnected) return 'gone';
        if(a===m.e) return 'ok';
        for(var o in k) if(k[o].on&&k[o].e===a&&a.isContentEditable&&s.rangeCount) k[o].r=s.getRangeAt(0).cloneRange();
        var from=null,to=null; try{from=m.e.selectionStart;to=m.e.selectionEnd;}catch(x){}
        m.e.focus({preventScroll:true});
        if(from!=null){try{m.e.setSelectionRange(from,to);}catch(x){}} else if(m.r){s.removeAllRanges();s.addRange(m.r);}
        return document.activeElement===m.e?'ok':'gone';
        """
    }
    nonisolated static func isTaken(_ id: Int, by hand: String) -> String {
        """
        var k=window.__squaddiveKeys||{},e=document.querySelector('[data-squaddive-id="\(id)"]');
        for(var o in k) if(o!==\(quoted(hand))&&k[o].on&&k[o].e&&k[o].e.isConnected&&e&&(k[o].e===e||e.contains(k[o].e))) return 'taken';
        return 'free';
        """
    }
    nonisolated static func finished(_ hand: String) -> String { "var m=(window.__squaddiveKeys||{})[\(quoted(hand))]; if(m) m.on=false; return 'ok';" }

    /// After the click: some pages put another field in place of the one clicked. Once it holds still, what a line already
    /// says is selected, so the new words take its place, and a longer text goes on at its end.
    private func settleField(for hand: String) async {
        _ = await js("""
            var last=null; for(var n=0;n<8;n++){ await new Promise(function(r){setTimeout(r,60);}); var now=document.activeElement; if(n>0&&now===last) break; last=now; }
            var e=document.activeElement; (window.__squaddiveKeys=window.__squaddiveKeys||{})[\(Self.quoted(hand))]={e:e,on:true};
            if(!e||!e.value) return 'empty';
            if(e.tagName==='INPUT') e.select(); else if(e.tagName==='TEXTAREA') e.setSelectionRange(e.value.length,e.value.length); return 'ok';
            """)
    }

    /// Where a field's text would end after each character, across the page, as far as the field is wide.
    private func textEnds(_ id: Int, _ text: String) async -> [Double] {
        let quoted = String(decoding: (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8), as: UTF8.self)
        let (out, ok) = await js("var e=document.querySelector('[data-squaddive-id=\"\(id)\"]'); if(!e||e.tagName!=='INPUT') return '[]'; var s=getComputedStyle(e), r=e.getBoundingClientRect(), g=document.createElement('canvas').getContext('2d'); g.font=s.fontWeight+' '+s.fontSize+' '+s.fontFamily; var x=r.left+parseFloat(s.paddingLeft)+g.measureText(e.value||'').width, a=[], t=''; for(const c of \(quoted)[0]){t+=c; a.push(Math.min(r.right-8, x+g.measureText(t).width+2))} return a")
        return ok ? (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [Double] ?? [] : []
    }

    /// PNG screenshot of the viewport (or the full page), base64.
    /// For a picture of a page in the colours it has in light or in dark, whatever the Mac is set to.
    func showColours(_ scheme: String) async {
        _ = try? await (try? await current())?.send("Emulation.setEmulatedMedia", ["features": [["name": "prefers-color-scheme", "value": scheme]]])
    }

    func screenshot(fullPage: Bool) async -> (String?, String) {
        do {
            let c = try await current()
            var p: [String: Any] = ["format": "jpeg", "quality": 80]
            if fullPage { p["captureBeyondViewport"] = true
                if let m = try? await c.send("Page.getLayoutMetrics"), let size = m["cssContentSize"] as? [String: Any] {
                    p["clip"] = ["x": 0, "y": 0, "width": size["width"] ?? 1280, "height": min(size["height"] as? Double ?? 900, 8000), "scale": 1]
                }
            }
            let r = try await c.send("Page.captureScreenshot", p, timeout: 30)
            return (r["data"] as? String, "ok")
        } catch { return (nil, error.localizedDescription) }
    }

    /// Saves the page as a PDF and returns its path.
    func pdf(to path: String?) async -> (String, Bool) {
        do {
            let c = try await current()
            let r = try await c.send("Page.printToPDF", ["printBackground": true, "preferCSSPageSize": true], timeout: 60)
            guard let b64 = r["data"] as? String, let data = Data(base64Encoded: b64) else { return ("No PDF data returned.", false) }
            let (title, _) = await js("return document.title")
            let safe = String(title.map { "/:\\".contains($0) ? "-" : $0 }.prefix(60)).trimmingCharacters(in: .whitespaces)
            let url = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/\(safe.isEmpty ? "page" : safe).pdf")
            try data.write(to: url)
            return (url.path, true)
        } catch { return ("PDF export failed: \(error.localizedDescription)", false) }
    }
}

/// Minimal Chrome DevTools Protocol client over a WebSocket: request/response by id; events are ignored.
final class CDPConnection: @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private let lock = NSLock()
    private(set) var isOpen = false

    init(url: URL) { task = URLSession.shared.webSocketTask(with: url) }

    func open() {
        task.maximumMessageSize = 64 * 1024 * 1024
        task.resume(); isOpen = true
        receive()
    }

    func close() {
        isOpen = false
        task.cancel(with: .goingAway, reason: nil)
        failAll(NSError(domain: "CDP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Connection closed"]))
    }

    private func failAll(_ e: Error) {
        lock.lock(); let p = pending; pending = [:]; lock.unlock()
        for c in p.values { c.resume(throwing: e) }
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let e):
                self.isOpen = false
                self.failAll(e)
            case .success(let msg):
                var data: Data?
                switch msg { case .string(let s): data = Data(s.utf8); case .data(let d): data = d; @unknown default: break }
                if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let id = obj["id"] as? Int {
                    self.lock.lock(); let c = self.pending.removeValue(forKey: id); self.lock.unlock()
                    if let err = obj["error"] as? [String: Any] {
                        c?.resume(throwing: NSError(domain: "CDP", code: err["code"] as? Int ?? -1, userInfo: [NSLocalizedDescriptionKey: err["message"] as? String ?? "CDP error"]))
                    } else {
                        c?.resume(returning: obj["result"] as? [String: Any] ?? [:])
                    }
                }
                self.receive()
            }
        }
    }

    private func allocateID() -> Int { lock.lock(); defer { lock.unlock() }; nextID += 1; return nextID }

    func send(_ method: String, _ params: [String: Any] = [:], timeout: Double = 15) async throws -> [String: Any] {
        let id = allocateID()
        let payload = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        return try await withCheckedThrowingContinuation { cont in
            lock.lock(); pending[id] = cont; lock.unlock()
            task.send(.string(String(decoding: payload, as: UTF8.self))) { [weak self] err in
                guard let err, let self else { return }
                self.lock.lock(); let c = self.pending.removeValue(forKey: id); self.lock.unlock()
                c?.resume(throwing: err)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let c = self.pending.removeValue(forKey: id); self.lock.unlock()
                c?.resume(throwing: NSError(domain: "CDP", code: -2, userInfo: [NSLocalizedDescriptionKey: "\(method) timed out"]))
            }
        }
    }
}
