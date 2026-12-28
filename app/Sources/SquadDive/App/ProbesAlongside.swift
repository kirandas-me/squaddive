import AppKit

// MARK: - The user works in one app while several agents work in others (no model calls)

extension Probes {
    /// Somebody types a letter in an app of their own while three agents open and use three other apps, with everything that
    /// could get in the way: apps that launch, a menu pick, a script that activates an app. Every key has to arrive, the
    /// pointer has to stay where they put it, and the agents' work has to come out right all the same.
    /// SQUADDIVE_CURSOR_FRAMES=<folder> saves pictures of these apps and nothing else.
    @MainActor static func alongside() async {
        NSApp.setActivationPolicy(.accessory)
        line("— You and your agents, at the same time (no model) —")
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func idle() -> Double { [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0 }
        for _ in 0..<60 where idle() < 20 { await wait(1) }
        guard idle() >= 20 else { check(false, "nobody is using the Mac"); return }
        let bundles = ["com.apple.calculator", "com.apple.Dictionary", "com.apple.FontBook"]
        let before = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        guard before.isDisjoint(with: bundles) else { check(false, "Calculator, Dictionary and Font Book are closed, so theirs aren't touched"); return }
        let wasFront = NSWorkspace.shared.frontmostApplication, home = Input.cursor
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-alongside-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // The user's app: another process, as theirs would be.
        let desk = Process(); desk.executableURL = Bundle.main.executableURL; desk.arguments = ["--typing-desk", folder.path]
        desk.standardOutput = FileHandle.nullDevice; desk.standardError = FileHandle.nullDevice
        guard (try? desk.run()) != nil else { check(false, "the user's app starts"); return }
        let deskPid = desk.processIdentifier
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        for _ in 0..<60 where front() != deskPid { await wait(0.1) }
        func done() {
            desk.terminate()
            for b in bundles { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == b }?.terminate() }
            Input.move(to: home); wasFront?.activate()
        }
        guard front() == deskPid else { check(false, "the user's app is in front"); done(); return }
        await wait(0.6)

        Takeover.shared.install()
        Crew.shared.load(); for a in Crew.samples { Crew.shared.save(a) }; Crew.shared.load()
        AgentCursors.shared.enabled = true
        let asked = Date()

        // The user, at a steady sixty words a minute with a breath after each sentence, and a hand on the mouse.
        let letter = "Dear Sam, thank you for the visit last week. We went through the plans again and like the second one best. "
            + "The windows on the south side could be a little wider. Could you send a new drawing before Friday? "
            + "We would also like to know what the oak floor costs, and whether the stairs can wait until spring. "
            + "The garden door sticks when it rains, so please have a look at that as well while you are here. "
            + "My sister asks if the shelves in the hall could go up to the ceiling, with a small ladder to reach the top ones. See you soon, and say hello to the team."
        let source = CGEventSource(stateID: .hidSystemState)
        var spot = CGPoint(x: 260, y: 300), moved: [CGFloat] = [], lost = false, touched = false, lentKeys = 0
        let user = Task { @MainActor in
            func put(_ p: CGPoint) { CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); spot = p }
            put(spot); await wait(0.3)
            for (i, ch) in letter.enumerated() {
                // Somebody took over, or the desk was lost: stop rather than type into another app.
                var tries = 0
                while front() != deskPid, !Front.isLent, tries < 60 { tries += 1; await wait(0.05) }
                guard front() == deskPid || Front.isLent else { lost = true; return }
                // Nothing here uses the real pointer, so when it has moved somebody is at the Mac: leave it to them.
                if hypot(Input.cursor.x - spot.x, Input.cursor.y - spot.y) > 2 { touched = true; return }
                if Front.isLent { lentKeys += 1 }
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    var u = Array(String(ch).utf16); e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
                    e?.post(tap: .cghidEventTap)
                }
                moved.append(hypot(Input.cursor.x - spot.x, Input.cursor.y - spot.y))
                if i % 40 == 39 { put(CGPoint(x: 240 + Double(i % 7) * 12, y: 290 + Double(i % 5) * 14)) }
                await wait(ch == "." || ch == "?" ? 1.0 : 0.1)
            }
        }
        await wait(2.2)

        let frames = ProcessInfo.processInfo.environment["SQUADDIVE_CURSOR_FRAMES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        var most = 0, inFront = 0, looks = 0
        let watcher = Task { @MainActor in
            var i = 0
            while !Task.isCancelled {
                most = max(most, AgentCursors.shared.cursors.count); looks += 1
                if front() == deskPid { inFront += 1 }
                if let frames { await frame(i, to: frames, bundles: bundles, also: [deskPid]) }
                i += 1; await wait(0.09)
            }
        }
        var said: [String] = []
        func work(_ name: String, _ calls: [(String, [String: Any])]) -> Task<Void, Never> {
            Task { @MainActor in
                guard let a = Crew.shared.agent(named: name) else { said.append("no \(name)"); return }
                let hand = Crew.shared.session(for: a).hand
                for (tool, input) in calls {
                    let o = await Front.$asked.withValue(asked) { await Hand.$current.withValue(hand) { await Tools.run(tool, input, ctx: ToolContext(agent: a, isSubtask: false)) } }
                    let t = o.content as? String ?? (o.content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
                    if o.isError { said.append("\(name) \(tool): \(t.prefix(220))") }
                    await wait(0.4)
                }
            }
        }
        let jobs = [
            work("Maya", [("open", ["target": "Calculator"]),
                          ("act", ["app": "Calculator", "look": false, "steps": [["key": "escape"], ["click": "1"], ["wait": 300], ["click": "2"], ["wait": 300], ["click": "multiply"], ["wait": 300], ["click": "4"], ["wait": 300], ["click": "equals"]] as [[String: Any]]]),
                          ("run_applescript", ["script": "tell application \"Calculator\" to activate"])]),
            work("Atlas", [("run_applescript", ["script": "tell application \"Dictionary\" to activate"]),
                           ("act", ["app": "Dictionary", "look": false, "steps": [["wait": 900], ["click": "Search"], ["key": "cmd+a"], ["type": "harbor"], ["wait": 600], ["key": "return"], ["wait": 600], ["scroll": "down"]] as [[String: Any]]]),
                           ("menu", ["app": "Dictionary", "path": ["Edit", "Select All"]])]),
            work("Iris", [("bash", ["command": "open -a 'Font Book'"]),
                          ("act", ["app": "Font Book", "look": false, "steps": [["wait": 1500], ["key": "cmd+f"], ["wait": 500], ["type": "Helvetica"], ["wait": 900]] as [[String: Any]]])]),
        ]
        for j in jobs { await j.value }
        // The worst moment: an agent has the front, and the user types on.
        let held = KeyHold.shared.count
        if let d = UserApps.running(bundleID: bundles[1]) {
            for _ in 0..<3 { await Front.borrow(d) { await wait(0.45) } }
        }
        let caught = KeyHold.shared.count - held
        // And the edges of it: the front goes back and forth quickly, and a key can fall right on the change.
        var swaps = 0
        for b in [bundles[0], bundles[2]] {
            guard let a = UserApps.running(bundleID: b) else { continue }
            for _ in 0..<30 where !user.isCancelled { if await Front.borrow(a, {}) { swaps += 1 }; await wait(0.03) }
        }
        let agentsDone = Date()
        await user.value
        let typedOn = Date().timeIntervalSince(agentsDone)
        await wait(0.8)
        watcher.cancel()

        if touched { line("Stopped: somebody is using the mouse. Nothing was typed after that; run it again when the Mac is free."); done(); return }
        for s in said { line("   " + s) }
        check(said.isEmpty, "every agent's steps ran")
        check(!lost, "the user could go on typing to the end")
        let got = (try? String(contentsOf: folder.appendingPathComponent("letter.txt"), encoding: .utf8)) ?? ""
        check(got == letter, "every key the user pressed arrived, in order (\(got.count) of \(letter.count)), over \(swaps) quick changes of the front")
        if got != letter { line("   it reads: \(got)") }
        if got != letter { line("   “\(got)”") }
        check(caught > 0, "keys pressed while an agent had the front were kept for the user's app (\(caught) key events)")
        line("   \(lentKeys) keys were pressed while another app had the front; \(KeyHold.shared.count) key events were held and passed on, \(Int(KeyHold.shared.worst * 1000)) ms late at worst")
        check((moved.max() ?? 9) < 2, "the user's pointer never moved by itself (at most \(String(format: "%.1f", moved.max() ?? 0)) pt)")
        check(front() == deskPid, "the user's app is in front at the end")
        line("   it was in front \(looks == 0 ? 0 : inFront * 100 / looks)% of the time, and the user typed for \(String(format: "%.0f", max(0, typedOn))) s after the agents were done")
        check(most == 3, "three agents had their cursors out at once (\(most))")
        func value(_ bundle: String, _ role: String) -> [String] {
            guard let a = UserApps.running(bundleID: bundle) else { return [] }
            var out: [String] = []
            func walk(_ e: AXUIElement, _ depth: Int) {
                if depth > 14 || out.count > 60 { return }
                if (AX.attr(e, kAXRoleAttribute) as String?) == role, let v: String = AX.attr(e, kAXValueAttribute) { out.append(v) }
                for k in (AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(k, depth + 1) }
            }
            for w in (AX.attr(AXUIElementCreateApplication(a.processIdentifier), kAXWindowsAttribute) as [AXUIElement]?) ?? [] { walk(w, 0) }
            return out
        }
        // Font Book keeps its search in the window's toolbar, which has more than one kind of field.
        let sums = value(bundles[0], "AXStaticText"), word = value(bundles[1], "AXTextField"), font = value(bundles[2], "AXTextField")
        check(sums.contains { $0.filter(\.isNumber) == "48" }, "Calculator shows 12 × 4 = 48 (\(sums.prefix(4)))")
        check(word.contains("harbor"), "Dictionary looked up “harbor” (\(word.prefix(3)))")
        check(font.contains("Helvetica"), "Font Book searched for “Helvetica” (\(font.prefix(3)))")
        done()
        await wait(0.5)
        fflush(stdout)
    }

    /// The app the user writes in, for the check above: a plain page that keeps what arrives in `letter.txt`.
    @MainActor static func typingDesk(_ folder: URL) {
        final class Keeper: NSObject, NSTextViewDelegate {
            let file: URL
            init(_ f: URL) { file = f }
            func textDidChange(_ n: Notification) { try? (n.object as? NSTextView)?.string.write(to: file, atomically: true, encoding: .utf8) }
        }
        let scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
        text.font = .systemFont(ofSize: 17); text.textContainerInset = NSSize(width: 26, height: 24)
        for off in [\NSTextView.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticSpellingCorrectionEnabled, \.isAutomaticTextReplacementEnabled, \.isAutomaticDashSubstitutionEnabled] { text[keyPath: off] = false }
        if #available(macOS 14.0, *) { text.inlinePredictionType = .no }
        let keeper = Keeper(folder.appendingPathComponent("letter.txt"))
        text.delegate = keeper
        let w = NSWindow(contentRect: NSRect(x: 120, y: 460, width: 560, height: 420), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Letter to Sam"; w.contentView = scroll; w.isReleasedWhenClosed = false
        objc_setAssociatedObject(w, "keeper", keeper, .OBJC_ASSOCIATION_RETAIN)
        DispatchQueue.main.async {
            w.makeKeyAndOrderFront(nil); w.makeFirstResponder(text)
            NSApp.activate(ignoringOtherApps: true)
        }
        objc_setAssociatedObject(NSApp!, "desk", w, .OBJC_ASSOCIATION_RETAIN)
    }
}
