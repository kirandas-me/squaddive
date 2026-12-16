import AppKit
import ApplicationServices
import ScreenCaptureKit
import os

private let actLog = Logger(subsystem: "com.agentos.shell", category: "agent")

/// `act`: a run of mouse and keyboard steps carried out in order, each one as soon as the model has written it (the
/// tool's input streams in, see `StepStream`), on the screen or inside one app in the background.
///
/// In the background, events go to that app's process and window, so the user's pointer, keyboard focus and front app
/// stay theirs, and several agents can each work in their own app at once. Targets can be named instead of measured:
/// the app's accessibility tree resolves a description in milliseconds. After the last step it waits for the screen
/// (or the app's window) to settle and returns a fresh picture, so seeing the result needs no extra model turn.
@MainActor
enum Act {
    static let definition: [String: Any] = [
        "name": "act",
        "description": "Carry out a sequence of mouse and keyboard steps in order, as one action. Each step runs as soon as you have written it, so put every step you already know into one call. Name an app to work inside it in the background: input goes straight to its window while the user keeps their own pointer, keyboard and front app, so it runs alongside the user and other agents; app \"screen\" acts on the screen as the user sees it. A target is either [x, y] pixels in the latest picture (of the screen, or of the app's window when an app is named) or a short description of the element, which is found through the app's accessibility tree. When the steps are done it waits for the screen to settle and returns a fresh picture (look: false skips it). With an app named and no steps, it just returns a picture of that app's window.",
        "input_schema": [
            "type": "object",
            "properties": [
                "app": ["type": "string", "description": "The app to work inside, in the background (name or bundle id), or \"screen\" to act on the screen as the user sees it."],
                "steps": ["type": "array", "description": "Steps in order. Each step has exactly one action key.", "items": [
                    "type": "object",
                    "properties": [
                        "click": ["description": "Target to click: [x, y] or a description of the element."],
                        "double_click": ["description": "Target to double-click."],
                        "right_click": ["description": "Target to right-click."],
                        "type": ["type": "string", "description": "Text to type into the focused element (\\n presses Return)."],
                        "into": ["description": "With type: the field to focus first."],
                        "key": ["type": "string", "description": "A key or combination, e.g. return, cmd+t, shift+tab."],
                        "repeat": ["type": "integer", "description": "With key: how many times."],
                        "scroll": ["type": "string", "enum": ["up", "down", "left", "right"]],
                        "amount": ["type": "integer", "description": "With scroll: lines (default 5)."],
                        "at": ["description": "With scroll: where."],
                        "drag": ["type": "array", "description": "[[x1, y1], [x2, y2]]"],
                        "open": ["type": "string", "description": "An app, file or URL to open (in the background when app is set)."],
                        "wait": ["type": "integer", "description": "Milliseconds to wait (max 10000)."],
                        "modifiers": ["type": "string", "description": "Held during a click or drag, e.g. cmd or shift+cmd."],
                    ] as [String: Any],
                ] as [String: Any]],
                "look": ["type": "boolean", "description": "Return a picture after the steps (default true)."],
            ] as [String: Any],
            "required": ["app"],
        ],
    ]

    // MARK: Where coordinates point

    /// How a picture of an app's window maps back to the screen: pixel / scale + origin = global point (top-left).
    struct WindowMap { let windowID: CGWindowID; let origin: CGPoint; let scale: CGFloat; let size: CGSize }
    static var windows: [pid_t: WindowMap] = [:]
    /// Runs whose steps began while streaming, waiting for their tool run (by tool_use id).
    static var streamed: [String: Run] = [:]
    /// A tiny luma grid of the last picture of each target (0 = the screen), to tell whether anything changed.
    private static var lastGrid: [pid_t: [UInt8]] = [:]

    // MARK: One call

    /// The state of one `act` call. Steps may start running while the call is still streaming; the rest (and the
    /// picture) happen when the tool runs.
    final class Run {
        let app: NSRunningApplication?
        let appName: String?
        var done = 0
        var notes: [String] = []
        var failed: String?
        var stopped = false
        init(app: NSRunningApplication?, appName: String?) { self.app = app; self.appName = appName }
        var pid: pid_t? { app?.processIdentifier }
        var background: Bool { app != nil }
    }

    /// The app an `act` input names, or nil for the screen.
    static func appName(_ v: Any?) -> String? {
        guard let n = (v as? String)?.trimmingCharacters(in: .whitespaces), !n.isEmpty, n.lowercased() != "screen" else { return nil }
        return n
    }

    static func makeRun(appName: String?) -> Run? {
        guard let n = Self.appName(appName) else { return Run(app: nil, appName: nil) }
        guard let a = runningApp(n) else { return nil }
        return Run(app: a, appName: a.localizedName ?? n)
    }

    private static func runningApp(_ q: String) -> NSRunningApplication? {
        let apps = UserApps.running.filter { $0.activationPolicy == .regular }
        return apps.first { $0.bundleIdentifier?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { $0.localizedName?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { ($0.localizedName ?? "").localizedCaseInsensitiveContains(q) }
    }

    /// The tool entry point: runs whatever steps the stream didn't, then settles and looks.
    static func run(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        let appName = Self.appName(input["app"])
        var run = (input["_actRun"] as? String).flatMap { streamed.removeValue(forKey: $0) }
        // app came after the steps in the stream, so the first steps ran on the screen: carry on in the app.
        if let r = run, r.background != (appName != nil) {
            let moved = makeRun(appName: appName)
            moved?.done = r.done
            if r.done > 0 { moved?.notes.append("the first \(r.done) steps ran on the screen, not in the background") }
            run = moved
        }
        if run == nil {
            if let n = appName, runningApp(n) == nil {
                // Not running yet: launch it without bringing it forward, then work in it.
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: n) ?? Tools.findApp(named: n) {
                    _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: UserApps.opening(url, activates: false))
                    for _ in 0..<40 where runningApp(n) == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
            run = makeRun(appName: appName)
        }
        guard let run else {
            return Tools.Outcome(content: "Error: no app named '\(appName ?? "")' is running or installed.", isError: true, summary: "No such app")
        }
        let steps = (input["steps"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        if run.failed == nil, !run.stopped {
            for step in steps.dropFirst(run.done) {
                if Task.isCancelled { run.stopped = true; break }
                if !(await perform(step, run)) { break }
            }
        }
        if run.background { HandsStats.shared.record(background: true) }

        var text = summary(run, total: steps.count)
        let sharing = CrewLink.shared.acted(ctx.agent.id, app: run.appName)
        if !sharing.isEmpty {
            text += "\n\(sharing.joined(separator: " and ")) \(sharing.count == 1 ? "is" : "are") also working \(run.appName.map { "in \($0)" } ?? "on the screen") right now."
        }
        let look = input["look"] as? Bool ?? true
        guard look else {
            return Tools.Outcome(content: text, isError: run.failed != nil, summary: title(run, total: steps.count))
        }
        let tS = Date()
        if !steps.isEmpty { await settle(pid: run.pid) }
        let tP = Date()
        do {
            let pic = try await picture(of: run)
            actLog.info("act settle \(Int(tP.timeIntervalSince(tS) * 1000))ms picture \(Int(Date().timeIntervalSince(tP) * 1000))ms")
            text += pic.note
            return Tools.Outcome(content: [["type": "text", "text": text], pic.image], isError: run.failed != nil, summary: title(run, total: steps.count))
        } catch {
            text += "\n(No picture: \(error.localizedDescription))"
            return Tools.Outcome(content: text, isError: run.failed != nil, summary: title(run, total: steps.count))
        }
    }

    private static func title(_ run: Run, total: Int) -> String {
        let where_ = run.appName.map { " in \($0)" } ?? ""
        if total == 0 { return "Looked\(where_)" }
        if let f = run.failed { return "Act\(where_) · stopped at step \(run.done + 1): \(f.prefix(50))" }
        return "Act\(where_) · \(run.done) step\(run.done == 1 ? "" : "s")"
    }

    private static func summary(_ run: Run, total: Int) -> String {
        var s = total == 0 ? "" : "Ran \(run.done) of \(total) steps\(run.appName.map { " in \($0) (background)" } ?? "")."
        if !run.notes.isEmpty { s += " " + run.notes.joined(separator: "; ") + "." }
        if let f = run.failed { s += "\nError at step \(run.done + 1): \(f). Later steps were not run." }
        else if run.stopped { s += "\nStopped before the remaining steps." }
        return s
    }

    // MARK: Steps

    /// Runs one step. Returns false (and records why) when it failed and the rest should not run.
    @discardableResult
    static func perform(_ step: [String: Any], _ run: Run) async -> Bool {
        if !run.background {
            if Takeover.shared.userActive {
                actLog.info("act: waiting for the user to let go")
                _ = await Takeover.shared.yield()
            }
            if Task.isCancelled { run.stopped = true; return false }
        }
        let t0 = Date()
        let err = await performStep(step, run)
        actLog.info("act step \(step.keys.sorted().joined(separator: ","), privacy: .public) \(Int(Date().timeIntervalSince(t0) * 1000))ms\(err.map { " error: " + $0 } ?? "", privacy: .public)")
        if let err { run.failed = err; return false }
        run.done += 1
        return true
    }

    private static func performStep(_ s: [String: Any], _ run: Run) async -> String? {
        let flags = Input.modifierFlags(s["modifiers"] as? String)
        for (key, button, count) in [("click", CGMouseButton.left, 1), ("double_click", .left, 2), ("right_click", .right, 1)] {
            guard let target = s[key] else { continue }
            return click(target, button: button, count: count, flags: flags, run)
        }
        if let text = s["type"] as? String {
            if let into = s["into"] {
                guard let f = locate(into, run) else { return "couldn't find \(describe(into))" }
                if let el = f.element { focus(el, run: run, center: f.point) }
                else if let p = f.point { click(at: p, button: .left, count: 1, flags: [], run) }
                usleep(40_000)
            }
            await typeText(text, run)
            run.notes.append("typed \(text.count) characters")
            return nil
        }
        if let combo = s["key"] as? String {
            let n = max(1, min(s["repeat"] as? Int ?? 1, 100))
            AgentCursor.show(.key(combo), pid: run.pid)
            for _ in 0..<n {
                // Keys about two frames apart, so an app that animates after each one doesn't drop the next.
                let since = Date().timeIntervalSince(Input.lastKey)
                if since < Input.keyGap { try? await Task.sleep(nanoseconds: UInt64((Input.keyGap - since) * 1_000_000_000)) }
                defer { Input.lastKey = Date() }
                guard Input.press(combo: combo, toPid: run.pid) else {
                    // A lone character the key table doesn't name is typed as itself.
                    if combo.count == 1 { await typeText(combo, run); continue }
                    return "unknown key '\(combo)'"
                }
            }
            return nil
        }
        if let dir = s["scroll"] as? String {
            let at = s["at"].flatMap { locate($0, run)?.point }
            scroll(dir, amount: s["amount"] as? Int ?? 5, at: at, run)
            return nil
        }
        if let d = s["drag"] as? [Any], d.count == 2, let a = point(d[0], run), let b = point(d[1], run) {
            drag(from: a, to: b, flags: flags, run)
            return nil
        }
        if let target = s["open"] as? String { return open(target, run) }
        if let ms = (s["wait"] as? Int) ?? (s["wait"] as? Double).map({ Int($0) }) {
            try? await Task.sleep(nanoseconds: UInt64(max(0, min(ms, 10_000))) * 1_000_000)
            return nil
        }
        return "a step needs one of click, double_click, right_click, type, key, scroll, drag, open or wait"
    }

    private static func describe(_ v: Any) -> String { (v as? String).map { "“\($0)”" } ?? "\(v)" }

    // MARK: Targets

    struct Found { let point: CGPoint?; let element: AXUIElement?; let label: String; let role: String }

    /// A target: [x, y] in the latest picture, or a description resolved through the accessibility tree.
    static func locate(_ v: Any, _ run: Run) -> Found? {
        if let p = point(v, run) { return Found(point: p, element: nil, label: "", role: "") }
        guard let q = v as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let pid = run.pid ?? frontPID() else { return nil }
        return ElementFinder.find(q, pid: pid)
    }

    static func point(_ v: Any, _ run: Run) -> CGPoint? {
        let c: [Double]
        if let d = v as? [Double], d.count == 2 { c = d }
        else if let i = v as? [Int], i.count == 2 { c = i.map(Double.init) }
        else if let a = v as? [Any], a.count == 2, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue { c = [x, y] }
        else { return nil }
        if let pid = run.pid {
            guard let m = windows[pid] else { return nil }
            return CGPoint(x: m.origin.x + c[0] / m.scale, y: m.origin.y + c[1] / m.scale)
        }
        return Screen.toScreenPoint(c)
    }

    /// The app the user is in (not Friday).
    private static func frontPID() -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f.processIdentifier }
        return WorldState.shared.lastUserApp?.processIdentifier
    }

    // MARK: Hands

    private static func click(_ target: Any, button: CGMouseButton, count: Int, flags: CGEventFlags, _ run: Run) -> String? {
        if point(target, run) == nil, target is [Any], run.background {
            return "no picture of \(run.appName ?? "the app")'s window yet, so coordinates can't be placed: act with no steps first, or name the target"
        }
        guard let f = locate(target, run) else { return "couldn't find \(describe(target))" }
        // A named button in a background app: press it directly, which works even when its window is covered.
        if run.background, button == .left, count == 1, flags.isEmpty, let el = f.element, ElementFinder.pressable.contains(f.role),
           AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
            run.notes.append("pressed “\(f.label.prefix(40))”")
            AgentCursor.show(.click, at: f.point, pid: run.pid, label: f.label)
            return nil
        }
        if run.background, let el = f.element, ElementFinder.textRoles.contains(f.role), button == .left, count == 1 {
            focus(el, run: run, center: f.point)
            return nil
        }
        guard let p = f.point else { return "\(describe(target)) has no position on screen" }
        click(at: p, button: button, count: count, flags: flags, label: f.label, run)
        if !f.label.isEmpty { run.notes.append("clicked “\(f.label.prefix(40))”") }
        return nil
    }

    private static func click(at p: CGPoint, button: CGMouseButton, count: Int, flags: CGEventFlags, label: String = "", _ run: Run) {
        guard let pid = run.pid else { Input.click(at: p, button: button, count: count, flags: flags, label: label); return }
        let shown: HandAction = button == .right ? .rightClick : count > 1 ? .doubleClick : .click
        // A window that isn't in front ignores most first clicks, so a single click on a control goes through
        // accessibility: press a button, focus a field, open a context menu.
        if count == 1, flags.isEmpty, let el = element(at: p, pid: pid) {
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            let name = [AX.attr(el, kAXTitleAttribute) as String?, AX.attr(el, kAXDescriptionAttribute)].compactMap { $0 }.first { !$0.isEmpty } ?? role
            let title = name == role ? label : name
            if button == .left, ElementFinder.pressable.contains(role), AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                AgentCursor.show(.click, at: p, pid: pid, label: title)
                run.notes.append("pressed “\(name.prefix(40))”"); return
            }
            if button == .left, ElementFinder.textRoles.contains(role),
               AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                AgentCursor.show(.click, at: p, pid: pid, label: title)
                run.notes.append("focused “\(name.prefix(40))”"); return
            }
            if button == .right, AXUIElementPerformAction(el, kAXShowMenuAction as CFString) == .success {
                AgentCursor.show(.rightClick, at: p, pid: pid, label: title)
                run.notes.append("opened the menu of “\(name.prefix(40))”"); return
            }
        }
        let (down, up): (CGEventType, CGEventType) = switch button {
        case .right: (.rightMouseDown, .rightMouseUp)
        case .center: (.otherMouseDown, .otherMouseUp)
        default: (.leftMouseDown, .leftMouseUp)
        }
        AgentCursor.show(shown, at: p, pid: pid, label: label)
        let wid = windowID(pid: pid, at: p)
        post(.mouseMoved, at: p, button: button, flags: flags, pid: pid, window: wid)
        for i in 1...max(1, count) {
            post(down, at: p, button: button, clicks: i, flags: flags, pid: pid, window: wid)
            post(up, at: p, button: button, clicks: i, flags: flags, pid: pid, window: wid)
        }
    }

    /// The app's own element at a screen point (its windows only, even when another app covers them).
    static func element(at p: CGPoint, pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.4)
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appEl, Float(p.x), Float(p.y), &el) == .success, let el else { return nil }
        var got: pid_t = 0
        guard AXUIElementGetPid(el, &got) == .success, got == pid else { return nil }
        return el
    }

    private static func drag(from a: CGPoint, to b: CGPoint, flags: CGEventFlags, _ run: Run) {
        guard let pid = run.pid else { Input.drag(from: a, to: b, flags: flags); return }
        AgentCursor.show(.drag(from: a), at: b, pid: pid)
        let wid = windowID(pid: pid, at: a)
        post(.leftMouseDown, at: a, button: .left, clicks: 1, flags: flags, pid: pid, window: wid)
        for i in 1...12 {
            let t = CGFloat(i) / 12
            post(.leftMouseDragged, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), button: .left, flags: flags, pid: pid, window: wid)
            usleep(8_000)
        }
        post(.leftMouseUp, at: b, button: .left, clicks: 1, flags: flags, pid: pid, window: wid)
    }

    private static func scroll(_ dir: String, amount: Int, at: CGPoint?, _ run: Run) {
        guard let pid = run.pid else { Input.scroll(at: at, direction: dir, amount: amount); return }
        let p = at ?? windows[pid].map { CGPoint(x: $0.origin.x + $0.size.width / 2, y: $0.origin.y + $0.size.height / 2) } ?? .zero
        AgentCursor.show(.scroll(dir), at: at, pid: pid)
        let n = Int32(max(1, min(amount, 50)))
        let (dy, dx): (Int32, Int32) = switch dir { case "up": (n, 0); case "down": (-n, 0); case "left": (0, n); default: (0, -n) }
        guard let e = CGEvent(scrollWheelEvent2Source: bgSource, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.location = p
        tag(e, window: windowID(pid: pid, at: p), at: p)
        e.postToPid(pid)
    }

    private static func focus(_ el: AXUIElement, run: Run, center: CGPoint?) {
        if run.background {
            if AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success, let c = center {
                click(at: c, button: .left, count: 1, flags: [], run)
            } else {
                AgentCursor.show(.click, at: center, pid: run.pid)
            }
        } else if let c = center {
            Input.click(at: c)
        } else {
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Types into the focused element. In the background, keystrokes go to the app's process; when the field didn't
    /// take them (some apps only read keys in their key window), the text is inserted through accessibility instead.
    private static func typeText(_ text: String, _ run: Run) async {
        AgentCursor.show(.type, pid: run.pid)
        guard let pid = run.pid else { Input.type(text); return }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.4)
        let field: AXUIElement? = AX.attr(appEl, kAXFocusedUIElementAttribute)
        let role: String? = field.flatMap { AX.attr($0, kAXRoleAttribute) }
        if role == "AXSecureTextField" { Input.type(text, toPid: pid); return }
        let before: String? = field.flatMap { AX.attr($0, kAXValueAttribute) }
        let caret = field.flatMap(selection)
        // One character per event: apps that read keys themselves (calculators, games, terminals) take only the
        // first character of a multi-character event.
        // The short pauses also let the rest of Friday (other agents, the cursors) draw while a long text goes in.
        for (i, ch) in text.enumerated() {
            if i % 12 == 11 { try? await Task.sleep(nanoseconds: 2_000_000) }
            if ch == "\n" { Input.press(combo: "Return", toPid: pid) }
            else if ch == "\t" { Input.press(combo: "Tab", toPid: pid) }
            else { Input.type(String(ch), toPid: pid) }
        }
        guard let field, let before, ElementFinder.textRoles.contains(role ?? "") else { return }
        // Typing over a selected word with the same word leaves the value as it was, so the caret counts too. A busy app
        // can take a while to read its keys; inserting before it does would enter the text twice.
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if (AX.attr(field, kAXValueAttribute) as String?) != before || selection(field) != caret { return }
        }
        if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            run.notes.append("inserted the text through accessibility")
        }
    }

    private static func selection(_ el: AXUIElement) -> NSRange? {
        guard let v: AXValue = AX.attr(el, kAXSelectedTextRangeAttribute) else { return nil }
        var r = CFRange()
        return AXValueGetValue(v, .cfRange, &r) ? NSRange(location: r.location, length: r.length) : nil
    }

    private static func open(_ target: String, _ run: Run) -> String? {
        let ws = NSWorkspace.shared
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = !run.background
        let appURL = run.app?.bundleURL
        let path = (target as NSString).expandingTildeInPath
        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") {
            if let appURL { ws.open([url], withApplicationAt: appURL, configuration: cfg) } else { ws.open([url], withApplicationAt: ws.urlForApplication(toOpen: url) ?? URL(fileURLWithPath: "/"), configuration: cfg) }
            return nil
        }
        if FileManager.default.fileExists(atPath: path) {
            let f = URL(fileURLWithPath: path)
            if let appURL { ws.open([f], withApplicationAt: appURL, configuration: cfg) } else { ws.open(f) }
            return nil
        }
        if let a = runningApp(target) {
            if !run.background { a.activate() }
            return nil
        }
        guard let url = ws.urlForApplication(withBundleIdentifier: target) ?? Tools.findApp(named: target) else {
            return "couldn't find an app, file or URL named '\(target)'"
        }
        ws.openApplication(at: url, configuration: UserApps.opening(url, activates: !run.background))
        return nil
    }

    // MARK: Background events

    /// Background events come from a private source: they don't disturb the real keyboard and mouse state, and they
    /// carry Friday's marker so Takeover never mistakes them for the user.
    private static let bgSource: CGEventSource? = {
        let s = CGEventSource(stateID: .privateState)
        s?.userData = Input.marker
        s?.localEventsSuppressionInterval = 0
        return s
    }()
    /// kCGMouseEventWindowUnderMousePointer and …ThatCanHandleThisEvent: events posted to a process skip the window
    /// server's hit test, so without a window number the app can't route a click.
    private static let windowUnder = CGEventField(rawValue: 91)!
    private static let windowCanHandle = CGEventField(rawValue: 92)!
    private static let windowNumber = CGEventField(rawValue: 51)!
    private static var pressNumber: Int64 = 1000
    /// Where the event is inside its window. The window server fills this in for real clicks; a posted one has to bring
    /// it, or web views ignore the press. Not a public function, so do without it if it's ever gone.
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setWindowLocation: SetWindowLocation? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: SetWindowLocation.self) }

    private static func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton, clicks: Int = 0, flags: CGEventFlags, pid: pid_t, window: CGWindowID?) {
        guard let e = CGEvent(mouseEventSource: bgSource, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        if clicks > 0 { e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        // A press, its drag and its release share a number; web views drop presses without one.
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown { pressNumber += 1 }
        e.setIntegerValueField(.mouseEventNumber, value: pressNumber)
        e.flags = flags
        tag(e, window: window, at: p)
        Input.lastPost = Date()
        e.postToPid(pid)
    }

    private static func tag(_ e: CGEvent, window: CGWindowID?, at p: CGPoint) {
        e.setIntegerValueField(.eventSourceUserData, value: Input.marker)
        if let w = window {
            e.setIntegerValueField(windowUnder, value: Int64(w))
            e.setIntegerValueField(windowCanHandle, value: Int64(w))
            e.setIntegerValueField(windowNumber, value: Int64(w))
            if let o = bounds(of: w)?.origin { setWindowLocation?(e, CGPoint(x: p.x - o.x, y: p.y - o.y)) }
        }
    }

    /// The app's window under `p`, else its frontmost normal window.
    static func windowID(pid: pid_t, at p: CGPoint?) -> CGWindowID? {
        // Only the on-screen list runs front to back, so it goes first; the full one adds the hidden windows.
        let info = [CGWindowListOption.optionOnScreenOnly, .optionAll].flatMap {
            CGWindowListCopyWindowInfo([$0, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        }
        var front: CGWindowID?, hidden: (id: CGWindowID, area: CGFloat)?
        for w in info {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], (b["Width"] ?? 0) > 80, (b["Height"] ?? 0) > 60 else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if (w[kCGWindowIsOnscreen as String] as? Bool) ?? false {
                if let p, r.contains(p) { return id }
                if front == nil { front = id }
            } else if r.width * r.height > hidden?.area ?? 0 {
                hidden = (id, r.width * r.height)
            }
        }
        return front ?? hidden?.id
    }

    private static func bounds(of wid: CGWindowID) -> CGRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
              let b = info.first?[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }

    // MARK: Seeing

    struct Picture { let image: [String: Any]; let note: String }

    /// A fresh picture of the screen, or of the app's frontmost window, and whether it changed since the last one.
    static func picture(of run: Run) async throws -> Picture {
        if let pid = run.pid {
            guard let wid = windowID(pid: pid, at: nil) else {
                throw NSError(domain: "Friday", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(run.appName ?? "the app") has no open window"])
            }
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let w = content.windows.first(where: { $0.windowID == wid }) else {
                throw NSError(domain: "Friday", code: 3, userInfo: [NSLocalizedDescriptionKey: "its window isn't capturable"])
            }
            let shot = try await WindowPicture.take(w, in: content, maxEdge: Screen.maxLongEdge)
            let cg = shot.image
            windows[pid] = WindowMap(windowID: wid, origin: shot.area.origin, scale: shot.scale, size: shot.area.size)
            let changed = noteChange(key: pid, grid(cg))
            guard let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
                throw NSError(domain: "Friday", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG encode failed"])
            }
            let note = "\nPicture: \(run.appName ?? "app") window “\(w.title ?? "")”, \(cg.width)×\(cg.height) px; coordinates for this app's steps are pixels in it\(w.isOnScreen ? "" : " (the window is not visible on screen)")\(changed)."
            return Picture(image: ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]], note: note)
        }
        let (shot, g) = try await Screen.captureWithGrid()
        Screen.lastScale = shot.scale; Screen.lastOrigin = shot.origin
        let changed = noteChange(key: 0, g)
        return Picture(image: ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpegBase64]],
                       note: "\nPicture: the screen, \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) px\(changed).")
    }

    private static func noteChange(key: pid_t, _ g: [UInt8]) -> String {
        defer { lastGrid[key] = g }
        guard let prev = lastGrid[key] else { return "" }
        return differs(prev, g) ? "" : "; nothing visible changed since the previous picture"
    }

    /// Waits until the screen (or the app's window) stops changing: animations, page loads, redraws. Up to ~1.2 s.
    static func settle(pid: pid_t?) async {
        let t0 = Date()
        // Finding the window to watch costs about as much as a capture: do it once, while the app reacts.
        async let f = tinyFilter(pid: pid)
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard let filter = await f else { return }
        let cfg = SCStreamConfiguration()
        cfg.width = 160; cfg.height = 100; cfg.showsCursor = false
        func shot() async -> [UInt8]? { (try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)).flatMap(grid) }
        var prev = await shot()
        while Date().timeIntervalSince(t0) < 1.2, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let g = await shot()
            guard let p = prev, let g else { return }
            if !differs(p, g) { return }
            prev = g
        }
    }

    private static func tinyFilter(pid: pid_t?) async -> SCContentFilter? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: pid == nil) else { return nil }
        if let pid {
            guard let wid = windows[pid]?.windowID ?? windowID(pid: pid, at: nil),
                  let w = content.windows.first(where: { $0.windowID == wid }) else { return nil }
            return SCContentFilter(desktopIndependentWindow: w)
        }
        guard let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return nil }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
    }

    static let gridW = 96, gridH = 60

    /// A small grayscale sample of an image, for cheap change detection.
    static func grid(_ cg: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: gridW * gridH)
        guard let ctx = CGContext(data: &out, width: gridW, height: gridH, bitsPerComponent: 8, bytesPerRow: gridW,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return out }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))
        return out
    }

    static func differs(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return true }
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 8 { return true }
        return false
    }

    // MARK: Safety labels

    /// What a step would touch, for the approval gate: the named target, or the element under a coordinate.
    static func label(of target: Any, appName: String?) -> String {
        if let s = target as? String { return s }
        let run = makeRun(appName: appName) ?? Run(app: nil, appName: nil)
        guard let p = point(target, run) else { return "" }
        if let pid = run.pid {
            let appEl = AXUIElementCreateApplication(pid)
            var el: AXUIElement?
            guard AXUIElementCopyElementAtPosition(appEl, Float(p.x), Float(p.y), &el) == .success, let el else { return "" }
            return [AX.attr(el, kAXTitleAttribute) as String?, AX.attr(el, kAXDescriptionAttribute), AX.attr(el, kAXValueAttribute) as String?]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        return Policy.labelAt(p)
    }
}

/// Finds a described element ("Search field", "Send button", "second result") in an app's accessibility tree.
/// Words of the description are matched against each element's title, description, value, placeholder and help;
/// a role word (field, button, link, tab, menu, checkbox) narrows the kind, and an ordinal picks among equals.
@MainActor
enum ElementFinder {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    static let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton",
                                         "AXTab", "AXMenuItem", "AXMenuBarItem", "AXDisclosureTriangle"]
    private static let roleWords: [String: Set<String>] = [
        "field": textRoles, "box": textRoles, "input": textRoles, "textbox": textRoles, "searchbox": textRoles, "bar": textRoles,
        "button": ["AXButton", "AXMenuButton", "AXPopUpButton"], "link": ["AXLink"], "checkbox": ["AXCheckBox"],
        "tab": ["AXTab", "AXRadioButton"], "menu": ["AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem"],
        "area": textRoles.union(["AXWebArea"]), "editor": ["AXTextArea"], "document": ["AXTextArea", "AXWebArea"],
        "row": ["AXRow", "AXCell"], "cell": ["AXCell"], "image": ["AXImage"], "result": ["AXLink", "AXRow", "AXCell", "AXStaticText"],
    ]
    private static let ordinals: [String: Int] = ["first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4,
                                                  "fifth": 5, "5th": 5, "sixth": 6, "6th": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "last": -1]
    private static let stop: Set<String> = ["the", "a", "an", "on", "in", "of", "to", "at", "for", "that", "this", "it", "one", "item",
                                           "element", "named", "called", "labeled", "labelled", "with", "page", "screen", "window"]
    private static let interactive: Set<String> = textRoles.union(pressable).union(["AXCell", "AXRow", "AXStaticText", "AXImage", "AXSlider", "AXIncrementor", "AXHeading"])

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { w in
            var w = String(w)
            if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { w.removeLast() }
            return w
        }
    }

    struct Candidate { let el: AXUIElement; let role: String; let label: String; let frame: CGRect }

    static func find(_ description: String, pid: pid_t) -> Act.Found? {
        let ws = words(description)
        var kinds: Set<String>?
        var ordinal: Int?
        var want: [String] = []
        for w in ws {
            if let o = ordinals[w] { ordinal = o; continue }
            if let r = roleWords[w] { kinds = (kinds ?? []).union(r); continue }
            if !stop.contains(w) { want.append(w) }
        }
        let quoted = description.lowercased().trimmingCharacters(in: .whitespaces)
        // A walk of a big UI (a web page) can take most of a second; steps in a row reuse it while the app's
        // windows are unchanged and the element picked from it is still where it was.
        let sig = signature(pid: pid)
        if let c = cache, c.pid == pid, c.sig == sig, Date().timeIntervalSince(c.at) < 4,
           let hit = pick(from: c.list, want: want, kinds: kinds, ordinal: ordinal, quoted: quoted), stillThere(hit) {
            return found(hit)
        }
        let all = candidates(pid: pid)
        cache = (pid, sig, Date(), all)
        guard let hit = pick(from: all, want: want, kinds: kinds, ordinal: ordinal, quoted: quoted) else { return nil }
        return found(hit)
    }

    private static var cache: (pid: pid_t, sig: String, at: Date, list: [Candidate])?

    /// Drops the remembered element list (after the app's UI may have changed in ways the signature misses).
    static func forget() { cache = nil }

    /// Which windows the app has and which is focused: a cheap check that the remembered elements are current.
    private static func signature(pid: pid_t) -> String {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.3)
        let wins = (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]?) ?? []
        let focused: AXUIElement? = AX.attr(appEl, kAXFocusedWindowAttribute)
        let title: String = focused.flatMap { AX.attr($0, kAXTitleAttribute) } ?? ""
        let kids = focused.flatMap { (AX.attr($0, kAXChildrenAttribute) as [AXUIElement]?)?.count } ?? 0
        return "\(wins.count)|\(title)|\(kids)|\(focused.map { CFHash($0) } ?? 0)"
    }

    private static func stillThere(_ c: Candidate) -> Bool {
        guard let pv: AXValue = AX.attr(c.el, kAXPositionAttribute) else { return false }
        var p = CGPoint.zero
        AXValueGetValue(pv, .cgPoint, &p)
        return abs(p.x - c.frame.minX) < 2 && abs(p.y - c.frame.minY) < 2
    }

    private static func found(_ pick: Candidate) -> Act.Found {
        let center = pick.frame.isEmpty ? nil : CGPoint(x: pick.frame.midX, y: pick.frame.midY)
        return Act.Found(point: center, element: pick.el, label: pick.label, role: pick.role)
    }

    private static func pick(from all: [Candidate], want: [String], kinds: Set<String>?, ordinal: Int?, quoted: String) -> Candidate? {
        var scored: [(Candidate, Double)] = []
        for c in all {
            if let kinds, !kinds.contains(c.role) { continue }
            let text = c.label.lowercased()
            let have = Set(words(c.label))
            var score: Double
            if want.isEmpty { score = kinds == nil ? 0 : 0.6 }
            else {
                let hit = want.filter { w in have.contains(w) || have.contains { $0.hasPrefix(w) && w.count >= 3 } }.count
                score = Double(hit) / Double(want.count)
                if text == want.joined(separator: " ") || text == quoted { score += 0.5 }
                else if text.contains(want.joined(separator: " ")) { score += 0.2 }
            }
            if kinds != nil { score += 0.2 }
            if score >= 0.6 { scored.append((c, score)) }
        }
        guard let best = scored.map(\.1).max() else { return nil }
        // Among the best matches, reading order: top to bottom, then left to right.
        var top = scored.filter { $0.1 >= best - 0.001 }.map(\.0)
        top.sort { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
        let pick: Candidate
        if let o = ordinal {
            let pool = top.count > 1 ? top : scored.map(\.0).sorted { $0.frame.minY < $1.frame.minY }
            guard !pool.isEmpty else { return nil }
            pick = o == -1 ? pool[pool.count - 1] : pool[min(o, pool.count) - 1]
        } else {
            pick = top[0]
        }
        return pick
    }

    private static func candidates(pid: pid_t) -> [Candidate] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.5)
        _ = AX.enableWebAccessibility(pid: pid)
        var roots: [AXUIElement] = []
        if let w: AXUIElement = AX.attr(appEl, kAXFocusedWindowAttribute) { roots.append(w) }
        for w in (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]? ?? []) where !roots.contains(where: { CFEqual($0, w) }) { roots.append(w) }
        var out: [Candidate] = []
        var seen = 0
        let t0 = Date()
        func walk(_ el: AXUIElement, depth: Int) {
            guard seen < 3000, depth < 45, Date().timeIntervalSince(t0) < 0.8 else { return }
            seen += 1
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            if role == "AXSecureTextField" { return }
            if interactive.contains(role) {
                let parts: [String?] = [AX.attr(el, kAXTitleAttribute), AX.attr(el, kAXDescriptionAttribute),
                                        role == "AXStaticText" || role == "AXHeading" || !textRoles.contains(role) ? AX.attr(el, kAXValueAttribute) as String? : nil,
                                        AX.attr(el, kAXPlaceholderValueAttribute), AX.attr(el, kAXHelpAttribute),
                                        AX.attr(el, kAXIdentifierAttribute)]
                var label = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                // Text fields are often labelled by the static text that titles them.
                if label.isEmpty, textRoles.contains(role), let t: AXUIElement = AX.attr(el, kAXTitleUIElementAttribute) {
                    label = (AX.attr(t, kAXValueAttribute) as String?) ?? ""
                }
                if !label.isEmpty || textRoles.contains(role) {
                    var frame = CGRect.zero
                    if let pv: AXValue = AX.attr(el, kAXPositionAttribute), let sv: AXValue = AX.attr(el, kAXSizeAttribute) {
                        var p = CGPoint.zero, s = CGSize.zero
                        AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
                        frame = CGRect(origin: p, size: s)
                    }
                    let enabled: Bool = AX.attr(el, kAXEnabledAttribute) ?? true
                    if enabled, frame.width > 1, frame.height > 1 || frame.isEmpty {
                        out.append(Candidate(el: el, role: role, label: String(label.prefix(200)), frame: frame))
                    }
                }
            }
            if let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) { for k in kids { walk(k, depth: depth + 1) } }
        }
        for r in roots { walk(r, depth: 0) }
        return out
    }
}

/// Pulls complete steps out of the `act` tool's input while the model is still writing it, so each step can run
/// the moment its object closes. Also notices the `app` value when it comes before the steps.
struct StepStream {
    private(set) var raw = ""
    private(set) var app: String?
    /// Whether the app value was complete before the steps began. If not, where the steps go isn't known yet.
    private(set) var appKnown = false
    /// True once the steps array has opened; `app` is final for streaming purposes from then on.
    private(set) var stepsOpen = false
    private var emitted = 0

    /// Feeds the next piece of JSON; returns steps that became complete.
    mutating func feed(_ chunk: String) -> [[String: Any]] {
        raw += chunk
        let b = Array(raw.utf8)
        var depth = 0, inStr = false, esc = false
        var strStart = 0
        var expectKey = false, key = "", lastString = ""
        var elemStart = -1
        var found: [[String: Any]] = []
        var count = 0
        for i in b.indices {
            let c = b[i]
            if inStr {
                if esc { esc = false }
                else if c == 0x5C { esc = true }
                else if c == 0x22 {
                    inStr = false
                    if depth == 1 {
                        let s = String(decoding: b[strStart..<i], as: UTF8.self)
                        if expectKey { lastString = s }
                        else if key == "app" && !stepsOpen {
                            app = (try? JSONSerialization.jsonObject(with: Data(("\"" + s + "\"").utf8), options: .fragmentsAllowed)) as? String ?? s
                            appKnown = true
                        }
                    }
                }
                continue
            }
            switch c {
            case 0x22: inStr = true; strStart = i + 1
            case 0x3A: if depth == 1 { key = lastString; expectKey = false }   // :
            case 0x2C: if depth == 1 { expectKey = true }                        // ,
            case 0x7B, 0x5B:                                                     // { [
                depth += 1
                if depth == 1 { expectKey = true }
                if depth == 2, key == "steps", c == 0x5B { stepsOpen = true }
                if depth == 3, key == "steps", c == 0x7B { elemStart = i }
            case 0x7D, 0x5D:                                                     // } ]
                if depth == 3, key == "steps", c == 0x7D, elemStart >= 0 {
                    count += 1
                    if count > emitted, let obj = (try? JSONSerialization.jsonObject(with: Data(b[elemStart...i]))) as? [String: Any] {
                        found.append(obj)
                    }
                    elemStart = -1
                }
                depth -= 1
            default: break
            }
        }
        emitted = max(emitted, count)
        return found
    }
}
