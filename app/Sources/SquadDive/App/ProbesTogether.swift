import AppKit
import ScreenCaptureKit

// MARK: - Four agents in four apps at the same moment

extension Probes {
    /// Four agents work in TextEdit, Numbers, Pages and Calculator at once, each in a new window of its own, and this measures how
    /// much of it really overlaps: two or more typing, two or more pointers on the move, and how long anything had to wait.
    /// SQUADDIVE_TOGETHER=live gives four real agents a request each instead of fixed steps (that costs model calls).
    /// SQUADDIVE_TOGETHER=beside gives TextEdit to the user, with key presses and a pointer of their own from a script, while three
    /// real agents work in the other apps.
    /// SQUADDIVE_TOGETHER=edges has nobody work there: the front only goes to the other apps and back, so that keys fall on the change.
    /// SQUADDIVE_TOGETHER=grid gives seven real agents a window each: two in a Chrome of their own, two in TextEdit, and one each in
    /// Numbers, Pages and Calculator.
    /// SQUADDIVE_FILM=<file.mp4> records those windows, the cursors and the dock, and nothing else on the screen.
    @MainActor static func together() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment, edges = env["SQUADDIVE_TOGETHER"] == "edges", beside = edges || env["SQUADDIVE_TOGETHER"] == "beside", grid = env["SQUADDIVE_TOGETHER"] == "grid", live = !edges && beside || grid || env["SQUADDIVE_TOGETHER"] == "live"
        line(edges ? "— The user types while the front changes as often as it can —" : beside ? "— The user and three real agents at the same moment —" : "— \(grid ? "Seven" : "Four") agents at the same moment (\(live ? "real agents" : "no model")) —")
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"] != nil else { check(false, "a scratch data folder is set"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func idle() -> Double { [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0 }
        for _ in 0..<60 where idle() < 15 { await wait(1) }
        guard idle() >= 15 else { check(false, "nobody is using the Mac"); return }
        let wasFront = NSWorkspace.shared.frontmostApplication

        // The stage: a new window in each app, side by side. What was open there already is left alone and out of the picture.
        struct Place { let name, bundle: String; let frame: CGRect; let open: URL? }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-together-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mail = folder.appendingPathComponent(beside ? "Letter to Sam.rtf" : "Email to Sam.rtf"), sheet = folder.appendingPathComponent("Office move.csv"), page = folder.appendingPathComponent("Welcome note.rtf")
        try? ((grid ? "What we need for the move" : "Item") + ",Quantity,Price\n" + String(repeating: ",,\n", count: 8)).write(to: sheet, atomically: true, encoding: .utf8)
        try? #"{\rtf1\ansi{\fonttbl\f0\fnil HelveticaNeue;}\f0\fs28 }"#.write(to: page, atomically: true, encoding: .utf8)
        try? (beside ? #"{\rtf1\ansi{\fonttbl\f0\fnil HelveticaNeue;}\f0\fs36 Letter\par }"# : grid ? #"{\rtf1\ansi{\fonttbl\f0\fnil HelveticaNeue;}\f0\fs30 To: Sam\par }"# : #"{\rtf1\ansi{\fonttbl\f0\fnil HelveticaNeue;}\f0\fs30 }"#).write(to: mail, atomically: true, encoding: .utf8)
        let list = folder.appendingPathComponent("Packing list.rtf")
        try? #"{\rtf1\ansi{\fonttbl\f0\fnil HelveticaNeue;}\f0\fs30 Packing list\par }"#.write(to: list, atomically: true, encoding: .utf8)
        let places = grid ? [
            Place(name: "Numbers", bundle: "com.apple.iWork.Numbers", frame: CGRect(x: 724, y: 44, width: 640, height: 500), open: sheet),
            Place(name: "TextEdit", bundle: "com.apple.TextEdit", frame: CGRect(x: 104, y: 556, width: 450, height: 490), open: mail),
            Place(name: "TextEdit 2", bundle: "com.apple.TextEdit", frame: CGRect(x: 566, y: 556, width: 380, height: 490), open: list),
            Place(name: "Pages", bundle: "com.apple.iWork.Pages", frame: CGRect(x: 958, y: 556, width: 700, height: 490), open: page),
            Place(name: "Calculator", bundle: "com.apple.calculator", frame: CGRect(x: 1674, y: 600, width: 230, height: 408), open: nil),
        ] : [
            Place(name: "TextEdit", bundle: "com.apple.TextEdit", frame: CGRect(x: 110, y: 60, width: 720, height: 555), open: mail),
            Place(name: "Numbers", bundle: "com.apple.iWork.Numbers", frame: CGRect(x: 850, y: 60, width: 960, height: 560), open: sheet),
            Place(name: "Pages", bundle: "com.apple.iWork.Pages", frame: CGRect(x: 110, y: 640, width: 1050, height: 408), open: page),
            Place(name: "Calculator", bundle: "com.apple.calculator", frame: CGRect(x: 1200, y: 640, width: 230, height: 408), open: nil),
        ]
        let ws = NSWorkspace.shared
        // Left behind by a run that was cut off.
        for p in places where p.open != nil {
            guard let a = UserApps.running(bundleID: p.bundle) else { continue }
            let name = p.open!.deletingPathExtension().lastPathComponent
            for w in AppWindows.list(pid: a.processIdentifier) where w.title.range(of: "^\(name)( \\d+)?(\\.rtf)?( — Edited)?$", options: .regularExpression) != nil { await shut(p.bundle, w.id) }
        }
        let ranBefore = Set(ws.runningApplications.compactMap(\.bundleIdentifier))
        guard !ranBefore.contains("com.apple.calculator") else { check(false, "Calculator is closed, so the user's isn't touched"); return }
        var old: [String: Set<CGWindowID>] = [:], windows: [String: CGWindowID] = [:]
        for p in places {
            old[p.name] = UserApps.running(bundleID: p.bundle).map { Set(AppWindows.list(pid: $0.processIdentifier).map(\.id)) } ?? []
            guard let app = ws.urlForApplication(withBundleIdentifier: p.bundle) else { check(false, "\(p.name) is installed"); return }
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            if let u = p.open { _ = try? await ws.open([u], withApplicationAt: app, configuration: cfg) } else { _ = try? await ws.openApplication(at: app, configuration: cfg) }
            // The new window, once it's there.
            for _ in 0..<80 where windows[p.name] == nil {
                await wait(0.15)
                guard let a = UserApps.running(bundleID: p.bundle) else { continue }
                let fresh = AppWindows.list(pid: a.processIdentifier).filter { $0.onScreen && !old[p.name]!.contains($0.id) }
                windows[p.name] = fresh.first?.id
            }
            guard let id = windows[p.name], let a = UserApps.running(bundleID: p.bundle), let el = AppWindows.element(id, pid: a.processIdentifier) else {
                line("   \(p.name): no new window (\(UserApps.running(bundleID: p.bundle).map { AppWindows.list(pid: $0.processIdentifier).filter(\.onScreen).count } ?? -1) on screen)"); continue
            }
            await wait(0.4)
            var o = p.frame.origin, s = p.frame.size
            for _ in 0..<2 {
                AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                if p.name != "Calculator" { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!) }
            }
        }
        let ready = places.filter { windows[$0.name] != nil }
        line("   on stage: \(ready.map(\.name).joined(separator: ", "))")

        // The squad.
        Extensions.importsClaudeSkills = false
        for (i, (n, c)) in ([("Maya", "#C39BFF"), ("Atlas", "#3BE0A6"), ("Iris", "#FF9B3D"), ("Juno", "#5CADFF")] + (grid ? [("Theo", "#FF6F91"), ("Nova", "#F2C94C"), ("Remy", "#2DD4D4")] : [])).dropFirst(beside ? 1 : 0).enumerated() {
            var a = AgentProfile(id: n.lowercased(), name: n, color: c, icon: "sparkles", role: "Helps with anything on this Mac.")
            a.isChief = i == 0; a.trust = TrustMode.autonomous.rawValue
            Crew.shared.save(a)
        }
        Crew.shared.load(); Takeover.shared.install()
        let dock = DockController()
        AgentCursors.shared.enabled = true
        AgentCursors.shared.homeOf = { [weak dock] in dock?.orbCenter($0) }
        dock.show()
        await wait(0.8)

        // Two of them in a browser that is theirs alone, each in a window of its own.
        var chrome: [CGWindowID] = []
        if grid {
            guard env["SQUADDIVE_BROWSER_PORT"] != nil else { check(false, "the browser is one of this check's own"); return }
            do { try await AgentBrowser.shared.ensureRunning(visible: true) } catch { check(false, "the agents' browser opened: \(error.localizedDescription)") }
            for (n, url, r) in [("Nova", "https://en.wikipedia.org/wiki/Main_Page", CGRect(x: 104, y: 44, width: 608, height: 500)), ("Remy", "https://www.openstreetmap.org/directions", CGRect(x: 1376, y: 44, width: 528, height: 500))] {
                guard let a = Crew.shared.agent(named: n) else { continue }
                await Hand.$current.withValue(Crew.shared.session(for: a).hand) {
                    _ = await AgentBrowser.shared.navigate(url)
                    guard let w = await AgentBrowser.shared.window(), let el = AppWindows.element(w.id, pid: w.pid) else { check(false, "\(n)'s browser window is there"); return }
                    var o = r.origin, s = r.size
                    for _ in 0..<2 {
                        AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                        AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
                    }
                    chrome.append(w.id)
                }
            }
            check(Set(chrome).count == 2, "two browser windows, one for each agent")
            await wait(1)
        }

        // The camera sees the new windows and what SquadDive draws.
        let camera = Camera(); camera.pointer = beside
        if let film = env["SQUADDIVE_FILM"] { await camera.start(to: URL(fileURLWithPath: film), bundles: ready.map(\.bundle), without: Set(old.values.flatMap { $0 }).subtracting(windows.values), only: Set(windows.values), also: Set(chrome)) }

        // What overlaps, sixty times a second; and from another thread, how long the app kept anything waiting.
        var both = 0.0, moved = 0.0, mixed = 0.0, typed = 0.0, busy = 0.0, last = Date(), at: [String: CGPoint] = [:], mostTyping = 0, mostMoving = 0, first: [String: Date] = [:]
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                let dt = Date().timeIntervalSince(last); last = Date()
                let writing = OwnHands.typing
                for k in writing where first[k] == nil { first[k] = last }
                let going = AgentCursors.shared.cursors.filter { k, c in !writing.contains(k) && at[k].map { hypot($0.x - c.pos.x, $0.y - c.pos.y) > 0.6 } ?? false }.count
                at = AgentCursors.shared.cursors.mapValues(\.pos)
                mostTyping = max(mostTyping, writing.count); mostMoving = max(mostMoving, going)
                if !writing.isEmpty { typed += dt }
                if writing.count > 1 { both += dt }
                if going > 1 { moved += dt }
                if going > 0, !writing.isEmpty { mixed += dt }
                if writing.count + going > 0 { busy += dt }
            }
        }
        let stall = Stall(); stall.start()
        let user = beside ? await typist(windows["TextEdit"]) : nil
        if beside, user == nil { check(false, "the user's window is in front") }
        let pointer = Input.cursor, t0 = Date()
        var said: [String] = []
        func scripted(_ agent: String, _ app: String, _ steps: [[String: Any]]) -> Task<Void, Never>? {
            guard windows[app] != nil, let a = Crew.shared.agent(named: agent) else { return nil }
            return Task { @MainActor in
                let s = Crew.shared.session(for: a); s.phase = .acting
                let o = await Front.$asked.withValue(t0) { await Hand.$current.withValue(s.hand) { await Tools.run("act", ["app": app, "look": false, "steps": steps], ctx: ToolContext(agent: a, isSubtask: false)) } }
                let t = o.content as? String ?? (o.content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
                said.append("\(agent) in \(app), \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(t.prefix(420))")
                if o.isError { check(false, "\(agent)'s steps ran") }
                s.phase = .done
            }
        }
        if live {
            let more = [("Theo", "TextEdit 2", "In the document Packing list that is open in TextEdit, below its heading, write about fourteen things to pack for moving a small office, one on each line."),
                        ("Nova", "", "Your own browser (browser=agent) shows Wikipedia. Find its article on standing desks by typing into the search box on the page, close any banner in the way, open its part on health, and tell me in two sentences whether they are worth it."),
                        ("Remy", "", "Your own browser (browser=agent) shows the directions form of OpenStreetMap. Type Union Station, Toronto as the start and Toronto Pearson Airport as the end into its two fields, get the route by car, and tell me how far it is and how long it takes.")]
            let asks = (grid ? more : []) + [("Maya", "TextEdit", "In the document Email to Sam that is open in TextEdit, write an email to Sam about our office move on Friday, with a subject line and about a hundred words. The movers come at nine, boxes and tape are in the kitchen, everyone labels their own things, and lunch is on us. Sign it from the office team."),
                        ("Atlas", "Numbers", "In the Office move sheet that is open in Numbers, list eight things we need for the office move, with a sensible quantity and price for each. The columns are there already."),
                        ("Iris", "Pages", "In the Welcome note document that is open in Pages, write a warm welcome note of about a hundred and twenty words for the first day in our new office."),
                        ("Juno", "Calculator", "In Calculator, by pressing its buttons, work out 12 desks at 340, then 18 chairs at 145, then 12 lamps at 38, each on its own, and then all three together. Tell me the four totals.")]
            let runs = asks.compactMap { ask -> AgentSession? in
                guard ask.1.isEmpty || windows[ask.1] != nil, !beside || ask.1 != "TextEdit", let a = Crew.shared.agent(named: ask.0) else { return nil }
                let s = Crew.shared.session(for: a); s.hudVisible = false
                s.run(ask.2); return s
            }
            await wait(1)
            for _ in 0..<900 where runs.contains(where: { [.thinking, .acting, .awaitingApproval].contains($0.phase) }) { await wait(0.2) }
            await user?.value
            for s in runs { said.append("\(s.agent.name): \(s.phase) \(String(format: "%.0f", Date().timeIntervalSince(t0))) s") }
        } else if edges {
            Takeover.shared.patience = 0.1
            var swaps = 0, i = 0
            while Typist.ended < t0, !Typist.now.lost {
                i += 1
                guard let a = UserApps.running(bundleID: [places[1], places[2]][i % 2].bundle) else { break }
                if await Front.borrow(a, { await wait(Double(i % 5) * 0.012) }) { swaps += 1 }
                await wait(0.02 + Double(i % 7) * 0.011)
            }
            Takeover.shared.patience = 1.2
            await user?.value
            let stray = windows["Pages"].flatMap { id in UserApps.running(bundleID: places[2].bundle).flatMap { AppWindows.element(id, pid: $0.processIdentifier) } }.flatMap { Typist.text(in: $0) } ?? "?"
            said.append("the front changed \(swaps) times; Pages reads “\(stray)”")
        } else {
            let jobs = [
                scripted("Maya", "TextEdit", [["type": "Subject: Office move on Friday\n\nHi Sam,\n\nThe movers come at nine on Friday. Boxes and tape are in the kitchen, so take what you need. Lunch is on us once the last desk is in.\n\nSee you there,\nMaya"]]),
                scripted("Atlas", "Numbers", [["click": CGPoint(x: 905, y: 270)], ["type": "Desks\t12\t340\nChairs\t18\t145\nLamps\t12\t38\nBoxes\t60\t2\n"], ["click": CGPoint(x: 962, y: 262)], ["wait": 200], ["click": CGPoint(x: 1000, y: 290)], ["wait": 200], ["click": CGPoint(x: 920, y: 300)]]),
                scripted("Iris", "Pages", [["type": "Welcome to the new office. The coffee is on, the windows open, and your desk is wherever you like it best. Take the morning to look around, find the garden behind the kitchen, and say hello to someone you have only ever met on a screen. We are glad you are here."]]),
                scripted("Juno", "Calculator", ["1", "2", "multiply", "3", "4", "0", "add", "1", "8", "multiply", "1", "4", "5", "equals"].map { ["click": $0] }),
            ]
            for j in jobs { await j?.value }
        }
        let took = Date().timeIntervalSince(t0)
        await wait(1.6)
        if !live, !edges, let id = windows["TextEdit"], let te = UserApps.running(bundleID: "com.apple.TextEdit"), let w = AppWindows.element(id, pid: te.processIdentifier) {
            // Text put into a field bit by bit: all of it arrives.
            func area(_ e: AXUIElement, _ d: Int = 0) -> AXUIElement? {
                if (AX.attr(e, kAXRoleAttribute) as String?) == kAXTextAreaRole { return e }
                return d > 5 ? nil : ((AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? []).lazy.compactMap { area($0, d + 1) }.first
            }
            if let a = area(w) {
                let words = "One more line: the garden behind the kitchen is open.\nSee you there."
                let ok = await OwnHands.write(words, into: a, pid: te.processIdentifier, hand: Crew.shared.agent(named: "Maya").map { Crew.shared.session(for: $0).hand })
                let now = (AX.attr(a, kAXValueAttribute) as String?) ?? ""
                check(ok && now.contains(words), "text put into a field bit by bit arrives whole")
            }
        }
        watcher.cancel(); stall.stop(); await camera.stop()
        if grid {
            await AgentBrowser.shared.shutdown()
        }
        if !edges { line("   an agent needed the front \(Front.times) times \(Front.last)") }

        for s in said { line("   " + s) }
        func s1(_ d: Double) -> String { String(format: "%.1f", d) }
        line("   \(s1(took)) s in all; somebody was typing for \(s1(typed)) s and hands were moving or typing for \(s1(busy)) s")
        // Beside the user one of them may well fill its sheet in one go, without a key.
        if !edges { check(beside || mostTyping >= 2 && both > 0.5, "two or more agents typed at the same moment, for \(s1(both)) s (up to \(mostTyping) at once)")
        check(mostMoving >= 2 || mixed > 0.5, "pointers moved at the same moment for \(s1(moved)) s (up to \(mostMoving) at once), and while others typed for \(s1(mixed)) s") }
        check(stall.worst < 0.25, "nothing in SquadDive waited longer than a blink (\(Int(stall.worst * 1000)) ms at worst, over 50 ms \(stall.long) times)")
        if !stall.times.isEmpty { line("   waits: " + stall.times.map { "\(Int($0.took * 1000)) ms at \(s1($0.at.timeIntervalSince(t0)))" }.joined(separator: ", ")) }
        if beside {
            let t = Typist.now
            check(!t.lost, "the user could go on typing to the end")
            check(t.strayed < 2, "the user's pointer only moved when they moved it (off by \(s1(t.strayed)) pt at most)")
            let doc = windows["TextEdit"].flatMap { id in UserApps.running(bundleID: "com.apple.TextEdit").flatMap { AppWindows.element(id, pid: $0.processIdentifier) } }
            let now = doc.flatMap { Typist.text(in: $0) } ?? ""
            check(now.hasSuffix(Typist.letter), "every key arrived, in order (\(now.count - Typist.heading) of \(Typist.letter.count) characters, \(t.lent) of them typed while an agent had the front, \(Int(KeyHold.shared.worst * 1000)) ms late at worst)")
            if now.hasSuffix(Typist.letter) == false { line("   it reads: \(now)") }
            if !edges { check(!first.isEmpty && first.values.allSatisfy { $0 < Typist.ended }, "\(first.count) of the agents wrote with keys, and all of them while the user was typing, not after") }
            Input.move(to: pointer)
        } else { check(hypot(Input.cursor.x - pointer.x, Input.cursor.y - pointer.y) < 2, "the user's own pointer never moved") }
        if let film = env["SQUADDIVE_FILM"] { line("   film: \(film) \(camera.problem ?? "")") }

        // The windows stay as they are when asked to, so somebody can look; otherwise only Calculator is closed.
        dock.panel.orderOut(nil)
        if env["SQUADDIVE_KEEP"] == nil {
            for p in ready where p.open != nil { await shut(p.bundle, windows[p.name]!) }
            UserApps.running(bundleID: "com.apple.calculator")?.terminate()
        }
        wasFront?.activate()
        await wait(0.5); fflush(stdout)
    }

    /// The user in the film: a letter typed at a steady pace into the app in front, and a hand on the mouse now and then.
    @MainActor enum Typist {
        struct State { var lost = false, strayed = 0.0, lent = 0 }
        static var now = State(), ended = Date.distantPast
        static let heading = "Letter\n".count
        static var letter = "Hi Sam,\n\nIt was good to see you last week. We walked through the new office again yesterday, and the light in the afternoon is even better than we remembered.\n\n"
            + "The big table goes by the south windows. Could you come by on Monday and help us hang the pictures? Bring your level, ours has gone missing again.\n\nSee you soon"
        static func text(in e: AXUIElement, _ depth: Int = 0) -> String? {
            if (AX.attr(e, kAXRoleAttribute) as String?) == kAXTextAreaRole { return AX.attr(e, kAXValueAttribute) as String? }
            return depth > 5 ? nil : ((AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? []).lazy.compactMap { text(in: $0, depth + 1) }.first
        }
    }

    /// Starts typing in that TextEdit window. It stops for good as soon as another app is in front for longer than an agent borrows it.
    @MainActor static func typist(_ window: CGWindowID?, letter: String? = nil) async -> Task<Void, Never>? {
        if let letter { Typist.letter = letter }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard let window, let app = UserApps.running(bundleID: "com.apple.TextEdit"), let w = AppWindows.element(window, pid: app.processIdentifier) else { return nil }
        let pid = app.processIdentifier
        func front() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        app.activate(); AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        for _ in 0..<40 where !front() { await wait(0.1) }
        await wait(0.4)
        // Only into the window that was made for it, never into something of the user's.
        let main: AXUIElement? = AX.attr(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
        guard front(), let main, CFEqual(main, w) else { return nil }
        Typist.now = .init()
        let source = CGEventSource(stateID: .hidSystemState)
        return Task { @MainActor in
            var spot = Input.cursor
            func glide(_ to: CGPoint) async {
                let from = spot
                for i in 1...26 {
                    let t = Double(i) / 26, e = t * t * (3 - 2 * t), p = CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e - sin(t * .pi) * 14)
                    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                    spot = p; await wait(0.016)
                }
            }
            defer { Typist.ended = Date() }
            let page = AppWindows.frame(of: window) ?? CGRect(x: 110, y: 60, width: 720, height: 555)
            await glide(CGPoint(x: page.minX + page.width * 0.72, y: page.minY + page.height * 0.5))
            // To the end of what is there.
            for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: 125, keyDown: down); e?.flags = .maskCommand; e?.post(tap: .cghidEventTap) }
            await wait(0.3)
            for (i, ch) in Typist.letter.enumerated() {
                var tries = 0
                while !front(), !Front.isLent, tries < 60 { tries += 1; await wait(0.05) }
                guard front() || Front.isLent else {
                    Typist.now.lost = true
                    line("   in front instead of the user's app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing")")
                    return
                }
                Typist.now.strayed = max(Typist.now.strayed, hypot(Input.cursor.x - spot.x, Input.cursor.y - spot.y))
                // Somebody is at the Mac: leave it to them.
                if Typist.now.strayed > 60 { Typist.now.lost = true; return }
                if Front.isLent { Typist.now.lent += 1 }
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: ch == "\n" ? 36 : 0, keyDown: down); e?.flags = []
                    if ch != "\n" { var u = Array(String(ch).utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u) }
                    e?.post(tap: .cghidEventTap)
                }
                if ch == "." || ch == "?" { await wait(0.25); await glide(CGPoint(x: page.minX + page.width * (0.6 + Double(i * 37 % 100) / 330), y: page.minY + page.height * (0.45 + Double(i * 53 % 100) / 230))); await wait(0.25) } else { await wait(ch == " " ? 0.1 : 0.075) }
            }
        }
    }

    /// Closes a window this check opened, and lets go of what was written in it.
    @MainActor static func shut(_ bundle: String, _ id: CGWindowID) async {
        guard let a = UserApps.running(bundleID: bundle), let w = AppWindows.element(id, pid: a.processIdentifier), let x: AXUIElement = AX.attr(w, kAXCloseButtonAttribute) else { return }
        _ = await AX.pressing(x)
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let w = AppWindows.element(id, pid: a.processIdentifier) else { return }
            func find(_ e: AXUIElement, _ depth: Int, _ inSheet: Bool) -> AXUIElement? {
                if depth > 8 { return nil }
                let role: String = AX.attr(e, kAXRoleAttribute) ?? "", t: String = AX.attr(e, kAXTitleAttribute) ?? ""
                if inSheet, role == "AXButton", ["Delete", "Don’t Save", "Don't Save"].contains(t) { return e }
                for k in (AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { if let f = find(k, depth + 1, inSheet || role == "AXSheet") { return f } }
                return nil
            }
            if let b = find(w, 0, false) { _ = await AX.pressing(b); return }
        }
    }

    /// Measures from outside the main thread how long that keeps things waiting.
    final class Stall: @unchecked Sendable {
        private(set) var worst = 0.0, long = 0
        private(set) var times: [(at: Date, took: Double)] = []
        private var on = true
        func start() {
            Thread.detachNewThread { [self] in
                while on {
                    let t = Date(), s = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { s.signal() }
                    s.wait()
                    let d = Date().timeIntervalSince(t)
                    worst = max(worst, d); if d > 0.05 { long += 1 }
                    if d > 0.05 { times.append((Date(), d)) }
                    usleep(8_000)
                }
            }
        }
        func stop() { on = false }
    }

    /// Films a few apps and SquadDive's own drawings, on a plain ground.
    @MainActor final class Camera: NSObject, SCStreamDelegate {
        private var stream: SCStream?, output: Any?
        /// The configuration doesn't keep it alive by itself.
        var ground = CGColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 1)
        var problem: String?
        /// Whether the Mac's own pointer is in the picture.
        var pointer = false
        func start(to url: URL, bundles: [String], without: Set<CGWindowID>, only: Set<CGWindowID>, also: Set<CGWindowID> = [], self own: Bool = true) async {
            guard #available(macOS 15.0, *) else { problem = "needs macOS 15"; return }
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
                let me = ProcessInfo.processInfo.processIdentifier
                let apps = c.applications.filter { own && $0.processID == me || bundles.contains($0.bundleIdentifier) }
                // Anything of these apps that was there before, or came along with the new window, stays out.
                // Only windows of an app that is filmed: for any other, an exception puts it into the picture.
                let filmed = Set(apps.map(\.processID))
                let out = c.windows.filter { w in filmed.contains(w.owningApplication?.processID ?? 0) && (w.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier && w.owningApplication?.processID != me || w.owningApplication.map { bundles.contains($0.bundleIdentifier) } ?? false && (without.contains(w.windowID) || !only.contains(w.windowID) && !(w.title ?? "").isEmpty)) }
                    // A window of an app that isn't filmed comes into the picture as an exception: that one, and no other of its app.
                    + c.windows.filter { also.contains($0.windowID) }
                if ProcessInfo.processInfo.environment["SQUADDIVE_CAMERA_LOG"] != nil {
                    print("films: \(apps.map { "\($0.bundleIdentifier) \($0.processID)" }), leaves out \(out.count) windows of \(Set(out.compactMap { $0.owningApplication?.processID }))")
                    for a in c.applications where a.bundleIdentifier.contains("squad") || a.bundleIdentifier.contains("agentos") { print("  there: \(a.bundleIdentifier) \(a.processID), windows \(c.windows.filter { $0.owningApplication?.processID == a.processID }.count)") }
                }
                let cfg = SCStreamConfiguration()
                cfg.width = d.width; cfg.height = d.height; cfg.showsCursor = pointer
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                cfg.backgroundColor = ground
                let s = SCStream(filter: SCContentFilter(display: d, including: apps, exceptingWindows: out), configuration: cfg, delegate: self)
                let r = SCRecordingOutputConfiguration(); r.outputURL = url; r.outputFileType = .mp4; r.videoCodecType = .h264
                try? FileManager.default.removeItem(at: url)
                let o = SCRecordingOutput(configuration: r, delegate: self)
                try s.addRecordingOutput(o)
                try await s.startCapture()
                stream = s; output = o
            } catch { problem = error.localizedDescription }
        }
        func stop() async {
            try? await stream?.stopCapture()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            stream = nil; output = nil
        }
    }
}

@available(macOS 15.0, *)
extension Probes.Camera: SCRecordingOutputDelegate {}
