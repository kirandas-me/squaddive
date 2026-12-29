import AppKit
import PDFKit
import ScreenCaptureKit
import SwiftUI

/// `SquadDive --demo-ui`: puts each surface on screen in each state with sample data and saves crisp PNGs of just those
/// panels to ~/.squaddive/ui-shots/. Used to review the visual design without driving the UI by hand.
@MainActor
enum UIDemo {
    /// `--demo-dash`: the dashboard, the access map, the memory graph and the teach panel, from the real app state.
    static func dash() async {
        Spend.shared.samplesOnly = true
        let dir = Brand.dataDir.appendingPathComponent("ui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.shared.reload(); Crew.shared.load(); Dashboard.shared.load(); Routines.shared.load(); UndoJournal.shared.start(); MemoryStore.shared.start()
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func winShot(_ n: Int?, _ name: String) async {
            guard let n else { print("no window for \(name)"); return }
            do { try await captureWindow(n, to: dir.appendingPathComponent(name)) } catch { print("capture \(name) failed: \(error.localizedDescription)") }
            fflush(stdout)
        }
        let chat = ChatWindowController.shared
        chat.go(.dashboard); await wait(3.0)
        await winShot(chat.windowNumber, "30-dashboard.png")
        chat.go(.dashboard); await wait(1.0)
        scrollMain(to: 1.0); await wait(1.2)
        await winShot(chat.windowNumber, "39-dashboard-bottom.png")
        chat.go(.settings, settingsTab: .permissions); await wait(2.5)
        await winShot(chat.windowNumber, "31-access.png")
        chat.go(.memory); await wait(6.0)
        await winShot(chat.windowNumber, "32-memory-graph.png")
        chat.close()
        let t = Teach.shared
        t.preview(.watching); await wait(1.0)
        await winShot(t.panelWindowNumber, "33-teach-watching.png")
        t.preview(.saved(routineID: "x", name: "File weekly receipts", steps: 9, inputs: 1)); await wait(0.8)
        await winShot(t.panelWindowNumber, "35-teach-saved.png")
        t.hide()
    }

    /// Scrolls the tallest scroll view in the main window to a fraction of its height (for screenshots).
    @MainActor static func scrollMain(to fraction: Double) {
        guard let root = ChatWindowController.shared.windowNumber.flatMap({ NSApp.window(withWindowNumber: $0) })?.contentView else { return }
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, let d = s.documentView, d.frame.height > (best?.documentView?.frame.height ?? 0), s.frame.width > 600 { best = s }
            v.subviews.forEach(walk)
        }
        walk(root)
        guard let s = best, let d = s.documentView else { return }
        let maxY = max(0, d.frame.height - s.contentView.bounds.height)
        let y = d.isFlipped ? maxY * fraction : maxY * (1 - fraction)
        s.contentView.scroll(to: NSPoint(x: 0, y: y)); s.reflectScrolledClipView(s.contentView)
    }

    /// Every main-window page and the floating panels, once in light and once in dark (`--demo-theme`).
    static func themes() async {
        Spend.shared.samplesOnly = true
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/theme", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.shared.reload(); Crew.shared.load(); Routines.shared.load(); UndoJournal.shared.start(); MemoryStore.shared.start()
        let crew = Crew.shared
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func winShot(_ n: Int?, _ name: String) async {
            guard let n else { print("no window for \(name)"); return }
            do { try await captureWindow(n, to: dir.appendingPathComponent(name)) } catch { print("capture \(name) failed: \(error.localizedDescription)") }
        }
        func shot(_ rect: NSRect, _ name: String) async {
            do { try await capture(rect, to: dir.appendingPathComponent(name)) } catch { print("capture \(name) failed: \(error.localizedDescription)") }
        }
        let chat = ChatWindowController.shared
        let bar = CommandBarController()
        let hud = HUDController()
        let dock = DockController()
        let now = Date()
        var t1 = TaskItem(title: "Tidy Downloads into folders by type", notes: "Move files into Images/, PDFs/, Archives/. Don't delete anything.", agentID: "maya"); t1.runAt = now.addingTimeInterval(86_400); t1.nextRun = t1.runAt; t1.status = .scheduled
        var t2 = TaskItem(title: "Call the dentist"); t2.status = .inbox
        var t3 = TaskItem(title: "Draft Q4 investor update", notes: "Keep it under 300 words.", agentID: "friday", priority: .high); t3.status = .running
        var t4 = TaskItem(title: "Email Jake the renewal summary", agentID: "iris"); t4.status = .needsYou
        var t5 = TaskItem(title: "Report installed git version", agentID: "atlas"); t5.status = .done; t5.lastResult = "Git 2.50.1 at /usr/bin/git."
        var t6 = TaskItem(title: "Rename screenshots by date", agentID: "maya"); t6.status = .todo
        TaskBoard.shared.loadDemo([t1, t2, t3, t4, t5, t6])
        for mode in ["light", "dark"] {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            await wait(0.8)
            for (name, place) in Self.places {
                chat.go(place); await wait(name == "memory" ? 5 : 1.6)
                await winShot(chat.windowNumber, "\(mode)-\(name).png")
            }
            // A real conversation (read-only) so bubbles, markdown and tool steps show up.
            if let m = ConversationStore.shared.list(crew.chief.id).first(where: { $0.title.lowercased().contains("briefing") }) ?? ConversationStore.shared.list(crew.chief.id).first {
                chat.show(agent: crew.chief, conversation: m.id); chat.go(.chat); await wait(2.0)
                await winShot(chat.windowNumber, "\(mode)-chat.png")
            }

            bar.show(target: crew.chief); bar.text = "Summarize my unread email"; await wait(1.0)
            await shot(bar.frame, "\(mode)-panel-commandbar.png")
            bar.hide()

            dock.snap(to: .right); dock.show(); await wait(1.2)
            await shot(dock.frame, "\(mode)-panel-dock.png")
            dock.hide()

            // The HUD skips the agent whose chat is focused, so step off the chief's chat first.
            chat.go(.dashboard); await wait(0.4)
            let s = crew.session(for: crew.chief)
            s.lastCommand = "Prep me for the renewal call"
            s.steps = [Step(icon: "terminal", title: "~/Documents $ ls -la · 41 ms", state: .ok, ms: 41),
                       Step(icon: "doc.text", title: "View Pricing_Schedule.xlsx", state: .running)]
            s.approval = Approval(title: "Send email to Jake", detail: "To: jake@example.com\nSubject: Renewal prep")
            s.phase = .awaitingApproval; s.hudVisible = true
            hud.refresh(); await wait(1.4)
            await shot(hud.frame, "\(mode)-panel-hud.png")
            s.approval = nil; s.phase = .idle; s.hudVisible = false; hud.refresh()

            // Panels are shot as screen regions so the desktop behind their glass is included.
            func panelFrame(_ n: Int?) -> NSRect { n.flatMap { NSApp.window(withWindowNumber: $0)?.frame } ?? .zero }
            let t = Teach.shared
            t.preview(.watching); await wait(0.8)
            await shot(panelFrame(t.panelWindowNumber).insetBy(dx: -20, dy: -20), "\(mode)-panel-teach.png")
            t.preview(.saved(routineID: "x", name: "File weekly receipts", steps: 9, inputs: 1)); await wait(0.8)
            await shot(panelFrame(t.panelWindowNumber).insetBy(dx: -20, dy: -20), "\(mode)-panel-teach-saved.png")
            t.hide()
        }
        chat.close()
        print("theme shots in \(dir.path)")
    }

    static let webPages: [(String, String)] = [
        ("light-svg", """
        <!doctype html><html><head><meta charset="utf-8"><style>body{font-family:-apple-system,sans-serif;margin:40px;color:#222}h1{font-size:20px}</style></head>
        <body><h1>Revenue by region</h1><svg width="420" height="240"><line x1="40" x2="400" y1="200" y2="200" stroke="#999"/><rect x="70" y="80" width="60" height="120" fill="#3b6fd8"/><rect x="180" y="50" width="60" height="150" fill="#e08a2c"/>
        <text x="100" y="70" text-anchor="middle" font-size="12">1,200</text><text x="210" y="40" text-anchor="middle" font-size="12">1,430</text><text x="100" y="222" text-anchor="middle" font-size="13">North</text><text x="210" y="222" text-anchor="middle" font-size="13">South</text></svg></body></html>
        """),
        ("light-canvas", """
        <!doctype html><html><head><meta charset="utf-8"><style>:root{color-scheme:light dark}body{margin:40px}</style></head><body><canvas id="c" width="420" height="240"></canvas>
        <script>const x=document.getElementById('c').getContext('2d');x.fillStyle='#3b6fd8';x.fillRect(70,80,60,120);x.fillStyle='#e08a2c';x.fillRect(180,50,60,150);x.fillStyle='#333';x.font='14px -apple-system';x.fillText('North 1,200',62,222);x.fillText('South 1,430',172,222);</script></body></html>
        """),
        ("both", """
        <!doctype html><html><head><meta charset="utf-8"><style>:root{color-scheme:light dark}body{font:15px -apple-system;margin:40px;background:light-dark(#fff,#17171a);color:light-dark(#222,#eee)}</style></head><body><h1>Made for both</h1><p>This page follows the mode.</p></body></html>
        """),
        ("dark-only", """
        <!doctype html><html><head><meta charset="utf-8"><style>body{font:15px -apple-system;margin:40px;background:#101018;color:#eee}</style></head><body><h1>Dark by design</h1><p>It keeps its own background.</p></body></html>
        """),
    ]

    /// Every page except Chats, with each tab as its own shot.
    static var places: [(String, Destination)] {
        [("dashboard", .init(route: .dashboard)), ("tasks", .init(route: .tasks)), ("memory", .init(route: .memory, memory: .knowledge)),
         ("people", .init(route: .memory, memory: .people)), ("agents", .init(route: .chat, details: true)), ("connectors", .init(route: .connectors)),
         ("activity", .init(route: .activity, activity: .runs)), ("files", .init(route: .activity, activity: .files))]
            + SettingsTab.allCases.map { ($0 == .general ? "settings" : $0.rawValue.lowercased(), .init(route: .settings, settings: $0)) }
    }

    /// `--demo-gallery` (scratch SQUADDIVE_DATA_DIR only): every page and panel with sample data, in light and dark.
    /// SQUADDIVE_DEMO_ONLY=dashboard,chat,dock limits it to names containing those words; SQUADDIVE_DEMO_MODES=dark picks modes.
    static func gallery() async {
        Spend.shared.samplesOnly = true
        let env = ProcessInfo.processInfo.environment
        guard env["SQUADDIVE_DATA_DIR"] != nil else { print("gallery needs a scratch SQUADDIVE_DATA_DIR"); return }
        let only = (env["SQUADDIVE_DEMO_ONLY"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let modes = (env["SQUADDIVE_DEMO_MODES"] ?? "light,dark").split(separator: ",").map(String.init)
        func want(_ name: String) -> Bool { only.isEmpty || only.contains { name.lowercased().contains($0) } }
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/gallery", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.importsClaudeSkills = false
        DashboardGreeting.nameOverride = "Alex"
        let backdrop = showBackdrop()
        defer { backdrop.close() }
        Extensions.shared.reload(); Crew.shared.load(); Routines.shared.load(); UndoJournal.shared.start(); MemoryStore.shared.start()
        Dashboard.shared.load(); Alarms.shared.load(); People.shared.load()
        seedPersonal()
        let crew = Crew.shared
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func winShot(_ name: String) async {
            guard let n = ChatWindowController.shared.windowNumber else { return }
            // As a piece of the screen, so what shows through the window's glass is in the picture.
            guard let frame = NSApp.window(withWindowNumber: n)?.frame else { return }
            do { try await capture(frame, to: dir.appendingPathComponent(name)); print("saved \(name)") } catch { print("capture \(name) failed: \(error.localizedDescription)") }
            fflush(stdout)
        }
        func shot(_ rect: NSRect, _ name: String) async {
            do { try await capture(rect, to: dir.appendingPathComponent(name)); print("saved \(name)") } catch { print("capture \(name) failed: \(error.localizedDescription)") }
            fflush(stdout)
        }
        let maya = crew.agent(named: "maya") ?? crew.chief
        let iris = crew.agent(named: "iris") ?? crew.chief
        let atlas = crew.agent(named: "atlas") ?? crew.chief

        // Sample tasks (in memory only).
        let now = Date()
        var t1 = TaskItem(title: "Tidy Downloads into folders by type", notes: "Move files into Images/, PDFs/, Archives/. Don't delete anything.", agentID: "maya"); t1.runAt = now.addingTimeInterval(4 * 86_400); t1.nextRun = t1.runAt; t1.status = .scheduled
        var t2 = TaskItem(title: "Summarize top 5 Hacker News stories", agentID: "iris"); t2.recurrence = .init(dailyAt: "09:00", weekdays: [2, 3, 4, 5, 6]); t2.nextRun = t2.recurrence!.next(after: now); t2.status = .scheduled
        var t3 = TaskItem(title: "Call the dentist"); t3.status = .inbox
        var t4 = TaskItem(title: "Draft Q4 investor update from Notion notes", notes: "Pull metrics from the dashboard, keep it under 300 words.", agentID: "friday", priority: .high); t4.status = .running
        var t5 = TaskItem(title: "Email Jake the renewal summary", agentID: "iris"); t5.status = .needsYou
        var t6 = TaskItem(title: "Report installed git version", agentID: "atlas"); t6.status = .done; t6.lastResult = "Git 2.50.1 (Apple Git-155) at /usr/bin/git."
        var t7 = TaskItem(title: "Rename screenshots on Desktop by date", agentID: "maya"); t7.status = .todo
        TaskBoard.shared.loadDemo([t1, t2, t3, t4, t5, t6, t7])
        let liveA = crew.subtaskSession(for: crew.chief); liveA.steps = [Step(icon: "puzzlepiece.extension", title: "notion › search · \"Q4 metrics\"", state: .running)]; liveA.phase = .acting
        TaskBoard.shared.demoLive(t4.id, liveA)
        let liveB = crew.subtaskSession(for: iris); liveB.approval = Approval(title: "Send email to Jake Moreno", detail: "To: jake@example.com\nSubject: Renewal"); liveB.phase = .awaitingApproval
        TaskBoard.shared.demoLive(t5.id, liveB)
        liveA.hudVisible = false; liveB.hudVisible = false

        // A sample chat with Maya, with an artifact in the canvas.
        let chat = ChatWindowController.shared
        // Wherever the pointer happens to rest, nothing in the pictures is hovered.
        chat.show()
        if let n = chat.windowNumber, let w = NSApp.window(withWindowNumber: n) { w.ignoresMouseEvents = true }
        let mayaSession = crew.session(for: maya)
        mayaSession.startNewConversation()
        mayaSession.title = "Deal Room pricing review"
        mayaSession.transcript = [
            ChatItem(role: .user, text: "Find every pricing term and deadline in the Deal Room and flag conflicts."),
            ChatItem(role: .assistant, text: "Found **6 pricing terms** and **1 conflict**: Contract_v2.pdf p.4 says net-60, Order_Form.pdf p.2 says net-30. Renewal notice is due **60 days** before term end.\n\n- Payment: net-60 vs net-30\n- Price cap: 5% a year\n- Renewal notice: 60 days",
                     steps: [.init(icon: "terminal", title: "~/Deal_Room $ pdftotext Contract_v2.pdf - | grep -n -i 'net-'", ok: true, ms: 41),
                             .init(icon: "doc.text", title: "View Pricing_Schedule.xlsx", ok: true, ms: 12),
                             .init(icon: "rectangle.on.rectangle", title: "Artifact · Deal Room pricing summary", ok: true, ms: 3)],
                     costUSD: 0.018, seconds: 9.4),
            ChatItem(role: .user, text: "Draft a note to Jake about the net-60 vs net-30 conflict."),
        ]
        let md = "# Deal Room pricing summary\n\n| Term | Source | Value |\n|---|---|---|\n| Payment | Contract_v2.pdf p.4 | net-60 |\n| Payment | Order_Form.pdf p.2 | **net-30** (conflict) |\n| Price cap | Contract_v2.pdf p.5 | 5% / year |\n\n- Renewal notice due **60 days** before term end\n- Recommend aligning on net-45\n"

        let dock = DockController()
        let bar = CommandBarController()
        let hud = HUDController()
        let bubble = DropBubbleController()
        let target = DropTarget(kind: .folder, title: "Deal_Room", appName: "Finder", bundleID: "com.apple.finder", path: "~/Documents/Deal_Room", frame: .zero)

        for mode in modes {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            await wait(0.6)
            for (name, place) in Self.places where want(name) {
                chat.go(place); await wait(name == "memory" ? 4 : name == "dashboard" ? 2.2 : 1.4)
                await winShot("\(mode)-\(name).png")
            }
            if want("board") { await BoardDemo.board(mode, shot: winShot) }
            if want("group") { await BoardDemo.group(mode, shot: winShot) }
            if want("connectors") {
                await BoardDemo.connectors(mode) { w, name in
                    do { try await captureWindow(w.windowNumber, to: dir.appendingPathComponent(name)); print("saved \(name)") } catch { print("capture \(name) failed: \(error.localizedDescription)") }
                }
            }
            if want("general") {
                // Settings › General is longer than the window: a picture for each screenful.
                chat.go(.settings, settingsTab: .general); await wait(2)
                for i in 0...5 { scrollMain(to: Double(i) / 5); await wait(0.6); await winShot("\(mode)-general-\(i + 1).png") }
            }
            if want("chat") {
                chat.show(agent: maya); chat.go(.chat)
                if CanvasModel.shared.items.isEmpty { _ = CanvasModel.shared.createArtifact(title: "Deal Room pricing summary", kind: "markdown", content: md) }
                chat.canvasVisible = true; await wait(1.8)
                await winShot("\(mode)-chat-canvas.png")
                chat.canvasVisible = false; await wait(1.0)
                await winShot("\(mode)-chat.png")
                // The same chat mid-turn: finished and running steps, a thought streaming, the composer's working edge.
                mayaSession.steps = [
                    Step(icon: "sparkle", title: "Thought for 3s", state: .ok, ms: 3100, kind: .thought,
                         detail: "Jake owns the renewal. Keep it short: name both documents, the two terms, and propose net-45."),
                    Step(icon: "doc.text", title: "Read Order_Form.pdf · p.2", state: .ok, ms: 220, kind: .tool, tool: "read_file",
                         input: "{\n  \"path\": \"~/Deal_Room/Order_Form.pdf\",\n  \"pages\": \"2\"\n}", output: "Payment terms: net-30 from invoice date."),
                    Step(icon: "envelope", title: "Mail · draft to Jake Moreno", state: .running, kind: .tool, tool: "mail_draft"),
                ]
                mayaSession.phase = .acting; crew.objectWillChange.send(); await wait(1.6)
                await winShot("\(mode)-chat-live.png")
                mayaSession.steps = [Step(icon: "sparkle", title: "Thinking", state: .running, kind: .thought,
                                          detail: "Comparing the two documents' payment clauses…")]
                await wait(1.2)
                await winShot("\(mode)-chat-thinking.png")
                mayaSession.steps = []; mayaSession.phase = .idle
            }
            // Connectors: the lists, a service in each state, and a skill.
            if want("extensions") {
                let nav = ExtensionsNav.shared, c = Connections.shared
                func at(_ place: ExtensionsPage.Place, _ name: String, tab: ExtensionsPage.Tab = .connectors, query: String = "", wait s: Double = 1.0, scroll: Double? = nil) async {
                    nav.tab = tab; await wait(0.2); nav.place = place; nav.query = query
                    await wait(s)
                    if let scroll { scrollMain(to: scroll); await wait(0.5) }
                    await winShot("\(mode)-ext-\(name).png")
                }
                MCPHub.shared.sync()
                chat.go(.connectors); await wait(1.5)
                await at(.list, "connectors", wait: 1.5)
                await at(.list, "connectors-end", scroll: 1)
                await at(.list, "search", query: "mail", wait: 3)
                await at(.service("linear"), "two-accounts")
                await at(.service("linear"), "two-accounts-end", scroll: 1)
                await at(.service("sentry"), "trouble")
                if Extensions.shared.servers.contains(where: { $0.name == "team-wiki" }) { await at(.service("team-wiki"), "outside") }
                await at(.service("github"), "key")
                await at(.service("slack"), "own-app")
                await at(.service("google"), "google")
                await at(.service("notion"), "new")
                c.preview(.browser(URL(string: "https://example.com")!), for: "notion")
                await at(.service("notion"), "browser")
                c.preview(.failed("You didn't allow access, so nothing was connected."), for: "notion")
                await at(.service("notion"), "failed")
                c.preview(nil, for: "notion")
                await at(.custom, "custom")
                await at(.list, "skills", tab: .skills, wait: 2.5)
                await at(.list, "skills-search", tab: .skills, query: "video", wait: 3.5)
                await at(.skill(.init(PopularSkill.all[4])), "skill", tab: .skills, wait: 3)
                await at(.list, "plugins", tab: .plugins, wait: 3.5)
                nav.tab = .connectors; nav.place = .list
            }
            // Pages an agent made: light only, drawn on a canvas, made for both modes, and dark only.
            if want("webpage") {
                chat.show(agent: maya); chat.go(.chat)
                let canvas = CanvasModel.shared, before = canvas.items
                for (name, html) in Self.webPages {
                    canvas.items = []
                    _ = canvas.createArtifact(title: name, kind: "html", content: html)
                    chat.canvasVisible = true; await wait(2.2)
                    await winShot("\(mode)-webpage-\(name).png")
                }
                canvas.items = before; chat.canvasVisible = false; await wait(0.6)
                // The same pages on dashboard cards, and two snippets: one that leaves its colours to the card, one written for white.
                let dash = Dashboard.shared, cards = dash.widgets
                for w in cards { dash.remove(w.id) }
                let snippets = [("plain-snippet", "<b>12 orders</b><p>Up from 9 yesterday</p><svg width='200' height='40'><rect width='80' height='14' y='4' fill='#3b6fd8'/><text x='90' y='16' font-size='12'>North</text></svg>"),
                                ("white-snippet", "<div style='color:#222'><b>12 orders</b><p>Up from 9 yesterday</p></div>")]
                for (name, html) in snippets + Self.webPages { _ = dash.add(DashWidget(id: name, title: name, kind: "html", data: Dashboard.json(["html": html]))) }
                chat.go(.dashboard); await wait(3.5)
                scrollMain(to: 1)
                await wait(0.6)
                await winShot("\(mode)-webpage-cards.png")
                for (name, _) in snippets + Self.webPages { dash.remove(name) }
                for w in cards { _ = dash.add(w) }
            }
            if want("groupchat") {
                let room = GroupChats.shared.start(members: [maya, atlas, iris], target: GroupTarget(target), request: nil)
                room.messages += [
                    GroupMessage(from: "you", kind: .user, text: "Go through the Deal Room and build a pricing comparison sheet."),
                    GroupMessage(from: "maya", kind: .post, text: "Split: I'll extract the terms. @Iris, current list prices. @Atlas, build pricing.xlsx once we've posted."),
                    GroupMessage(from: "iris", kind: .post, text: "Found the pricing page: 4 tiers, annual billing."),
                    GroupMessage(from: "atlas", kind: .reply, text: "Built pricing.xlsx with the net-30/net-60 conflict highlighted."),
                ]
                chat.showGroup(room.id); await wait(1.4)
                await winShot("\(mode)-groupchat.png")
                GroupChats.shared.delete(room); chat.groupID = nil
            }
            chat.go(.dashboard); await wait(0.3)
            if want("dock") {
                dock.snap(to: .right); dock.show(); await wait(1.2)
                await shot(dock.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-dock.png")
                dock.snap(to: .bottom); await wait(1.0)
                await shot(dock.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-dock-bottom.png")
                await wait(0.7)   // a second frame, to check that working agents animate and idle ones hold still
                await shot(dock.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-dock-bottom-2.png")
                dock.pointed = "chats"; await wait(0.6)
                await shot(dock.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-dock-tool.png")
                dock.pointed = maya.id; dock.showLabel(for: maya, orbInWindow: dock.orbFrames[maya.id] ?? .zero); await wait(0.6)
                await shot(dock.frame.insetBy(dx: -24, dy: -24).union(dock.frame.offsetBy(dx: 0, dy: 90)), "\(mode)-panel-dock-agent.png")
                dock.hideLabel(maya); dock.pointed = nil
                dock.hide()
            }
            if want("commandbar") {
                bar.show(target: maya); bar.text = "Find every pricing term and deadline in the Deal Room"; await wait(1.0)
                await shot(bar.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-commandbar.png")
                bar.target = nil; bar.text = "/"; await wait(0.7)
                await shot(bar.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-commandbar-slash.png")
                bar.hide(); await wait(0.3)
            }
            if want("bubble") {
                let m = NSPoint(x: (NSScreen.main?.frame.midX ?? 700) - 200, y: (NSScreen.main?.frame.midY ?? 500) + 100)
                bubble.open(agent: maya, target: target, at: m); await wait(1.0)
                await shot(bubble.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-bubble.png")
                bubble.text = "Compare these and flag what conflicts"
                bubble.open(team: [maya, atlas, iris], target: target, at: m); bubble.text = "Compare these and flag what conflicts"; await wait(0.8)
                await shot(bubble.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-bubble-group.png")
                bubble.close(); await wait(0.3)
            }
            if want("group") {
                dock.snap(to: .right); dock.show(); await wait(0.6)
                dock.demoBasket([maya, atlas, iris]); await wait(1.0)
                if let f = dock.basketPanel?.frame { await shot(f, "\(mode)-panel-group.png") }
                dock.clearBasket(); await wait(0.3); dock.hide()
            }
            if want("drag") {
                let hl = HighlightModel(); hl.visible = true
                let hp = PanelFactory.make(HUDPanel.self, root: TargetHighlight(model: hl), size: NSSize(width: 460, height: 280))
                hp.setFrameOrigin(NSPoint(x: 300, y: 300))
                for (name, team, place, group) in [("one", [maya], nil, false), ("over", [maya], target, false), ("add", [atlas], nil, true), ("team", [maya, atlas, iris], target, false)] as [(String, [AgentProfile], DropTarget?, Bool)] {
                    hl.tint = DS.accent
                    if place != nil { hp.orderFrontRegardless() } else { hp.orderOut(nil) }
                    dock.lift(team); dock.ghostModel.target = place; dock.ghostModel.grouping = group; dock.carry(to: hp.frame.center); await wait(0.8)
                    await shot(hp.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-drag-\(name).png")
                    dock.dropGhost()
                }
                hp.orderOut(nil)
            }
            if want("update"), let v = AppVersion("9.0.0") {
                let r = Release(version: v, tag: "v9.0.0", notes: "## What is new\n\n- Agents finish long tasks faster\n- **Follow mode** keeps your screen on the agent you choose\n- Fixed: the dock could stay behind a full screen window")
                for (name, p) in [("available", Updater.Phase.available(r)), ("downloading", .downloading(0.42)), ("waiting", .waiting), ("failed", .failed("The download was interrupted, so nothing was installed. Try again."))] {
                    _ = Updater.shared.demo(p); await wait(0.8)
                    await shot(Updater.shared.demo(p), "\(mode)-panel-update-\(name).png")
                }
                Updater.shared.dismiss()
            }
            if want("hud") {
                let voice = VoiceEngine.shared
                voice.state = .listening
                for i in 0..<voice.levels.count { voice.levels[i] = abs(sin(Double(i) / 3)) * 0.6 }
                voice.level = 0.55
                let chief = crew.session(for: crew.chief)
                chief.lastCommand = "Prep me for the renewal call"
                chief.steps = [Step(icon: "person.2.wave.2", title: "Maya is working on it…", state: .running)]
                chief.phase = .acting; chief.hudVisible = true
                let ms = crew.subtaskSession(for: maya)
                ms.steps = [Step(icon: "terminal", title: "~/Deal_Room $ pdftotext Contract_v2.pdf - | grep -n price · 41 ms", state: .ok, ms: 41),
                            Step(icon: "doc.text", title: "View Pricing_Schedule.xlsx", state: .running)]
                ms.phase = .acting; ms.hudVisible = true
                hud.refresh(); await wait(1.4)
                await shot(hud.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-hud.png")
                voice.state = .idle
                ms.approval = Approval(title: "Send email to Jake Moreno", detail: "To: jake@example.com\nSubject: Renewal prep\n\nHi Jake, notes attached.")
                ms.phase = .awaitingApproval; await wait(1.0)
                await shot(hud.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-hud-approval.png")
                ms.approval = nil; ms.phase = .done; ms.finalText = "Found 6 pricing terms and 1 conflict."
                chief.phase = .done; chief.finalText = "Renewal prep is ready on your Desktop."; await wait(1.0)
                await shot(hud.frame.insetBy(dx: -24, dy: -24), "\(mode)-panel-hud-done.png")
                for s in [chief, ms] { s.phase = .idle; s.hudVisible = false }
                hud.refresh(); await wait(0.3)
            }
        }
        chat.close()
        print("dir \(dir.path)")
    }

    static func run() async {
        Spend.shared.samplesOnly = true
        let dir = Brand.dataDir.appendingPathComponent("ui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.importsClaudeSkills = false
        DashboardGreeting.nameOverride = "Alex"
        let backdrop = showBackdrop()
        defer { backdrop.close() }
        Extensions.shared.reload()
        Crew.shared.load()
        let crew = Crew.shared
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func winShot(_ name: String) async {
            guard let n = ChatWindowController.shared.windowNumber else { return }
            do { try await captureWindow(n, to: dir.appendingPathComponent(name)) } catch { print("capture \(name) failed: \(error.localizedDescription)") }
        }
        func shot(_ rect: NSRect, _ name: String) async {
            do { try await capture(rect, to: dir.appendingPathComponent(name)); print("saved \(name)  frame=\(rect)") }
            catch { print("capture \(name) failed: \(error.localizedDescription)") }
            fflush(stdout)
        }

        // Dock (vertical, right edge) and horizontal variant.
        let dock = DockController()
        dock.snap(to: .right); dock.show(); await wait(1.2)
        await shot(dock.frame, "01-dock-vertical.png")
        if let lf = dock.demoLabel(index: 3) { await wait(0.5); await shot(dock.frame.union(lf), "01b-dock-label.png") }
        dock.hideLabel(AgentProfile(id: "", name: "", color: "", icon: "", role: ""))
        dock.snap(to: .bottom); await wait(1.0)
        await shot(dock.frame, "02-dock-horizontal.png")
        dock.snap(to: .right); await wait(0.6)

        // Command bar addressed to Maya, then slash suggestions.
        let bar = CommandBarController()
        let maya = crew.agent(named: "maya") ?? crew.chief
        bar.show(target: maya); bar.text = "Find every pricing term and deadline in the Deal Room"; await wait(1.0)
        await shot(bar.frame, "03-command-bar-agent.png")
        bar.target = nil; bar.text = "/"; await wait(0.6)
        await shot(bar.frame, "04-command-bar-slash.png")
        bar.hide(); await wait(0.3)

        // Drop bubble on a folder.
        let bubble = DropBubbleController()
        let target = DropTarget(kind: .folder, title: "Deal_Room", appName: "Finder", bundleID: "com.apple.finder",
                                path: "~/Documents/Deal_Room", frame: .zero)
        let m = NSPoint(x: (NSScreen.main?.frame.midX ?? 700) - 200, y: (NSScreen.main?.frame.midY ?? 500) + 100)
        Ripple.play(at: m, tint: maya.nsTint)
        bubble.open(agent: maya, target: target, at: m); await wait(1.0)
        await shot(bubble.frame, "05-drop-bubble.png")
        bubble.close(); await wait(0.3)

        // Group basket (⇧-drag orbs into it) and the bubble when the basket lands on a folder.
        let atlasA = crew.agent(named: "atlas") ?? crew.chief
        let irisA = crew.agent(named: "iris") ?? crew.chief
        dock.demoBasket([maya, atlasA, irisA]); await wait(1.0)
        if let bf = dock.basketPanel?.frame { await shot(bf, "05b-group-basket.png") }
        dock.clearBasket(); await wait(0.3)
        bubble.open(team: [maya, atlasA, irisA], target: target, at: m); await wait(1.0)
        await shot(bubble.frame, "05c-group-drop-bubble.png")
        bubble.close(); await wait(0.3)

        // HUD: voice pill + parallel agents (chief delegating to Maya and Iris), approval, done.
        let hud = HUDController()
        let voice = VoiceEngine.shared
        voice.state = .listening
        for i in 0..<voice.levels.count { voice.levels[i] = abs(sin(Double(i) / 3)) * 0.6 }
        voice.level = 0.55
        let chief = crew.session(for: crew.chief)
        chief.lastCommand = "Prep me for the Acme renewal call"
        chief.steps = [Step(icon: "person.2.wave.2", title: "Maya is working on it…", state: .running),
                       Step(icon: "person.2.wave.2", title: "Iris is working on it…", state: .running)]
        chief.phase = .acting; chief.hudVisible = true
        let ms = crew.subtaskSession(for: maya)
        ms.steps = [Step(icon: "terminal", title: "~/Documents/Deal_Room $ pdftotext Contract_v2.pdf - | grep -i -n price · 41 ms", state: .ok, ms: 41),
                    Step(icon: "doc.text", title: "View Pricing_Schedule.xlsx", state: .running)]
        ms.phase = .acting; ms.hudVisible = true
        let iris = crew.agent(named: "iris") ?? crew.chief
        let fs = crew.subtaskSession(for: iris)
        fs.steps = [Step(icon: "eye", title: "Read UI · Google Chrome — window — 212 elements in 61 ms", state: .running)]
        fs.phase = .acting; fs.hudVisible = true
        hud.refresh(); await wait(1.4)
        await shot(hud.frame, "06-hud-voice-and-crew.png")
        voice.state = .idle

        fs.approval = Approval(title: "Send email to Jake Moreno", detail: "To: jake@example.com\nSubject: Acme renewal prep\n\nHi Jake, notes attached: 6 pricing terms, 1 conflict in Contract_v2.pdf (net-60 vs net-30).")
        fs.phase = .awaitingApproval; await wait(1.0)
        await shot(hud.frame, "07-hud-approval.png")
        fs.approval = nil; fs.phase = .done; fs.finalText = "Pulled Acme's latest pricing page into ~/Desktop/acme_pricing.csv (24 rows)."
        ms.phase = .done; ms.finalText = "Found 6 pricing terms and 1 conflict: Contract_v2.pdf p.4 says net-60, Order_Form.pdf p.2 says net-30."
        chief.goal = AgentSession.Goal(objective: "Prep me for the Acme renewal call", progress: ["Criteria: pricing summary, open risks, last 3 email threads"])
        chief.phase = .acting; chief.steps.append(Step(icon: "envelope", title: "AppleScript · tell application \"Mail\" · 120 ms", state: .running))
        await wait(1.2)
        await shot(hud.frame, "08-hud-results-and-goal.png")

        // Target highlight around a fake window-sized region.
        let hl = HighlightModel(); hl.tint = DS.accent; hl.visible = true
        let hp = PanelFactory.make(HUDPanel.self, root: TargetHighlight(model: hl), size: NSSize(width: 420, height: 260))
        hp.setFrameOrigin(NSPoint(x: 200, y: 200)); hp.orderFrontRegardless()
        dock.lift([maya]); dock.ghostModel.target = target; dock.carry(to: hp.frame.center); await wait(1.0)
        await shot(hp.frame.insetBy(dx: -12, dy: -12), "09-target-highlight.png")
        hp.orderOut(nil); dock.dropGhost()

        // Tasks with sample data (in memory only — your real board is untouched).
        let now = Date()
        var t1 = TaskItem(title: "Tidy Downloads into folders by type", notes: "Move files into Images/, PDFs/, Archives/, Installers/. Don't delete anything.", agentID: "maya"); t1.runAt = now.addingTimeInterval(4 * 86_400); t1.nextRun = t1.runAt; t1.status = .scheduled
        var t2 = TaskItem(title: "Summarize top 5 Hacker News stories", agentID: "iris"); t2.recurrence = .init(dailyAt: "09:00", weekdays: [2, 3, 4, 5, 6]); t2.nextRun = t2.recurrence!.next(after: now); t2.status = .scheduled
        var t3 = TaskItem(title: "Call the dentist"); t3.status = .inbox
        var t4 = TaskItem(title: "Draft Q4 investor update from Notion notes", notes: "Pull metrics from the dashboard, keep it under 300 words.", agentID: "friday", priority: .high); t4.status = .running
        var t5 = TaskItem(title: "Email Jake the Acme renewal summary", agentID: "iris"); t5.status = .needsYou
        var t6 = TaskItem(title: "Report installed git version", agentID: "atlas"); t6.status = .done; t6.lastResult = "Git 2.50.1 (Apple Git-155) at /usr/bin/git."
        var t7 = TaskItem(title: "Rename screenshots on Desktop by date", agentID: "maya"); t7.status = .todo
        var t8 = TaskItem(title: "Check free disk space", agentID: "atlas"); t8.recurrence = .init(everyMinutes: 120); t8.nextRun = now.addingTimeInterval(3000); t8.status = .scheduled
        TaskBoard.shared.loadDemo([t1, t2, t3, t4, t5, t6, t7, t8])
        let liveA = crew.subtaskSession(for: crew.chief); liveA.steps = [Step(icon: "puzzlepiece.extension", title: "notion › search · \"Q4 metrics\"", state: .running)]; liveA.phase = .acting
        TaskBoard.shared.demoLive(t4.id, liveA)
        let liveB = crew.subtaskSession(for: iris); liveB.approval = Approval(title: "Send email to Jake Moreno", detail: "To: jake@example.com\nSubject: Acme renewal"); liveB.phase = .awaitingApproval
        TaskBoard.shared.demoLive(t5.id, liveB)
        liveA.hudVisible = false; liveB.hudVisible = false

        // Chat window with a sample conversation and the canvas showing an artifact and a PDF.
        let chat = ChatWindowController.shared
        let mayaSession = crew.session(for: maya)
        mayaSession.startNewConversation()
        mayaSession.title = "Deal Room pricing review"
        let pdfURL = Brand.dataDir.appendingPathComponent("demo-contract.pdf")
        let img = NSImage(size: NSSize(width: 612, height: 792), flipped: false, drawingHandler: { r in
            NSColor.white.setFill(); r.fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.black]
            ("Master Services Agreement" as NSString).draw(at: NSPoint(x: 60, y: 700), withAttributes: a)
            let b: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.darkGray]
            ("4.2 Payment terms: net-60 from invoice date.\n4.3 Annual price increase capped at 5%.\n7.1 Renewal notice due 60 days before term end." as NSString)
                .draw(in: NSRect(x: 60, y: 560, width: 500, height: 120), withAttributes: b)
            return true
        })
        if let page = PDFPage(image: img) {
            let doc = PDFDocument(); doc.insert(page, at: 0); doc.write(to: pdfURL)
        }
        mayaSession.transcript = [
            ChatItem(role: .user, text: "Find every pricing term and deadline in the Deal Room and flag conflicts.", attachments: [pdfURL.path]),
            ChatItem(role: .assistant, text: "Found **6 pricing terms** and **1 conflict**: Contract_v2.pdf p.4 says net-60, Order_Form.pdf p.2 says net-30. Renewal notice is due **60 days** before term end. Summary: ~/.squaddive/artifacts-demo.md",
                     steps: [.init(icon: "terminal", title: "~/Deal_Room $ pdftotext Contract_v2.pdf - | grep -n -i 'net-'", ok: true, ms: 41),
                             .init(icon: "doc.text", title: "View Pricing_Schedule.xlsx", ok: true, ms: 12),
                             .init(icon: "rectangle.on.rectangle", title: "Artifact · Deal Room pricing summary", ok: true, ms: 3)],
                     costUSD: 0.018, seconds: 9.4),
            ChatItem(role: .user, text: "Draft a note to Jake about the net-60 vs net-30 conflict."),
        ]
        let md = "# Deal Room pricing summary\n\n| Term | Source | Value |\n|---|---|---|\n| Payment | Contract_v2.pdf p.4 | net-60 |\n| Payment | Order_Form.pdf p.2 | **net-30** (conflict) |\n| Price cap | Contract_v2.pdf p.5 | 5% / year |\n\n- Renewal notice due **60 days** before term end\n- Recommend aligning on net-45\n"
        try? md.write(to: Brand.dataDir.appendingPathComponent("artifacts-demo.md"), atomically: true, encoding: .utf8)
        chat.show(agent: maya)
        CanvasModel.shared.open(pdfURL.path)
        _ = CanvasModel.shared.createArtifact(title: "Deal Room pricing summary", kind: "markdown", content: md)
        await wait(2.0)
        await winShot("13-chat-and-canvas.png")
        // The chat's files in the canvas (shown in place of an empty canvas), then the header with the canvas hidden.
        let arts = Brand.dataDir.appendingPathComponent("artifacts", isDirectory: true)
        for (name, body) in [("pricing-comparison.csv", "term,contract,order form\npayment,net-60,net-30\n"),
                             ("note-to-jake.md", "Hi Jake, the contract says net-60 but the order form says net-30.\n")] {
            try? body.write(to: arts.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        for p in ((try? FileManager.default.contentsOfDirectory(atPath: arts.path)) ?? []).map({ arts.appendingPathComponent($0).path }) {
            FileHistory.shared.note(p, created: true, agent: maya, conversationID: mayaSession.conversationID, chatTitle: mayaSession.title)
        }
        CanvasModel.shared.items.removeAll(); await wait(1.2)
        await winShot("13c-canvas-files.png")
        chat.canvasVisible = false; await wait(1.0)
        await winShot("13d-chat-canvas-hidden.png")
        chat.canvasVisible = true
        // A group chat (sample messages, deleted afterwards).
        let room = GroupChats.shared.start(members: [maya, atlasA, irisA], target: GroupTarget(target), request: nil)
        room.messages += [
            GroupMessage(from: "you", kind: .user, text: "Go through the Deal Room: pull every pricing term, check the vendor's site for current list prices, and build a comparison sheet."),
            GroupMessage(from: "maya", kind: .post, text: "Split: I'll extract the terms from the PDFs. @Iris, current list prices from the vendor site. @Atlas, build pricing.xlsx once we've posted our numbers."),
            GroupMessage(from: "iris", kind: .post, text: "Found the pricing page: 4 tiers, annual billing. Posting the table in a minute."),
            GroupMessage(from: "maya", kind: .reply, text: "Extracted **6 pricing terms** from 3 PDFs. One conflict: Contract_v2.pdf p.4 says net-60, Order_Form.pdf p.2 says net-30."),
            GroupMessage(from: "atlas", kind: .reply, text: "Built pricing.xlsx: contract terms next to current list prices, with the net-30/net-60 conflict highlighted."),
        ]
        chat.canvasVisible = false
        chat.showGroup(room.id); await wait(1.6)
        await winShot("13b-group-chat.png")
        GroupChats.shared.delete(room); chat.groupID = nil
        // The same window's other sections.
        chat.go(.tasks); await wait(1.4)
        await winShot("12-tasks.png")
        chat.go(.memory); await wait(1.0)
        await winShot("14-memory.png")
        chat.go(Destination(route: .chat, details: true)); await wait(1.0)
        await winShot("10-agents.png")
        for (i, t) in [SettingsTab.usage, .channels, .vault].enumerated() {
            chat.go(.settings, settingsTab: t); await wait(1)
            await winShot("\(15 + i)-\(t.rawValue.lowercased()).png")
        }
        // Personal layer — seeded only into a scratch data folder, never the user's real one.
        if ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil {
            Dashboard.shared.load(); Alarms.shared.load(); People.shared.load()
            chat.go(.dashboard); await wait(1.2)
            await winShot("19-dashboard-empty.png")
            seedPersonal()
            chat.go(Destination(route: .memory, memory: .people)); await wait(1.0)
            await winShot("20-people.png")
            chat.go(.dashboard); await wait(2.5)
            await winShot("19-dashboard.png")
            chat.go(Destination(route: .memory, memory: .knowledge)); await wait(3.0)
            await winShot("21-memory-graph.png")
        }
        chat.go(.settings, settingsTab: .general); await wait(1.0)
        await winShot("11-settings.png")
        chat.go(.chat)
        chat.close()
        print("dir \(dir.path)")
    }

    /// `SquadDive --demo-trust` (scratch SQUADDIVE_DATA_DIR only): approval card with an action preview, the Activity page, Personality settings.
    /// The first run at the size of its design, one picture per moment.
    static func welcome() async {
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/welcome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Crew.shared.load()
        let w = Welcome.shared, size = NSSize(width: 1240, height: 820)
        func shot(_ name: String) async {
            try? await Task.sleep(for: .seconds(1.2))
            guard let n = w.window?.windowNumber else { return }
            do { try await captureWindow(n, to: dir.appendingPathComponent(name + ".png")); print("saved \(name)") } catch { print("\(name): \(error.localizedDescription)") }
        }
        AboutYou.shared.set { $0 = .init() }
        w.pose(.name, size: size, you: "Alex"); await shot("02-your-name")
        w.pose(.about, size: size, you: "Alex"); await shot("03-about-empty")
        AboutYou.shared.set { $0.age = 34; $0.gender = "Woman"; $0.place = "Lisbon, Portugal" }
        w.pose(.name, size: size, you: "Alex"); try? await Task.sleep(for: .seconds(0.3))
        w.pose(.about, size: size, you: "Alex"); await shot("04-about-full")
        w.pose(.agent, size: size, you: "Alex", agent: "Nova"); await shot("05-agent-name")
        w.pose(.call, size: size, agent: "Nova"); await shot("06-call")
        w.pose(.call, size: size, agent: "Nova", teaching: 1, said: 3); await shot("07-say")
        w.pose(.call, size: size, agent: "Nova", teaching: 3); await shot("07b-known")
        w.pose(.brain, size: size, agent: "Nova", teaching: 3); await shot("08-brain")
        w.pose(.access, size: size, agent: "Nova", teaching: 3); await shot("09-allowed")
        w.window?.close()
    }

    /// `SquadDive --demo-tour`: every page of the tour in light and dark, or with `SQUADDIVE_DEMO_FRAMES` each page from start to end.
    static func tour() async {
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/tour", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = Showing.shared
        guard Showing.folder != nil else { print("no recordings in this build"); return }
        // Every page from start to end as pictures of this one window, fifteen a second, for putting together as a film.
        if let frames = ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_FRAMES"] {
            let out = URL(fileURLWithPath: frames, isDirectory: true)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            NSApp.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_LIGHT"] != nil ? .aqua : .darkAqua)
            var n = 0
            for i in t.deck.pages.indices {
                await t.pose(i, at: 0)
                for second in stride(from: 0, to: max(t.length, 0.1), by: 1.0 / 15) {
                    await t.pose(i, at: second)
                    try? await Task.sleep(for: .seconds(0.08))
                    guard let w = t.window?.windowNumber else { continue }
                    try? await captureWindow(w, to: out.appendingPathComponent(String(format: "%04d.png", n)))
                    n += 1
                }
            }
            t.window?.close()
            return
        }
        for mode in ["dark", "light"] {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            for (i, second) in [2.0, 1.0, 1.2, 0.9, 1.0].enumerated() {
                await t.pose(i, at: second)
                try? await Task.sleep(for: .seconds(0.9))
                guard let n = t.window?.windowNumber else { continue }
                do { try await captureWindow(n, to: dir.appendingPathComponent("\(mode)-\(i + 1).png")); print("saved \(mode)-\(i + 1)") } catch { print("\(mode)-\(i + 1): \(error.localizedDescription)") }
            }
        }
        t.window?.close()
    }

    static func trust() async {
        Spend.shared.samplesOnly = true
        guard ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("needs SQUADDIVE_DATA_DIR"); return }
        let dir = Brand.dataDir.appendingPathComponent("ui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.shared.reload(); Crew.shared.load()
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-demo-\(UUID().uuidString.prefix(4))").path
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        for (n, kb) in [("export-1.csv", 340), ("export-2.csv", 512), ("notes.md", 4)] {
            try? String(repeating: "x", count: kb * 1024).write(toFile: tmp + "/" + n, atomically: true, encoding: .utf8)
        }
        let hud = HUDController()
        let s = Crew.shared.session(for: Crew.shared.chief)
        s.lastCommand = "Clean up the old exports"
        s.steps = [Step(icon: "magnifyingglass", title: "Found 2 exports older than 30 days", state: .ok, ms: 18)]
        s.hudVisible = true
        let cmd = "rm \(tmp)/export-*.csv"
        s.approval = Approval(title: "Run a command that deletes files", detail: cmd, preview: ActionPreview.shellPreview(cmd, cwd: tmp))
        s.phase = .awaitingApproval
        hud.refresh(); await wait(1.4)
        do { try await capture(hud.frame, to: dir.appendingPathComponent("30-approval-preview.png")) } catch { print("hud: \(error)") }
        try? "line one\nline two\nthe price is 40\nline four\n".write(toFile: tmp + "/notes.md", atomically: true, encoding: .utf8)
        s.approval = Approval(title: "Edit a file outside your projects", detail: tmp + "/notes.md",
                              preview: ActionPreview.editPreview(["command": "str_replace", "path": tmp + "/notes.md", "old_str": "the price is 40", "new_str": "the price is 45 (updated)"]))
        await wait(1.0)
        do { try await capture(hud.frame, to: dir.appendingPathComponent("31-approval-diff.png")) } catch { print("hud: \(error)") }
        s.approval = nil; s.phase = .idle; s.hudVisible = false; hud.refresh()

        let a = Audit.shared
        let runs: [(String, [(String, String, String, Bool)], String)] = [
            ("Clean up the old exports", [("bash", "find ~/Downloads -name 'export-*.csv' -mtime +30", "Found 2 files", true),
                                          ("approval", "Approved: Run a command that deletes files", "", true),
                                          ("bash", "rm ~/Downloads/export-*.csv", "Removed 2 files (852 KB)", true)], "Removed **2 old exports** (852 KB) from Downloads."),
            ("Reply to Dana about Thursday", [("search_personal", "Dana Thursday", "3 results", true),
                                              ("blocked", "Sending to a new recipient needs approval", "", false)], "Drafted the reply — waiting for your OK to send."),
        ]
        for (cmd, acts, result) in runs.reversed() {
            let id = "u-demo\(UUID().uuidString.prefix(4).lowercased())"
            a.log(.init(run: id, agent: "SquadDive", agentID: Crew.shared.chief.id, kind: "start", title: cmd))
            for (tool, input, out, ok) in acts {
                let kind = tool == "approval" ? "approval" : tool == "blocked" ? "blocked" : "tool"
                a.log(.init(run: id, agent: "SquadDive", agentID: Crew.shared.chief.id, kind: kind, title: kind == "tool" ? out : input,
                            tool: kind == "tool" ? tool : "bash", input: kind == "tool" ? input : nil, output: out, ok: ok, ms: kind == "tool" ? 40 : nil))
            }
            a.log(.init(run: id, agent: "SquadDive", agentID: Crew.shared.chief.id, kind: "end", title: "Finished", output: result, ok: true))
        }
        let chat = ChatWindowController.shared
        chat.show(agent: Crew.shared.chief)
        AuditPage.demoOpenNewest = true
        chat.go(Destination(route: .activity, activity: .runs)); await wait(1.6)
        if let n = chat.windowNumber { try? await captureWindow(n, to: dir.appendingPathComponent("32-audit.png")) }
        chat.go(.settings); await wait(1.2)
        if let n = chat.windowNumber { try? await captureWindow(n, to: dir.appendingPathComponent("33-settings-personality.png")) }
        chat.close()
        try? FileManager.default.removeItem(atPath: tmp)
        print("dir \(dir.path)")
    }

    static func seedPersonal() {
        let d = Dashboard.shared
        let iso = ISO8601DateFormatter()
        func at(_ h: Double) -> String { iso.string(from: Date().addingTimeInterval(h * 3600)) }
        func add(_ title: String, _ kind: String, _ size: String, _ icon: String, _ data: Any, prompt: String? = nil, every: Int = 3600) {
            let w = d.add(DashWidget(id: "", title: title, kind: kind, size: size, icon: icon, owner: "friday", data: Dashboard.json(data)))
            d.update(w.id) { x in
                x.lastRefresh = Date().addingTimeInterval(-420)
                if let prompt { x.source = DashSource(type: "agent", prompt: prompt, every: every) }
            }
        }
        add("Upcoming meetings", "events", "l", "calendar", ["items": [
            ["title": "Design review · Northwind", "start": at(0.6), "end": at(1.3), "location": "Zoom", "badge": "prep ready",
             "note": "Arjun and Mei. Last time you agreed to cut the onboarding to 3 steps; bring the new funnel numbers (+18% activation)."],
            ["title": "1:1 with Sam", "start": at(3), "location": "Blue Bottle, Hayes Valley", "note": "Sam asked about the Q1 hiring plan — draft is in ~/.squaddive/prep/sam.md"],
            ["title": "Dinner with Priya", "start": at(26), "location": "Tartine, Mission District", "note": "Her birthday is March 12 — she mentioned wanting a film camera."],
        ]], prompt: "meetings")
        add("Weather", "weather", "m", "cloud.sun", ["location": "San Francisco", "place": "San Francisco, US",
            "current": ["temperature_2m": 24.6, "apparent_temperature": 25.1, "weather_code": 2, "wind_speed_10m": 9, "relative_humidity_2m": 61],
            "daily": ["time": (0..<5).map { MemoryStore.dayFormatter.string(from: Date().addingTimeInterval(Double($0) * 86400)) },
                      "weather_code": [2, 61, 3, 0, 1], "temperature_2m_max": [28, 26, 27, 29, 29], "temperature_2m_min": [18, 18, 17, 18, 19]]])
        add("BLR → SFO fares (Mar 14–28)", "metric", "m", "chart.line.downtrend.xyaxis",
            ["value": "₹71,240", "label": "Cheapest round trip", "delta": "-9%", "trend": [84200, 82100, 80900, 79300, 78400, 77950, 74600, 71240],
             "note": "Air India via DEL · 22h 40m · checked 7 min ago"], prompt: "fares", every: 21600)
        add("Water", "counter", "s", "drop.fill", ["value": 5, "goal": 8, "unit": "glasses", "label": "today", "reset": "daily", "day": MemoryStore.dayFormatter.string(from: Date())])
        add("To-do", "checklist", "s", "checklist", ["items": [["text": "Renew passport", "done": true], ["text": "Book SFO hotel", "done": false], ["text": "Send Q1 plan to Sam", "done": false]]])
        add("Upcoming flights", "events", "m", "airplane", ["items": [
            ["title": "BLR → SFO · AI 175", "start": at(24 * 98), "location": "T2 · seat 14A", "badge": "on time", "note": "Booking ref KX7P2Q"]]], prompt: "flights")
        add("Trip hotels", "list", "m", "bed.double", ["items": [
            ["title": "Hotel Zephyr, SFO", "subtitle": "Not booked yet · Mar 14–20", "detail": "$219/night · 4.4★ · 8 min to the office", "badge": "not booked"],
            ["title": "The Hoxton, SF", "subtitle": "$245/night · 4.6★", "detail": "Closer to Hayes Valley meetings", "badge": "option"]]], prompt: "hotels")
        add("Food ideas", "list", "m", "fork.knife", ["items": [
            ["title": "Ghee roast masala dosa", "subtitle": "Rameshwaram Cafe · ₹180 · 25 min", "icon": "takeoutbag.and.cup.and.straw"],
            ["title": "Mini tiffin + filter coffee", "subtitle": "CTR · ₹150 · 30 min", "icon": "cup.and.saucer"],
            ["title": "Paneer kathi roll", "subtitle": "Rolls Mania · ₹210 · 20 min", "icon": "takeoutbag.and.cup.and.straw"]]], prompt: "food", every: 10800)
        add("Social", "list", "m", "bell.badge", ["items": [
            ["title": "Mei replied to your thread", "badge": "X", "time": at(-0.3)],
            ["title": "3 people viewed your profile", "badge": "LinkedIn", "time": at(-2)],
            ["title": "Arjun tagged you in a photo", "badge": "Instagram", "time": at(-5)]]], prompt: "social")
        add("Reminders", "reminders", "m", "alarm", [:])
        Alarms.shared.add(Alarm(title: "Stand-up", due: Date().addingTimeInterval(3600 * 15), repeatRule: "weekdays"))
        Alarms.shared.add(Alarm(title: "Leave for the airport", kind: "alarm", due: Date().addingTimeInterval(3600 * 24 * 97.8)))

        let ps = People.shared
        ps.upsert(Person(name: "Priya", relation: "sister", details: "Lives in Portland, works at a design studio. Vegetarian, loves film photography.", aliases: ["Pri"], birthday: "03-12"))
        ps.upsert(Person(name: "Arjun", relation: "college friend", details: "Product designer in Berlin. Big football fan."))
        ps.upsert(Person(name: "Amma", relation: "mother", details: "Calls on Sundays. Prefers voice notes over texts.", birthday: "08-02"))
        ps.upsert(Person(name: "Sam Lee", relation: "manager", details: "Weekly 1:1 on Tuesdays. Cares about hiring and metrics."))

        let mem = MemoryStore.shared
        let me = AgentProfile(id: "friday", name: "Friday", color: "#fff", icon: "x", role: "")
        _ = mem.upsert(entities: [["name": "Northwind", "type": "org", "summary": "The user's company"], ["name": "Onboarding v3", "type": "project", "summary": "3-step onboarding redesign"],
                                  ["name": "Dosa", "type": "preference", "summary": "Favourite breakfast"], ["name": "SFO trip", "type": "trip", "summary": "Mar 14–28, San Francisco"]],
                       relations: [["from": "user", "relation": "works at", "to": "Northwind", "exclusive": true], ["from": "Arjun", "relation": "works on", "to": "Onboarding v3"],
                                   ["from": "user", "relation": "likes", "to": "Dosa"], ["from": "Priya", "relation": "lives in", "to": "Pune", "exclusive": true],
                                   ["from": "Priya", "relation": "is sister of", "to": "user"], ["from": "Sam Lee", "relation": "manages", "to": "user"],
                                   ["from": "user", "relation": "flying to", "to": "SFO trip"], ["from": "Arjun", "relation": "lives in", "to": "Berlin", "exclusive": true],
                                   ["from": "Onboarding v3", "relation": "part of", "to": "Northwind"], ["from": "Mei", "relation": "works at", "to": "Northwind"]], by: me)
        _ = mem.upsert(entities: [], relations: [["from": "Priya", "relation": "lives in", "to": "Hyderabad", "exclusive": true], ["from": "Priya", "relation": "works at", "to": "Flipkart"]], by: me)
    }

    /// Captures one window by itself (works even when other windows cover it).
    /// A plain gradient behind the floating panels while they're photographed, in place of the real desktop.
    static func showBackdrop(_ colors: [Color] = []) -> NSWindow {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.contentView = colors.isEmpty ? NSHostingView(rootView: DemoWallpaper()) : NSHostingView(rootView: LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        w.orderFrontRegardless()
        return w
    }

    static func captureWindow(_ number: Int, to url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let w = content.windows.first(where: { $0.windowID == CGWindowID(number) }) else { print("window not found"); return }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        cfg.width = Int(w.frame.width * scale); cfg.height = Int(w.frame.height * scale)
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        try NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
        print("saved \(url.lastPathComponent)")
    }

    static func capture(_ rect: NSRect, to url: URL) async throws {
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main!
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
        // Only this process's windows (panels plus the neutral backdrop): nothing else on the screen ends up in docs images.
        // By window, not by app: an app filter matches the bundle ID, so it would include the user's own running SquadDive.
        let mine = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }
        let others = content.windows.filter { w in !mine.contains { $0.windowID == w.windowID } }
        let filter = SCContentFilter(display: display, excludingWindows: others)
        let r = rect.insetBy(dx: -12, dy: -12).intersection(screen.frame)
        let local = CGRect(x: r.minX - screen.frame.minX, y: screen.frame.maxY - r.maxY, width: r.width, height: r.height)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = local
        cfg.width = Int(local.width * screen.backingScaleFactor)
        cfg.height = Int(local.height * screen.backingScaleFactor)
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
        try png?.write(to: url)
    }
}

/// A wallpaper of our own to stand behind the app's glass in pictures: a ridge line at dusk.
struct DemoWallpaper: View {
    var body: some View {
        Canvas { c, size in
            c.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.16, green: 0.27, blue: 0.47), Color(red: 0.55, green: 0.56, blue: 0.70), Color(red: 0.96, green: 0.70, blue: 0.53), Color(red: 0.98, green: 0.84, blue: 0.66)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width * 0.15, y: size.height * 0.8)))
            let ridges: [(CGFloat, CGFloat, Color)] = [(0.56, 0.055, Color(red: 0.62, green: 0.50, blue: 0.58)), (0.66, 0.07, Color(red: 0.36, green: 0.37, blue: 0.52)),
                                                       (0.77, 0.06, Color(red: 0.19, green: 0.26, blue: 0.41)), (0.88, 0.045, Color(red: 0.09, green: 0.15, blue: 0.27))]
            for (n, r) in ridges.enumerated() {
                var p = Path(); p.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0, through: size.width, by: 4) {
                    let t = x / size.width * 6 + CGFloat(n) * 1.9
                    p.addLine(to: CGPoint(x: x, y: size.height * (r.0 - r.1 * (sin(t) * 0.6 + sin(t * 2.3 + 1) * 0.3 + sin(t * 5.1) * 0.1))))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                c.fill(p, with: .color(r.2))
            }
        }
    }
}
