import AppKit
import ApplicationServices

/// `point_at`: shows the user where something is instead of doing it. The agent's cursor goes to the element and stays,
/// with a mark around it if wanted, until the user clicks there or a while has passed. Nothing is ever pressed.
@MainActor
enum Pointing {
    static let definition = Tools.tool("point_at",
        "Show the user something on their screen instead of doing it for them, when they want to be shown or taught: your cursor goes to an element and stays there with a short label, and can circle, highlight or draw an arrow to it. It never clicks or types. Targets are found the same way as in `act`. The mark goes away when the user clicks the target, when you point at something else, or after a while. For several steps, use wait: it returns once the user has clicked the target, so you can point at the next thing.",
        ["app": ["type": "string", "description": "The app the element is in (name or bundle id). Omit for the app in front."],
         "window": ["type": "string", "description": "Which of its windows, by title or part of it."],
         "target": ["description": "What to point at: a short description of the element, or [x, y] pixels in the latest picture."],
         "label": ["type": "string", "description": "A few words shown beside your cursor, for example what to do there."],
         "mark": ["type": "string", "enum": ["point", "circle", "highlight", "arrow"], "description": "How to show it (default point: the cursor alone)."],
         "wait": ["type": "boolean", "description": "Wait until the user has clicked it, at most \(Int(PointMarks.lasts)) s (default false)."]],
        required: ["target"])

    static func run(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        func fail(_ s: String, _ title: String) -> Tools.Outcome { .init(content: "Error: \(s).", isError: true, summary: title) }
        guard let target = input["target"] else { return fail("point_at needs a target", "Nothing to point at") }
        guard !BackgroundMode.shared.isOn else { return fail("background mode is on, so nothing is drawn on the user's screen. Describe where it is instead", "Background mode is on") }
        let name = Act.appName(input["app"])
        guard let run = Act.makeRun(appName: name, window: input["window"] as? String) else { return fail("no app named '\(name ?? "")' is running", "No such app") }
        if let e = Act.take(run) { return fail(e, "No such window") }
        guard let pid = run.pid ?? Act.frontPID() else { return fail("there is no app in front to point in", "No app in front") }
        let app = NSRunningApplication(processIdentifier: pid)

        var found = Act.locate(target, run)
        if found == nil, let q = target as? String { found = menuBarItem(q, pid: pid) }
        guard let found, let p = found.point else {
            return fail("couldn't find \((target as? String).map { "“\($0)”" } ?? "\(target)") in \(app?.localizedName ?? "the app"). Take a picture or an ax_snapshot, then name it as it appears there or give its coordinates", "Couldn't find it")
        }
        // Coordinates point at the control under them, when there is one: the mark fits it and follows it.
        let el = found.element ?? Act.element(at: p, pid: pid, window: run.window)
        var frame = el.flatMap(AX.frame) ?? .zero
        let inWindow = run.window.flatMap(AppWindows.frame)
        let vague = found.element == nil && (frame.width > 400 || frame.height > 200 || !frame.contains(p))
        if vague || frame.isEmpty { frame = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44) }
        if let w = inWindow, found.role != "AXMenuBarItem", !w.intersects(frame) {
            return fail("“\(found.label.prefix(40))” is there but scrolled out of view. Scroll to it first", "Out of view")
        }

        // The user has to see it. In a dry run the windows stay as they are.
        var seen = WindowSight.look(pid: pid, at: p, window: run.window)
        if !seen.onScreen || seen.covered || found.role == "AXMenuBarItem" && app?.isActive != true, ctx.session?.trust != .dryRun {
            if let w = run.window.flatMap({ AppWindows.element($0, pid: pid) }) { AXUIElementPerformAction(w, kAXRaiseAction as CFString) }
            if !Front.isTheirs { app?.activate() }
            for _ in 0..<20 where app?.isActive != true && !Front.isTheirs { try? await Task.sleep(nanoseconds: 25_000_000) }
            try? await Task.sleep(nanoseconds: 150_000_000)
            seen = WindowSight.look(pid: pid, at: p, window: run.window)
            if !vague, let el, let now = AX.frame(of: el) { frame = now }
        }

        let label = (input["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shape = PointMarks.Shape(rawValue: input["mark"] as? String ?? "point") ?? .point
        let hand = Hand.current ?? Hand(key: "live", agentID: ctx.agent.id, name: ctx.agent.name, color: ctx.agent.color)
        let what = found.label.isEmpty ? "that spot" : "“\(AgentCursors.tidy(found.label).prefix(40))”"
        let mark = PointMarks.shared.show(hand, shape, frame: frame, element: vague ? nil : el, pid: pid, window: seen.window ?? run.window, label: label.isEmpty ? AgentCursors.tidy(found.label) : label)
        let hidden = seen.covered || !seen.onScreen ? " Another window covers it at the moment." : ""
        guard input["wait"] as? Bool == true else {
            return .init(content: "Pointing at \(what) in \(app?.localizedName ?? "the app"). Nothing was clicked.\(hidden)", summary: "Pointing at \(what)")
        }
        let end = await mark.ended()
        let how = switch end {
        case .clicked: "The user clicked \(what)."
        case .closed: "The window closed before the user clicked \(what)."
        case .replaced: "The mark was taken away before the user clicked \(what)."
        case .expired: "The user hasn't clicked \(what) yet. Ask whether they need help, or point again."
        }
        return .init(content: how, summary: end == .clicked ? "The user clicked \(what)" : "Pointed at \(what)")
    }

    /// The menus along the top of the screen aren't in any window. "File", "the File menu".
    private static func menuBarItem(_ q: String, pid: pid_t) -> Act.Found? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let bar: AXUIElement = AX.attr(app, kAXMenuBarAttribute), let items: [AXUIElement] = AX.attr(bar, kAXChildrenAttribute) else { return nil }
        let want = ElementFinder.words(q).filter { !["menu", "the", "bar", "in", "open"].contains($0) }
        guard !want.isEmpty else { return nil }
        for i in items {
            guard let t: String = AX.attr(i, kAXTitleAttribute), ElementFinder.words(t) == want, let f = AX.frame(of: i) else { continue }
            return Act.Found(point: CGPoint(x: f.midX, y: f.midY), element: i, label: t, role: "AXMenuBarItem")
        }
        return nil
    }
}

extension AX {
    /// Where an element is on screen (global, origin top-left).
    static func frame(of el: AXUIElement) -> CGRect? {
        guard let pv: AXValue = attr(el, kAXPositionAttribute), let sv: AXValue = attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &p), AXValueGetValue(sv, .cgSize, &s), s.width > 0, s.height > 0 else { return nil }
        return CGRect(origin: p, size: s)
    }
}
