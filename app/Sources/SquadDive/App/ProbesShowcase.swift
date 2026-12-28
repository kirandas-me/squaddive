import AppKit
import ScreenCaptureKit

// MARK: - The README's films

extension Probes {
    /// What a film shows, read from a JSON file, so a scene can be changed without a build.
    struct Showcase: Decodable {
        struct Member: Decodable { let name, color: String; let role: String?; let tools: [String]? }
        /// A window on the stage: a document in an app, or a page in the agents' own browser for the agent named.
        struct Window: Decodable { let name: String; let bundle, file, url, agent: String?; let frame: [Double]; let menu: [[String]]? }
        /// A recording that is said to Live mode, so many seconds in.
        struct Line: Decodable { let wav: String; let at: Double }
        /// What somebody at the Mac types meanwhile, into the window named.
        struct Person: Decodable { let window, text: String; let at: Double }
        let agents: [Member], windows: [Window], say: [Line]
        let person: Person?
        let settle, limit: Double
        let ground: [Double]?
    }

    /// `--showcase-probe` with SQUADDIVE_SCENE=<scene.json> and SQUADDIVE_FILM=<file.mp4>: puts a few windows side by side, says a
    /// recorded request to Live mode, and films real agents doing it. Needs a scratch SQUADDIVE_DATA_DIR and a SQUADDIVE_BROWSER_PORT
    /// of its own. It costs model calls. Windows that were open before stay as they are and out of the picture.
    @MainActor static func showcase() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"] != nil, env["SQUADDIVE_BROWSER_PORT"] != nil else { check(false, "a scratch data folder and a browser port are set"); return }
        guard let path = env["SQUADDIVE_SCENE"], let data = FileManager.default.contents(atPath: path) else { check(false, "a scene is given"); return }
        let scene: Showcase
        do { scene = try JSONDecoder().decode(Showcase.self, from: data) } catch { check(false, "the scene can be read: \(error)"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9)) }
        func idle() -> Double { [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0 }
        for _ in 0..<60 where idle() < 15 { await wait(1) }
        guard idle() >= 15 else { check(false, "nobody is using the Mac"); return }
        let ws = NSWorkspace.shared, wasFront = ws.frontmostApplication
        // Nothing is played, and nothing here is kept as a setting.
        UserDefaults.standard.setVolatileDomain(["speakReplies": false, "dock.edge": "right", "dock.vertical": true, "dock.hidden": false], forName: UserDefaults.argumentDomain)
        Settings.shared.speakReplies = false

        Extensions.importsClaudeSkills = false
        for (i, m) in scene.agents.enumerated() {
            var a = AgentProfile(id: m.name.lowercased(), name: m.name, color: m.color, icon: "sparkles", role: m.role ?? "Helps with anything on this Mac.")
            a.isChief = i == 0; a.trust = TrustMode.autonomous.rawValue; a.tools = m.tools
            Crew.shared.save(a)
        }
        Crew.shared.load(); GroupChats.shared.load(); Takeover.shared.install()

        // The stage: a drawn landscape over whatever is on the screen, and the windows on it.
        let backdrop = UIDemo.showBackdrop(); backdrop.level = .normal; backdrop.orderFrontRegardless()
        defer { backdrop.close() }
        await wait(0.3)
        func put(_ el: AXUIElement, _ f: [Double]) {
            var o = CGPoint(x: f[0], y: f[1]), s = CGSize(width: f[2], height: f[3])
            for _ in 0..<2 {
                AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
            }
        }
        var old = Set<CGWindowID>(), windows: [String: (id: CGWindowID, bundle: String)] = [:], chrome: [CGWindowID] = []
        defer { wasFront?.activate() }
        for w in scene.windows {
            if let url = w.url {
                guard let a = Crew.shared.agent(named: w.agent ?? "") else { check(false, "\(w.name) belongs to an agent"); return }
                do { try await AgentBrowser.shared.ensureRunning(visible: true) } catch { check(false, "the agents' browser opened: \(error.localizedDescription)"); return }
                await Hand.$current.withValue(Crew.shared.session(for: a).hand) {
                    _ = await AgentBrowser.shared.navigate(url)
                    if let b = await AgentBrowser.shared.window(), let el = AppWindows.element(b.id, pid: b.pid) { put(el, w.frame); chrome.append(b.id)
                        // The page has the keyboard, not the address bar.
                        func page(_ e: AXUIElement, _ d: Int) -> AXUIElement? {
                            if (AX.attr(e, kAXRoleAttribute) as String?) == "AXWebArea" { return e }
                            return d > 12 ? nil : ((AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? []).lazy.compactMap { page($0, d + 1) }.first
                        }
                        await wait(1)
                        if let p = page(el, 0) { AXUIElementSetAttributeValue(p, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
                    } else { check(false, "\(a.name)'s browser window is there") }
                }
                continue
            }
            guard let bundle = w.bundle, let file = w.file, let app = ws.urlForApplication(withBundleIdentifier: bundle) else { check(false, "\(w.name) has an app and a file"); return }
            let before = UserApps.running(bundleID: bundle).map { Set(AppWindows.list(pid: $0.processIdentifier).map(\.id)) } ?? []
            old.formUnion(before)
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            _ = try? await ws.open([URL(fileURLWithPath: file)], withApplicationAt: app, configuration: cfg)
            for _ in 0..<80 where windows[w.name] == nil {
                await wait(0.15)
                guard let a = UserApps.running(bundleID: bundle) else { continue }
                windows[w.name] = AppWindows.list(pid: a.processIdentifier).first { $0.onScreen && !before.contains($0.id) }.map { ($0.id, bundle) }
            }
            guard let id = windows[w.name]?.id, let a = UserApps.running(bundleID: bundle), let el = AppWindows.element(id, pid: a.processIdentifier) else { check(false, "\(w.name) opened"); continue }
            await wait(0.5)
            for m in w.menu ?? [] { let r = await AX.pickMenu(appQuery: a.localizedName, path: m); if !r.hasPrefix("OK") { line("   \(w.name), \(m.joined(separator: " › ")): \(r.prefix(200))") }; await wait(0.4) }
            put(el, w.frame)
        }
        guard windows.count + chrome.count == scene.windows.count else { return }

        let dock = DockController(), hud = HUDController()
        AgentCursors.shared.enabled = true
        AgentCursors.shared.homeOf = { [weak dock] in dock?.orbCenter($0) }
        Pour.shared.spout = { [weak dock] in dock?.spout($0) }
        Pour.shared.dockWindow = { [weak dock] in dock?.panel.windowNumber }
        dock.show()
        await wait(scene.settle)

        let live = LiveMode.shared
        if let first = scene.say.first {
            // A recording instead of the microphone, which stays shut.
            setenv("SQUADDIVE_LIVE_FEED", "/dev/null", 1)
            live.start()
            for _ in 0..<600 where live.state != .listening { await wait(0.1) }
            guard live.state == .listening, FileManager.default.fileExists(atPath: first.wav) else { check(false, "Live mode listens (\(live.state))"); return }
        }
        let camera = Camera(); camera.pointer = scene.person != nil
        if let g = scene.ground { camera.ground = CGColor(red: g[0], green: g[1], blue: g[2], alpha: 1) }
        if let film = env["SQUADDIVE_FILM"] {
            await camera.start(to: URL(fileURLWithPath: film), bundles: Array(Set(windows.values.map(\.bundle))), without: old.subtracting(windows.values.map(\.id)), only: Set(windows.values.map(\.id)), also: Set(chrome))
        }
        let t0 = Date(), pointer = Input.cursor
        func now() -> Double { Date().timeIntervalSince(t0) }
        var both = 0.0, last = Date(), most = 0, place: [String: CGPoint] = [:]
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                await wait(0.016)
                let dt = Date().timeIntervalSince(last); last = Date()
                let writing = OwnHands.typing
                let going = AgentCursors.shared.cursors.filter { k, c in !writing.contains(k) && place[k].map { hypot($0.x - c.pos.x, $0.y - c.pos.y) > 0.6 } ?? false }.count
                place = AgentCursors.shared.cursors.mapValues(\.pos)
                most = max(most, writing.count + going)
                if writing.count + going > 1 { both += dt }
            }
        }
        var phases: [UUID: String] = [:]
        let log = Task { @MainActor in
            while !Task.isCancelled {
                await wait(0.1)
                for s in Crew.shared.sessions {
                    let p = "\(s.phase) \(s.steps.last.map { $0.title } ?? "")"
                    if phases[s.id] != p { phases[s.id] = p; line(String(format: "%6.1f  %@: %@", now(), s.agent.name, String(p.prefix(170)))) }
                }
            }
        }
        var person: Task<Void, Never>?
        if let p = scene.person, let w = windows[p.window] {
            person = Task { @MainActor in
                await wait(p.at - now())
                if let t = await typist(w.id, letter: p.text) { await t.value } else { check(false, "the user's window is in front") }
            }
        }
        for l in scene.say { await wait(l.at - now()); line(String(format: "%6.1f  said: %@", now(), URL(fileURLWithPath: l.wav).lastPathComponent)); await live.feed(URL(fileURLWithPath: l.wav)) }
        await wait(4)
        func busy() -> Bool { !Crew.shared.busySessions.isEmpty || !Waiters.shared.active.isEmpty }
        while busy(), now() < scene.limit { await wait(0.2) }
        await person?.value
        await wait(2.5)
        line(String(format: "   %.1f s; two or more hands at work for %.1f s, up to %d at once", now(), both, most))
        if scene.person == nil { check(hypot(Input.cursor.x - pointer.x, Input.cursor.y - pointer.y) < 2, "the user's own pointer never moved") } else { check(!Typist.now.lost, "the user could go on typing to the end") }
        for s in Crew.shared.sessions where !s.finalText.isEmpty { line("   \(s.agent.name): \(s.finalText.replacingOccurrences(of: "\n", with: " ").prefix(500))") }
        watcher.cancel(); log.cancel()
        await camera.stop()
        if let p = camera.problem { line("   film: \(p)") }
        live.stop(); Crew.shared.busySessions.forEach { $0.cancel() }
        dock.panel.orderOut(nil); _ = hud
        if env["SQUADDIVE_KEEP"] == nil {
            for w in windows.values { await shut(w.bundle, w.id) }
            await AgentBrowser.shared.shutdown()
        }
        fflush(stdout)
    }
}
