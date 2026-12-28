import AppKit
import ScreenCaptureKit
import SwiftUI

extension Probes {
    /// `--drops-probe`: the dock's own drag code against a real Finder window and a TextEdit document.
    /// An agent dropped alone or from the group basket must land on exactly what is under it, and the bubble must say
    /// so. Then what an agent is told about the user's screen, which is how "this" and "that" get their meaning.
    /// The probe plays the user's hand, so the real pointer never moves. No model calls, unless SQUADDIVE_DROP_LIVE=1: then
    /// the agents also do what the bubble says (three short requests on Sonnet) and their answers are checked.
    /// SQUADDIVE_DROP_FRAMES=<folder> also records it (only SquadDive's panels, the sample window and a plain backdrop).
    /// With `--record-drops-only`, stop after the two Finder examples, before the ones that open TextEdit.
    @MainActor static func drops() async {
        NSApp.setActivationPolicy(.accessory)
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let recordOnly = CommandLine.arguments.contains("--record-drops-only")
        // SQUADDIVE_FILM=<file.mp4> films one agent and a group at the screen's own size, on SQUADDIVE_DROP_FOLDER, with real answers.
        let film = env["SQUADDIVE_FILM"].flatMap { f in env["SQUADDIVE_DROP_FOLDER"].map { (URL(fileURLWithPath: f), URL(fileURLWithPath: $0)) } }
        let live = env["SQUADDIVE_DROP_LIVE"] == "1" || film != nil
        if recordOnly && (env["SQUADDIVE_DATA_DIR"]?.isEmpty != false || env["SQUADDIVE_DROP_FRAMES"]?.isEmpty != false) {
            check(false, "recording needs an isolated data folder and a frame directory")
            return
        }
        Crew.shared.load()
        if film != nil, Crew.shared.agents.isEmpty { for n in ["Maya", "Atlas", "Iris"] { var a = Crew.shared.add(n); a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }; Crew.shared.load() }
        guard let maya = Crew.shared.agent(named: "maya"), let atlas = Crew.shared.agent(named: "atlas"), let iris = Crew.shared.agent(named: "iris") else {
            check(false, "default crew has Maya, Atlas and Iris"); return
        }
        let before = NSWorkspace.shared.frontmostApplication, pointer0 = NSEvent.mouseLocation

        if live {
            guard env["SQUADDIVE_DATA_DIR"] != nil else { check(false, "live drops need a scratch SQUADDIVE_DATA_DIR"); return }
            Extensions.importsClaudeSkills = false; Extensions.shared.reload()
            for var a in Crew.shared.agents { a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }
            Crew.shared.load(); GroupChats.shared.load(); UndoJournal.shared.start()
        }
        /// Waits for the agents to finish; nil when they don't.
        func finished(_ limit: Double = 120) async -> Double? {
            let t0 = Date()
            await wait(1.5)
            while !Crew.shared.busySessions.isEmpty { if Date().timeIntervalSince(t0) > limit { return nil }; await wait(0.25) }
            return Date().timeIntervalSince(t0)
        }
        // A sample folder, shown in its own Finder window.
        let root = URL(fileURLWithPath: "/Users/Shared/Deal Room", isDirectory: true)
        guard !fm.fileExists(atPath: root.path) else { check(false, "\(root.path) already exists; move it away first"); return }
        if let film { try? fm.copyItem(at: film.1, to: root) } else { try? fm.createDirectory(at: root.appendingPathComponent("Signed"), withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        let contract = film == nil ? "Contract v2.txt" : "Contract v2.docx"
        for (name, text) in [("Contract v2.txt", "Payment terms: net 60.\nRenewal notice: 60 days before the term ends.\n"),
                             ("Order form.txt", "Payment terms: net 30.\nRenewal notice: 30 days before the term ends.\n"),
                             ("Pricing.csv", "Plan,Seats,Monthly\nTeam,25,40\nBusiness,100,32\n")] where film == nil {
            try? text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let backdrop = UIDemo.showBackdrop(film != nil ? [] : [Color(red: 0.05, green: 0.14, blue: 0.35), Color(red: 0.11, green: 0.34, blue: 0.73), Color(red: 0.41, green: 0.67, blue: 0.96)]); defer { backdrop.close() }
        // Recording: in front of the user's own windows, so none of them is dropped on or named.
        if film != nil || env["SQUADDIVE_DROP_FRAMES"]?.isEmpty == false { backdrop.level = .normal; backdrop.orderFrontRegardless() }
        let screen = NSScreen.main!, vf = screen.visibleFrame, top = screen.frame.maxY
        let dock = DockController(), bubble = DropBubbleController()
        var hand = NSPoint(x: vf.midX, y: vf.midY), shift = false
        dock.pointer = { hand }; dock.shiftHeld = { shift }
        bubble.beside = { dock.frame }
        var dropped: (who: [String], target: DropTarget)?
        dock.onDrop = { a, t, p in dropped = ([a.name], t); bubble.open(agent: a, target: t, at: p) }
        dock.onGroupDrop = { m, t, p in dropped = (m.map(\.name), t); bubble.open(team: m, target: t, at: p) }
        bubble.onRun = { CommandRouter.handle($2, explicitAgent: $0, viaVoice: false, context: $1.contextLine, attachments: $1.paths) }
        bubble.onRunGroup = { GroupChats.shared.start(members: $0, target: GroupTarget($1), request: $2, show: false) }
        dock.snap(to: .right); dock.show(); await wait(1.2)
        defer { dock.hide() }

        let dockTop = top - dock.frame.maxY
        var win = film == nil ? CGRect(x: vf.maxX - 840, y: dockTop + 30, width: 600, height: 300) : CGRect(x: vf.maxX - 1060, y: 180, width: 800, height: 340)      // top-left origin
        // An open macOS prompt can't be dropped on, so the sample window goes beside it.
        let prompts = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ["UserNotificationCenter", "SecurityAgent"].contains($0[kCGWindowOwnerName as String] as? String ?? "") }
            .compactMap { ($0[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } }
            .filter { $0.intersects(win) }
        if let edge = prompts.map(\.maxX).max(), vf.maxX - 130 - edge > 480 {
            win = CGRect(x: edge + 12, y: win.minY, width: vf.maxX - 130 - edge - 12, height: win.height)
            print("(a macOS prompt is open: the sample window is beside it)")
        }
        let made = ScriptRunner.run("""
        tell application "Finder"
          set w to make new Finder window to (POSIX file "\(root.path)" as alias)
          set bounds of w to {\(Int(win.minX)), \(Int(win.minY)), \(Int(win.maxX)), \(Int(win.maxY))}
          set current view of w to icon view
          set toolbar visible of w to false
          set arrangement of icon view options of w to arranged by name
          set icon size of icon view options of w to \(film == nil ? 64 : 112)
          return id of w
        end tell
        """, language: .appleScript)
        guard made.ok, let finderID = Int(made.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { check(false, "a Finder window for the sample folder (\(made.output))"); return }
        defer { _ = ScriptRunner.run("tell application \"Finder\" to close Finder window id \(finderID)", language: .appleScript) }
        /// Puts an app's window on top once the user's hands are off the keyboard and mouse, so nothing of theirs covers it.
        func front(_ bundle: String, _ raise: String) async -> Bool {
            for _ in 0..<40 {
                let idle = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 9
                if idle > 1.5 {
                    _ = ScriptRunner.run("tell application id \"\(bundle)\"\nactivate\n\(raise)\nend tell", language: .appleScript)
                    await wait(0.5)
                    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle { return true }
                }
                await wait(0.75)
            }
            return false
        }
        func finder() async -> Bool { await front("com.apple.finder", "set index of Finder window id \(finderID) to 1") }
        guard await finder() else { check(false, "the sample window is in front (the Mac was in use)"); return }
        await wait(0.6)

        // Recording: the sample Finder window, SquadDive's panels and the backdrop; nothing else on the screen.
        let region = CGRect(x: win.minX - 60, y: dockTop - 20, width: vf.maxX - win.minX + 60, height: dock.frame.height + 40)
        let recorder = env["SQUADDIVE_DROP_FRAMES"].map { dir in Task { await record(region, finderTitle: root.lastPathComponent, to: URL(fileURLWithPath: dir)) } }
        defer { recorder?.cancel() }
        let camera = Camera(), hud = film.map { _ in HUDController() }
        if let film {
            let id = AppWindows.list(pid: NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 0).first { $0.title == root.lastPathComponent }?.id
            guard let id else { check(false, "the sample window can be filmed"); return }
            await camera.start(to: film.0, bundles: ["com.apple.finder"], without: [], only: [id])
            if let p = camera.problem { check(false, p); return }
            line(String(format: "at %.2f start", Date().timeIntervalSince1970)); await wait(1)
        }

        /// Where an item's icon is, in global top-left coordinates.
        func icon(_ name: String) -> CGPoint? {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else { return nil }
            func find(_ el: AXUIElement, _ depth: Int) -> CGPoint? {
                if let f: String = AX.attr(el, kAXFilenameAttribute), f == name, let r = place(el), win.contains(CGPoint(x: r.midX, y: r.midY)) { return CGPoint(x: r.midX, y: r.midY) }
                guard depth < 14, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) else { return nil }
                for k in kids { if let p = find(k, depth + 1) { return p } }
                return nil
            }
            return find(AXUIElementCreateApplication(pid), 0)
        }
        func place(_ el: AXUIElement) -> CGRect? {
            guard let pv: AXValue = AX.attr(el, kAXPositionAttribute), let sv: AXValue = AX.attr(el, kAXSizeAttribute) else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
            return CGRect(origin: p, size: s)
        }
        func cocoa(_ p: CGPoint) -> NSPoint { NSPoint(x: p.x, y: top - p.y) }
        /// Moves the hand there the way a person would, calling the dock's drag handler all the way.
        func glide(to end: NSPoint, _ seconds: Double = 0.9, _ step: () -> Void) async {
            let start = hand, n = Int(seconds * 60)
            for i in 1...n {
                let t = Double(i) / Double(n), e = t * t * (3 - 2 * t)
                hand = NSPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e + sin(t * .pi) * 26)
                step(); await wait(1.0 / 60)
            }
            for _ in 0..<12 { step(); await wait(1.0 / 60) }
        }
        func orb(_ a: AgentProfile) -> NSPoint { dock.orbCenter(a.id) ?? dock.frame.center }
        func drag(_ a: AgentProfile, to p: NSPoint) async {
            dropped = nil; hand = orb(a)
            await glide(to: p) { dock.orbDragChanged(a) }
            await wait(0.45); dock.orbDragEnded(a); await wait(0.9)
        }
        func type(_ s: String) async { for c in s { bubble.text.append(c); await wait(0.028) } }
        func same(_ p: String?, _ u: URL) -> Bool { p.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == u.standardizedFileURL.path }

        line("— Dropping one agent —")
        mark("one", env)
        if film != nil {} else if await finder(), let p = icon("Signed") {
            await drag(maya, to: cocoa(p))
            check(dropped?.target.kind == .folder && same(dropped?.target.path, root.appendingPathComponent("Signed")), "on a folder's icon: that folder (\(dropped?.target.path ?? "nothing"))")
            bubble.close(); await wait(0.5)
        } else { check(false, "found the folder's icon") }
        if await finder(), let p = icon(contract) {
            await drag(maya, to: cocoa(p))
            check(dropped?.target.kind == .file && same(dropped?.target.path, root.appendingPathComponent(contract)), "on a file's icon: that file")
            check(bubble.isOpen && bubble.agent?.id == maya.id && !bubble.isGroup, "the bubble opens for \(maya.name) and that file")
            await type("What are the payment terms here?"); await wait(1.0)
            if live {
                bubble.submit()
                let s = await finished(), answer = Crew.shared.session(for: maya).finalText
                check(s != nil && answer.contains("60") && (answer.range(of: "30").map { answer.range(of: "60")!.lowerBound < $0.lowerBound } ?? true), "\(maya.name) answers from that file, in \(Int(s ?? 0)) s: \(answer.prefix(160))")
                if film != nil { line(String(format: "at %.2f answered", Date().timeIntervalSince1970)); await wait(5) }
            }
            bubble.close(); await wait(0.5)
        } else { check(false, "found the file's icon") }

        line("— Dropping a group —")
        if film != nil {
            Crew.shared.session(for: maya).hudVisible = false; await wait(1)
            line(String(format: "at %.2f group", Date().timeIntervalSince1970)); await wait(0.8)
        }
        mark("group", env)
        let basketAt = NSPoint(x: win.maxX - 40, y: top - win.maxY - 90)
        for a in [maya, atlas, iris] {
            hand = orb(a); shift = true
            await glide(to: basketAt, 0.6) { dock.orbDragChanged(a) }
            dock.orbDragEnded(a); shift = false; await wait(0.35)
        }
        check(dock.basket.map(\.name) == [maya.name, atlas.name, iris.name], "⇧-drag collects the selected agents in the basket")
        _ = await finder()
        dropped = nil; hand = dock.basketPanel?.frame.center ?? basketAt
        // An empty spot in the window stands for the folder it shows.
        await glide(to: cocoa(CGPoint(x: win.midX - 120, y: win.maxY - 40))) { dock.basketDragChanged() }
        await wait(0.45); dock.basketDragEnded(); await wait(0.9)
        check(dropped?.who == [maya.name, atlas.name, iris.name] && dropped?.target.kind == .folder && same(dropped?.target.path, root), "dropping the basket in the window puts all three on the folder it shows")
        check(bubble.isGroup && dock.basket.isEmpty, "the bubble is for the group and the basket is empty again")
        await type(film == nil ? "Compare these and flag what conflicts" : "Compare the contract with the order form. Check that the prices add up. Draft a note to Jake about whatever conflicts."); await wait(film == nil ? 1.2 : 2.2)
        if live {
            bubble.submit()
            let s = await finished(240), room = GroupChats.shared.rooms.first
            let posts = (room?.messages ?? []).filter { $0.kind != .user }, all = posts.map(\.text).joined(separator: " ")
            check(s != nil && ["60", "30"].allSatisfy { all.range(of: "net[ -]?\($0)", options: [.regularExpression, .caseInsensitive]) != nil }, "the group finds that net 60 and net 30 conflict, in \(Int(s ?? 0)) s")
            for m in posts { line("    \(m.from): \(m.text.replacingOccurrences(of: "\n", with: " ").prefix(220))") }
            if let room {
                if film != nil { line(String(format: "at %.2f done", Date().timeIntervalSince1970)); await wait(3); bubble.close() }
                ChatWindowController.shared.showGroup(room.id)
                if film != nil { ChatWindowController.shared.place(NSRect(x: vf.maxX - 1250, y: top - 945, width: 1130, height: 790)); await wait(7) }
                await wait(2)
                if let n = ChatWindowController.shared.windowNumber { try? await UIDemo.captureWindow(n, to: Brand.dataDir.appendingPathComponent("group.png")) }
                ChatWindowController.shared.close()
            }
        }
        bubble.close(); await wait(0.5)
        mark("end", env)
        recorder?.cancel()
        if film != nil { line(String(format: "at %.2f end", Date().timeIntervalSince1970)); await camera.stop(); _ = hud }
        if recordOnly || film != nil { before?.activate(); return }

        line("— Dropping on an app window and on nothing —")
        let doc = root.appendingPathComponent("Order form.txt")
        // Opened and placed without a script, so nothing depends on macOS letting this copy steer TextEdit.
        let te = "com.apple.TextEdit", there = Set(UserApps.running(bundleID: te).map { AppWindows.list(pid: $0.processIdentifier).map(\.id) } ?? [])
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: te) {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            _ = try? await NSWorkspace.shared.open([doc], withApplicationAt: app, configuration: cfg)
        }
        var note: (pid: pid_t, id: CGWindowID, el: AXUIElement)?
        for _ in 0..<40 where note == nil {
            await wait(0.15)
            if let a = UserApps.running(bundleID: te), let w = AppWindows.list(pid: a.processIdentifier).first(where: { $0.onScreen && !there.contains($0.id) }),
               let el = AppWindows.element(w.id, pid: a.processIdentifier) { note = (a.processIdentifier, w.id, el) }
        }
        guard let note else { check(false, "the document opened in TextEdit"); return }
        defer { if let x: AXUIElement = AX.attr(note.el, kAXCloseButtonAttribute) { AXUIElementPerformAction(x, kAXPressAction as CFString) } }
        var at = win.origin, size = win.size
        AXUIElementSetAttributeValue(note.el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &at)!)
        AXUIElementSetAttributeValue(note.el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        func frontNote() async {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(note.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(note.el, kAXRaiseAction as CFString)
            await wait(0.6)
        }
        await frontNote()
        await drag(atlas, to: cocoa(CGPoint(x: win.midX, y: win.midY)))
        check(dropped?.target.kind == .app && dropped?.target.appName == "TextEdit" && dropped?.target.title.contains("Order form") == true, "on an app's window: that app and window (\(dropped?.target.shortLabel ?? "nothing"))")
        if live {
            // The agent's own pointer and keyboard, wherever the request came from: a drop, a chat, a group. Live mode is off all along.
            AgentCursors.shared.enabled = true
            AgentCursors.shared.homeOf = { dock.orbCenter($0) }
            func words() -> String {
                func find(_ e: AXUIElement, _ depth: Int) -> String? {
                    if (AX.attr(e, kAXRoleAttribute) as String?) == kAXTextAreaRole { return AX.attr(e, kAXValueAttribute) }
                    guard depth < 6, let kids: [AXUIElement] = AX.attr(e, kAXChildrenAttribute) else { return nil }
                    for k in kids { if let t = find(k, depth + 1) { return t } }
                    return nil
                }
                return find(note.el, 0) ?? ""
            }
            /// Runs until everybody is done; who had a pointer out, by name.
            func watched(_ limit: Double) async -> (Double?, Set<String>) {
                let t0 = Date(); var out: Set<String> = []
                await wait(0.5)
                while true {
                    for c in AgentCursors.shared.cursors.values { out.insert(c.hand.name) }
                    if Crew.shared.busySessions.isEmpty, Date().timeIntervalSince(t0) > 2 { return (Date().timeIntervalSince(t0), out) }
                    if Date().timeIntervalSince(t0) > limit { return (nil, out) }
                    await wait(0.1)
                }
            }
            func result(_ how: String, _ who: [AgentProfile], _ typed: [String], _ r: (Double?, Set<String>)) {
                let t = words()
                check(r.0 != nil && typed.allSatisfy(t.contains), "\(how): typed into the window, in \(Int(r.0 ?? 0)) s")
                check(who.allSatisfy { r.1.contains($0.name) }, "\(how): with its own pointer (\(r.1.sorted().joined(separator: ", ").ifEmpty("nobody")))")
            }
            await type("Type a new last line here in the window: Checked by Atlas"); bubble.submit()
            result("dropped on the window", [atlas], ["Checked by Atlas"], await watched(90))
            bubble.close(); await wait(0.4)
            CommandRouter.handle("In the TextEdit window with the order form, type a new last line: Seen by Iris", explicitAgent: iris, viaVoice: false)
            result("asked in its chat", [iris], ["Seen by Iris"], await watched(90))
            for a in [maya, iris] {
                hand = orb(a); shift = true
                await glide(to: basketAt, 0.5) { dock.orbDragChanged(a) }
                dock.orbDragEnded(a); shift = false; await wait(0.35)
            }
            await frontNote()
            dropped = nil; hand = dock.basketPanel?.frame.center ?? basketAt
            await glide(to: cocoa(CGPoint(x: win.midX, y: win.midY))) { dock.basketDragChanged() }
            await wait(0.45); dock.basketDragEnded(); await wait(0.9)
            check(bubble.isGroup && dropped?.target.appName == "TextEdit", "the group lands on the window")
            await type("Each of you types a new last line here in the window yourself: Signed, and your name"); bubble.submit()
            let r = await watched(150), t = words()
            check(r.0 != nil && t.contains("Signed") && t.components(separatedBy: "Maya").count > 1 && t.components(separatedBy: "Iris").count > 2, "a group on the window: both typed into it, in \(Int(r.0 ?? 0)) s")
            check([maya, iris].allSatisfy { r.1.contains($0.name) }, "a group on the window: each with its own pointer (\(r.1.sorted().joined(separator: ", ")))")
            line("    the document now: " + t.replacingOccurrences(of: "\n", with: " | ").suffix(300))
            await frontNote()
        }
        bubble.close(); await wait(0.4)
        await drag(atlas, to: orb(iris))
        check(dropped == nil && !bubble.isOpen, "let go over the dock: nothing happens")

        line("— What \"this\" means —")
        // The user selects a line; the agent is told the app, the window, the document and the selection.
        if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first?.processIdentifier {
            await frontNote()
            if let el: AXUIElement = AX.attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) {
                var r = CFRange(location: 0, length: 22)
                if let v = AXValueCreate(.cfRange, &r) { AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) }
            }
            await wait(0.4)
            let seen = WorldState.shared.snapshot()
            check(seen.contains("frontmost_app: TextEdit"), "the agent is told which app the user is in")
            check(seen.contains("selected_text: Payment terms: net 30."), "the selected text")
            check(seen.contains("open_document: ") && seen.contains("Order%20form.txt") || seen.contains("Order form.txt"), "the open document")
            if live {
                CommandRouter.handle("What does this mean? One sentence.", explicitAgent: Crew.shared.chief, viaVoice: false)
                let s = await finished(), answer = Crew.shared.session(for: Crew.shared.chief).finalText
                check(s != nil && answer.contains("30"), "asked \u{201C}what does this mean?\u{201D}, SquadDive explains the selected line, in \(Int(s ?? 0)) s: \(answer.prefix(200))")
                line(String(format: "    model cost ≈ $%.2f", Crew.shared.sessions.reduce(0) { $0 + $1.costUSD }))
            }
        }
        check(hypot(NSEvent.mouseLocation.x - pointer0.x, NSEvent.mouseLocation.y - pointer0.y) < 3, "the real pointer never moved (fails if you moved it)")
        before?.activate()
    }

    /// Notes when each part starts, so the recording can be cut.
    private static func mark(_ name: String, _ env: [String: String]) {
        guard let dir = env["SQUADDIVE_DROP_FRAMES"] else { return }
        let s = "\(name) \(Int(Date().timeIntervalSince1970 * 1000))\n", f = URL(fileURLWithPath: dir).appendingPathComponent("marks.txt")
        try? (((try? String(contentsOf: f, encoding: .utf8)) ?? "") + s).write(to: f, atomically: true, encoding: .utf8)
    }

    @MainActor static func record(_ r: CGRect, finderTitle: String, to dir: URL) async {
        let me = ProcessInfo.processInfo.processIdentifier
        while !Task.isCancelled {
            let next = Date().addingTimeInterval(1.0 / 15)
            if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
               let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
                let shown = c.windows.filter { $0.owningApplication?.processID == me || ($0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.title == finderTitle) }
                let cfg = SCStreamConfiguration(); cfg.showsCursor = false
                cfg.sourceRect = r; let k = NSScreen.main?.backingScaleFactor ?? 1; cfg.width = Int(r.width * k); cfg.height = Int(r.height * k)
                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, including: shown), configuration: cfg) {
                    try? NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.95])?
                        .write(to: dir.appendingPathComponent("f\(Int(Date().timeIntervalSince1970 * 1000)).jpg"))
                }
            }
            let left = next.timeIntervalSinceNow; if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
        }
    }
}

extension Probes {
    /// `--key-probe`: the check the setup window makes before it saves a key. Free: it only lists models.
    static func keys() async {
        for (p, fake) in [(Settings.Provider.anthropic, "sk-ant-not-a-real-key"), (.openai, "sk-not-a-real-key")] {
            print("\(await KeyCheck.run(fake, for: p) == .rejected ? "✓" : "✗") \(p.label) refuses a made-up key")
            if ProcessInfo.processInfo.environment["SQUADDIVE_KEYCHAIN"] != nil {   // never over the real key
                let saved = p == .anthropic ? Settings.shared.saveAPIKey(fake) : Settings.shared.saveOpenAIKey(fake)
                print("\(saved && Settings.shared.hasKey(for: p) ? "✓" : "✗") \(p.label) key saved to the test Keychain entry")
                continue
            }
            guard let k = Settings.shared.key(for: p) else { print("- no \(p.label) key here to check"); continue }
            print("\(await KeyCheck.run(k, for: p) == .ok ? "✓" : "✗") \(p.label) accepts the stored key")
        }
        fflush(stdout)
    }
}
