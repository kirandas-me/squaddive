import AppKit
import ApplicationServices

extension Probes {
    /// `SquadDive --this-run` with SQUADDIVE_SHOTS=<folder>, a scratch SQUADDIVE_DATA_DIR and a free SQUADDIVE_BROWSER_PORT: an agent
    /// is told to do something to "these", with the pointer on a live web page (SQUADDIVE_THIS_PAGE) in a Chrome that is the run's
    /// own. The sentence (SQUADDIVE_THIS_SAY) goes the way spoken words go, and a real model does the work, billed to your key.
    /// Pictures of the page before and after are saved, and what "these" was and what the agent said are printed.
    @MainActor static func thisRun() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"]?.isEmpty == false, env["SQUADDIVE_BROWSER_PORT"] != nil, let shots = env["SQUADDIVE_SHOTS"] else {
            check(false, "a scratch SQUADDIVE_DATA_DIR, a SQUADDIVE_BROWSER_PORT and SQUADDIVE_SHOTS are set"); return
        }
        let page = env["SQUADDIVE_THIS_PAGE"] ?? "https://www.google.com/travel/flights?q=Flights%20from%20Toronto%20to%20San%20Francisco%20on%202027-01-11%20through%202027-01-15&hl=en&gl=ca&curr=CAD"
        let say = env["SQUADDIVE_THIS_SAY"] ?? "Atlas, filter these to nonstop"
        // The page's own size, as the site draws it.
        let want = CGSize(width: 740, height: 813)
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done() { if Date() > end { return false }; await wait(0.2) }
            return true
        }

        Crew.shared.load()
        if Crew.shared.agents.isEmpty { for n in ["Maya", "Atlas", "Iris"] { var a = Crew.shared.add(n); a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }; Crew.shared.load() }
        guard let name = say.split(separator: ",").first.map(String.init), let agent = Crew.shared.agent(named: name.lowercased()) else { check(false, "the sentence starts with an agent's name"); return }
        Extensions.importsClaudeSkills = false; Extensions.shared.reload()
        GroupChats.shared.load(); UndoJournal.shared.start()
        let hud = HUDController(); defer { _ = hud }
        let hand = Crew.shared.session(for: agent).hand
        try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)

        do { try await AgentBrowser.shared.ensureRunning(visible: true) } catch { check(false, "the run's browser opened: \(error.localizedDescription)"); return }
        func js(_ code: String) async -> String { await Hand.$current.withValue(hand) { await AgentBrowser.shared.js(code).0 } }
        func shoot(_ name: String) async {
            let data = await Hand.$current.withValue(hand) { await AgentBrowser.shared.screenshot(fullPage: false).0 }
            guard let data, let bytes = Data(base64Encoded: data) else { line("(no picture for \(name))"); return }
            try? bytes.write(to: URL(fileURLWithPath: shots).appendingPathComponent(name + ".jpg"))
            line("    saved \(name).jpg, \(bytes.count / 1024) KB")
        }
        var frame = CGRect(x: 96, y: 84, width: want.width, height: want.height + 90)
        var win: (pid: pid_t, id: CGWindowID)?
        await Hand.$current.withValue(hand) {
            _ = await AgentBrowser.shared.navigate(page)
            if let w = await AgentBrowser.shared.window() { win = (w.pid, w.id) }
        }
        guard let win, let el = AppWindows.element(win.id, pid: win.pid) else { check(false, "the page's window is there"); await AgentBrowser.shared.shutdown(); return }
        // The window is sized until the page inside is the size wanted.
        for _ in 0..<3 {
            var o = frame.origin, s = frame.size
            AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
            AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
            await wait(0.8)
            let inner = await js("return window.innerWidth + 'x' + window.innerHeight").split(separator: "x").compactMap { Double($0) }
            guard inner.count == 2 else { break }
            if inner[0] == want.width, inner[1] == want.height { break }
            frame.size.width += want.width - inner[0]; frame.size.height += want.height - inner[1]
        }
        // In front, as the page you are looking at is.
        let before = NSWorkspace.shared.frontmostApplication
        defer { before?.activate() }
        // The page must be what is under the pointer, or the words would be about some other window.
        let spot = CGPoint(x: frame.midX, y: frame.midY + 60)
        func onTop() -> Bool {
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let under = all.first { w in
                guard (w[kCGWindowLayer as String] as? Int) == 0, let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(spot)
            }
            return (under?[kCGWindowOwnerPID as String] as? pid_t) == win.pid
        }
        for _ in 0..<6 where !onTop() {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(win.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            NSRunningApplication(processIdentifier: win.pid)?.activate(options: [.activateAllWindows])
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
            await wait(1.2)
        }
        guard onTop() else { check(false, "the page is the window under the pointer"); await AgentBrowser.shared.shutdown(); return }
        await wait(5)
        line("    the page is \(await js("return window.innerWidth + 'x' + window.innerHeight + ' @' + window.devicePixelRatio")): \(await js("return document.title"))")
        await shoot("before")
        if let scheme = env["SQUADDIVE_THIS_LOOK"] {
            // Only a picture of the page, in light or dark. Nothing is asked of an agent.
            await Hand.$current.withValue(hand) { await AgentBrowser.shared.showColours(scheme) }
            await wait(2.5); await shoot(scheme)
            await AgentBrowser.shared.shutdown(); return
        }

        // The pointer is on the page as the words come.
        let p = spot
        WorldState.shared.pointer = { p }
        defer { WorldState.shared.pointer = { Input.cursor } }
        let moment = Task { await WorldState.shared.moment(for: say, pointer: p) }
        let m = await moment.value
        if case .one(let t)? = m.pointed { line("    \(PointedAt.line(say, t))  [\(t.kind.rawValue) \(t.url ?? "")]") } else { line("    “these” was not found: \(String(describing: m.pointed))") }
        let t0 = Date()
        CommandRouter.handle(say, explicitAgent: nil, viaVoice: true, moment: moment)
        check(await until(20) { !Crew.shared.busySessions.isEmpty }, "the sentence went to \(Crew.shared.busySessions.map(\.agent.name).joined(separator: ", "))")
        let ended = await until(240) { Crew.shared.busySessions.isEmpty }
        check(ended, "\(agent.name) finished in \(Int(Date().timeIntervalSince(t0))) s")
        line("    \(agent.name): \(Crew.shared.session(for: agent).finalText.replacingOccurrences(of: "\n", with: " ").prefix(500))")
        await wait(2.5)
        line("    the page is now: \(await js("return document.title + ' | scrollY ' + window.scrollY"))")
        await shoot("after")
        _ = await js("window.scrollTo(0, 0); return 1"); await wait(1)
        await shoot("after-top")
        await AgentBrowser.shared.shutdown()
    }
}
