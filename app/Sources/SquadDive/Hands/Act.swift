import AppKit
import ApplicationServices
import ScreenCaptureKit
import os

let actLog = Logger(subsystem: "com.agentos.shell", category: "agent")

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
        "description": "Carry out a sequence of mouse and keyboard steps in order, as one action. Each step runs as soon as you have written it, so put every step you already know into one call. Name an app to work inside it in the background: input goes straight to its window while the user keeps their own pointer, keyboard and front app, so it runs alongside the user and other agents; app \"screen\" acts on the screen as the user sees it. A target is either [x, y] pixels in the latest picture (of the screen, or of the app's window when an app is named) or a short description of the element, which is found through the app's accessibility tree. When the steps are done it waits for the screen to settle and returns a fresh picture (look: false skips it). With an app named and no steps, it just returns a picture of that app's window. You keep working in the window you first used until it closes or you name another with window, whatever the user or other agents bring to the front. Every step checks that the window still shows what you last saw; if it doesn't, nothing more runs and you get a fresh picture to go on from.",
        "input_schema": [
            "type": "object",
            "properties": [
                "app": ["type": "string", "description": "The app to work inside, in the background (name or bundle id), or \"screen\" to act on the screen as the user sees it."],
                "window": ["type": "string", "description": "Which of the app's windows, by its title or part of it (one without a title is listed as \"(no title)\"). Give it before steps when the app has several; omit to stay in the one you're in (at first, the front one)."],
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
                "again": ["type": "boolean", "description": "Only after an answer said a step had already gone out: true sends it a second time on purpose."],
            ] as [String: Any],
            "required": ["app"],
        ],
    ]

    // MARK: Where coordinates point

    /// Runs whose steps began while streaming, waiting for their tool run (by tool_use id).
    static var streamed: [String: Run] = [:]
    /// The last picture of each window (0 = the screen) in small, to tell whether anything changed.
    private static var lastLook: [CGWindowID: (look: StillGuard.Look, active: Bool)] = [:]

    // MARK: One call

    /// The state of one `act` call. Steps may start running while the call is still streaming; the rest (and the
    /// picture) happen when the tool runs.
    final class Run {
        let app: NSRunningApplication?
        let appName: String?
        var done = 0
        var notes: [String] = []
        var failed: String?
        var stopped = false { didSet { if stopped { halt.set() } } }
        /// The last press may not have been taken, so it isn't known where text would go.
        var doubted = false
        /// Ends long typing in the middle of a step.
        let halt = Halt()
        /// The window title the call asked for, and the window the run works in once it's settled.
        var wanted: String?
        var window: CGWindowID?
        /// What that window showed when the agent last looked, and the windows there were when the run began.
        var page: String?
        var known: Set<CGWindowID> = []
        var lastStep: Date?
        var hasKeyboard = false
        /// Dry run: goes to each target and says what it would have done there, and does nothing.
        var dry = false
        /// What the agent is held to, for what it opens.
        var sandbox = Sandbox.Level.guarded
        /// The steps that ran, and what they sent.
        var ran: [[String: Any]] = []
        var sent: [Sent] = []
        init(app: NSRunningApplication?, appName: String?, window: String? = nil) {
            self.app = app; self.appName = appName
            wanted = window.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        }
        /// Whether what just changed is most likely this run's own doing.
        var justActed: Bool { lastStep.map { Date().timeIntervalSince($0) < 3 } ?? false }
        var pid: pid_t? { app?.processIdentifier }
        var background: Bool { app != nil }
    }

    /// The app an `act` input names, or nil for the screen.
    static func appName(_ v: Any?) -> String? {
        guard let n = (v as? String)?.trimmingCharacters(in: .whitespaces), !n.isEmpty, n.lowercased() != "screen" else { return nil }
        return n
    }

    static func makeRun(appName: String?, window: String? = nil) -> Run? {
        guard let n = Self.appName(appName) else { return Run(app: nil, appName: nil) }
        guard let a = runningApp(n), PrivateApps.refusal(a) == nil else { return nil }
        return Run(app: a, appName: a.localizedName ?? n, window: window)
    }

    private static func runningApp(_ q: String) -> NSRunningApplication? {
        let apps = UserApps.running.filter { $0.activationPolicy == .regular }
        return apps.first { $0.bundleIdentifier?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { $0.localizedName?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { ($0.localizedName ?? "").localizedCaseInsensitiveContains(q) }
    }

    /// The tool entry point: runs whatever steps the stream didn't, then settles and looks.
    static func run(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        let appName = Self.appName(input["app"]), dry = input["_dryRun"] as? Bool == true, level = Sandbox.level(for: ctx.agent)
        var run = (input["_actRun"] as? String).flatMap { streamed.removeValue(forKey: $0) }
        // app came after the steps in the stream, so the first steps ran on the screen: carry on in the app.
        let wanted = input["window"] as? String
        if let r = run, r.background != (appName != nil) {
            let moved = makeRun(appName: appName, window: wanted)
            moved?.done = r.done; moved?.ran = r.ran; moved?.sent = r.sent
            if r.done > 0 { moved?.notes.append("the first \(r.done) steps ran on the screen, not in the background") }
            run = moved
        }
        if run == nil {
            if dry, let n = appName, runningApp(n) == nil {
                let steps = (input["steps"] as? [Any] ?? []).count
                return Tools.Outcome(content: DryRun.result("opened \(n)\(steps > 0 ? " and carried out \(steps) step\(steps == 1 ? "" : "s") in it" : "")") + " It isn't open, so there is no picture.", summary: "Would have opened \(n)")
            }
            if let n = appName, runningApp(n) == nil {
                // Not running yet: launch it without bringing it forward, then work in it.
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: n) ?? Tools.findApp(named: n) {
                    if let why = PrivateApps.refusal(app: url) { return Tools.Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
                    if let why = Launch.refusal(app: url, level: level) { return Tools.Outcome(content: "Error: \(why).", isError: true, summary: "Not opened") }
                    _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: UserApps.opening(url, activates: false))
                    for _ in 0..<40 where runningApp(n) == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
            run = makeRun(appName: appName, window: wanted)
        }
        // The same for a window named after the steps.
        if let r = run, r.wanted == nil, let wanted, !wanted.isEmpty {
            let was = r.window
            r.wanted = wanted; r.window = nil
            if r.failed == nil, let e = take(r) { r.failed = e }
            if r.done > 0, let was, r.window != was { r.notes.append("the first \(r.done) steps ran in another window, before you named this one") }
        }
        guard let run else {
            return Tools.Outcome(content: "Error: no app named '\(appName ?? "")' is running or installed.", isError: true, summary: "No such app")
        }
        if let why = OffLimits.outsideError(bundleID: run.app?.bundleIdentifier) { return Tools.Outcome(content: "Error: \(why).", isError: true, summary: "Left \(Brand.appName) to you") }
        let steps = (input["steps"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        run.dry = run.dry || dry
        run.sandbox = level
        if !run.dry, input["again"] as? Bool != true, let s = SendOnce.repeated(by: Array(steps.dropFirst(run.done)), run) {
            return Tools.Outcome(content: "Error: you already \(s.what) (\(s.at.formatted(date: .omitted, time: .standard))), in work that was cut off after it, and these steps would do it a second time. Nothing was run. Give only the steps that are still to do; set again: true if a second time is really meant.",
                                 isError: true, summary: "Already \(s.what.prefix(50))")
        }
        if run.failed == nil, !run.stopped {
            for step in steps.dropFirst(run.done) {
                if Task.isCancelled { run.stopped = true; break }
                if !(await perform(step, run)) { break }
            }
        }
        if run.background, !run.dry { HandsStats.shared.record(background: true) }
        if run.failed != nil || run.stopped { SendOnce.doubt(run.sent) } else if !run.dry, !run.ran.isEmpty { SendOnce.clear() }

        var text = summary(run, total: steps.count)
        let sharing = CrewLink.shared.acted(ctx.session.map(CrewLink.key) ?? ctx.agent.id, app: run.appName)
        if !sharing.isEmpty {
            text += "\n\(sharing.joined(separator: " and ")) \(sharing.count == 1 ? "is" : "are") also working \(run.appName.map { "in \($0)" } ?? "on the screen") right now."
        }
        let look = input["look"] as? Bool ?? true
        guard look else {
            return Tools.Outcome(content: text, isError: run.failed != nil, summary: title(run, total: steps.count))
        }
        let tS = Date()
        if !steps.isEmpty { await settle(pid: run.pid, window: run.window) }
        let tP = Date()
        do {
            let pic = try await picture(of: run)
            actLog.info("act settle \(Int(tP.timeIntervalSince(tS) * 1000))ms picture \(Int(Date().timeIntervalSince(tP) * 1000))ms")
            text += pic.note
            return Tools.Outcome(content: [["type": "text", "text": text], pic.image], isError: run.failed != nil, summary: title(run, total: steps.count),
                                 changed: run.dry || !StillGuard.counts(run.ran) ? nil : pic.changed)
        } catch {
            text += "\n(No picture: \(error.localizedDescription))"
            return Tools.Outcome(content: text, isError: run.failed != nil, summary: title(run, total: steps.count))
        }
    }

    private static func title(_ run: Run, total: Int) -> String {
        let where_ = run.appName.map { " in \($0)" } ?? ""
        if total == 0 { return "Looked\(where_)" }
        if run.dry { return run.failed.map { "Dry run\(where_) · \($0.prefix(60))" } ?? "Dry run\(where_) · \(run.done) step\(run.done == 1 ? "" : "s"), nothing done" }
        if let f = run.failed { return "Act\(where_) · stopped at step \(run.done + 1): \(f.prefix(50))" }
        return "Act\(where_) · \(run.done) step\(run.done == 1 ? "" : "s")"
    }

    private static func summary(_ run: Run, total: Int) -> String {
        if run.dry, total > 0 {
            var s = run.notes.isEmpty ? "Dry run: nothing was done." : DryRun.result(run.notes.joined(separator: "; "))
            if let f = run.failed { s += "\nError at step \(run.done + 1): \(f). Later steps were not looked at." }
            return s
        }
        var s = total == 0 ? "" : "Ran \(run.done) of \(total) steps\(run.appName.map { " in \($0) (background)" } ?? "")."
        if !run.notes.isEmpty { s += " " + run.notes.joined(separator: "; ") + "." }
        if let f = run.failed {
            s += "\nError at step \(run.done + 1): \(f). Later steps were not run."
            if run.done > 0 {
                s += " Step\(run.done == 1 ? " 1 has" : "s 1 to \(run.done) have") already run\(run.sent.isEmpty ? "" : " and \(run.sent.map(\.what).joined(separator: ", "))"): go on from there, don't give them again."
            }
        }
        else if run.stopped { s += "\nStopped before the remaining steps." }
        return s
    }

    // MARK: Steps

    /// Runs one step. Returns false (and records why) when it failed and the rest should not run.
    @discardableResult
    static func perform(_ step: [String: Any], _ run: Run) async -> Bool {
        if run.dry { return await rehearse(step, run) }
        if !run.background {
            if Takeover.shared.userActive {
                actLog.info("act: waiting for the user to let go")
                _ = await Takeover.shared.yield()
            }
        }
        if Task.isCancelled || run.stopped { run.stopped = true; return false }
        let halt = run.halt
        return await withTaskCancellationHandler { await whole { await carryOut(step, run) } } onCancel: { halt.set() }
    }

    private static func carryOut(_ step: [String: Any], _ run: Run) async -> Bool {
        let t0 = Date()
        if let pid = run.pid { await OwnHands.answered(pid) }
        var err = ready(step, run)
        if err == nil {
            await look(for: step, run)
            let sending = SendOnce.begin(step, run)
            if step["open"] != nil { await Front.keep(for: 4, { !Front.isMe($0) }) { err = await performStep(step, run) } } else { err = await performStep(step, run) }
            run.lastStep = Date()
            if let sending { if err == nil { run.sent.append(sending) } else { SendOnce.undo(sending) } }
            if !run.background { SeenScreen.acted() }
        }
        actLog.info("act step \(step.keys.sorted().joined(separator: ","), privacy: .public) \(Int(Date().timeIntervalSince(t0) * 1000))ms\(err.map { " error: " + $0 } ?? "", privacy: .public)")
        if let err { run.failed = err; return false }
        run.done += 1
        run.ran.append(step)
        return true
    }

    /// Finds what a step names beside the main thread, so the lookups that follow have it at once.
    private static func look(for step: [String: Any], _ run: Run) async {
        guard let pid = run.pid ?? frontPID(), OffLimits.appError(pid: pid) == nil else { return }
        for k in ["click", "double_click", "right_click", "into", "at"] {
            if let q = step[k] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty { await ElementFinder.prepare(q, pid: pid, window: run.window) }
        }
    }

    /// The agent's cursor gets there first, then the press happens, like any hand.
    private static func lead(to p: CGPoint?, _ run: Run) async {
        guard let p, let pid = run.pid else { return }
        let t = AgentCursors.shared.lead(Hand.current, to: p, pid: pid)
        if t > 0 { try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000)) }
    }

    /// A dry run's step: the cursor goes to what the step would touch and says so. The app stays as it is, so a target
    /// that only an earlier step would have brought up isn't there yet; that is noted, not an error.
    private static func rehearse(_ s: [String: Any], _ run: Run) async -> Bool {
        if s["wait"] != nil { run.done += 1; return true }
        if run.done == 0, let e = ready(s, run) { run.failed = e; return false }
        await look(for: s, run)
        let verbs = [("click", "clicked", "click"), ("double_click", "double-clicked", "double-click"), ("right_click", "right-clicked", "right-click")]
        let target = verbs.lazy.compactMap { s[$0.0] }.first ?? s["into"] ?? s["at"] ?? (s["drag"] as? [Any])?.first
        let found = target.flatMap { locate($0, run) }
        if let target, found == nil, run.done == 0 { run.failed = "couldn't find \(describe(target))"; return false }
        var name = found?.label ?? ""
        if name.isEmpty, let target { name = target is [Any] ? label(of: target, appName: run.appName) : target as? String ?? "" }
        let on = name.isEmpty ? target.map { "\($0)" } ?? "" : "“\(name.prefix(40))”"
        let short = { (t: String) in "“\(t.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: " ").prefix(60))”" }
        // The cursor's note leaves out what would be typed, like all of its notes.
        let what: String, note: String
        if let v = verbs.first(where: { s[$0.0] != nil }) { (what, note) = ("\(v.1) \(on)", name.isEmpty ? v.2 : "\(v.2) \(on)") }
        else if let t = s["type"] as? String { (what, note) = ("typed \(short(t))\(target == nil ? "" : " into \(on)")", "type here") }
        else if let k = s["key"] as? String { (what, note) = ("pressed \(k)\((s["repeat"] as? Int).map { " \($0) times" } ?? "")", "press \(HandAction.pretty(k))") }
        else if let d = s["scroll"] as? String { (what, note) = ("scrolled \(d)", "scroll \(d)") }
        else if s["drag"] != nil { (what, note) = ("dragged from \(on)", "drag from here") }
        else if let o = s["open"] as? String { (what, note) = ("opened \(short(o))", "open \(short(o))") }
        else { run.failed = "a step needs one of click, double_click, right_click, type, key, scroll, drag, open or wait"; return false }
        run.notes.append(what + (target != nil && found == nil ? " (not there yet)" : ""))
        AgentCursor.show(.point, at: found?.point, pid: run.pid, label: "would " + note)
        // Long enough to see the cursor arrive before it goes on to the next one.
        if found?.point != nil { try? await Task.sleep(nanoseconds: 450_000_000) }
        run.done += 1
        return true
    }

    // MARK: The right window

    /// Settles which window the run works in: the one it names, else the one this agent is already in, else the front one.
    static func take(_ run: Run) -> String? {
        guard let pid = run.pid, run.window == nil else { return nil }
        let all = AppWindows.open(pid: pid), held = HeldWindows.get(pid), app = run.appName ?? "the app"
        run.known = Set(all.map(\.id))
        func hold(_ w: AppWindows.Window) {
            let page = AppWindows.page(w.id, pid: pid)
            HeldWindows.set(pid, .init(id: w.id, title: w.title, page: page))
            run.window = w.id; run.page = page
        }
        if let want = run.wanted {
            guard let w = HeldWindows.find(want, in: all, pid: pid) else {
                return "\(app) has no window “\(want)”. Its windows: \(AppWindows.names(all))"
            }
            if w.id != held?.id { hold(w) } else { run.window = w.id; run.page = held?.page }
            return nil
        }
        if let held {
            if AppWindows.isOpen(held.id, pid: pid) { run.window = held.id; run.page = held.page; return nil }
            HeldWindows.set(pid, nil)
            if let b = held.back, let w = all.first(where: { $0.id == b }), AppWindows.isOpen(b, pid: pid) { hold(w); return nil }
            return "your window “\(held.title)” has closed. \(app)'s windows: \(AppWindows.names(all)). Pick one with window"
        }
        // Not the hidden helper windows apps keep around: with only those, the app has nothing open.
        if let w = all.first(where: { $0.onScreen || !$0.title.isEmpty || AppWindows.element($0.id, pid: pid) != nil }) { hold(w) }
        return nil
    }

    /// Whether it's unclear which window steps are for: the app has several and the agent hasn't chosen one yet.
    static func unclearWindow(_ run: Run) -> Bool {
        guard let pid = run.pid, run.wanted == nil, HeldWindows.get(pid) == nil else { return false }
        return AppWindows.list(pid: pid).filter { $0.onScreen && !$0.title.isEmpty }.count > 1
    }

    /// Goes along to a window this run's own steps just opened.
    private static func follow(_ run: Run) {
        guard let pid = run.pid, let from = run.window, run.justActed, let f = AppWindows.focused(pid: pid), f != from, !run.known.contains(f),
              let w = AppWindows.open(pid: pid).first(where: { $0.id == f }), w.onScreen, !w.title.isEmpty,
              !over(from, pid: pid).contains(f) else { return }
        run.known.insert(f)
        run.window = f; run.page = AppWindows.page(f, pid: pid)
        HeldWindows.set(pid, .init(id: f, title: w.title, page: run.page, back: from))
        run.notes.append("that opened “\(w.title.prefix(60))”, where you are now")
    }

    private static func usesPoint(_ s: [String: Any]) -> Bool {
        ["click", "double_click", "right_click", "into", "at", "drag"].contains { s[$0] is [Any] }
    }

    private static func usesPointer(_ s: [String: Any]) -> Bool {
        ["click", "double_click", "right_click", "into", "scroll", "drag"].contains { s[$0] != nil }
    }

    /// Checked before every step: the window is still there and still shows what the agent last saw. Returns why not.
    private static func ready(_ s: [String: Any], _ run: Run) -> String? {
        guard let pid = run.pid else {
            // On the user's own screen, the first action has to find things where the agent saw them.
            if let why = OffLimits.outsideError(step: s, run) { return why }
            guard run.done == 0 else { return nil }
            if s["type"] != nil && s["into"] == nil || s["key"] != nil { return SeenScreen.changed(at: nil) }
            let target = s["click"] ?? s["double_click"] ?? s["right_click"] ?? s["into"] ?? s["at"] ?? (s["drag"] as? [Any])?.first
            return target.flatMap { point($0, run) }.flatMap { SeenScreen.changed(at: $0) }
        }
        if let e = take(run) { return e }
        follow(run)
        guard let id = run.window, s["wait"] == nil else { return nil }
        if !AppWindows.isOpen(id, pid: pid) {
            let title = HeldWindows.get(pid)?.title ?? ""
            run.window = nil
            if !run.justActed { return take(run) ?? "your window “\(title)” has closed" }
            // The run closed it itself: carry on in the one it came from, or the front one.
            if take(run) != nil, let e = take(run) { return e }
        }
        guard let now = run.window else { return nil }
        let page = AppWindows.page(now, pid: pid)
        if !AppWindows.samePage(run.page, page) {
            guard run.justActed || AppWindows.renamed(run.page, to: page) else {
                return "this window now shows \(AppWindows.shortPage(page ?? "")), not \(AppWindows.shortPage(run.page ?? "")) as when you last looked, so nothing was done"
            }
            run.page = page
        }
        if usesPoint(s) {
            guard let pic = HeldWindows.get(pid)?.picture, let f = AppWindows.frame(of: now) else {
                return "no picture of this \(run.appName ?? "app") window yet, so coordinates can't be placed: act with no steps first, or name the target"
            }
            if HeldWindows.resized(pic.window, f) { return "the window has changed size since your picture, so those coordinates no longer fit" }
        }
        return nil
    }

    /// The window an event at `p` belongs to: the run's own, or a pop-over or menu lying over it.
    private static func hit(_ p: CGPoint, _ run: Run) -> CGWindowID? {
        guard let pid = run.pid, let id = run.window else { return nil }
        return over(id, pid: pid).first { AppWindows.frame(of: $0)?.contains(p) == true } ?? id
    }

    private static func over(_ id: CGWindowID, pid: pid_t) -> Set<CGWindowID> {
        WindowPicture.attached(to: id, pid: pid, in: CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    /// An app has one keyboard, so agents in different windows of it take turns. Waiting agents, by app.
    private static var keyboard: [pid_t: [CheckedContinuation<Void, Never>]] = [:]

    private static func takeKeyboard(_ pid: pid_t) async {
        if keyboard[pid] == nil { keyboard[pid] = []; return }
        await withCheckedContinuation { keyboard[pid]?.append($0) }
    }

    private static func releaseKeyboard(_ pid: pid_t) {
        guard var waiting = keyboard[pid] else { return }
        if waiting.isEmpty { keyboard[pid] = nil; return }
        let next = waiting.removeFirst()
        keyboard[pid] = waiting
        next.resume()
    }

    /// Keys sent to an app go to whichever of its windows has the keyboard, and a click in another one only moves the
    /// keyboard there, so the run's window has to have it first. When the user is in another window of the same app,
    /// this waits for a pause and hands the keyboard back after.
    private static func withKeyboard(_ run: Run, _ body: () async -> String?) async -> String? {
        guard let pid = run.pid, let id = run.window, !run.hasKeyboard else { return await body() }
        await takeKeyboard(pid)
        run.hasKeyboard = true
        defer { run.hasKeyboard = false; releaseKeyboard(pid) }
        // The window takes keys and presses from where it is; the front stays the user's.
        if let app = run.app { await WindowKeys.wake(app, id) }
        func has() -> Bool {
            guard let f = AppWindows.focused(pid: pid) else { return true }
            return f == id || !run.known.contains(f) || over(id, pid: pid).contains(f)
        }
        if has() {
            let err = await body()
            await taken(pid)
            return err
        }
        let shared = run.app?.isActive ?? false
        if shared { _ = await Takeover.shared.yield() }
        let before = AppWindows.focused(pid: pid)
        guard await giveKeyboard(to: id, pid: pid) else {
            return "another \(run.appName ?? "app") window has the keyboard and wouldn't give it up, so nothing was done"
        }
        let err = await body()
        await taken(pid)
        if shared, let before, AppWindows.focused(pid: pid) == id {
            try? await Task.sleep(nanoseconds: 150_000_000)
            _ = await giveKeyboard(to: before, pid: pid)
        }
        return err
    }

    /// Waits until an app has read what was sent to it when somebody else is next: its keyboard mustn't move on before.
    private static func taken(_ pid: pid_t) async {
        guard keyboard[pid]?.isEmpty == false else { return }
        try? await Task.sleep(nanoseconds: 30_000_000)
        await OwnHands.answered(pid)
    }

    /// Writes straight into the window's own field while another agent, or the user, has the app's keyboard in another of its
    /// windows. Nil when it takes the keyboard after all.
    private static func writeBeside(_ text: String, _ run: Run) async -> String?? {
        guard let pid = run.pid, let id = run.window, !run.hasKeyboard, keyboard[pid] != nil || AppWindows.focused(pid: pid) != id,
              OffLimits.appError(pid: pid) == nil else { return nil }
        await WindowKeys.learn(id, pid: pid)
        guard let el = WindowKeys.field(in: id) else { return nil }
        let body = String(text.reversed().drop { $0 == "\n" }.reversed()), returns = text.count - body.count
        guard !body.isEmpty, !body.contains("\t"), (AX.attr(el, kAXRoleAttribute) as String?) == kAXTextAreaRole || !body.contains("\n") else { return nil }
        let before: String? = AX.attr(el, kAXValueAttribute)
        if !(await OwnHands.write(body, into: el, pid: pid, window: id, hand: Hand.current, halt: run.halt)) {
            if run.halt.isSet { return .some("stopped while typing") }
            guard (AX.attr(el, kAXValueAttribute) as String?) != before else { return nil }
            return .some("only part of the text went in; read the field before going on")
        }
        run.notes.append("typed \(text.count) characters")
        guard returns > 0 else { return .some(nil) }
        // A Return may send something, so it goes in as the key it is.
        return .some(await withKeyboard(run) {
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<returns { Input.press(combo: "Return", toPid: pid) }
            try? await Task.sleep(nanoseconds: 30_000_000)
            return nil
        })
    }

    /// The app is told that this window has the keyboard, without a press that something in it could take for a click and
    /// without changing which window is on top. Bringing the window forward is the fallback.
    static func giveKeyboard(to id: CGWindowID, pid: pid_t) async -> Bool {
        func arrived() async -> Bool {
            for _ in 0..<12 {
                if AppWindows.focused(pid: pid) == id { return true }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return false
        }
        if WindowKeys.pick(pid, window: id), await arrived() { return true }
        guard let w = AppWindows.element(id, pid: pid) else { return false }
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        if await arrived() { return true }
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        return await arrived()
    }

    private static func performStep(_ s: [String: Any], _ run: Run) async -> String? {
        if !run.background, usesPointer(s) { await OwnWindows.clear() }
        let flags = Input.modifierFlags(s["modifiers"] as? String)
        for (key, button, count) in [("click", CGMouseButton.left, 1), ("double_click", .left, 2), ("right_click", .right, 1)] {
            guard let target = s[key] else { continue }
            return await click(target, button: button, count: count, flags: flags, run)
        }
        if let text = s["type"] as? String {
            if run.doubted, s["into"] == nil { return "the press before this changed nothing visible, so nothing was typed; look at where the cursor is first" }
            if let into = s["into"], run.background, let el = locate(into, run)?.element { WindowKeys.writes(in: run.window, el) }
            if s["into"] == nil, let done = await writeBeside(text, run) { return done }
            return await withKeyboard(run) {
                if let into = s["into"] {
                    guard let f = locate(into, run) else { return missing(into, run) }
                    if let el = f.element { await focus(el, run: run, center: f.point) }
                    else if let p = f.point, let e = await click(at: p, button: .left, count: 1, flags: [], run) { return e }
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                if let e = await typeText(text, run) { return e }
                run.notes.append("typed \(text.count) characters")
                return nil
            }
        }
        if let combo = s["key"] as? String {
            return await withKeyboard(run) { await pressKey(combo, times: s["repeat"] as? Int ?? 1, run) }
        }
        if let dir = s["scroll"] as? String {
            let at = s["at"].flatMap { locate($0, run)?.point }
            if !run.background, let e = OffLimits.pointError(at: at ?? Input.cursor) { return e }
            scroll(dir, amount: s["amount"] as? Int ?? 5, at: at, run)
            return nil
        }
        if let d = s["drag"] as? [Any], d.count == 2, let a = point(d[0], run), let b = point(d[1], run) {
            if !run.background, let e = OffLimits.pointError(at: a) { return e }
            return await withKeyboard(run) { await landing(at: a, run) { await drag(from: a, to: b, flags: flags, run) } }
        }
        if let target = s["open"] as? String { return open(target, run) }
        if let ms = (s["wait"] as? Int) ?? (s["wait"] as? Double).map({ Int($0) }) {
            let end = Date().addingTimeInterval(Double(max(0, min(ms, 10_000))) / 1000)
            while !run.halt.isSet, end > Date() { try? await Task.sleep(nanoseconds: UInt64(max(1, min(50, end.timeIntervalSinceNow * 1000)) * 1_000_000)) }
            return nil
        }
        return "a step needs one of click, double_click, right_click, type, key, scroll, drag, open or wait"
    }

    private static func pressKey(_ combo: String, times: Int, _ run: Run) async -> String? {
        if let e = OffLimits.keyboardError(pid: run.pid, text: combo.count == 1) { return e }
        AgentCursor.show(.key(combo), pid: run.pid)
        if WindowKeys.leaves(combo) { WindowKeys.writes(in: run.window, nil) }
        let times = max(1, min(times, 100))
        for i in 0..<times {
            if run.halt.isSet { return "stopped after \(i) of \(times) presses" }
            // Keys about two frames apart, so an app that animates after each one doesn't drop the next.
            let since = Date().timeIntervalSince(Input.lastKey)
            if since < Input.keyGap { try? await Task.sleep(nanoseconds: UInt64((Input.keyGap - since) * 1_000_000_000)) }
            defer { Input.lastKey = Date() }
            if !run.background, let e = await KeyboardGuard.check() { return "\(e), so \(i == 0 ? "nothing was pressed" : "it stopped after \(i) of \(times) presses")" }
            defer { if !run.background { KeyboardGuard.pressed(combo) } }
            if times == 1, let e = await openWithKeys(combo, run) { return e.isEmpty ? nil : e }
            let (ok, copied) = await AgentClipboard.press(combo, toPid: run.pid)
            if !copied { run.notes.append("nothing was copied: check what is selected") }
            guard ok else {
                // A lone character the key table doesn't name is typed as itself.
                if combo.count == 1 { if let e = await typeText(combo, run) { return e }; continue }
                return "unknown key '\(combo)'"
            }
        }
        return nil
    }

    /// Shortcuts that put the cursor somewhere or open a panel, which what follows counts on.
    private static let opening: Set<String> = ["cmd+f", "command+f", "cmd+l", "command+l", "cmd+o", "command+o", "cmd+p", "command+p", "cmd+,", "command+,", "cmd+alt+f", "cmd+shift+f"]

    /// Some apps let such a shortcut pass while they're in the background, and what is typed next would go nowhere. When
    /// nothing came of it, the steps end there, and the next one in this app is pressed in front. Never the same one twice: an app
    /// can be slow to show what it opened. Nil when this isn't one of those; empty when it's done.
    private static func openWithKeys(_ combo: String, _ run: Run) async -> String? {
        guard opening.contains(combo.lowercased().replacingOccurrences(of: " ", with: "")), let app = run.app, let pid = run.pid, !app.isActive else { return nil }
        let look = await tinyFilter(pid: pid, window: run.window)
        var before: [UInt8]?
        if let look { before = await sample(look) }
        func place() -> (AXUIElement?, Int) { (AX.attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), AppWindows.open(pid: pid).count) }
        let (field, windows) = place()
        func came() async -> Bool {
            for _ in 0..<4 {
                try? await Task.sleep(nanoseconds: 110_000_000)
                let (f, w) = place()
                if w != windows { return true }
                if let f, field.map({ !CFEqual($0, f) }) ?? true { return true }
                if let look, let before, let g = await sample(look), differs(before, g) { return true }
            }
            return false
        }
        if WindowKeys.isAwake(pid, run.window), !needsFront.contains(pid) {
            guard Input.press(combo: combo, toPid: pid) else { return "unknown key '\(combo)'" }
            // Pressed with the cursor already in the field, it has nothing to change.
            if await came() || field.map({ ["AXTextField", "AXSearchField", "AXComboBox"].contains(AX.attr($0, kAXRoleAttribute) as String? ?? "") }) == true { return "" }
            needsFront.insert(pid)
            return "nothing visible came of \(combo); look, and press it again if it wasn't taken"
        }
        guard await Front.borrow(app, { try? await Task.sleep(nanoseconds: 60_000_000); Input.press(combo: combo, toPid: pid); try? await Task.sleep(nanoseconds: 60_000_000) }) else {
            return "\(combo) does nothing while \(run.appName ?? "the app") is in the background, and macOS wouldn't bring it forward just now; click the field or button instead"
        }
        let note = "brought \(run.appName ?? "the app") forward for a moment"
        if !run.notes.contains(note) { run.notes.append(note) }
        return ""
    }

    private static func missing(_ v: Any, _ run: Run) -> String {
        if run.pid == nil, v is String, let e = OffLimits.appError(pid: frontPID()) { return e }
        // What is there instead saves the next look.
        let names = v is String ? (run.pid ?? frontPID()).map { ElementFinder.names(pid: $0, window: run.window) } ?? [] : []
        return "couldn't find \(describe(v))" + (names.isEmpty ? "" : " (what is there: \(names.joined(separator: ", ")))")
    }

    private static func describe(_ v: Any) -> String { (v as? String).map { "“\($0)”" } ?? "\(v)" }

    // MARK: Targets

    struct Found { let point: CGPoint?; let element: AXUIElement?; let label: String; let role: String }

    /// A target: [x, y] in the latest picture, or a description resolved through the accessibility tree.
    static func locate(_ v: Any, _ run: Run) -> Found? {
        if let p = point(v, run) { return Found(point: p, element: nil, label: "", role: "") }
        guard let q = v as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let pid = run.pid ?? frontPID(), OffLimits.appError(pid: pid) == nil else { return nil }
        return ElementFinder.find(q, pid: pid, window: run.window)
    }

    static func point(_ v: Any, _ run: Run) -> CGPoint? {
        // A place on the screen itself, from SquadDive's own commands. A model's numbers never arrive as one.
        if let p = v as? CGPoint { return p }
        let c: [Double]
        if let d = v as? [Double], d.count == 2 { c = d }
        else if let i = v as? [Int], i.count == 2 { c = i.map(Double.init) }
        else if let a = v as? [Any], a.count == 2, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue { c = [x, y] }
        else { return nil }
        if let pid = run.pid {
            guard let h = HeldWindows.get(pid), let pic = h.picture, run.window == nil || run.window == h.id else { return nil }
            return HeldWindows.point(CGPoint(x: c[0], y: c[1]), origin: pic.origin, scale: pic.scale, then: pic.window, now: AppWindows.frame(of: h.id) ?? pic.window)
        }
        return Screen.toScreenPoint(c)
    }

    /// The app the user is in (not SquadDive).
    static func frontPID() -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f.processIdentifier }
        return WorldState.shared.lastUserApp?.processIdentifier
    }

    // MARK: Hands

    private static func click(_ target: Any, button: CGMouseButton, count: Int, flags: CGEventFlags, _ run: Run) async -> String? {
        guard let f = locate(target, run) else { return missing(target, run) }
        // A named button in a background app: press it directly, which works even when its window is covered.
        await lead(to: f.point, run)
        if run.background, button == .left, count == 1, flags.isEmpty, let el = f.element, ElementFinder.pressable.contains(f.role) {
            AgentCursor.show(.click, at: f.point, pid: run.pid, label: f.label)
            let took = await AX.trying(el)
            if took != .no { run.notes.append("pressed “\(f.label.prefix(40))”" + (took == .unsure ? " but \(AX.unsure)" : "")); return nil }
        }
        if run.background, let el = f.element, ElementFinder.textRoles.contains(f.role), button == .left, count == 1 {
            await focus(el, run: run, center: f.point)
            return nil
        }
        guard let p = f.point else { return "\(describe(target)) has no position on screen" }
        if let e = await click(at: p, button: button, count: count, flags: flags, label: f.label, run) { return e }
        if !f.label.isEmpty { run.notes.append("clicked “\(f.label.prefix(40))”") }
        return nil
    }

    private static func click(at p: CGPoint, button: CGMouseButton, count: Int, flags: CGEventFlags, label: String = "", _ run: Run) async -> String? {
        guard let pid = run.pid else {
            if let e = OffLimits.pointError(at: p) { return e }
            KeyboardGuard.clicked(at: p)
            let m = button == .left ? AgentClipboard.move(named: label) : nil
            _ = await AgentClipboard.through(m) { Input.click(at: p, button: button, count: count, flags: flags, label: label) }
            if m == nil { AgentClipboard.pressed() }
            return nil
        }
        let shown: HandAction = button == .right ? .rightClick : count > 1 ? .doubleClick : .click
        run.doubted = false
        await lead(to: p, run)
        // A window that isn't in front ignores most first clicks, so a single click on a control goes through
        // accessibility: press a button, focus a field, open a context menu.
        if count == 1, flags.isEmpty, let el = element(at: p, pid: pid, window: run.window) {
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            let name = [AX.attr(el, kAXTitleAttribute) as String?, AX.attr(el, kAXDescriptionAttribute)].compactMap { $0 }.first { !$0.isEmpty } ?? role
            let title = name == role ? label : name
            let m = button == .left ? AgentClipboard.move(named: title) : nil
            let took = button == .right ? await AX.trying(el, kAXShowMenuAction)
                : button == .left && ElementFinder.pressable.contains(role) ? await AgentClipboard.through(m) { await AX.trying(el) }.0 : .no
            if m == nil, took != .no { AgentClipboard.pressed() }
            if took != .no {
                AgentCursor.show(button == .right ? .rightClick : .click, at: p, pid: pid, label: title)
                run.notes.append((button == .right ? "opened the menu of" : "pressed") + " “\(name.prefix(40))”" + (took == .unsure ? " but \(AX.unsure)" : "")); return nil
            }
            if button == .left, ElementFinder.textRoles.contains(role),
               AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                WindowKeys.writes(in: run.window, el)
                AgentCursor.show(.click, at: p, pid: pid, label: title)
                run.notes.append(await caret(in: el, at: p) ?? "focused “\(name.prefix(40))”"); return nil
            }
        }
        let (down, up): (CGEventType, CGEventType) = switch button {
        case .right: (.rightMouseDown, .rightMouseUp)
        case .center: (.otherMouseDown, .otherMouseUp)
        default: (.leftMouseDown, .leftMouseUp)
        }
        AgentCursor.show(shown, at: p, pid: pid, label: label)
        // Whatever this puts the cursor in, it's no longer the field from before.
        WindowKeys.writes(in: run.window, nil)
        return await withKeyboard(run) {
            let wid = hit(p, run)
            return await landing(at: p, run) {
                let m = button == .left ? AgentClipboard.move(named: label) : nil
                _ = await AgentClipboard.through(m) {
                    post(.mouseMoved, at: p, button: button, flags: flags, pid: pid, window: wid)
                    for i in 1...max(1, count) {
                        post(down, at: p, button: button, clicks: i, flags: flags, pid: pid, window: wid)
                        post(up, at: p, button: button, clicks: i, flags: flags, pid: pid, window: wid)
                    }
                }
                if m == nil { AgentClipboard.pressed() }
            }
        }
    }

    /// A click in text puts the cursor where it lands. Focusing a field alone leaves the cursor where it was, and what is typed
    /// next would go there. Returns where it is now, for the agent to check, or nil when there is no text yet.
    private static func caret(in el: AXUIElement, at p: CGPoint) async -> String? {
        guard let text = AX.attr(el, kAXValueAttribute) as String?, !text.isEmpty else { return nil }
        let ns = text as NSString
        func ask(_ name: String, _ v: AXValue) -> AXValue? {
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(el, name as CFString, v, &out) == .success, let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
            return (out as! AXValue)
        }
        var at = p, hit = CFRange(), box = CGRect.zero
        guard let place = AXValueCreate(.cgPoint, &at), let r = ask(kAXRangeForPositionParameterizedAttribute, place), AXValueGetValue(r, .cfRange, &hit),
              hit.location >= 0, hit.location <= ns.length else { return "focused the text, but its cursor may not be where you clicked: check, or move it with keys" }
        func bounds(_ at: Int) -> CGRect {
            var one = CFRange(location: at, length: 1), b = CGRect.zero
            if let q = AXValueCreate(.cfRange, &one), let v = ask(kAXBoundsForRangeParameterizedAttribute, q) { AXValueGetValue(v, .cgRect, &b) }
            return b
        }
        // Below the last line the answer is often 0, or nothing useful. For whoever clicks there it is the end.
        let last = bounds(ns.length - 1), below = last.height > 0 && p.y > last.maxY
        if !below, hit.length > 0 { box = bounds(hit.location) }
        let spot = below ? ns.length : caret(char: hit, box: box, click: p, in: ns)
        var want = CFRange(location: spot, length: 0)
        guard let v = AXValueCreate(.cfRange, &want), AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) == .success else {
            return "focused the text, but its cursor may not be where you clicked: check, or move it with keys"
        }
        // The app puts it there in its own time, and keys sent before that would go to the old place.
        for _ in 0..<10 where selection(el) != NSRange(location: spot, length: 0) { try? await Task.sleep(nanoseconds: 20_000_000) }
        return "put the cursor " + whereabouts(spot, in: ns)
    }

    /// The place between two characters that a click on one of them means: before it, or after it from its middle on.
    /// A click past the end of a line stays on that line.
    nonisolated static func caret(char: CFRange, box: CGRect, click: CGPoint, in text: NSString) -> Int {
        guard char.length > 0, char.location < text.length, box.width > 0, click.x > box.midX else { return min(char.location, text.length) }
        let c = text.character(at: char.location)
        return c == 10 || c == 13 || c == 0x2028 || c == 0x2029 ? char.location : min(char.location + char.length, text.length)
    }

    nonisolated static func whereabouts(_ at: Int, in text: NSString) -> String {
        let line = text.lineRange(for: NSRange(location: at, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: at - line.location)).suffix(24)
        let after = text.substring(with: NSRange(location: at, length: NSMaxRange(line) - at)).trimmingCharacters(in: .newlines).prefix(24)
        if before.isEmpty, after.isEmpty { return "on an empty line" }
        return before.isEmpty ? "at the start of the line, before “\(after)”" : after.isEmpty ? "at the end of the line, after “\(before)”" : "between “\(before)” and “\(after)”"
    }

    /// Apps in which a press on a document did nothing visible while they were in the background.
    private static var needsFront: Set<pid_t> = []

    /// Sends a press once, where it will land. Some apps draw their document themselves and take the first press on it only as
    /// "come forward" while they're behind. So before a press on such a document the window is awake, or the app comes forward
    /// for a moment. It is never sent again to be sure: what was pressed twice may have been sent or bought twice, while a press
    /// that did nothing is reported, and the next one in this app is made in front. Returns why the press couldn't be made, so
    /// that what follows (typing, mostly) doesn't go to the wrong place.
    private static func landing(at p: CGPoint, _ run: Run, _ send: () async -> Void) async -> String? {
        guard let app = run.app, !app.isActive, let el = element(at: p, pid: app.processIdentifier, window: run.window),
              isDrawn(role: AX.attr(el, kAXRoleAttribute)) else { await send(); return nil }
        let pid = app.processIdentifier, look = await tinyFilter(pid: pid, window: run.window)
        var before: [UInt8]?
        if let look { before = await sample(look) }
        func changed() async -> Bool {
            guard let look, let before else { return true }
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let g = await sample(look), !differs(before, g) else { return true }
            }
            return false
        }
        if WindowKeys.isAwake(pid, run.window), !needsFront.contains(pid) {
            await send()
            // A press where the cursor already is changes nothing either: a window that has its document in hand took it.
            if await changed() || holdsDocument(pid, run.window) { return nil }
            needsFront.insert(pid)
            run.doubted = true
            run.notes.append("the press at that place changed nothing visible, so check whether it was taken")
            return nil
        }
        // Not brought forward means not pressed, so that can be tried again: macOS sometimes keeps an app back right after it was in front.
        var landed = await Front.borrow(app, send)
        if !landed {
            try? await Task.sleep(nanoseconds: 400_000_000)
            landed = await Front.borrow(app, send)
        }
        guard landed else { return "a press there does nothing while \(run.appName ?? "the app") is in the background, and macOS wouldn't bring it forward just now; move there with keys, or try again" }
        let note = "brought \(run.appName ?? "the app") forward for a moment"
        if !run.notes.contains(note) { run.notes.append(note) }
        // Nothing in front either: then being behind wasn't the reason.
        if !(await changed()) { needsFront.remove(pid) }
        return nil
    }

    private static func holdsDocument(_ pid: pid_t, _ window: CGWindowID?) -> Bool {
        guard let window, let f: AXUIElement = AX.attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), AppWindows.id(of: f) == window,
              let role: String = AX.attr(f, kAXRoleAttribute) else { return false }
        return isDrawn(role: role) || ElementFinder.textRoles.contains(role)
    }

    /// Whether the element under a point is only the frame around something the app draws itself.
    nonisolated static func isDrawn(role: String?) -> Bool { role == "AXScrollArea" || role == "AXLayoutArea" }

    /// The app's own element at a screen point, even when another app covers it. With several of the app's windows on
    /// top of each other, only the one in `window` counts.
    static func element(at p: CGPoint, pid: pid_t, window: CGWindowID?) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.4)
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appEl, Float(p.x), Float(p.y), &el) == .success, let el else { return nil }
        var got: pid_t = 0
        guard AXUIElementGetPid(el, &got) == .success, got == pid else { return nil }
        guard let window, let w = AppWindows.id(of: el), w != window, !over(window, pid: pid).contains(w) else { return el }
        return nil
    }

    private static func drag(from a: CGPoint, to b: CGPoint, flags: CGEventFlags, _ run: Run) async {
        guard let pid = run.pid else { KeyboardGuard.clicked(at: a); Input.drag(from: a, to: b, flags: flags); return }
        await lead(to: a, run)
        AgentCursor.show(.drag(from: a), at: b, pid: pid)
        let wid = hit(a, run)
        post(.leftMouseDown, at: a, button: .left, clicks: 1, flags: flags, pid: pid, window: wid)
        for i in 1...12 {
            let t = CGFloat(i) / 12
            post(.leftMouseDragged, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), button: .left, flags: flags, pid: pid, window: wid)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        post(.leftMouseUp, at: b, button: .left, clicks: 1, flags: flags, pid: pid, window: wid)
    }

    private static func scroll(_ dir: String, amount: Int, at: CGPoint?, _ run: Run) {
        guard let pid = run.pid else { Input.scroll(at: at, direction: dir, amount: amount); return }
        let p = at ?? run.window.flatMap(AppWindows.frame).map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        AgentCursor.show(.scroll(dir), at: at, pid: pid)
        let n = Int32(max(1, min(amount, 50)))
        let (dy, dx): (Int32, Int32) = switch dir { case "up": (n, 0); case "down": (-n, 0); case "left": (0, n); default: (0, -n) }
        guard let e = CGEvent(scrollWheelEvent2Source: bgSource, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.location = p
        tag(e, window: hit(p, run), at: p)
        e.postToPid(pid)
    }

    private static func focus(_ el: AXUIElement, run: Run, center: CGPoint?) async {
        if run.background {
            await lead(to: center, run)
            WindowKeys.writes(in: run.window, el)
            if AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success, let c = center {
                _ = await click(at: c, button: .left, count: 1, flags: [], run)
            } else {
                AgentCursor.show(.click, at: center, pid: run.pid)
            }
        } else if let c = center {
            KeyboardGuard.clicked(at: c)
            Input.click(at: c)
        } else {
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Types into the focused element. In the background, keystrokes go to the app's process; when the field didn't
    /// take them (some apps only read keys in their key window), the text is inserted through accessibility instead.
    /// Returns why nothing was typed.
    private static func typeText(_ text: String, _ run: Run) async -> String? {
        if let e = OffLimits.keyboardError(pid: run.pid, text: true) { return e }
        guard let pid = run.pid else { AgentCursor.show(.type); return await KeyboardGuard.type(text, halt: run.halt) }
        let home = run.window
        AgentCursor.show(.type, at: await OwnHands.aside { Caret.point(pid: pid, window: home) }, pid: pid)
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.4)
        let field: AXUIElement? = AX.attr(appEl, kAXFocusedUIElementAttribute)
        let role: String? = field.flatMap { AX.attr($0, kAXRoleAttribute) }
        let before: String? = field.flatMap { AX.attr($0, kAXValueAttribute) }
        let caret = field.flatMap(selection)
        // The Returns at the end wait until the text is in: a chat field empties itself on Return, which would look like
        // text that never arrived, and putting it in again would send it twice.
        let body = String(text.reversed().drop { $0 == "\n" }.reversed())
        func finish() { for _ in 0..<(text.count - body.count) { Input.press(combo: "Return", toPid: pid) } }
        let hand = Hand.current
        let eye = body.count < 8 ? nil : run.window.map { w in Task { @MainActor in await OwnHands.follow(pid: pid, window: w, hand: hand) } }
        let typed = await OwnHands.type(body, pid: pid, window: run.window, hand: hand, halt: run.halt)
        // The field to go on in, should somebody else have the app's keyboard by then.
        if text.contains("\t") { WindowKeys.writes(in: run.window, nil) }
        else if let field, let id = run.window, ElementFinder.textRoles.contains(role ?? ""), AppWindows.id(of: field) == id { WindowKeys.writes(in: id, field) }
        eye?.cancel()
        // Half a message must not be sent off by the Return at its end.
        if typed < body.count { return "stopped after \(typed) of \(body.count) characters" }
        guard !body.isEmpty, let field, let before, ElementFinder.textRoles.contains(role ?? "") else { finish(); return nil }
        // Typing over a selected word with the same word leaves the value as it was, so the caret counts too. A busy app
        // can take a while to read its keys; inserting before it does would enter the text twice.
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if (AX.attr(field, kAXValueAttribute) as String?) != before || selection(field) != caret { finish(); return nil }
        }
        if body.contains("\n") {
            run.notes.append("couldn't confirm that the text went in, check the picture")
        } else if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, body as CFString) == .success {
            run.notes.append("inserted the text through accessibility")
        }
        finish()
        return nil
    }

    private static func selection(_ el: AXUIElement) -> NSRange? {
        guard let v: AXValue = AX.attr(el, kAXSelectedTextRangeAttribute) else { return nil }
        var r = CFRange()
        return AXValueGetValue(v, .cfRange, &r) ? NSRange(location: r.location, length: r.length) : nil
    }

    private static func open(_ target: String, _ run: Run) -> String? {
        if let why = PrivateApps.opening(target) { return why }
        if Sandbox.holdsKeys(target) { return Sandbox.keysError }
        if let why = Launch.refusal(target, with: run.app?.bundleURL, level: run.sandbox) { return why }
        if !run.background { KeyboardGuard.loosen() }
        let ws = NSWorkspace.shared
        let front = !run.background && !Front.isTheirs
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = front
        let appURL = run.app?.bundleURL
        let path = (target as NSString).expandingTildeInPath
        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") {
            if let appURL { ws.open([url], withApplicationAt: appURL, configuration: cfg) } else { ws.open([url], withApplicationAt: ws.urlForApplication(toOpen: url) ?? URL(fileURLWithPath: "/"), configuration: cfg) }
            return nil
        }
        if FileManager.default.fileExists(atPath: path) {
            let f = URL(fileURLWithPath: path)
            if let appURL { ws.open([f], withApplicationAt: appURL, configuration: cfg) } else { ws.open(f, configuration: cfg) }
            return nil
        }
        if let a = runningApp(target) {
            if front { a.activate() }
            return nil
        }
        guard let url = ws.urlForApplication(withBundleIdentifier: target) ?? Tools.findApp(named: target) else {
            return "couldn't find an app, file or URL named '\(target)'"
        }
        if let why = PrivateApps.refusal(app: url) ?? Launch.refusal(app: url, level: run.sandbox) { return why }
        ws.openApplication(at: url, configuration: UserApps.opening(url, activates: front))
        return nil
    }

    // MARK: Background events

    /// Background events come from a private source: they don't disturb the real keyboard and mouse state, and they
    /// carry SquadDive's marker so Takeover never mistakes them for the user.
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

    /// One click at a screen point that goes to an app's window whatever covers it, without moving the user's pointer.
    static func press(at p: CGPoint, pid: pid_t, window: CGWindowID?) {
        for t in [CGEventType.leftMouseDown, .leftMouseUp] { post(t, at: p, button: .left, clicks: 1, flags: [], pid: pid, window: window) }
    }

    static func tag(_ e: CGEvent, window: CGWindowID?, at p: CGPoint) {
        e.setIntegerValueField(.eventSourceUserData, value: Input.marker)
        if let w = window {
            e.setIntegerValueField(windowUnder, value: Int64(w))
            e.setIntegerValueField(windowCanHandle, value: Int64(w))
            e.setIntegerValueField(windowNumber, value: Int64(w))
            if let o = AppWindows.frame(of: w)?.origin { setWindowLocation?(e, CGPoint(x: p.x - o.x, y: p.y - o.y)) }
        }
    }

    // MARK: Seeing

    struct Picture { let image: [String: Any]; let note: String; let changed: Bool? }

    /// A fresh picture of the screen, or of the window the run is in, and whether it changed since the last one.
    static func picture(of run: Run) async throws -> Picture {
        if let pid = run.pid {
            follow(run)
            var gone = ""
            if let id = run.window, !AppWindows.isOpen(id, pid: pid) {
                gone = "\n“\(HeldWindows.get(pid)?.title ?? "That window")” has closed."
                run.window = nil; run.wanted = nil
            }
            if let e = take(run) {
                // A window the call named has to be that one. One that has closed was let go of just now: take the next.
                if run.wanted != nil { throw NSError(domain: "SquadDive", code: 4, userInfo: [NSLocalizedDescriptionKey: e]) }
                _ = take(run)
            }
            guard let wid = run.window else {
                throw NSError(domain: "SquadDive", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(run.appName ?? "the app") has no open window; open or create one first"])
            }
            let content = try await Sight.content(desktop: false, onScreenOnly: false)
            guard let w = content.windows.first(where: { $0.windowID == wid }) else {
                throw NSError(domain: "SquadDive", code: 3, userInfo: [NSLocalizedDescriptionKey: "its window isn't capturable"])
            }
            let shot = try await WindowPicture.take(w, in: content, maxEdge: Screen.maxLongEdge)
            let cg = shot.image
            let page = AppWindows.page(wid, pid: pid), all = AppWindows.open(pid: pid)
            let title = all.first { $0.id == wid }?.title ?? w.title ?? ""
            HeldWindows.set(pid, .init(id: wid, title: title, page: page, picture: (shot.area.origin, shot.scale, w.frame), back: HeldWindows.get(pid)?.back))
            let changed = noteChange(wid, StillGuard.look(cg), active: WindowKeys.isAwake(pid, wid) || run.app?.isActive == true)
            guard let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
                throw NSError(domain: "SquadDive", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG encode failed"])
            }
            let others = AppWindows.names(all, except: wid)
            let note = "\(gone)\nPicture: \(run.appName ?? "app") window “\(title)”\(page.map { ", showing \(AppWindows.shortPage($0))" } ?? ""), \(cg.width)×\(cg.height) px; coordinates for this app's steps are pixels in it\(w.isOnScreen ? "" : " (the window is not visible on screen)")\(changed == false ? Self.unchanged : "").\(others.isEmpty ? "" : " Other windows of it: \(others).")"
            return Picture(image: ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]], note: note, changed: changed)
        }
        let (shot, look) = try await Screen.captureWithLook()
        Screen.lastScale = shot.scale; Screen.lastOrigin = shot.origin
        SeenScreen.looked()
        let changed = noteChange(0, look)
        return Picture(image: ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpegBase64]],
                       note: "\nPicture: the screen, \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) px\(changed == false ? Self.unchanged : "").", changed: changed)
    }

    private static let unchanged = "; nothing visible changed since the previous picture"

    /// Whether a window looks different from the last picture of it, or nil when that can't be said: this is the first, or the
    /// window became the active one or stopped being it since, which changes its title and the ring around its field by itself.
    static func noteChange(_ window: CGWindowID, _ now: StillGuard.Look, active: Bool = true) -> Bool? {
        defer { lastLook[window] = (now, active) }
        return lastLook[window].flatMap { $0.active == active ? StillGuard.differs($0.look, now) : nil }
    }

    /// Waits until the screen (or the app's window) stops changing: animations, page loads, redraws. Up to ~1.2 s.
    static func settle(pid: pid_t?, window: CGWindowID? = nil) async {
        let t0 = Date()
        // Finding the window to watch costs about as much as a capture: do it once, while the app reacts.
        async let f = tinyFilter(pid: pid, window: window)
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard let filter = await f else { return }
        var prev = await sample(filter)
        while Date().timeIntervalSince(t0) < 1.2, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let g = await sample(filter)
            guard let p = prev, let g else { return }
            if !differs(p, g) { return }
            prev = g
        }
    }

    /// A tiny picture of the screen or a window, to tell whether anything changed.
    private static func sample(_ filter: Sight.Filter) async -> [UInt8]? {
        let cfg = SCStreamConfiguration()
        cfg.width = 160; cfg.height = 100; cfg.showsCursor = false
        return (try? await Sight.picture(filter, cfg)).flatMap(grid)
    }

    static func tinyFilter(pid: pid_t?, window: CGWindowID?) async -> Sight.Filter? {
        guard let content = try? await Sight.content(onScreenOnly: pid == nil) else { return nil }
        if let pid {
            guard let wid = window ?? AppWindows.list(pid: pid).first?.id,
                  let w = content.windows.first(where: { $0.windowID == wid }) else { return nil }
            return Sight.window(w)
        }
        guard let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return nil }
        return Sight.screen(d, content)
    }

    static let gridW = 96, gridH = 60

    /// A small grayscale sample of an image, for cheap change detection.
    static func grid(_ cg: CGImage) -> [UInt8] { grid(cg, gridW, gridH) }

    nonisolated static func grid(_ cg: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return out }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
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
            guard let el = element(at: p, pid: pid, window: HeldWindows.get(pid)?.id) else { return "" }
            return [AX.attr(el, kAXTitleAttribute) as String?, AX.attr(el, kAXDescriptionAttribute), OffLimits.value(of: el)]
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
    nonisolated static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    nonisolated static let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton",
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
    nonisolated private static let interactive: Set<String> = textRoles.union(pressable).union(["AXCell", "AXRow", "AXStaticText", "AXImage", "AXSlider", "AXIncrementor", "AXHeading"])

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { w in
            var w = String(w)
            if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { w.removeLast() }
            return w
        }
    }

    struct Candidate { let el: AXUIElement; let role: String; let label: String; let frame: CGRect }

    static func find(_ description: String, pid: pid_t, window: CGWindowID? = nil) -> Act.Found? {
        let w = Wanted(description), key = place(pid, window)
        // `prepare` has only just looked: what it found is what there is.
        if let c = cache[key], Date().timeIntervalSince(c.checked) < 0.4 { return pick(from: c.list, w).map(found) }
        // A walk of a big UI (a web page) can take most of a second; steps in a row reuse it while the app's
        // windows are unchanged and the element picked from it is still where it was.
        let sig = signature(pid: pid)
        if let c = cache[key], c.sig == sig, Date().timeIntervalSince(c.at) < 4, let hit = pick(from: c.list, w), stillThere(hit) { return found(hit) }
        let all = candidates(pid: pid, window: window)
        keep(all, sig, key)
        return pick(from: all, w).map(found)
    }

    /// Looks for a control beside the main thread and remembers what it saw, so that `find` answers at once.
    static func prepare(_ description: String, pid: pid_t, window: CGWindowID?) async {
        let w = Wanted(description), key = place(pid, window), old = cache[key]
        let hit = old.flatMap { Date().timeIntervalSince($0.at) < 4 ? pick(from: $0.list, w) : nil }
        AX.enableWebAccessibility(pid: pid)
        let (sig, new) = await OwnHands.aside { () -> (String, [Candidate]?) in
            let sig = signature(pid: pid)
            if let hit, old?.sig == sig, stillThere(hit) { return (sig, nil) }
            return (sig, walk(pid: pid, window: window))
        }
        if let new { keep(new, sig, key) } else { cache[key]?.checked = Date() }
    }

    /// What a description asks for: words in the name, kinds of control, and which one of several.
    private struct Wanted {
        var want: [String] = [], kinds: Set<String>?, ordinal: Int?, quoted: String
        @MainActor init(_ description: String) {
            quoted = description.lowercased().trimmingCharacters(in: .whitespaces)
            for w in words(description) {
                if let o = ordinals[w] { ordinal = o; continue }
                if let r = roleWords[w] { kinds = (kinds ?? []).union(r); continue }
                if !stop.contains(w) { want.append(w) }
            }
        }
    }

    private static func place(_ pid: pid_t, _ window: CGWindowID?) -> String { "\(pid)|\(window ?? 0)" }

    private static func keep(_ list: [Candidate], _ sig: String, _ key: String) {
        cache = cache.filter { Date().timeIntervalSince($0.value.at) < 4 }
        cache[key] = Seen(sig: sig, at: Date(), checked: Date(), list: list)
    }

    /// The controls there are, by name, fields first: enough to choose from, not the whole page.
    static func names(pid: pid_t, window: CGWindowID?) -> [String] {
        let all = (cache[place(pid, window)].flatMap { Date().timeIntervalSince($0.at) < 4 ? $0.list : nil } ?? candidates(pid: pid, window: window)).filter { $0.role != "AXStaticText" && $0.role != "AXHeading" }
        var out: [String] = []
        for c in all.filter({ textRoles.contains($0.role) }) + all.filter({ !textRoles.contains($0.role) }) {
            let n = c.label.isEmpty ? "a text field without a name" : "“\(c.label.prefix(30))”"
            if !out.contains(n) { out.append(n) }
            if out.count == 14 { break }
        }
        return out
    }

    private struct Seen { var sig: String; var at: Date; var checked: Date; var list: [Candidate] }
    /// One for each window somebody works in, so agents don't throw out what another has just read.
    private static var cache: [String: Seen] = [:]

    /// Drops the remembered element list (after the app's UI may have changed in ways the signature misses).
    static func forget() { cache = [:] }

    /// Which windows the app has and which is focused: a cheap check that the remembered elements are current.
    nonisolated private static func signature(pid: pid_t) -> String {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.3)
        let wins = (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]?) ?? []
        let focused: AXUIElement? = AX.attr(appEl, kAXFocusedWindowAttribute)
        let title: String = focused.flatMap { AX.attr($0, kAXTitleAttribute) } ?? ""
        let kids = focused.flatMap { (AX.attr($0, kAXChildrenAttribute) as [AXUIElement]?)?.count } ?? 0
        return "\(wins.count)|\(title)|\(kids)|\(focused.map { CFHash($0) } ?? 0)"
    }

    nonisolated private static func stillThere(_ c: Candidate) -> Bool {
        guard let pv: AXValue = AX.attr(c.el, kAXPositionAttribute) else { return false }
        var p = CGPoint.zero
        AXValueGetValue(pv, .cgPoint, &p)
        return abs(p.x - c.frame.minX) < 2 && abs(p.y - c.frame.minY) < 2
    }

    private static func found(_ pick: Candidate) -> Act.Found {
        let center = pick.frame.isEmpty ? nil : CGPoint(x: pick.frame.midX, y: pick.frame.midY)
        return Act.Found(point: center, element: pick.el, label: pick.label, role: pick.role)
    }

    private static func pick(from all: [Candidate], _ w: Wanted) -> Candidate? {
        let (want, kinds, ordinal, quoted) = (w.want, w.kinds, w.ordinal, w.quoted)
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

    static func candidates(pid: pid_t, window: CGWindowID?) -> [Candidate] {
        _ = AX.enableWebAccessibility(pid: pid)
        return walk(pid: pid, window: window)
    }

    /// Reads the app's controls. From any thread: a big page takes most of a second.
    nonisolated private static func walk(pid: pid_t, window: CGWindowID?) -> [Candidate] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.5)
        var roots: [AXUIElement] = []
        if let w: AXUIElement = AX.attr(appEl, kAXFocusedWindowAttribute) { roots.append(w) }
        for w in (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]? ?? []) where !roots.contains(where: { CFEqual($0, w) }) { roots.append(w) }
        // In one window: that one, and the app's dialogs and panels. Another document can have the same button.
        if let window {
            roots.removeAll { w in
                guard let id = AppWindows.id(of: w), id != window else { return false }
                return (AX.attr(w, kAXSubroleAttribute) as String? ?? kAXStandardWindowSubrole) == kAXStandardWindowSubrole
            }
            roots.sort { a, b in AppWindows.id(of: a) == window && AppWindows.id(of: b) != window }
        }
        var out: [Candidate] = [], rest: [([AXUIElement], Int)] = []
        var seen = 0
        let t0 = Date()
        func walk(_ el: AXUIElement, depth: Int) {
            guard seen < 3000, depth < 45, Date().timeIntervalSince(t0) < 0.8 else { return }
            seen += 1
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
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
                // A search field with something in it often has no name left to go by.
                if textRoles.contains(role), (AX.attr(el, kAXSubroleAttribute) as String?) == kAXSearchFieldSubrole, !label.lowercased().contains("search") { label += label.isEmpty ? "Search" : " Search" }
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
            if let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) {
                let (now, later) = AX.split(kids, of: el, role: role)
                for k in now { walk(k, depth: depth + 1) }
                if !later.isEmpty { rest.append((later, depth + 1)) }
            }
        }
        for r in roots { walk(r, depth: 0) }
        // Rows that are scrolled out of sight, once everything in sight has been read.
        for (kids, depth) in rest { for k in kids { walk(k, depth: depth) } }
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
    private(set) var window: String?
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
                        else if (key == "app" || key == "window") && !stepsOpen {
                            let v = (try? JSONSerialization.jsonObject(with: Data(("\"" + s + "\"").utf8), options: .fragmentsAllowed)) as? String ?? s
                            if key == "app" { app = v; appKnown = true } else { window = v }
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
