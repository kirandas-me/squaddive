import AppKit
import ScreenCaptureKit

// MARK: - Steps that must not go wrong quietly: dry run, pointing, sends, focus (no model calls)

extension Probes {
    /// Drives two small windows of its own (built on the spot, shown for seconds at the screen's edge) through `act`.
    /// SQUADDIVE_PROBE_FOREGROUND=1 adds the parts that use the real keyboard, once the user has been idle for a moment.
    @MainActor static func steps() async {
        print("— steps —")
        NSApp.setActivationPolicy(.accessory)
        guard AXIsProcessTrusted() else { print("✗ no Accessibility permission for this build"); return }
        Crew.shared.load()
        guard let bench = await Bench.launch("DiveBench", at: 0), let thief = await Bench.launch("DiveThief", at: 1) else { print("✗ couldn't build the test windows"); return }
        defer { bench.quit(); thief.quit() }
        let agent = Crew.shared.chief, hand = Hand(key: "probe-steps", agentID: agent.id, name: agent.name, color: agent.color)
        func act(_ steps: [[String: Any]], _ more: [String: Any] = [:]) async -> (text: String, ok: Bool) {
            let o = await Hand.$current.withValue(hand) { await Tools.run("act", ["app": "DiveBench", "steps": steps, "look": false].merging(more) { $1 }, ctx: ToolContext(agent: agent, isSubtask: true)) }
            return ((o.content as? String) ?? ((o.content as? [[String: Any]])?.first?["text"] as? String ?? ""), !o.isError)
        }

        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        if ProcessInfo.processInfo.environment["SQUADDIVE_PROBE_FOREGROUND"] == "1" {
            guard await Bench.idle() else { return }
            let user = NSWorkspace.shared.frontmostApplication
            defer { user?.activate() }
            await bench.front()
            guard bench.app.isActive else { check(false, "the test window came to the front"); return }
            let long = String(repeating: "abcdefghij", count: 120)
            var r = await act([["type": "one\n"], ["type": "two"], ["key": "return"]], ["app": "screen"])      // right after the switch
            await pause(0.3)
            check(r.ok && bench.state.messages == ["one", "two"], "typing and Return on the screen work (\(bench.state.summary)) \(r.text)")
            // Another window takes the front while the text is going in.
            let steal = Task { @MainActor in await pause(0.05); await thief.front() }
            r = await act([["type": long], ["key": "return"]], ["app": "screen"])
            await steal.value; await pause(0.4)
            check(!r.ok && thief.state.field.count <= 18 && thief.state.messages.isEmpty, "typing stops when another window comes to the front (\(bench.state.field.count) characters in the right window, \(thief.state.field.count) in the other) \(r.text)")
            // …and before a step that was meant for the first one.
            await bench.front()
            guard bench.app.isActive else { return }
            _ = await act([["key": "right"]], ["app": "screen"])
            await thief.front()
            let had = thief.state.field.count
            r = await act([["key": "x", "repeat": 5]], ["app": "screen"])
            await pause(0.3)
            check(!r.ok && thief.state.field.count == had, "a key meant for the window before isn't pressed in the next one: \(r.text)")
            thief.quit()
            await marks(bench, agent, hand)
            fflush(stdout)
            return
        }
        func text(_ r: [String: Any]) -> String {
            let c = r["content"]
            return c as? String ?? (c as? [[String: Any]])?.compactMap { $0["text"] as? String ?? $0["content"] as? String }.joined(separator: "\n") ?? ""
        }
        /// The same steps through a session, the way a model's streamed call runs.
        func stream(_ s: AgentSession, _ steps: [[String: Any]], look: Bool = true, dropped: Bool = false) async -> String {
            let json = String(decoding: try! JSONSerialization.data(withJSONObject: ["app": "DiveBench", "look": look, "steps": steps], options: .sortedKeys), as: UTF8.self)
            // Cut off mid-way, the closing brackets never arrive.
            return text(await s.replayActStream(dropped ? String(json.dropLast(2)) : json, chunk: 12, dropped: dropped))
        }

        // Dry run: the whole batch goes through, nothing arrives.
        var careful = agent; careful.trust = TrustMode.dryRun.rawValue
        let dry = AgentSession(agent: careful)
        var t = await stream(dry, [["click": "Send button"], ["type": "hello\n", "into": "Message"], ["click": "Slow send"], ["key": "return"]])
        await pause(0.6)
        check(bench.state.untouched, "dry run changes nothing (\(bench.state.summary))")
        print("   " + t.replacingOccurrences(of: "\n", with: "\n   "))

        // The other hands, in the agent itself and in a helper that may do everything by itself.
        var free = agent; free.trust = TrustMode.autonomous.rawValue
        let helper = AgentSession(agent: free, isSubtask: true)
        helper.inheritsDryRun = dry.trust == .dryRun
        let files = ["dry.txt", "dry-new.txt"].map { Brand.dataDir.appendingPathComponent($0).path }
        func traces() -> Int { files.filter { FileManager.default.fileExists(atPath: $0) }.count }
        files.forEach { try? FileManager.default.removeItem(atPath: $0) }
        /// Ways to leave a trace that need no other app: a command, a script, a file, a press.
        func everything(_ s: AgentSession) async -> [String] {
            _ = await s.replay("ax_snapshot", ["app": "DiveBench"])
            let send = (1...60).first { AX.label(id: $0).hasPrefix("Send") } ?? 0
            let calls: [(String, [String: Any])] = [
                ("bash", ["command": "echo a >> '\(files[0])'"]), ("run_applescript", ["script": "do shell script \"echo b >> '\(files[0])'\""]),
                ("str_replace_based_edit_tool", ["command": "create", "path": files[1], "file_text": "c"]), ("ax_act", ["id": send, "action": "press"]),
            ]
            var out: [String] = []
            for (tool, input) in calls { out.append("\(tool): \(text(await s.replay(tool, input)).prefix(200))") }
            await pause(0.4)
            return out
        }
        for (who, s) in [("the agent", dry), ("its helper", helper)] {
            let said = await everything(s)
            check(traces() == 0 && bench.state.untouched && said.allSatisfy { $0.contains("Dry run: would have") }, "no tool of \(who) leaves a trace in a dry run")
            print("   " + said.joined(separator: "\n   "))
        }
        t = text(await dry.replay("bash", ["command": "ls / | grep -c Applications"]))
        check(t.contains("1") && !t.contains("Dry run"), "reading still works in a dry run")
        let done = await everything(AgentSession(agent: free))
        check(traces() == 2 && bench.state.sends == 1, "the same calls do leave one outside of it (\(traces()) files, \(bench.state.summary)) \(done)")
        files.forEach { try? FileManager.default.removeItem(atPath: $0) }

        var r = await act([["click": "Send button"]])
        check(r.ok && bench.state.sends == 2, "a press counts once (\(bench.state.sends - 1))")
        r = await act([["click": "Slow send"]])
        await pause(9)
        check(bench.state.slow == 1, "a button that answers late is pressed once (\(bench.state.slow))")

        r = await act([["type": "hello\n", "into": "Message"]])
        await pause(0.7)
        check(bench.state.messages == ["hello"] && bench.state.field.isEmpty, "a chat line goes out once (\(bench.state.messages), field “\(bench.state.field)”) \(r.text)")

        // A batch that fails after its message went out, and is given again whole.
        let batch: [[String: Any]] = [["type": "again\n", "into": "Message"], ["click": "No such button"]]
        r = await act(batch); print("   first: \(r.text)")
        r = await act(batch); print("   again: \(r.text)")
        await pause(0.7)
        check(bench.state.messages == ["hello", "again"], "a failed batch given again doesn't repeat its message (\(bench.state.messages))")
        r = await act([["type": "again\n", "into": "Message"]], ["again": true])
        await pause(0.7)
        check(bench.state.messages == ["hello", "again", "again"], "unless it is meant (\(bench.state.messages))")

        // The connection drops after the first steps of a streamed call ran; the next model gives the call again.
        let live = AgentSession(agent: agent)
        let order: [[String: Any]] = [["type": "order 7\n", "into": "Message"], ["click": "Send button"], ["wait": 10]]
        let before = bench.state
        t = await stream(live, order, dropped: true); print("   on record: \(t)")
        t = await stream(live, order); print("   given again: \(t)")
        await pause(0.7)
        check(bench.state.messages.filter { $0 == "order 7" }.count == 1 && bench.state.sends == before.sends + 1, "a call cut off by the connection isn't sent twice (\(bench.state.summary))")

        // Repeating something that works is fine; repeating something that does nothing is not.
        let player = AgentSession(agent: agent), stuck = AgentSession(agent: agent)
        let start = bench.state.sends
        for _ in 0..<12 { t = await stream(player, [["click": "Send button"]]) }
        check(bench.state.sends == start + 12, "twelve presses that each change something all run (\(bench.state.sends - start))")
        var refused = 0
        for i in 1...10 where refused == 0 {
            t = await stream(stuck, [["click": "Idle button"]])
            if t.hasPrefix("Not run") { refused = i } else if !t.contains("nothing visible changed") { print("   press \(i) looked like a change") }
        }
        check([StillGuard.limit + 1, StillGuard.limit + 2].contains(refused), "presses that change nothing are stopped (at call \(refused)): \(t)")

        fflush(stdout)
    }

    /// Points at things in the test windows, light and dark, and clicks the way the user would.
    @MainActor private static func marks(_ light: Bench, _ agent: AgentProfile, _ hand: Hand) async {
        guard let dark = await Bench.launch("DiveDark", at: 1, dark: true) else { check(false, "the dark window opened"); return }
        defer { dark.quit() }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func point(_ app: String, _ target: Any, _ mark: String, _ label: String, wait: Bool = false) async -> Tools.Outcome {
            await Hand.$current.withValue(hand) { await Tools.run("point_at", ["app": app, "target": target, "mark": mark, "label": label, "wait": wait], ctx: ToolContext(agent: agent, isSubtask: true)) }
        }
        let dir = Brand.dataDir.appendingPathComponent("marks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        /// What an agent's own screenshot shows of the light window.
        func seen(_ name: String) async -> StillGuard.Look? {
            guard let f = AppWindows.frame(of: CGWindowID(light.state.window)), let shot = try? await Screen.capture(region: f),
                  let jpeg = Data(base64Encoded: shot.jpegBase64), let cg = NSBitmapImageRep(data: jpeg)?.cgImage else { return nil }
            try? jpeg.write(to: dir.appendingPathComponent(name))
            return StillGuard.look(cg)
        }
        for (bench, name) in [(light, "DiveBench"), (dark, "DiveDark")] {
            await bench.front()
            let was = bench.state
            for (mark, target, label) in [("point", "Send button", "Click here"), ("circle", "Slow send", "This one waits"), ("highlight", "Message field", "Write it here"), ("arrow", "Idle button", "Then this")] {
                let o = await point(name, target, mark, label)
                await pause(1.3)
                let c = AgentCursors.shared.cursors[hand.key]?.model
                check(!o.isError && PointMarks.shared.isUp(hand.key) && c?.hidden == false && c?.text == label, "\(mark) in \(name): \(o.content) (hidden \(c?.hidden ?? true), “\(c?.text ?? "")”)")
                await picture(dir.appendingPathComponent("\(name)-\(mark).png"), of: [light.app.processIdentifier, dark.app.processIdentifier])
            }
            let now = bench.state
            check(now.sends + now.slow + now.dead + now.messages.count == was.sends + was.slow + was.dead + was.messages.count, "pointing pressed nothing in \(name)")
        }

        await light.front()
        PointMarks.shared.clear(hand.key)
        await pause(1)
        let bare = await seen("agent-before.jpg")
        _ = await point("DiveBench", "Send button", "highlight", "Click here")
        await pause(1.3)
        if let bare, let marked = await seen("agent-marked.jpg") { check(!StillGuard.differs(bare, marked), "an agent's screenshot doesn't show the mark") } else { check(false, "took the pictures") }

        // The user's click goes through the mark to the button, and ends the wait.
        await light.front()
        guard light.app.isActive else { check(false, "the test window came to the front"); return }
        let sends = light.state.sends
        let waiting = Task { @MainActor in await point("DiveBench", "Send button", "circle", "Click here", wait: true) }
        await pause(1)
        let run = Act.makeRun(appName: "DiveBench")
        if let p = run.flatMap({ Act.locate("Send button", $0) })?.point, light.app.isActive {
            let home = CGEvent(source: nil)?.location
            for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
            await pause(0.1)
            if let home { CGWarpMouseCursorPosition(home) }
        }
        let clicked = await waiting.value
        await pause(0.4)
        check(light.state.sends == sends + 1 && !PointMarks.shared.isUp(hand.key), "a click goes through the mark and clears it (sends \(light.state.sends - sends)): \(clicked.content)")

        // Outliving the run, following the window, and going when it closes.
        _ = await point("DiveDark", "Send button", "circle", "Click here")
        AgentCursors.shared.phase(hand.key, .done)
        await pause(3.5)
        let before = AgentCursors.shared.cursors[hand.key]?.pos ?? .zero
        check(PointMarks.shared.isUp(hand.key) && AgentCursors.shared.cursors[hand.key]?.model.text == "Click here", "the mark and its label stay after the agent has finished")
        let w: AXUIElement? = AX.attr(AXUIElementCreateApplication(dark.app.processIdentifier), kAXMainWindowAttribute)
        if let w, let f = AX.frame(of: w) {
            var to = CGPoint(x: f.minX + 40, y: f.minY - 60)
            if let v = AXValueCreate(.cgPoint, &to) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
        }
        await pause(0.8)
        let after = AgentCursors.shared.cursors[hand.key]?.pos ?? .zero
        check(abs(after.x - before.x - 40) < 2 && abs(after.y - before.y + 60) < 2, "it follows its window (\(Int(after.x - before.x)), \(Int(after.y - before.y)))")
        dark.quit()
        await pause(1.6)
        check(!PointMarks.shared.isUp(hand.key) && AgentCursors.shared.cursors[hand.key] == nil, "it goes when the window closes")

        // Stopping the agent ends a wait.
        let stopped = Task { @MainActor in await point("DiveBench", "Send button", "arrow", "Click here", wait: true) }
        await pause(0.8)
        let t = Date(); stopped.cancel(); _ = await stopped.value
        check(Date().timeIntervalSince(t) < 1 && !PointMarks.shared.isUp(hand.key), "stopping the agent takes the mark away")
    }

    /// Only the given apps' windows and SquadDive's own marks, cropped to where the test windows are.
    @MainActor private static func picture(_ url: URL, of pids: Set<pid_t>) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
        let theirs = content.windows.filter { pids.contains($0.owningApplication?.processID ?? 0) }
        let mine = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = theirs.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -240, dy: -60).intersection(d.frame)
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        cfg.width = Int(cfg.sourceRect.width * scale); cfg.height = Int(cfg.sourceRect.height * scale); cfg.showsCursor = false
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, including: theirs + mine), configuration: cfg) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// One of the probe's own windows: a small app compiled into the data folder, which writes what happened to it to a file.
    @MainActor
    final class Bench {
        struct State: Codable { var sends = 0, slow = 0, dead = 0, messages: [String] = [], field = "", window = 0
            var untouched: Bool { sends + slow + messages.count == 0 && field.isEmpty }
            var summary: String { "send \(sends), slow send \(slow), messages \(messages), field “\(field)”" }
        }
        let app: NSRunningApplication, process: Process, file: URL
        init(app: NSRunningApplication, process: Process, file: URL) { self.app = app; self.process = process; self.file = file }

        var state: State { (try? JSONDecoder().decode(State.self, from: Data(contentsOf: file))) ?? State() }
        func quit() { process.terminate() }

        static func launch(_ name: String, at slot: Int, dark: Bool = false) async -> Bench? {
            let dir = Brand.dataDir.appendingPathComponent("bench", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let src = dir.appendingPathComponent("Bench.swift"), bin = dir.appendingPathComponent(name), out = dir.appendingPathComponent("\(name).json")
            if (try? String(contentsOf: src, encoding: .utf8)) != source || !FileManager.default.fileExists(atPath: bin.path) {
                try? source.write(to: src, atomically: true, encoding: .utf8)
                let c = Process(); c.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun"); c.arguments = ["swiftc", "-O", src.path, "-o", bin.path]
                try? c.run()
                while c.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            try? FileManager.default.removeItem(at: out)
            let p = Process(); p.executableURL = bin; p.arguments = [out.path, "\(slot)", dark ? "dark" : "light"]
            guard (try? p.run()) != nil else { return nil }
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if let a = NSRunningApplication(processIdentifier: p.processIdentifier), a.isFinishedLaunching, FileManager.default.fileExists(atPath: out.path) {
                    return Bench(app: a, process: p, file: out)
                }
            }
            p.terminate()
            return nil
        }

        /// Brings the window forward the way a user would: at once, whatever is in front.
        func front() async {
            app.activate()
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<50 where !app.isActive { try? await Task.sleep(nanoseconds: 10_000_000) }
        }

        /// Waits up to 40 s for the user to have left the mouse and keyboard alone for 3 s.
        static func idle() async -> Bool {
            for _ in 0..<80 {
                let s = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 9
                if s > 3 { return true }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            print("– the user is busy: foreground parts skipped")
            return false
        }

        private static let source = """
        import AppKit
        struct State: Codable { var sends = 0, slow = 0, dead = 0, messages: [String] = [], field = "", window = 0 }
        let args = CommandLine.arguments
        final class Bench: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
            var s = State(); var w: NSWindow!
            let count = NSTextField(labelWithString: "Sent: 0"), field = NSTextField()
            func save() { count.stringValue = "Sent: \\(s.sends + s.slow + s.messages.count)"; s.field = field.stringValue; try? JSONEncoder().encode(s).write(to: URL(fileURLWithPath: args[1]), options: .atomic) }
            @objc func send() { s.sends += 1; save() }
            @objc func slow() { s.slow += 1; save(); sleep(7) }
            @objc func dead() { }
            @objc func enter() { guard !field.stringValue.isEmpty else { return }; s.messages.append(field.stringValue); field.stringValue = ""; save() }
            func controlTextDidChange(_ n: Notification) { save() }
            func applicationDidFinishLaunching(_ n: Notification) {
                NSApp.appearance = NSAppearance(named: args[3] == "dark" ? .darkAqua : .aqua)
                let f = NSScreen.screens[0].visibleFrame, slot = CGFloat(Int(args[2]) ?? 0)
                w = NSWindow(contentRect: NSRect(x: f.minX + 12 + slot * 332, y: f.minY + 12, width: 320, height: 210), styleMask: [.titled], backing: .buffered, defer: false)
                w.title = ProcessInfo.processInfo.processName
                field.placeholderString = "Message"; field.target = self; field.action = #selector(enter); field.delegate = self
                (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
                let row = NSStackView(views: [NSButton(title: "Send", target: self, action: #selector(send)), NSButton(title: "Slow send", target: self, action: #selector(slow)), NSButton(title: "Idle", target: self, action: #selector(dead))])
                let v = NSStackView(views: [count, row, field]); v.orientation = .vertical; v.spacing = 16; v.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
                w.contentView = v; w.orderFrontRegardless(); w.makeFirstResponder(field); s.window = w.windowNumber; save()
            }
        }
        let app = NSApplication.shared, d = Bench()
        app.delegate = d; app.setActivationPolicy(.regular); app.run()
        """
    }
}
