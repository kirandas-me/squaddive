import AppKit
import ApplicationServices
import SwiftUI

extension Probes {
    /// `SquadDive --learn-film` with SQUADDIVE_FILM=<file.mp4> and a scratch SQUADDIVE_DATA_DIR: films Watch and learn from start to end.
    /// The hand is the Mac's own pointer and keyboard, because that is what the recorder watches: it clicks Watch and learn on the dock,
    /// logs one expense in a sample spreadsheet, clicks Done and names what was learned. Then an agent is dropped on a folder of sample
    /// receipts and asked to log them. A real model reads them, billed to your key. The spreadsheet is in a copy of Numbers the film
    /// opens for itself and quits; a Numbers that is already open is left alone. Keep your hands off the Mac while it runs: every click is
    /// checked to land on SquadDive's own panels or the film's windows, and the run stops when it wouldn't.
    /// SQUADDIVE_FILM_TRY=1 replays what was learned twice without an agent or a model.
    @MainActor static func learnFilm() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"]?.isEmpty == false, let out = env["SQUADDIVE_FILM"] else { check(false, "a scratch SQUADDIVE_DATA_DIR and SQUADDIVE_FILM are set"); return }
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
        GroupChats.shared.load(); UndoJournal.shared.start(); Routines.shared.load()
        let before = NSWorkspace.shared.frontmostApplication

        // Sample books: a spreadsheet of expenses and a folder of receipts. Nothing in them is real.
        let numbersID = "com.apple.iWork.Numbers"
        let root = URL(fileURLWithPath: "/Users/Shared/Books", isDirectory: true), receipts = root.appendingPathComponent("Receipts")
        guard !fm.fileExists(atPath: root.path) else { check(false, "\(root.path) already exists; move it away first"); return }
        try? fm.createDirectory(at: receipts, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let sheet = root.appendingPathComponent("Expenses.csv")
        try? "Date,Vendor,Category,Amount\n\"Dec 22, 2026\",Figma,Software,$45.00\n\"Dec 19, 2026\",WeWork,Office,$350.00\n\"Dec 17, 2026\",Uber,Travel,$27.40\n".write(to: sheet, atomically: true, encoding: .utf8)
        let papers: [(file: String, vendor: String, date: String, lines: [(String, String)], total: String)] = [
            ("Delta receipt", "Delta", "December 24, 2026", [("YYZ to SFO, Main Cabin", "$389.00"), ("Taxes and fees", "$23.60")], "$412.60"),
            ("Notion invoice", "Notion Labs, Inc.", "December 26, 2026", [("Plus plan, 10 members, monthly", "$120.00")], "$120.00"),
            ("Blue Bottle receipt", "Blue Bottle Coffee", "December 27, 2026", [("Latte x 2", "$11.00"), ("Croissant x 2", "$7.50")], "$18.50"),
            ("Uber receipt", "Uber", "December 28, 2026", [("Trip, SFO to Market St", "$31.70"), ("Booking fee", "$2.50")], "$34.20"),
        ]
        for p in papers { receipt(to: receipts.appendingPathComponent(p.file + ".pdf"), vendor: p.vendor, date: p.date, lines: p.lines, total: p.total) }

        let backdrop = UIDemo.showBackdrop([]); defer { backdrop.close() }
        backdrop.level = .normal; backdrop.orderFrontRegardless()
        let screen = NSScreen.main!, top = screen.frame.maxY

        // The film shows the work in the windows, without the lines that say which tool is running.
        let dock = DockController(), bubble = DropBubbleController(), hud: HUDController? = env["SQUADDIVE_FILM_HUD"] == "1" ? HUDController() : nil
        bubble.beside = { dock.frame }
        dock.onDrop = { a, t, p in bubble.open(agent: a, target: t, at: p) }
        bubble.onRun = { CommandRouter.handle($2, explicitAgent: $0, viaVoice: false, context: $1.contextLine, attachments: $1.paths) }
        dock.snap(to: .left); dock.show(); await wait(1.2)
        defer { dock.hide(); _ = hud }

        // The spreadsheet, in a copy of Numbers that is the film's own.
        let win = CGRect(x: 120, y: 96, width: 860, height: 600), folder = CGRect(x: 1010, y: 96, width: 460, height: 300)      // top-left origin
        guard let numbersURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: numbersID) else { check(false, "Numbers is installed"); return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true; cfg.addsToRecentItems = false; cfg.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        let theirs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: numbersID).map(\.processIdentifier))
        guard let numbers = try? await NSWorkspace.shared.open([sheet], withApplicationAt: numbersURL, configuration: cfg) else { check(false, "Numbers opened the sample spreadsheet"); return }
        let numbersPID = numbers.processIdentifier
        // Only a copy that wasn't there before is the film's to type into, and to quit.
        guard !theirs.contains(numbersPID) else { check(false, "Numbers gave the film a copy of its own"); return }
        UserApps.filmCopies[numbersID] = numbersPID
        defer { UserApps.filmCopies[numbersID] = nil; numbers.forceTerminate() }
        var sheetWin: CGWindowID?
        _ = await until(25) { sheetWin = AppWindows.list(pid: numbersPID).first { (AppWindows.frame(of: $0.id)?.width ?? 0) > 400 }?.id; return sheetWin != nil }
        guard let sheetWin, let sheetEl = AppWindows.element(sheetWin, pid: numbersPID) else { check(false, "the spreadsheet's window is there"); return }
        await wait(1.5)
        var o = win.origin, sz = win.size
        for _ in 0..<2 {
            AXUIElementSetAttributeValue(sheetEl, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
            AXUIElementSetAttributeValue(sheetEl, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &sz)!)
        }
        // Bigger, and with nothing beside the table.
        for _ in 0..<(Int(env["SQUADDIVE_FILM_ZOOM"] ?? "") ?? 2) { _ = await AX.pickMenu(appQuery: "Numbers", path: ["View", "Zoom", "Zoom In"]); await wait(0.3) }
        func named(_ role: String, _ name: String, in el: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
            if (AX.attr(el, kAXRoleAttribute) as String?) == role, [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { (AX.attr(el, $0) as String?) == name }) { return el }
            guard depth < 6, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) else { return nil }
            for k in kids.prefix(60) { if let f = named(role, name, in: k, depth + 1) { return f } }
            return nil
        }
        if named(kAXButtonRole as String, "Duplicate Sheet", in: sheetEl) != nil, let b = named(kAXRadioButtonRole as String, "Format", in: sheetEl) { AXUIElementPerformAction(b, kAXPressAction as CFString); await wait(0.6) }
        // Numbers says the table was imported, for a few seconds.
        let note = "Table data was imported and can be adjusted."
        _ = await until(15) { named(kAXStaticTextRole as String, note, in: sheetEl) == nil && (AX.attr(sheetEl, kAXChildrenAttribute) as [AXUIElement]? ?? []).allSatisfy { (AX.attr($0, kAXValueAttribute) as String?) != note } }

        let made = ScriptRunner.run("""
        tell application "Finder"
          set w to make new Finder window to (POSIX file "\(receipts.path)" as alias)
          set toolbar visible of w to false
          set bounds of w to {\(Int(folder.minX)), \(Int(folder.minY)), \(Int(folder.maxX)), \(Int(folder.maxY))}
          set current view of w to icon view
          set arrangement of icon view options of w to arranged by name
          set icon size of icon view options of w to 72
          return id of w
        end tell
        """, language: .appleScript)
        guard made.ok, let finderID = Int(made.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { check(false, "a Finder window for the receipts (\(made.output))"); return }
        defer { _ = ScriptRunner.run("tell application \"Finder\" to close Finder window id \(finderID)", language: .appleScript) }
        await wait(1)
        guard let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
              let papersWin = AppWindows.list(pid: finderPID).first(where: { $0.title == receipts.lastPathComponent })?.id else { check(false, "the receipts window can be filmed"); return }
        numbers.activate(); await wait(1.2)

        func place(_ el: AXUIElement) -> CGRect? {
            guard let pv: AXValue = AX.attr(el, kAXPositionAttribute), let sv: AXValue = AX.attr(el, kAXSizeAttribute) else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
            return CGRect(origin: p, size: s)
        }
        func words(_ el: AXUIElement) -> String {
            [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].compactMap { AX.attr(el, $0) as String? }.joined(separator: " | ")
        }
        /// The cell that shows `text`, in global top-left coordinates.
        func cell(_ text: String) -> CGRect? {
            var best: CGRect?
            func walk(_ el: AXUIElement, _ depth: Int) {
                if words(el).contains(text), let r = place(el), r.width < 400, r.height < 80, best == nil || r.width * r.height < best!.width * best!.height { best = r }
                guard depth < 16, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) else { return }
                for k in kids.prefix(400) { walk(k, depth + 1) }
            }
            walk(sheetEl, 0)
            return best
        }
        if env["SQUADDIVE_FILM_DUMP"] != nil {
            var n = 0
            func dump(_ el: AXUIElement, _ depth: Int) {
                guard n < 160 else { return }
                let role: String = AX.attr(el, kAXRoleAttribute) ?? "?", r = place(el) ?? .zero
                n += 1; line(String(repeating: " ", count: depth) + "\(role) “\(words(el).prefix(50))” \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))")
                guard depth < 16, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) else { return }
                for k in kids.prefix(40) { dump(k, depth + 1) }
            }
            dump(sheetEl, 0)
        }
        // Numbers tells nobody where its cells are: the first row's date is a place in the film's own window.
        let at = (env["SQUADDIVE_FILM_CELL"] ?? "108,256").split(separator: ",").compactMap { Double($0) }
        let dateCell = CGPoint(x: win.minX + at[0], y: win.minY + at[1])

        let hand = RealHand(windows: [sheetWin, papersWin], apps: [numbersPID, finderPID])
        func inNumbers() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == numbersPID }
        /// A place in the teaching panel, measured from a corner of its glass: its buttons have no names a walk of the window finds.
        func inPanel(right: CGFloat? = nil, left: CGFloat? = nil, down: CGFloat? = nil, up: CGFloat? = nil) -> CGPoint? {
            guard let f = NSApp.windows.first(where: { $0.windowNumber == Teach.shared.panelWindowNumber })?.frame.insetBy(dx: TeachPanelView.margin, dy: TeachPanelView.margin) else { return nil }
            return CGPoint(x: left.map { f.minX + $0 } ?? f.maxX - (right ?? 0), y: down.map { top - f.maxY + $0 } ?? top - f.minY - (up ?? 0))
        }

        let camera = Camera(); camera.pointer = true
        await camera.start(to: URL(fileURLWithPath: out), bundles: ["com.apple.finder", numbersID], without: [], only: [sheetWin, papersWin])
        if let p = camera.problem { check(false, p); return }
        defer { before?.activate() }
        await hand.move(to: CGPoint(x: 420, y: 800), 0.4)
        stamp("start"); await wait(1)
        if env["SQUADDIVE_FILM_LOOK"] != nil { await wait(1.5); await camera.stop(); return }

        // MARK: Showing it once

        let teach = Teach.shared
        guard await hand.click(dock.spout("tool.teach").map { CGPoint(x: $0.midX, y: top - $0.midY) }, "Watch and learn on the dock"), await until(4, { teach.phase == .watching }) else {
            check(false, "clicking Watch and learn starts watching"); await camera.stop(); return
        }
        stamp("watching"); await wait(0.9)
        guard await hand.click(dateCell, "the first row of the spreadsheet"), inNumbers() else { check(false, "the spreadsheet takes the click"); teach.discard(); await camera.stop(); return }
        await wait(0.5)
        // A new row on top, then the expense across it.
        await hand.key(126, .maskAlternate); await wait(0.8)
        switch env["SQUADDIVE_FILM_UP"] ?? "none" {
        case "arrow": await hand.key(126); await wait(0.4)
        case "click": _ = await hand.click(dateCell, "the new row"); await wait(0.4)
        default: break
        }
        let shown = ["Dec 23, 2026", "Linear", "Software", "$96.00"]
        for (i, t) in shown.enumerated() { await hand.type(t); await wait(0.3); await hand.key(i == shown.count - 1 ? 36 : 48); await wait(0.45) }
        await wait(0.8)
        stamp("shown")
        if hand.stray { check(false, "the spreadsheet stayed in front"); teach.discard(); await camera.stop(); return }
        let seen = teach.demo.steps
        for s in seen { line("    \(Teach.line(s).text)") }
        check(seen.filter { $0.kind == "type" }.map(\.text) == shown, "what was typed was seen (\(seen.filter { $0.kind == "type" }.map(\.text).joined(separator: ", ")))")

        guard await hand.click(inPanel(right: 76, up: 31), "Done, learn this") else { teach.discard(); await camera.stop(); return }
        var learned = ""
        _ = await until(10) { if case .saved(_, let n, _, _) = teach.phase { learned = n; return true }; return false }
        check(!learned.isEmpty, "it is learned as “\(learned)”")
        stamp("learned"); await wait(1.2)
        teach.keepOpen()
        // Its name is a guess: a click on it and a few keys change it.
        let name = "Log an expense"
        if await hand.click(inPanel(left: 150, down: 46), "the name") {
            await hand.key(0, .maskCommand); await wait(0.15); await hand.type(name); await wait(0.3); await hand.key(36); await wait(0.6)
        }
        guard let routine = Routines.shared.all.first else { check(false, "there is a routine"); await camera.stop(); return }
        check(routine.name == name, "it is called “\(routine.name)” now")
        line("    inputs: \(routine.inputs.map { "\($0.name)=\($0.example)" }.joined(separator: ", "))")
        for s in routine.steps { line("    step: \(s.summary)") }
        stamp("named"); await wait(1.4)
        teach.close(); await wait(0.7)

        if env["SQUADDIVE_FILM_TRY"] != nil {
            for row in [["Dec 24, 2026", "Delta Air Lines", "Travel", "$412.60"], ["Dec 26, 2026", "Notion", "Software", "$120.00"]] {
                let r = await Routines.shared.run(routine, inputs: Dictionary(uniqueKeysWithValues: zip(routine.inputs.map(\.name), row)))
                line("    replay \(row[1]): \(r.ok ? "ok" : "failed"), \(r.background) in the background, \(r.usedScreen) on the screen")
                for l in r.log { line("      \(l)") }
                await wait(1.5)
            }
            for t in ["Linear", "Delta", "Notion", "Figma", "WeWork", "Uber"] { line("    “\(t)” is at \(cell(t).map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "nowhere")") }
            stamp("end"); await wait(1.5)
            await camera.stop(); return
        }

        // MARK: An agent does the rest

        // What was shown is looked over by the lead agent first, which may try it in a document of its own. The film waits for that
        // and closes what it opened; the wait is cut.
        _ = await until(240) { Crew.shared.busySessions.isEmpty && Demonstration.shared.status != "Writing the skill…" }
        await wait(1)
        for w in AppWindows.list(pid: numbersPID) where w.id != sheetWin && (AppWindows.frame(of: w.id)?.width ?? 0) > 300 {
            guard let el = AppWindows.element(w.id, pid: numbersPID), let x: AXUIElement = AX.attr(el, kAXCloseButtonAttribute) else { continue }
            AXUIElementPerformAction(x, kAXPressAction as CFString); await wait(1.2)
            if let b = named(kAXButtonRole as String, "Delete", in: el) ?? named(kAXButtonRole as String, "Don’t Save", in: el) { AXUIElementPerformAction(b, kAXPressAction as CFString); await wait(0.8) }
            line("(closed “\(w.title)”, which the lead agent had opened)")
        }
        line("    looked over: \(Demonstration.shared.status)")
        if let r = Routines.shared.all.first(where: { $0.id == routine.id }) {
            line("    now: inputs \(r.inputs.map(\.name).joined(separator: ", ")); ran \(r.runs) time(s)")
            for st in r.steps { line("    step now: \(st.summary.prefix(160))") }
        }
        let triedRuns = Routines.shared.all.first { $0.id == routine.id }?.runs ?? 0
        numbers.activate(); AXUIElementPerformAction(sheetEl, kAXRaiseAction as CFString); await wait(1.0); hand.stray = false
        stamp("ready"); await wait(0.8)

        guard let orb = dock.orbCenter(maya.id) else { check(false, "found Maya on the dock"); await camera.stop(); return }
        _ = await hand.drag(from: CGPoint(x: orb.x, y: top - orb.y), to: CGPoint(x: folder.midX, y: folder.maxY - 50))
        if !(await until(3, { bubble.isOpen })) { check(false, "dropping Maya on the receipts opens her bubble"); await camera.stop(); return }
        await wait(0.6)
        let ask = "Log these receipts"
        await hand.type(ask); await wait(0.4)
        if bubble.text != ask { line("(the keys didn't reach the bubble: “\(bubble.text)”)"); bubble.text = ask; await wait(0.3) }
        stamp("asked")
        await hand.key(36); await wait(0.5)
        if Crew.shared.busySessions.isEmpty { bubble.submit() }
        let t0 = Date()
        await wait(1.5)
        _ = await until(240) { Crew.shared.busySessions.isEmpty }
        let runs = (Routines.shared.all.first { $0.id == routine.id }?.runs ?? 0) - triedRuns
        check(runs == papers.count, "Maya logged \(runs) of \(papers.count) receipts with what was learned, in \(Int(Date().timeIntervalSince(t0))) s")
        line("    Maya: \(Crew.shared.session(for: maya).finalText.replacingOccurrences(of: "\n", with: " ").prefix(400))")
        for r in Routines.shared.all { line("    routine “\(r.name)” ran \(r.runs) time(s)\(r.lastResult.map { ", last: \($0)" } ?? "")") }
        for t in ["Linear", "Delta", "Notion", "Blue Bottle", "Uber", "Figma", "WeWork"] { line("    “\(t)” is at \(cell(t).map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "nowhere")") }
        Crew.shared.session(for: maya).hudVisible = false
        stamp("done"); await wait(4)
        stamp("end")
        await camera.stop()
    }

    /// A one-page sample receipt.
    private static func receipt(to url: URL, vendor: String, date: String, lines: [(String, String)], total: String) {
        var box = CGRect(x: 0, y: 0, width: 420, height: 560)
        guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        c.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        NSColor.white.setFill(); box.fill()
        func put(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool = false, right: Bool = false, grey: Bool = false) {
            let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular), .foregroundColor: grey ? NSColor.gray : NSColor.black])
            a.draw(at: CGPoint(x: right ? x - a.size().width : x, y: y))
        }
        put(vendor, 36, 486, 26, bold: true)
        put("Receipt", 36, 458, 13, grey: true)
        put(date, 384, 458, 13, right: true, grey: true)
        var y: CGFloat = 400
        for l in lines { put(l.0, 36, y, 14); put(l.1, 384, y, 14, right: true); y -= 30 }
        NSColor.lightGray.setFill(); CGRect(x: 36, y: y + 12, width: 348, height: 1).fill()
        put("Total", 36, y - 18, 16, bold: true); put(total, 384, y - 18, 16, bold: true, right: true)
        put("Paid with card ending 4417. Thank you.", 36, 40, 11, grey: true)
        NSGraphicsContext.restoreGraphicsState()
        c.endPDFPage(); c.closePDF()
    }
}
