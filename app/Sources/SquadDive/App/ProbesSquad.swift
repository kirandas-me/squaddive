import AppKit
import SwiftUI

extension Probes {
    /// `--squad-voice-probe`: recorded sentences go through Live mode's own path (speech model, end of turn, everything after) and
    /// have to fill the group basket, drop agents on a folder, split one sentence between three of them, and reach the next
    /// agent with what the others were told. The stand-in model answers, so it is free; nothing is played and the microphone
    /// stays shut. SQUADDIVE_SQUAD_FRAMES=<folder> records SquadDive's panels and the sample window. It opens and closes one Finder window of its own.
    @MainActor static func squadVoice() async {
        NSApp.setActivationPolicy(.accessory)
        line("— The squad by voice (recorded speech, stand-in model on this Mac) —")
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        let model = StandInModel()
        guard await model.install(), !Settings.shared.speakReplies else { check(false, "every model call goes to the stand-in, and nothing is spoken"); return }
        defer { model.stop() }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let crew = Crew.shared, fm = FileManager.default
        crew.load(); for a in Crew.samples { crew.save(a) }; crew.load(); GroupChats.shared.load()
        guard let maya = crew.agent(named: "Maya"), let atlas = crew.agent(named: "Atlas"), let iris = crew.agent(named: "Iris") else { check(false, "the sample crew"); return }

        // A folder in a Finder window of its own.
        let root = URL(fileURLWithPath: "/Users/Shared/SquadDive voice probe", isDirectory: true)
        guard !fm.fileExists(atPath: root.path) else { check(false, "\(root.path) already exists; move it away first"); return }
        try? fm.createDirectory(at: root.appendingPathComponent("Invoices"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try? "March 1200\nApril 900\n".write(to: root.appendingPathComponent("Invoices/Spring.txt"), atomically: true, encoding: .utf8)
        try? "1 March\n".write(to: root.appendingPathComponent("Invoices.txt"), atomically: true, encoding: .utf8)
        if ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_MODES"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        let vf = NSScreen.main!.visibleFrame, top = NSScreen.main!.frame.maxY
        let win = CGRect(x: vf.midX - 300, y: top - vf.maxY + 120, width: 600, height: 320)
        let before = NSWorkspace.shared.frontmostApplication
        let made = ScriptRunner.run("""
        tell application "Finder"
          set w to make new Finder window to (POSIX file "\(root.path)" as alias)
          set bounds of w to {\(Int(win.minX)), \(Int(win.minY)), \(Int(win.maxX)), \(Int(win.maxY))}
          set current view of w to icon view
          return id of w
        end tell
        """, language: .appleScript)
        guard made.ok, let id = Int(made.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { check(false, "a Finder window for the sample folder (\(made.output))"); return }
        defer { _ = ScriptRunner.run("tell application \"Finder\" to close Finder window id \(id)", language: .appleScript); before?.activate() }
        // In front once the user's hands are off the keyboard and mouse.
        var inFront = false
        for _ in 0..<60 where !inFront {
            let idle = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 9
            if idle > 1.5 {
                _ = ScriptRunner.run("tell application \"Finder\"\nactivate\nset index of Finder window id \(id) to 1\nend tell", language: .appleScript)
                await wait(0.4)
                inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
            }
            if !inFront { await wait(0.5) }
        }
        guard inFront else { check(false, "the sample window is in front (the Mac was in use)"); return }
        WorldState.shared.testUserApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first

        // The dock and the drop box, wired as the app wires them. Showing them must not change the user's own setting.
        let hidden = UserDefaults.standard.object(forKey: "dock.hidden")
        let dock = DockController(), bubble = DropBubbleController()
        bubble.beside = { dock.frame }
        var dropped: (who: [String], target: DropTarget)?
        dock.onDrop = { a, t, p in dropped = ([a.id], t); bubble.open(agent: a, target: t, at: p) }
        dock.onGroupDrop = { m, t, p in dropped = (m.map(\.id), t); bubble.open(team: m, target: t, at: p) }
        SquadHands.shared.dock = dock; SquadHands.shared.bubble = bubble
        dock.show(); await wait(0.8)
        defer {
            for w in NSApp.windows { w.orderOut(nil) }
            if let hidden { UserDefaults.standard.set(hidden, forKey: "dock.hidden") } else { UserDefaults.standard.removeObject(forKey: "dock.hidden") }
        }
        // The probe's hand, in the window's empty part; the real pointer never moves.
        line("Finder shows \(await NamedTarget.finder().folders.count) folder(s)")
        // A macOS prompt that waits on the screen may cover part of it, and nobody is dropped on one of those.
        let spots = [CGPoint(x: win.maxX - 60, y: win.maxY - 60), CGPoint(x: win.maxX - 16, y: win.maxY - 60), CGPoint(x: win.maxX - 16, y: win.midY)]
        guard let onFolder = spots.first(where: { if case .finder = TargetDetector.hit(at: $0) { true } else { false } }) else { check(false, "the sample window can be seen (something covers it)"); return }
        let away = CGPoint(x: 4, y: top - 4)
        var hand = onFolder
        WorldState.shared.pointer = { hand }
        defer { WorldState.shared.pointer = { Input.cursor } }

        // Recordings, made with the Mac's own voice and never played.
        let sounds = fm.temporaryDirectory.appendingPathComponent("squad-voice-\(UUID().uuidString)")
        try? fm.createDirectory(at: sounds, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sounds) }
        func say(_ s: String, _ n: Int) -> URL {
            let u = sounds.appendingPathComponent("\(n).aiff"), p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", "Samantha", "-r", "175", "-o", u.path, s]
            try? p.run(); p.waitUntilExit()
            return u
        }
        let lines = ["Put Maya and Atlas in the basket.", "Drop them on this folder, please.", "Maya and Atlas, take the invoices folder and find the totals.",
                     "Maya, list the files in the folder. Iris, count the words in the report. Atlas, draw a chart of the sales.", "Iris, do the same for the other one.",
                     "Take Maya out of the basket."]
        let files = lines.enumerated().map { say($1, $0) }
        model.toolTurns = 1
        let live = LiveMode.shared
        setenv("SQUADDIVE_LIVE_FEED", files[0].path, 1)
        live.start()
        defer { live.stop() }
        for _ in 0..<600 where live.state != .listening { await wait(0.1) }
        guard live.state == .listening else { check(false, "Live mode listens (\(live.state))"); return }
        func settled(_ limit: Double = 12, _ done: () -> Bool) async -> Bool {
            let t0 = Date()
            while !done() { if Date().timeIntervalSince(t0) > limit { return false }; await wait(0.02) }
            return true
        }
        let area = win.union(CGRect(x: dock.frame.minX, y: top - dock.frame.maxY, width: dock.frame.width, height: dock.frame.height)).insetBy(dx: -60, dy: -40).intersection(CGRect(x: vf.minX, y: top - vf.maxY, width: vf.width, height: vf.height))
        let recorder = ProcessInfo.processInfo.environment["SQUADDIVE_SQUAD_FRAMES"].map { dir in Task { await record(area, finderTitle: root.lastPathComponent, to: URL(fileURLWithPath: dir)) } }
        defer { recorder?.cancel() }
        func same(_ a: String?, _ b: String) -> Bool { a.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == b }
        func ms() -> String { live.lastTiming.map { "heard “\($0.text)” · \($0.actMs.map { "\($0) ms from the end of speech" } ?? "no action")" } ?? "nothing heard" }
        func idle() async { _ = await settled(20) { crew.busySessions.isEmpty } }

        var ok = await settled(20) { dock.basket.map(\.id) == [maya.id, atlas.id] }
        check(ok, "“\(lines[0])” fills the basket"); line("  " + ms())
        check(model.requests.isEmpty, "no model was asked")
        await wait(1.2)

        // "This" is what the hand was on when they said it, though it leaves right after.
        let leave = Task { @MainActor in
            while !live.caption.lowercased().contains("this") { await wait(0.02) }
            await wait(0.12); hand = away
        }
        await live.feed(files[1]); leave.cancel()
        ok = await settled { dropped != nil }
        check(ok && Set(dropped?.who ?? []) == [maya.id, atlas.id] && same(dropped?.target.path, root.path), "“\(lines[1])” drops both on the folder the hand was on (\(dropped?.target.path ?? "nothing · \(SquadHands.shared.last) · under the hand: \(TargetDetector.hit(at: onFolder))"))")
        line("  " + ms())
        check(bubble.isOpen, "and asks what they should do there")
        check(model.requests.isEmpty, "still no model")
        hand = onFolder; bubble.close(); await wait(0.6)

        await live.feed(files[2])
        ok = await settled { GroupChats.shared.rooms.contains { $0.target?.context.contains(root.path + "/Invoices") == true } && Set(model.requests.map(\.agent)).isSuperset(of: ["Maya", "Atlas"]) }
        check(ok, "“\(lines[2])” starts both on \(GroupChats.shared.rooms.first?.target?.context ?? "nothing")"); line("  " + ms())
        await idle(); await wait(0.4); model.forget()

        await live.feed(files[3])
        ok = await settled { Set(model.requests.map(\.agent)).isSuperset(of: ["Maya", "Atlas", "Iris"]) }
        let starts = [maya, iris, atlas].compactMap { a in model.requests.first { $0.agent == a.name } }
        check(ok && !model.requests.contains { $0.agent == crew.chief.name }, "three parts, three agents, and the lead wasn't asked")
        if let a = starts.map(\.at).min(), let b = starts.map(\.at).max() { line(String(format: "  first requests %.0f ms apart · ", b.timeIntervalSince(a) * 1000) + ms()) }
        for (a, w) in [(maya, "files"), (iris, "words"), (atlas, "chart")] {
            let own = model.requests.first { $0.agent == a.name }?.user.components(separatedBy: "</context>").last ?? ""
            check(own.lowercased().contains(w), "\(a.name) got their own part")
        }
        await idle(); await wait(0.4); model.forget()

        await live.feed(files[4])
        ok = await settled { model.requests.contains { $0.agent == "Iris" } }
        let told = model.requests.first { $0.agent == "Iris" }?.user ?? ""
        check(ok && told.contains("<said_to_the_squad>") && told.lowercased().contains("list the files") && told.contains("Maya → Finished"), "“\(lines[4])” reaches Iris with what the others were asked and answered")
        line("  " + ms())
        await idle()

        await live.feed(files[0]); _ = await settled { dock.basket.count == 2 }; await wait(1)
        await live.feed(files[5])
        check(await settled { dock.basket.map(\.id) == [atlas.id] }, "“\(lines[5])” takes Maya out"); line("  " + ms())

        // The command bar takes the same words.
        CommandRouter.handle("empty the basket", explicitAgent: nil, viaVoice: false)
        check(dock.basket.isEmpty, "typed: “empty the basket”")
        dropped = nil
        CommandRouter.handle("drop Iris on the Invoices folder", explicitAgent: nil, viaVoice: false)
        check(await settled { same(dropped?.target.path, root.path + "/Invoices") } && dropped?.who == [iris.id], "typed: “drop Iris on the Invoices folder” (\(dropped?.target.path ?? SquadHands.shared.last))")
        bubble.close(); await wait(0.4)

        // Two things with that name: one question, and the answer finishes the job.
        dropped = nil
        CommandRouter.handle("drop Iris on Invoices", explicitAgent: nil, viaVoice: false)
        check(await settled { SquadHands.shared.last.hasPrefix("Which one") } && dropped == nil, "two of that name: “\(SquadHands.shared.last)”")
        CommandRouter.handle("the folder", explicitAgent: nil, viaVoice: false)
        check(await settled { same(dropped?.target.path, root.path + "/Invoices") }, "“the folder” settles it")
        bubble.close(); await wait(0.4)

        // A part that needs another's result waits for it and gets it.
        model.forget(); crew.sessions.forEach { if !$0.isBusy { $0.startNewConversation() } }
        CommandRouter.handle("Maya, list the files in the folder. Atlas, draw a chart from Maya's numbers.", explicitAgent: nil, viaVoice: false)
        check(await settled(20) { model.requests.contains { $0.agent == "Atlas" } }, "“… Atlas, draw a chart from Maya's numbers” starts Atlas")
        let first = model.requests.filter { $0.agent == "Maya" }.map(\.at).max(), second = model.requests.first { $0.agent == "Atlas" }
        check(first != nil && second != nil && second!.at > first! && second!.user.contains("Finished: Maya"), "after Maya, with Maya's result")
        await idle()

        // The lead's tool goes the same way.
        let ctx = crew.session(for: crew.chief).tools
        let a = await SquadHands.shared.run(["action": "group", "agents": ["Maya", "Iris"]], ctx: ctx)
        check(!a.isError && dock.basket.map(\.id) == [maya.id, iris.id], "the lead's tool fills the basket")
        let b = await SquadHands.shared.run(["action": "send", "target": root.path + "/Invoices", "request": "Count the invoices"], ctx: ctx)
        check(!b.isError && dock.basket.isEmpty && GroupChats.shared.rooms.contains { $0.memberIDs == [maya.id, iris.id] }, "and sends the basket to a folder (\(b.summary))")
        let c = await SquadHands.shared.run(["action": "send", "agents": ["Maya"], "target": "Nothing of this name 7Q"], ctx: ctx)
        check(c.isError, "but not to something that isn't there")
        await idle()
    }
}
