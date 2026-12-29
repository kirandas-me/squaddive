import AppKit
import ApplicationServices
import SwiftUI

extension Probes {
    /// `SquadDive --web-film` with SQUADDIVE_FILM=<file.mp4>, a scratch SQUADDIVE_DATA_DIR and a free SQUADDIVE_BROWSER_PORT: films an
    /// agent dropped on a web page and asked to do something with what is on it. The page (SQUADDIVE_FILM_PAGE) is the live one, in a
    /// Chrome that is the film's own; the request (SQUADDIVE_FILM_ASK) is typed by the Mac's own keyboard, and a real model does the
    /// work, billed to your key. What it saves goes into a sample folder shown beside the page. A spreadsheet the agent opens
    /// is filmed too, moved beside the page, and closed again afterwards without being kept.
    @MainActor static func webFilm() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"]?.isEmpty == false, env["SQUADDIVE_BROWSER_PORT"] != nil, let out = env["SQUADDIVE_FILM"] else {
            check(false, "a scratch SQUADDIVE_DATA_DIR, a SQUADDIVE_BROWSER_PORT and SQUADDIVE_FILM are set"); return
        }
        let page = env["SQUADDIVE_FILM_PAGE"] ?? "https://www.ycombinator.com/companies"
        let ask = env["SQUADDIVE_FILM_ASK"] ?? "Put these companies in a spreadsheet in Leads"
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func stamp(_ what: String) { line(String(format: "at %.2f %@", Date().timeIntervalSince1970, what)) }
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done() { if Date() > end { return false }; await wait(0.1) }
            return true
        }

        Crew.shared.load()
        if Crew.shared.agents.isEmpty { for n in ["Maya", "Atlas", "Iris"] { var a = Crew.shared.add(n); a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }; Crew.shared.load() }
        guard let maya = Crew.shared.agent(named: "maya") else { check(false, "the crew has Maya"); return }
        Extensions.importsClaudeSkills = false; Extensions.shared.reload()
        GroupChats.shared.load(); UndoJournal.shared.start()
        let before = NSWorkspace.shared.frontmostApplication

        let root = URL(fileURLWithPath: "/Users/Shared/Leads", isDirectory: true)
        guard !fm.fileExists(atPath: root.path) else { check(false, "\(root.path) already exists; move it away first"); return }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let backdrop = UIDemo.showBackdrop([]); defer { backdrop.close() }
        backdrop.level = .normal; backdrop.orderFrontRegardless()
        let top = NSScreen.main!.frame.maxY

        let dock = DockController(), bubble = DropBubbleController(), hud = HUDController()
        bubble.beside = { dock.frame }
        var dropped: DropTarget?
        dock.onDrop = { a, t, p in dropped = t; bubble.open(agent: a, target: t, at: p) }
        bubble.onRun = { CommandRouter.handle($2, explicitAgent: $0, viaVoice: false, context: $1.contextLine, attachments: $1.paths) }
        dock.snap(to: .left); dock.show(); await wait(1.2)
        defer { dock.hide(); _ = hud }

        // The page, in a browser window of the film's own.
        // The page has the screen, as a browser does; the folder floats over a corner of it. Top-left origin.
        let web = CGRect(x: 96, y: 84, width: 1390, height: 956), folder = CGRect(x: 1116, y: 124, width: 340, height: 236)
        // Where the result goes: the agent's own window with the file in it, or a spreadsheet it opens.
        let sheetPlace = CGRect(x: 706, y: 390, width: 750, height: 624)
        // Spreadsheets: the ones open before stay out of the picture, and one left by an earlier take is closed.
        let numbers = "com.apple.iWork.Numbers"
        func sheets() -> [(el: AXUIElement, id: CGWindowID, title: String)] {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: numbers).first?.processIdentifier else { return [] }
            return AppWindows.list(pid: pid).compactMap { w in AppWindows.element(w.id, pid: pid).map { ($0, w.id, w.title) } }
        }
        /// Closes a spreadsheet window the film opened, and declines to keep it.
        func shut(_ el: AXUIElement, _ title: String) async {
            guard let x: AXUIElement = AX.attr(el, kAXCloseButtonAttribute) else { return }
            AXUIElementPerformAction(x, kAXPressAction as CFString); await wait(1.2)
            func button(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
                if let r: String = AX.attr(e, kAXRoleAttribute), r == (kAXButtonRole as String), let t: String = AX.attr(e, kAXTitleAttribute), ["Delete", "Don’t Save", "Don't Save"].contains(t) { return e }
                guard depth < 8, let kids: [AXUIElement] = AX.attr(e, kAXChildrenAttribute) else { return nil }
                for k in kids { if let b = button(k, depth + 1) { return b } }
                return nil
            }
            if let b = button(el, 0) { AXUIElementPerformAction(b, kAXPressAction as CFString); await wait(0.8) }
            line("(closed the spreadsheet “\(title)”: \(sheets().contains { $0.title == title } ? "still open" : "gone"))")
        }
        for w in sheets() where w.title.hasPrefix("YC Companies") { await shut(w.el, w.title) }
        let sheetsBefore = Set(sheets().map(\.id))
        do { try await AgentBrowser.shared.ensureRunning(visible: true) } catch { check(false, "the film's browser opened: \(error.localizedDescription)"); return }
        var shown: (pid: pid_t, id: CGWindowID)?
        await Hand.$current.withValue(Crew.shared.session(for: maya).hand) {
            _ = await AgentBrowser.shared.navigate(page)
            guard let w = await AgentBrowser.shared.window(), let el = AppWindows.element(w.id, pid: w.pid) else { return }
            var o = web.origin, s = web.size
            for _ in 0..<2 {
                AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
            }
            shown = (w.pid, w.id)
        }
        guard let shown else { check(false, "the page's window is there"); await AgentBrowser.shared.shutdown(); return }
        await wait(3)
        // The list itself, not the page's heading.
        _ = await Hand.$current.withValue(Crew.shared.session(for: maya).hand) { await AgentBrowser.shared.js("window.scrollTo(0, \(env["SQUADDIVE_FILM_SCROLL"] ?? "300")); return 1") }
        await wait(0.8)

        let made = ScriptRunner.run("""
        tell application "Finder"
          set w to make new Finder window to (POSIX file "\(root.path)" as alias)
          set toolbar visible of w to false
          set bounds of w to {\(Int(folder.minX)), \(Int(folder.minY)), \(Int(folder.maxX)), \(Int(folder.maxY))}
          set current view of w to icon view
          set arrangement of icon view options of w to arranged by name
          set icon size of icon view options of w to 96
          return id of w
        end tell
        """, language: .appleScript)
        guard made.ok, let finderID = Int(made.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { check(false, "a Finder window for the sample folder (\(made.output))"); await AgentBrowser.shared.shutdown(); return }
        func close() async {
            _ = ScriptRunner.run("tell application \"Finder\" to close Finder window id \(finderID)", language: .appleScript)
            await AgentBrowser.shared.shutdown()
            before?.activate()
        }
        _ = ScriptRunner.run("tell application id \"com.apple.finder\"\nactivate\nset index of Finder window id \(finderID) to 1\nend tell", language: .appleScript)
        await wait(1)
        guard let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == finderPID,
              let sample = AppWindows.list(pid: finderPID).first(where: { $0.title == root.lastPathComponent })?.id else { check(false, "the sample window is in front and can be filmed"); await close(); return }
        let hand = RealHand(windows: [sample, shown.id], apps: [finderPID, shown.pid])

        let camera = Camera(); camera.pointer = true
        await camera.start(to: URL(fileURLWithPath: out), bundles: ["com.apple.finder", "com.google.Chrome", numbers], without: [], only: [sample, shown.id])
        if let p = camera.problem { check(false, p); await close(); return }
        await hand.move(to: CGPoint(x: 70, y: 880), 0.4)
        stamp("start"); await wait(1)

        // MARK: The drop and the request

        guard let orb = dock.orbCenter(maya.id) else { check(false, "found Maya on the dock"); await camera.stop(); await close(); return }
        _ = await hand.drag(from: CGPoint(x: orb.x, y: top - orb.y), to: CGPoint(x: web.minX + 470, y: web.midY + 60))
        guard await until(4, { bubble.isOpen }), let dropped else { check(false, "dropping Maya on the page opens her bubble"); await camera.stop(); await close(); return }
        line("    dropped on: \(dropped.kind.rawValue) “\(dropped.title)” \(dropped.url ?? "(no address)")")
        line("    told: \(dropped.contextLine)")
        await wait(0.6)
        await hand.type(ask); await wait(0.4)
        if bubble.text != ask { line("(the keys didn't reach the bubble: “\(bubble.text)”)"); bubble.text = ask; await wait(0.3) }
        stamp("asked")
        await hand.key(36); await wait(0.5)
        if Crew.shared.busySessions.isEmpty { bubble.submit() }
        let t0 = Date()
        await wait(1.5)
        // A spreadsheet it opens goes beside the page the moment it is there.
        var opened: (el: AXUIElement, title: String)?, chatPlaced = false
        _ = await until(300) {
            if opened == nil, let w = sheets().first(where: { !sheetsBefore.contains($0.id) }) {
                var o = sheetPlace.origin, s = sheetPlace.size
                for _ in 0..<2 {
                    AXUIElementSetAttributeValue(w.el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                    AXUIElementSetAttributeValue(w.el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
                }
                opened = (w.el, w.title)
                stamp("sheet")
            }
            if !chatPlaced, ChatWindowController.shared.windowNumber != nil {
                ChatWindowController.shared.place(NSRect(x: sheetPlace.minX, y: top - sheetPlace.maxY, width: sheetPlace.width, height: sheetPlace.height))
                chatPlaced = true
                stamp("chat")
            }
            return Crew.shared.busySessions.isEmpty
        }
        let files = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        check(!files.isEmpty, "Maya saved \(files.joined(separator: ", ")) in \(Int(Date().timeIntervalSince(t0))) s")
        line("    Maya: \(Crew.shared.session(for: maya).finalText.replacingOccurrences(of: "\n", with: " ").prefix(400))")
        if let f = files.first, let text = try? String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) {
            let rows = text.split(whereSeparator: \.isNewline)
            line("    \(f): \(rows.count) lines"); for r in rows.prefix(6) { line("      \(r.prefix(150))") }
        }
        // The answer is in the agent's window too, so its card steps aside for what was made.
        if chatPlaced { Crew.shared.session(for: maya).hudVisible = false }
        stamp("done"); await wait(6)
        if let o = opened { line("    spreadsheet window: “\(o.title)” at \(sheets().first { $0.title == o.title }.flatMap { AppWindows.frame(of: $0.id) }.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "?")") }
        stamp("end")
        await camera.stop()
        ChatWindowController.shared.close()
        if let o = opened { await shut(o.el, o.title) }
        await close()
    }
}
