import AppKit

// MARK: - act: streamed steps, background hands, named targets (no model calls)

extension Probes {
    @MainActor static func hands() async {
        print("— act / background hands —")
        let ctx = ToolContext(agent: Crew.shared.chief, isSubtask: false)

        // 1. Steps come out of a streaming input as soon as each one closes, and app is known before them.
        var ss = StepStream()
        let json = #"{"app":"TextEdit","steps":[{"key":"cmd+a"},{"type":"hi \"x\" {y} ]"},{"click":[10,20]}],"look":false}"#
        var got: [[String: Any]] = []
        var appWhenFirst: String?
        var i = json.startIndex
        while i < json.endIndex {
            let j = json.index(i, offsetBy: 3, limitedBy: json.endIndex) ?? json.endIndex
            let new = ss.feed(String(json[i..<j]))
            if appWhenFirst == nil, !new.isEmpty { appWhenFirst = ss.app }
            got += new
            i = j
        }
        check(got.count == 3 && appWhenFirst == "TextEdit", "stream: 3 steps out in order, app known before the first (\(got.count), \(appWhenFirst ?? "nil"))")
        check(got[safe: 1]?["type"] as? String == "hi \"x\" {y} ]", "stream: quotes and brackets inside strings survive")

        // 2. Instant commands.
        for (said, want) in [("Scroll down a bit.", "scroll"), ("next tab", "key"), ("press command shift t", "key"), ("open Calculator", "open"),
                             ("open my last email from Sam", nil), ("type hello", "type"), ("type a reply to Sam", nil)] as [(String, String?)] {
            let s = LiveInstant.steps(for: said)
            check((s?.first?.keys.contains { $0 == want }) ?? (want == nil), "instant: “\(said)” → \(s.map { "\($0)" } ?? "model")")
        }

        let front = NSWorkspace.shared.frontmostApplication
        let pointer = Input.cursor
        let wasRunning = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false

        // 3. Calculator in the background: named buttons, coordinates in its window picture, and typed keys.
        if let calc = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.calculator") {
            _ = try? await NSWorkspace.shared.openApplication(at: calc, configuration: cfg)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            func display() -> String {
                guard let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.calculator" }) else { return "" }
                return ElementFinder.texts(pid: a.processIdentifier).joined(separator: " | ")
            }
            var t0 = Date()
            var out = await Tools.run("act", ["app": "Calculator", "steps": [["key": "escape"], ["key": "escape"], ["click": "5"], ["click": "add"], ["click": "7"], ["click": "equals"]]], ctx: ctx)
            print("   named: \(Int(Date().timeIntervalSince(t0) * 1000)) ms · \(text(out))")
            check(display().contains("12"), "Calculator by named buttons in the background: 5 + 7 = 12 (display: \(display().prefix(80)))")
            check((out.content as? [[String: Any]])?.contains { $0["type"] as? String == "image" } == true, "…and a picture of its window came back")

            // Named lookups in a row reuse one walk of the app's elements.
            if let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.calculator" }) {
                ElementFinder.forget()
                var tf = Date(); let f1 = ElementFinder.find("9", pid: a.processIdentifier); let walk = Date().timeIntervalSince(tf) * 1000
                tf = Date(); let f2 = ElementFinder.find("divide", pid: a.processIdentifier); let reuse = Date().timeIntervalSince(tf) * 1000
                print(String(format: "   element lookup: first %.1f ms, next %.1f ms", walk, reuse))
                check(f1 != nil && f2 != nil && reuse < walk, "named lookups reuse the element list while the app is unchanged")
            }

            if let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.calculator" }),
               let eight = ElementFinder.find("8", pid: a.processIdentifier), let c = eight.point, let m = HeldWindows.get(a.processIdentifier)?.picture {
                let px = [Double((c.x - m.origin.x) * m.scale), Double((c.y - m.origin.y) * m.scale)]
                t0 = Date()
                out = await Tools.run("act", ["app": "Calculator", "steps": [["key": "escape"], ["key": "escape"], ["click": px], ["click": "multiply"], ["click": "2"], ["click": "equals"]], "look": false], ctx: ctx)
                try? await Task.sleep(nanoseconds: 300_000_000)
                print("   coordinates \(px.map { Int($0) }): \(Int(Date().timeIntervalSince(t0) * 1000)) ms · \(text(out))")
                check(display().contains("16"), "Calculator by window-picture coordinates in the background: 8 × 2 = 16 (display: \(display().prefix(80)))")
            } else { check(false, "found Calculator's 8 button and window map") }

            t0 = Date()
            out = await Tools.run("act", ["app": "Calculator", "steps": [["key": "escape"], ["key": "escape"], ["type": "9*9"], ["key": "return"]], "look": false], ctx: ctx)
            print("   keys: \(Int(Date().timeIntervalSince(t0) * 1000)) ms · \(text(out))")
            try? await Task.sleep(nanoseconds: 300_000_000)
            check(display().contains("81"), "Calculator by keystrokes to its process in the background: 9*9 = 81 (display: \(display().prefix(80)))")
        }

        // 3b. The model-turn path: steps streamed in, the tool run finishing the call.
        let chief = Crew.shared.session(for: Crew.shared.chief)
        var tr = Date()
        var r = await chief.replayActStream(#"{"app":"Calculator","steps":[{"key":"escape"},{"key":"escape"},{"click":"3"},{"click":"multiply"},{"click":"4"},{"click":"equals"}]}"#)
        print("   streamed (background): \(Int(Date().timeIntervalSince(tr) * 1000)) ms · \(((r["content"] as? [[String: Any]])?.first?["text"] as? String ?? "\(r["content"] ?? "")").replacingOccurrences(of: "\n", with: " ").prefix(200))")
        check(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.calculator" }
                .map { ElementFinder.texts(pid: $0.processIdentifier).joined(separator: " | ").contains("12") } ?? false, "streamed act in the background: 3 × 4 = 12")
        if ProcessInfo.processInfo.environment["SQUADDIVE_PROBE_FOREGROUND"] == "1" {
            tr = Date()
            r = await chief.replayActStream(#"{"app":"screen","steps":[{"open":"Calculator"},{"wait":400},{"key":"escape"},{"key":"escape"},{"type":"6*7"},{"key":"return"}]}"#)
            print("   streamed (screen): \(Int(Date().timeIntervalSince(tr) * 1000)) ms · \(((r["content"] as? [[String: Any]])?.first?["text"] as? String ?? "\(r["content"] ?? "")").replacingOccurrences(of: "\n", with: " ").prefix(200))")
            check(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.calculator" }
                    .map { ElementFinder.texts(pid: $0.processIdentifier).joined(separator: " | ").contains("42") } ?? false, "streamed act on the screen: 6 × 7 = 42")
            front?.activate()
        }

        // 3c. Crew board: agents working at once see what the others are doing and where.
        if Crew.shared.agents.isEmpty { Crew.shared.load() }
        if let other = Crew.shared.agents.first(where: { !$0.isChief }) {
            let chief = Crew.shared.chief
            let chiefS = Crew.shared.session(for: chief), otherS = Crew.shared.session(for: other)
            CrewLink.shared.began(otherS, task: "work out 123 × 4 in Calculator")
            CrewLink.shared.step(otherS, "Act in Calculator · 4 steps")
            _ = CrewLink.shared.acted(other.id, app: "Calculator")
            let board = CrewLink.shared.board(for: chief.id) ?? ""
            check(board.contains(other.name) && board.contains("Calculator") && board.contains("123"), "crew board: \(chief.name) sees what \(other.name) is doing and where")
            check(!(CrewLink.shared.board(for: other.id) ?? "").contains("- \(other.name):"), "crew board: an agent isn't shown its own entry")
            CrewLink.shared.began(chiefS, task: "probe")
            let sharing = CrewLink.shared.acted(chief.id, app: "Calculator")
            check(sharing == [other.name], "crew: acting in the same app names the other agent (\(sharing))")
            CrewLink.shared.ended(otherS, ok: true); CrewLink.shared.ended(chiefS, ok: true)
            check((CrewLink.shared.board(for: chief.id) ?? "").contains("finished"), "crew board: a finished task stays visible with its result")
            let names = Tools.definitions(for: ctx, screenshots: true).compactMap { $0["name"] as? String }
            check(names.contains("crew") && names.contains("act"), "crew and act tools are offered")
        }

        // 3d. Live answers end the turn unless they announce more work.
        for (reply, want) in [("Atlas worked it out in Calculator: 123 times 4 is 492.", false), ("It's 5:20 PM.", false),
                              ("I'll open Safari and look that up.", true), ("Let me check your calendar.", true),
                              ("Opening it now — I'm going to sort the files next.", true), ("You have three meetings today.", false)] {
            check(AgentSession.announcesWork(reply) == want, "live: “\(reply)” \(want ? "gets a check" : "ends the turn")")
        }

        // 4. TextEdit in the background: type into a document whose window is not in front.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-hands-probe")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("note.txt")
        try? "".write(to: file, atomically: true, encoding: .utf8)
        await closeProbeNote()
        if let te = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            _ = try? await NSWorkspace.shared.open([file], withApplicationAt: te, configuration: cfg)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let t0 = Date()
            let out = await Tools.run("act", ["app": "TextEdit", "steps": [["click": "text area"], ["type": "Hello from SquadDive, typed in the background."]]], ctx: ctx)
            print("   TextEdit: \(Int(Date().timeIntervalSince(t0) * 1000)) ms · \(text(out))")
            let body = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.TextEdit" }
                .map { ElementFinder.texts(pid: $0.processIdentifier, roles: ["AXTextArea"]).joined() } ?? ""
            check(body.contains("Hello from SquadDive"), "TextEdit document typed in the background (text: \(body.prefix(60)))")
        }

        // The user's screen was left alone.
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front?.processIdentifier,
              "front app unchanged (\(front?.localizedName ?? "?") → \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        check(hypot(Input.cursor.x - pointer.x, Input.cursor.y - pointer.y) < 2, "pointer didn't move")

        // 5. Settle + picture cost on the screen.
        let t0 = Date()
        await Act.settle(pid: nil)
        let t1 = Date()
        let pic = try? await Act.picture(of: Act.Run(app: nil, appName: nil))
        // Steps that arrive before the app is named wait for the tool run instead of going to the front app.
        var late = StepStream()
        let early = late.feed(#"{"steps":[{"key":"a"}],"app":"Calculator"}"#)
        check(!early.isEmpty && !late.appKnown, "stream: steps before the app is named are not treated as screen steps")
        print("   screen settle \(Int(t1.timeIntervalSince(t0) * 1000)) ms, picture \(Int(Date().timeIntervalSince(t1) * 1000)) ms\(pic?.note ?? " (failed)")")

        // Tidy up what this probe opened.
        await closeProbeNote()
        for app in NSWorkspace.shared.runningApplications where ["com.apple.calculator", "com.apple.TextEdit"].contains(app.bundleIdentifier ?? "") {
            guard !wasRunning.contains(app.bundleIdentifier ?? "") else { continue }
            if app.bundleIdentifier == "com.apple.TextEdit" {
                var e: NSDictionary?
                NSAppleScript(source: "tell application \"TextEdit\" to close every document saving no")?.executeAndReturnError(&e)
            }
            app.terminate()
        }
        try? FileManager.default.removeItem(at: dir)
    }

    /// `--caret-probe`: clicks inside text in a TextEdit window that isn't in front, and checks that what is typed next goes there.
    /// Free, on a scratch document of its own. The user's app stays in front and their pointer still.
    @MainActor static func caret() async {
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        let text = "Hi Dana,\n\nWe make time for it. See you soon!\n\nThe Toronto team"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-caret-\(UUID().uuidString.prefix(6)).txt")
        try? text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let ws = NSWorkspace.shared, front = ws.frontmostApplication, pointer = Input.cursor
        guard let te = ws.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        guard let app = try? await ws.open([file], withApplicationAt: te, configuration: cfg) else { check(false, "the document opened"); return }
        var win: AXUIElement?, area: AXUIElement?
        for _ in 0..<40 where area == nil {
            try? await Task.sleep(nanoseconds: 150_000_000)
            win = (AX.attr(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as [AXUIElement]? ?? []).first { (AX.attr($0, kAXTitleAttribute) as String?) == file.lastPathComponent }
            var rest = win.map { [$0] } ?? []
            while let e = rest.popLast(), area == nil {
                if (AX.attr(e, kAXRoleAttribute) as String?) == "AXTextArea" { area = e }
                rest += AX.attr(e, kAXChildrenAttribute) as [AXUIElement]? ?? []
            }
        }
        guard let win, let area else { check(false, "the document's window is there"); return }
        front?.activate(); try? await Task.sleep(nanoseconds: 500_000_000)
        func box(_ at: Int) -> CGRect {
            var r = CFRange(location: at, length: 1), out: CFTypeRef?, b = CGRect.zero
            AXUIElementCopyParameterizedAttributeValue(area, kAXBoundsForRangeParameterizedAttribute as CFString, AXValueCreate(.cfRange, &r)!, &out)
            if let out { AXValueGetValue(out as! AXValue, .cgRect, &b) }
            return b
        }
        func say(_ click: CGPoint, _ words: String, _ want: String, _ name: String) async {
            let out = await Tools.run("act", ["app": "TextEdit", "window": file.lastPathComponent, "steps": [["click": click], ["type": words]], "look": false], ctx: ToolContext(agent: Crew.shared.chief, isSubtask: true))
            try? await Task.sleep(nanoseconds: 250_000_000)
            let now = AX.attr(area, kAXValueAttribute) as String? ?? ""
            check(now == want, name + (now == want ? "" : ": “\(now)”"))
            line("   \((out.content as? String ?? "").prefix(230))")
        }
        let see = (text as NSString).range(of: "See").location
        var want = text.replacingOccurrences(of: "it. See", with: "it. It may snow. See")
        var b = box(see)
        await say(CGPoint(x: b.minX + 1, y: b.midY), "It may snow. ", want, "a click in the middle of a line types there")
        b = box(0)
        want = want.replacingOccurrences(of: "Dana,", with: "Dana, hello")
        await say(CGPoint(x: b.minX + 260, y: b.midY), " hello", want, "a click past the end of a line types at its end")
        b = box((want as NSString).length - 1)
        want += "!"
        await say(CGPoint(x: b.maxX + 80, y: b.midY + 60), "!", want, "a click below the text types at the very end")
        check(ws.frontmostApplication?.processIdentifier == front?.processIdentifier, "the user's app stayed in front")
        check(hypot(Input.cursor.x - pointer.x, Input.cursor.y - pointer.y) < 2, "the user's pointer never moved")
        if let close: AXUIElement = AX.attr(win, kAXCloseButtonAttribute) { AXUIElementPerformAction(close, kAXPressAction as CFString) }
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Closes the probe's own note.txt window in TextEdit (it autosaves to the probe's temporary file), and only that.
    @MainActor private static func closeProbeNote() async {
        guard let te = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.TextEdit" }) else { return }
        let appEl = AXUIElementCreateApplication(te.processIdentifier)
        for w in (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]? ?? []) where (AX.attr(w, kAXTitleAttribute) as String?) == "note.txt" {
            if let close: AXUIElement = AX.attr(w, kAXCloseButtonAttribute) { AXUIElementPerformAction(close, kAXPressAction as CFString) }
            try? await Task.sleep(nanoseconds: 600_000_000)
            print("   closed the probe's note.txt window")
        }
    }

    private static func text(_ o: Tools.Outcome) -> String {
        if let s = o.content as? String { return s.replacingOccurrences(of: "\n", with: " ") }
        return ((o.content as? [[String: Any]])?.first?["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
    }
}

extension ElementFinder {
    /// Values and titles of an app's static texts (or other roles), for checking results in probes.
    static func texts(pid: pid_t, roles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea"]) -> [String] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.5)
        var out: [String] = []
        func walk(_ el: AXUIElement, _ d: Int) {
            guard d < 30, out.count < 80 else { return }
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            if roles.contains(role), let v: String = AX.attr(el, kAXValueAttribute) ?? AX.attr(el, kAXDescriptionAttribute), !v.isEmpty { out.append(v) }
            for k in (AX.attr(el, kAXChildrenAttribute) as [AXUIElement]? ?? []) { walk(k, d + 1) }
        }
        for w in (AX.attr(appEl, kAXWindowsAttribute) as [AXUIElement]? ?? []) { walk(w, 0) }
        return out
    }
}
