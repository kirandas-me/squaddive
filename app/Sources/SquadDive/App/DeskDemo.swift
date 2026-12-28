import AppKit
import SwiftUI

// Pictures of everything the squad does on the desktop, over a sample desktop of our own (`--demo-desk`). Nothing here talks to a
// model, listens, or looks at the user's windows.

extension UIDemo {
    static func desk() async {
        let env = ProcessInfo.processInfo.environment
        guard env["SQUADDIVE_DATA_DIR"] != nil else { print("needs a scratch SQUADDIVE_DATA_DIR"); return }
        let only = (env["SQUADDIVE_DEMO_ONLY"] ?? "").split(separator: ",").map(String.init)
        let modes = (env["SQUADDIVE_DEMO_MODES"] ?? "light,dark").split(separator: ",").map(String.init)
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/desk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Extensions.importsClaudeSkills = false
        Spend.shared.samplesOnly = true

        let crew = Crew.shared
        for (i, (name, color)) in [("Juno", "#5CADFF"), ("Maya", "#C39BFF"), ("Iris", "#FF9B3D"), ("Atlas", "#3BE0A6")].enumerated() {
            var a = AgentProfile(id: name.lowercased(), name: name, color: color, icon: "sparkles", role: "Helps with anything on this Mac.")
            a.isChief = i == 0
            crew.save(a)
        }
        crew.load()
        func agent(_ n: String) -> AgentProfile { crew.agents.first { $0.name == n } ?? crew.chief }
        let juno = agent("Juno"), maya = agent("Maya"), iris = agent("Iris"), atlas = agent("Atlas")
        let room = GroupChats.shared.start(members: [juno, atlas, iris], target: nil, request: nil)
        GroupChats.shared.rename(room, to: "Supplier review")

        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let screen = NSScreen.main!, full = screen.frame, vf = screen.visibleFrame
        let backdrop = showBackdrop(); defer { backdrop.close() }
        backdrop.level = .normal; backdrop.orderFrontRegardless()

        // The sample windows, from the top left of the screen as macOS counts.
        let files = CGRect(x: 170, y: 104, width: 430, height: 352), sheet = CGRect(x: 616, y: 104, width: 540, height: 424)
        func window(_ r: CGRect, _ view: some View) -> NSWindow {
            let w = NSWindow(contentRect: r.cocoaRect, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true; w.ignoresMouseEvents = true
            w.contentView = NSHostingView(rootView: view)
            w.orderFrontRegardless()
            return w
        }
        let one = window(files, SampleFiles()), two = window(sheet, SampleSheet()); defer { one.close(); two.close() }
        let invoices = DropTarget(kind: .folder, title: "Invoices", appName: "Finder", bundleID: "com.apple.finder", path: "/Users/Shared/Suppliers/Invoices",
                                  frame: CGRect(x: files.minX + 300, y: files.minY + 62, width: 102, height: 96), windowID: CGWindowID(one.windowNumber))
        let budget = DropTarget(kind: .app, title: "Q4 budget", appName: "Numbers", bundleID: "com.apple.Numbers", frame: sheet, windowID: CGWindowID(two.windowNumber))

        let dock = DockController(), bubble = DropBubbleController(), hud = HUDController(), bar = CommandBarController()
        var hand = NSPoint(x: vf.midX, y: vf.midY), shift = false
        dock.pointer = { hand }; dock.shiftHeld = { shift }
        bubble.beside = { dock.frame }
        Pour.shared.spout = { dock.spout($0) }
        dock.edge = .left; dock.vertical = true

        func work(_ a: AgentProfile, _ p: AgentSession.Phase, _ step: String = "") {
            let s = crew.session(for: a)
            s.steps = step.isEmpty ? [] : [Step(icon: "doc.text", title: step, state: .running)]
            s.phase = p; s.hudVisible = false
        }
        for mode in modes {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            func shot(_ name: String, _ stage: () async -> Void) async {
                guard only.isEmpty || only.contains(where: { name.contains($0) }) else { return }
                await stage()
                do { try await capture(full, to: dir.appendingPathComponent("\(mode)-\(name).png")); print("saved \(mode)-\(name)") } catch { print("capture \(name) failed: \(error.localizedDescription)") }
                fflush(stdout)
            }
            /// Carries an agent over a target, without asking what is really there.
            func carry(_ a: AgentProfile, over t: DropTarget?, at p: CGPoint) async {
                dock.lastProbe = .distantFuture
                hand = p.cocoa
                dock.orbDragChanged(a)
                dock.hoveredTarget = t; dock.showHighlight(t, agent: a)
                await wait(0.7)
            }
            func letGo() { dock.hint.hide(); dock.hoveredTarget = nil; dock.showHighlight(nil, agent: juno); dock.dropGhost(); dock.draggingAgent = nil; dock.overFace = nil; dock.trayTakes = false; shift = false }

            work(juno, .idle); work(maya, .acting, "Sorting the invoices"); work(atlas, .acting, "Reading the contracts"); work(iris, .awaitingApproval)
            dock.show(); await wait(1.2)

            await shot("01-dock") { _ = dock.demoLabel(index: 3); await wait(0.6) }
            dock.hideTip()
            await shot("02-over-folder") { await carry(juno, over: invoices, at: CGPoint(x: invoices.frame.midX + 10, y: invoices.frame.midY + 20)) }
            await shot("03-over-window") { await carry(juno, over: budget, at: CGPoint(x: sheet.midX, y: sheet.midY)) }
            letGo(); await wait(0.3)
            await shot("04-over-agent") {
                if let p = dock.orbCenter(maya.id) { await carry(juno, over: nil, at: CGPoint(x: p.x + 14, y: full.maxY - p.y)) }
            }
            letGo(); await wait(0.3)
            await shot("05-shift-second") {
                dock.demoBasket([juno], at: NSPoint(x: files.minX + 120, y: full.maxY - files.maxY - 70)); await wait(0.7)
                shift = true
                await carry(maya, over: nil, at: CGPoint(x: files.minX + 250, y: files.maxY + 105))
            }
            letGo(); await wait(0.3)
            await shot("06-tray") { dock.demoBasket(dock.basket.isEmpty ? [juno, maya, atlas] : [maya, atlas], at: NSPoint(x: files.minX + 120, y: full.maxY - files.maxY - 70)); await wait(0.9) }
            dock.clearBasket(); await wait(0.4)

            await shot("07-one-drop") { bubble.open(agent: juno, target: invoices, at: CGPoint(x: invoices.frame.midX, y: invoices.frame.midY).cocoa); await wait(1.4) }
            bubble.close(); await wait(0.6)
            await shot("08-crew-split") {
                bubble.open(team: [juno, maya, atlas], target: budget, at: CGPoint(x: sheet.midX, y: sheet.midY).cocoa); await wait(1.0)
                bubble.text = "Add up the totals. Chart November. Write a two-line summary."; await wait(1.2)
            }
            await shot("09-crew-work") {
                if !bubble.isOpen { bubble.open(team: [juno, maya, atlas], target: budget, at: CGPoint(x: sheet.midX, y: sheet.midY).cocoa); bubble.text = "Add up the totals. Chart November. Write a two-line summary."; await wait(1) }
                let job = CrewJob(room: room, members: [juno, maya, atlas], parts: bubble.parts, request: bubble.text)
                job.demo([.done, .working, .starting])
                bubble.follow(job); await wait(1.0)
                WorkBadges.shared.show([maya, atlas], on: budget) { crew.session(for: $0) }; await wait(0.9)
            }
            await shot("10-crew-done") { bubble.job?.demo([.done, .done, .done]); await wait(1.0) }
            bubble.close(); await wait(0.6)

            let words = "Juno, what’s going on in these?"
            for (name, scene) in [("11-voice-idle", VoiceScene.idle("Listening", "Say a name, or point at something")), ("12-voice-you", .you(words, pace: 0)),
                                  ("13-voice-answer", .them(agent: juno.id, "Northwind went down 70, Harbor Print went up 70, and Lindgren stayed the same."))] {
                await shot(name) { PointedAt.shared.show(budget); hud.demoScene = scene; await wait(3.0) }
            }
            hud.demoScene = nil; await wait(0.8)

            await shot("14-on-it") {
                DropNotes.shared.landed(maya, in: invoices)
                crew.session(for: maya).hudVisible = true; crew.session(for: atlas).hudVisible = true; hud.refresh(); await wait(1.4)
            }
            await shot("15-approval") {
                crew.session(for: maya).hudVisible = false; crew.session(for: atlas).hudVisible = false
                let s = crew.session(for: iris)
                s.approval = Approval(title: "Send email to Jake", detail: "To: jake@example.com\nSubject: Renewal prep"); s.hudVisible = true
                hud.refresh(); await wait(1.4)
            }
            await shot("16-result") {
                let s = crew.session(for: iris)
                s.approval = nil; s.phase = .done; s.finalText = "Sorted 34 invoices into four folders by supplier.\n\nTwo had no date, so they stayed where they were."; s.hudVisible = true
                hud.refresh(); await wait(1.4)
            }
            for s in crew.sessions { s.hudVisible = false; s.finalText = ""; s.approval = nil }
            hud.refresh(); work(iris, .awaitingApproval); await wait(0.6)

            let steps = [Demonstration.Step(t: 0, kind: "app", app: "Finder", window: "Suppliers"), Demonstration.Step(t: 2, kind: "click", app: "Finder", window: "Suppliers", element: "button November.pdf", target: AXLocator(role: "AXImage", title: "November.pdf")),
                         Demonstration.Step(t: 5, kind: "key", app: "Preview", window: "November.pdf", text: "⌘C", combo: "cmd+c"), Demonstration.Step(t: 9, kind: "type", app: "Numbers", window: "Q4 budget", element: "November", text: "3,640")]
            await shot("17-learn") { Teach.shared.preview(.watching, steps: steps); await wait(1.4) }
            await shot("18-learned") { Teach.shared.preview(.saved(routineID: "x", name: "Copy invoice totals", steps: 4, inputs: 1)); await wait(1.4) }
            Teach.shared.close(); await wait(0.5)

            await shot("19-cursors") {
                let c = [(juno, CGPoint(x: sheet.minX + 330, y: sheet.minY + 150), HandAction.type, "typing in November"), (maya, CGPoint(x: sheet.minX + 210, y: sheet.minY + 300), .point, "")].map { a, p, act, text in
                    let c = AgentCursors.Cursor(hand: Hand(key: a.id, agentID: a.id, name: a.name, color: a.color), start: p)
                    c.model.arrive(act, text: text)
                    return c
                }
                await wait(1.0)
                Self.held = c
            }
            Self.held.forEach { $0.close() }; Self.held = []
            await shot("20-command-bar") { bar.show(target: juno); bar.text = "Summarize my unread email"; await wait(1.2) }
            bar.hide(); await wait(0.4)
        }
        dock.hide(); await wait(0.3)
        print("desk shots in \(dir.path)")
    }

    private static var held: [AgentCursors.Cursor] = []
}

private struct SampleWindow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(DS.ink.opacity(0.14)).frame(width: 11, height: 11) }
                Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 8)
            }
            .frame(height: 41).padding(.horizontal, 14)
            Rectangle().fill(DS.ink.opacity(0.1)).frame(height: 1)
            content
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct SampleFiles: View {
    private let names = ["Northwind", "Contracts", "Invoices", "Receipts", "November.pdf", "Terms.pdf"]
    var body: some View {
        SampleWindow(title: "Suppliers") {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(136), spacing: 0), count: 3), spacing: 27) {
                ForEach(names, id: \.self) { n in
                    VStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(for: n.hasSuffix(".pdf") ? .pdf : .folder)).resizable().frame(width: 58, height: 52)
                        Text(n).font(.system(size: 12, weight: .medium))
                    }
                }
            }
            .padding(.top, 26).padding(.horizontal, 11)
        }
    }
}

private struct SampleSheet: View {
    private let rows = [["Supplier", "October", "November", "Change"], ["Northwind", "3,710", "3,640", "−70"], ["Harbor Print", "1,240", "1,310", "+70"],
                        ["Lindgren", "2,050", "2,050", "0"], ["Oak & Pine", "880", "940", "+60"]]
    var body: some View {
        SampleWindow(title: "Q4 budget") {
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { j in
                        Text(rows[i][j]).font(.system(size: 12.5, weight: i == 0 ? .semibold : .regular)).padding(.horizontal, 13)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: j == 0 ? .leading : .trailing)
                            .background(j == 2 && (1...3).contains(i) ? DS.accentSoft : .clear)
                    }
                }
                .frame(height: 33)
                Rectangle().fill(DS.ink.opacity(0.08)).frame(height: 1)
            }
        }
    }
}
