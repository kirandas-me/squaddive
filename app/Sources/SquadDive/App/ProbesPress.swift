import AppKit
import SwiftUI

/// `SquadDive --press-probe <place,…|all>`: goes to each page of the window and presses every button on it, one at a time, and says which
/// did nothing, held the app up, or never came back. For a copy with its own ID and data. What would leave the app (a page in the browser,
/// Finder, a file window, the clipboard) is only noted; what would make macOS ask something, make a sound or fetch a big file is left out.
@MainActor
enum PressProbe {
    private static var outside: [String] = []
    private static var menu: NSMenu?
    private static var slowest = 0.0, last = Date()
    private static func say(_ s: String) { print(s); fflush(stdout) }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    struct Thing { var label: String; var role: String; var value: String; var frame: NSRect; var element: NSObject; var enabled: Bool; var chosen = false }

    static let leftOut = #"(?i)^(quit|restart|talk|live|watch and learn|dictat|hear|play|listen|preview|allow|turn on|grant|request|download|get |install|record|teach|try it|start listening|reveal|show me|update now|unlock|minimi|zoom|full ?screen|split view|use my location|wake word|answer only|index my|re-index|start tunnel|live mode|(tue|wed|thu|fri|sat|sun) ·|ask$)|microphone|voice sample|contacts|^apple$|^parakeet$|^qwen3$|lm studio|your server|codex|chatgpt|gemma|ollama"#

    static func places() -> [(String, () -> Void)] {
        let c = ChatWindowController.shared
        var out: [(String, () -> Void)] = Crew.shared.agents.prefix(1).map { a in ("chat", { c.look(at: a.id) }) }
        if let r = GroupChats.shared.rooms.first { out.append(("group", { c.showGroup(r.id) })) }
        out.append(("details", { if let a = Crew.shared.agents.last { c.look(at: a.id) }; c.over = .details }))
        out.append(("background", { c.over = .background }))
        out.append(("board", { c.go(.dashboard) }))
        for t in ExtensionsPage.Tab.allCases { out.append(("connectors." + t.rawValue.lowercased(), { ExtensionsNav.shared.tab = t; ExtensionsNav.shared.open(.list); c.go(.connectors) })) }
        for id in ["linear", "google", "github", "stripe"] { out.append(("service." + id, { ExtensionsNav.shared.open(.service(id)); c.go(.connectors) })) }
        out.append(("connectors.custom", { ExtensionsNav.shared.open(.custom); c.go(.connectors) }))
        for t in SettingsTab.allCases { out.append(("settings." + t.rawValue.lowercased(), { c.go(.settings, settingsTab: t) })) }
        out.append(("tasks", { c.go(.tasks) }))
        out.append(("memory", { c.memoryTab = .knowledge; c.go(.memory) })); out.append(("people", { c.memoryTab = .people; c.go(.memory) }))
        out.append(("runs", { c.activityTab = .runs; c.go(.activity) })); out.append(("files", { c.activityTab = .files; c.go(.activity) }))
        return out
    }

    static func run(_ which: String) async {
        guard Bundle.main.bundleIdentifier != Brand.bundleID, ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { say("needs a copy of the app with its own ID and data"); return }
        hold()
        let on = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: on) { NSApp.perform(on, with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString) }
        let beat = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { slowest = max(slowest, Date().timeIntervalSince(last)); last = Date() } }
        RunLoop.main.add(beat, forMode: .common)
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in MainActor.assumeIsolated { menu = n.object as? NSMenu } }
        // As when somebody opens it: macOS doesn't let an app started from a shell come to the front by itself.
        // The checks of the desktop begin before the window was ever open, and coming forward opens it.
        if which == "desk" { await desk(); return }
        await Probes.comeForward()
        if which == "menus" { await menus(); return }
        let c = ChatWindowController.shared, wanted = which.split(separator: ",").map(String.init)
        c.go(.dashboard); await wait(1.2)
        // Tall enough that nothing waits below the fold.
        let free: @convention(block) (AnyObject, NSRect, NSScreen?) -> NSRect = { _, r, _ in r }
        if let w = window, let m = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))) {
            method_setImplementation(m, imp_implementationWithBlock(free))
            w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - 2000, width: w.frame.width, height: 2000), display: true); await wait(0.5)
        }
        if which == "slash" { await slash(); return }
        if which == "sweep" { await sweep(); return }
        if let folder = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_PICTURES"], let w = window {
            for (tag, size) in ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_MIN"] != nil ? [("min", NSSize(width: 760, height: 480))] : [("min", w.contentRect(forFrameRect: NSRect(origin: .zero, size: w.minSize)).size), ("mid", NSSize(width: 1080, height: 720)), ("wide", NSSize(width: 1800, height: 1000))] {
                w.setContentSize(size); await wait(0.3)
                for (name, go) in places() where which == "all" || wanted.contains(where: { name.hasPrefix($0) }) {
                    await settle(go); await wait(0.25)
                    try? picture()?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name.replacingOccurrences(of: " ", with: "-"))_\(tag).png"))
                }
            }
            say("press: pictures taken"); return
        }
        var pressed = 0, dead = 0, slow = 0, rail = false
        for (name, go) in places() where which == "all" || wanted.contains(where: { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + " ") }) {
            await settle(go)
            var spots = Set<String>()
            let list = things().filter { t in isButton(t) && t.enabled && (!rail || !onRail(t)) && spots.insert("\(Int(t.frame.midX / 3)) \(Int(t.frame.midY / 3))").inserted }
            rail = true
            var count: [String: Int] = [:]
            say("== \(name): \(list.count) to press")
            if ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_LIST"] != nil { say("   " + list.map { "\($0.role.dropFirst(2)):\($0.label.prefix(46))" }.joined(separator: " | ")); continue }
            for t in list {
                let k = t.role + "|" + t.label, n = count[k, default: 0]; count[k] = n + 1
                let title = "\(t.label.isEmpty ? "(no name)" : String(t.label.prefix(60)))\(n > 0 ? " #\(n + 1)" : "")"
                if t.label.isEmpty, name.hasSuffix("other apps") { say("   – (no name) [\(t.role)]: left out"); continue }
                if let only = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_ONLY"], t.label.range(of: only, options: .regularExpression) == nil { continue }
                if t.label.range(of: leftOut, options: .regularExpression) != nil { say("   – \(title): left out"); continue }
                if n > 1 { continue }   // the same button on row after row
                await settle(go)
                guard let now = things().filter({ $0.role + "|" + $0.label == k }).dropFirst(n).first else { say("   ? \(title): gone when it was its turn"); continue }
                let r = await press(now)
                if let folder = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_AFTER"] {
                    let file = "\(name) \(title)".replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
                    try? picture()?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file + ".png"))
                }
                pressed += 1
                if r.ms > 250 { slow += 1 }
                if r.what.isEmpty { dead += 1 }
                say("   \(r.what.isEmpty ? "✗ NOTHING" : "✓") \(title) [\(now.role)\(window?.isKeyWindow == true ? "" : ", window not in front")]\(t.label.isEmpty || r.what.isEmpty ? " at \(Int(now.frame.midX - (window?.frame.minX ?? 0))),\(Int((window?.frame.maxY ?? 0) - now.frame.midY))" : ""): \(r.what)\(r.ms > 250 ? " — HELD UP \(r.ms) ms" : "")")
                // Every line of a menu too.
                for i in r.items.indices where r.items[i].on {
                    let line = r.items[i].title
                    if line.isEmpty || line.range(of: leftOut, options: .regularExpression) != nil { continue }
                    await settle(go)
                    guard let again = things().filter({ $0.role + "|" + $0.label == k }).dropFirst(n).first else { break }
                    let x = await press(again, line: i)
                    pressed += 1; if x.what.isEmpty { dead += 1 }; if x.ms > 250 { slow += 1 }
                    say("      \(x.what.isEmpty ? "✗ NOTHING" : "✓") \(title) › \(line.prefix(50)): \(x.what)\(x.ms > 250 ? " — HELD UP \(x.ms) ms" : "")")
                }
            }
        }
        say("press: \(pressed) pressed, \(dead) did nothing, \(slow) held the app up")
    }

    // MARK: Commands with a slash

    /// `--press-probe slash`: types into the message box of a chat and of a group with real key events, and uses the list of commands.
    /// Asks every page what is under the pointer, all over it, while the pages change. Run it with MallocScribble=1 and
    /// whatever was let go too early crashes here.
    private static func sweep() async {
        guard let w = window, let top = w.contentView?.superview else { return }
        let end = Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["SQUADDIVE_SWEEP"] ?? "") ?? 60)
        var asked = 0, rounds = 0
        while Date() < end {
            for (_, go) in places().shuffled() {
                go()
                for _ in 0..<6 {
                    for x in stride(from: 6, to: top.bounds.width, by: 37) { for y in stride(from: 6, to: top.bounds.height, by: 41) { _ = top.hitTest(NSPoint(x: x, y: y)); asked += 1 } }
                    await wait(0.03)
                }
            }
            rounds += 1
        }
        say("   ✓ \(asked) places asked in \(rounds) rounds of \(places().count) pages, still running")
    }

    private static func slash() async {
        let c = ChatWindowController.shared, codes: [String: (UInt16, Int)] = ["up": (126, 0xF700), "down": (125, 0xF701), "return": (36, 13), "esc": (53, 27)]
        func key(_ k: String) async {
            let code = codes[k]?.0 ?? 0, chars = codes[k].map { String(UnicodeScalar($0.1)!) } ?? k
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                if let w = window, let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: code > 120 ? [.numericPad, .function] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                            context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(0.06)
        }
        func type(_ s: String) async { for x in s { await key(String(x)) }; await wait(0.3) }
        func listed() -> Int { things().filter { $0.label.hasPrefix("/") }.count }
        func expect(_ ok: Bool, _ what: String) { say("   \(ok ? "✓" : "✗ FAILED") \(what)") }
        func keep(_ name: String) {
            guard let f = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_PICTURES"] else { return }
            try? picture()?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: f).appendingPathComponent("slash_\(name).png"))
        }
        window?.setContentSize(NSSize(width: 1000, height: 640))
        guard let a = Crew.shared.agents.first else { return }
        c.look(at: a.id); c.draft = ""; await wait(0.8); c.wantsFocus.toggle(); await wait(0.3)
        await type("/"); expect(c.draft == "/" && listed() == 6, "/ shows the commands (\(listed()), “\(c.draft)”)"); keep("chat")
        await key("down"); await key("down"); await wait(0.3); keep("chat_third")
        await key("return"); await wait(0.3); expect(c.draft == "/every " && listed() == 0, "two down and Return write the third (“\(c.draft)”)")
        await type("0m look"); await key("return"); await wait(0.3); expect(c.draft == "/every 0m look" && c.problem != nil, "one that can't be read stays, with a reason (\(c.problem ?? "none"))"); keep("problem")
        await type("!"); expect(c.draft == "/every 0m look!", "and typing goes on behind it (“\(c.draft)”)")
        c.draft = ""; await wait(0.2); await type("/ta"); expect(listed() >= 2, "/ta shows what begins like that (\(listed()))")
        await key("esc"); await wait(0.3); expect(listed() == 0 && c.draft == "/ta", "Esc puts the list away and leaves the words")
        await type("sk Buy milk"); await key("return"); await wait(0.5)
        expect(c.draft.isEmpty && TaskBoard.shared.tasks.contains { $0.title == "Buy milk" && $0.agentID == a.id }, "/task adds one for this agent"); keep("done")
        expect(c.session.transcript.suffix(2).map(\.text) == ["/task Buy milk", "Added to the board: Buy milk"] && !c.session.isBusy, "and the chat says so, without a model")
        guard let g = GroupChats.shared.rooms.first else { return }
        c.showGroup(g.id); c.draft = ""; await wait(0.8); c.wantsFocus.toggle(); await wait(0.3)
        await type("/"); expect(c.draft == "/" && things().contains { $0.label.hasPrefix("/task") } && !things().contains { $0.label.hasPrefix("/goal") }, "a group offers only what needs no agent (\(listed()))"); keep("group")
        await type("goal x"); await key("return"); await wait(0.3); expect(c.draft == "/goal x" && c.problem != nil, "and says so for the others (\(c.problem ?? "none"))")
        c.draft = ""
    }

    // MARK: Beside the window

    /// `--press-probe desk`: the menus and links before the window was open, notices while an agent works, and the dock's own hiding.
    private static func desk() async {
        func expect(_ ok: Bool, _ what: String) { say("   \(ok ? "✓" : "✗ FAILED") \(what)") }
        func press(_ chars: String, _ code: UInt16, in w: NSWindow?) async {
            guard let w, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                  context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(e, atStart: false); await wait(0.25)
        }
        let c = ChatWindowController.shared, bar = CommandBarController(), mine = NSApp.windows.compactMap { $0 as? KeyPanel }.last
        expect(!c.isVisible && NSApp.mainMenu?.item(withTitle: "Edit") != nil, "the menus are there before the window was open")
        bar.show(); await wait(0.8); bar.text = "one"; await wait(0.2)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("two", forType: .string)
        await press("a", 0, in: mine); await press("v", 9, in: mine)
        expect(bar.text == "two", "⌘A and ⌘V work in the command bar (“\(bar.text)”)")
        Inbound.handle(url: URL(string: "squaddive://ask")!, bar: bar); expect(bar.text == "two", "a link without words leaves what is typed")
        bar.text = "/every 0m x"; bar.submit(); await wait(0.3); expect(bar.visible && bar.text == "/every 0m x" && bar.problem != nil, "a command it can't read stays in the bar (\(bar.problem ?? "none"))")
        bar.text = "two"; bar.hide(); await wait(0.4)
        Inbound.handle(url: URL(string: "squaddive://open")!, bar: bar); await wait(0.6)
        expect(c.isVisible && !bar.visible && bar.text == "two", "squaddive://open opens the window and leaves the bar")
        c.close(); await wait(1.2)
        if let i = NSApp.mainMenu?.item(withTitle: "View")?.submenu?.item(withTitle: "Tasks"), let m = i.menu { m.performActionForItem(at: m.index(of: i)); await wait(0.6) }
        expect(c.isVisible && c.route == .tasks, "View › Tasks opens them"); c.close(); await wait(1)

        guard let a = Crew.shared.agents.first else { return }
        let s = Crew.shared.session(for: a)
        s.phase = .acting; s.hudVisible = true
        CommandRouter.toast(a, "Scheduled one"); CommandRouter.toast(a, "Scheduled two"); await wait(0.2)
        func notices() -> [String] { HUDController.shownSessions.filter(\.showsNotice).map(\.finalText) }
        expect(notices() == ["Scheduled two"] && HUDController.shownSessions.contains { $0 === s }, "a notice shows beside the work (\(notices()))")
        BackgroundMode.shared.set(true); CommandRouter.toast(a, "Scheduled three"); await wait(0.2)
        expect(notices() == ["Scheduled three"] && !HUDController.shownSessions.contains { $0 === s }, "and in background mode, where the work doesn't (\(notices()))")
        BackgroundMode.shared.set(false); s.phase = .idle; s.hudVisible = false

        let dock = DockController(); dock.snap(to: .left); dock.show(); await wait(0.8)
        func snap(_ name: String) async {
            guard let folder = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_AFTER"] else { return }
            try? await UIDemo.captureWindow(dock.panel.windowNumber, to: URL(fileURLWithPath: folder).appendingPathComponent("dock-\(name).png"))
        }
        for side in [DockController.Edge.left, .bottom, .floating] {
            dock.snap(to: side); await wait(0.6)
            let open = dock.frame
            await snap("\(side)-full")
            guard let b = things(in: dock.panel).first(where: { $0.label == "Shrink" }) else { expect(false, "the dock has a button to shrink it"); break }
            _ = await Self.press(b); await wait(0.6)
            let one = things(in: dock.panel).filter(isButton)
            expect(dock.small && one.map(\.label) == [Brand.appName] && max(dock.frame.width, dock.frame.height) < 90 && open.insetBy(dx: -2, dy: -2).contains(dock.frame), "\(side): Shrink leaves one small circle where the dock was (\(Int(dock.frame.width))×\(Int(dock.frame.height)))")
            expect(dock.spout(a.id) != nil && dock.orbCenter(a.id).map(dock.frame.contains) == true, "what an agent opens comes out of the circle")
            await snap("\(side)-small")
            if side == .left { for (p, name) in [(AgentSession.Phase.acting, "working"), (.awaitingApproval, "needs-you"), (.idle, "")] { s.phase = p; s.onPhaseChange?(p); await wait(0.6); if !name.isEmpty { await snap(name) } } }
            guard let c = one.first else { break }
            _ = await Self.press(c); await wait(0.7)
            expect(!dock.small && things(in: dock.panel).filter(isButton).count > 5 && abs(dock.frame.midX - open.midX) < 3 && abs(dock.frame.midY - open.midY) < 3, "\(side): a click on it opens the dock again")
        }
        dock.snap(to: .left); await wait(0.6)
        guard let f = NSScreen.screens.first(where: { $0.frame.intersects(dock.frame) })?.frame else { return }
        if dock.frame.contains(NSEvent.mouseLocation) { say("   – the pointer is on the dock, so it won't hide") }
        dock.autoHide = true; await wait(2.2); expect(dock.collapsed && dock.frame.maxX <= f.minX + 8, "the dock hides without having been pointed at (\(Int(dock.frame.maxX - f.minX)))")
        dock.autoHide = false; await wait(0.6); expect(!dock.collapsed && dock.frame.minX >= f.minX, "and comes back when that is off")
        dock.snap(to: .floating); await wait(0.5); dock.autoHide = true; await wait(2.2); expect(dock.edge != .floating && dock.collapsed, "one that floats goes to an edge to hide (\(dock.edge))")
        dock.setAside(true); dock.toggle(); await wait(0.4); expect(dock.hint.visible && !dock.isVisible, "turned off behind the window, it says so (“\(dock.hint.text)”)")
        await wait(2); expect(!dock.hint.visible, "for a moment")
    }

    // MARK: The menus

    /// `--press-probe menus`: uses every item of the menu bar, of the icon next to the clock and of the Dock icon, and looks at what it did.
    private static func menus() async {
        guard let app = NSApp.delegate as? AppDelegate, let icon = app.statusItem?.menu, let bar = NSApp.mainMenu else { say("   ✗ FAILED no menus"); return }
        var tried = Set<String>(), failed = 0
        func expect(_ ok: Bool, _ what: String) { if !ok { failed += 1 }; say("   \(ok ? "✓" : "✗ FAILED") \(what)") }
        func shown(_ m: NSMenu) -> [NSMenuItem] { m.delegate?.menuNeedsUpdate?(m); m.update(); return m.items.filter { !$0.isSeparatorItem && !$0.isHidden } }
        /// Chooses the item that is called `title` now, and says whether `done` came true.
        func use(_ m: NSMenu?, _ name: String, _ title: String, _ what: String, _ done: () -> Bool) async {
            tried.insert(name + title); outside = []; slowest = 0; last = Date()
            guard let m, let i = shown(m).first(where: { $0.title == title || ["Undo", "Redo"].contains(title) && $0.title.hasPrefix(title) }) else { expect(false, "\(name) › \(title) is there"); return }
            guard i.isEnabled else { expect(false, "\(name) › \(title) can be chosen"); return }
            m.performActionForItem(at: m.index(of: i))
            for _ in 0..<40 where !done() { await wait(0.05) }
            expect(done(), "\(name) › \(title): \(what)\(ms > 250 ? " — HELD UP \(ms) ms" : "")"); await wait(0.2)
        }
        /// What would leave the app, or make it hear or record: it has somebody to do it, and can be chosen or not.
        func ready(_ m: NSMenu?, _ name: String, _ title: String, on: Bool = true) {
            tried.insert(name + title)
            guard let m, let i = shown(m).first(where: { $0.title == title }), let a = i.action else { expect(false, "\(name) › \(title) is there"); return }
            let who = NSApp.target(forAction: a, to: i.target, from: i) as? NSObject
            expect(i.isEnabled == on && (!on || who?.responds(to: a) == true), "\(name) › \(title): \(on ? "ready" : "off, there is nothing to do")")
        }
        func menu(_ t: String) -> NSMenu? { bar.item(withTitle: t)?.submenu }
        let c = ChatWindowController.shared, me = Brand.appName

        say("== the icon: " + shown(icon).map(\.title).joined(separator: " · "))
        expect(shown(icon).map(\.title) == ["Open \(me)", "Ask…", "Go Live", dockTitle, "Settings…", "Quit \(me)"], "nothing else is in it at rest")
        c.close(); await wait(1)
        await use(icon, "Icon", "Open \(me)", "the window opens") { c.isVisible }
        await use(icon, "Icon", "Settings…", "they open") { c.route == .settings }
        await use(icon, "Icon", "Ask…", "the bar opens") { NSApp.windows.contains { $0 is KeyPanel && $0.isVisible } }
        key(53, "\u{1b}"); await wait(0.5)
        for _ in 0..<2 { let was = dockTitle; await use(icon, "Icon", was, "the dock follows") { dockTitle != was } }
        ready(icon, "Icon", "Go Live"); ready(icon, "Icon", "Quit \(me)")
        if let a = Crew.shared.agents.first {
            let s = Crew.shared.session(for: a); s.phase = .acting
            expect(shown(icon).contains { $0.title == "Stop Everything" }, "Stop Everything comes while somebody works")
            await use(icon, "Icon", "Stop Everything", "they stop") { !s.isBusy }
            s.phase = .idle; expect(!shown(icon).contains { $0.title == "Stop Everything" }, "and goes after")
        }

        let dockIcon = app.applicationDockMenu(NSApp)
        say("== the Dock icon: " + (dockIcon?.items.map(\.title).joined(separator: " · ") ?? "none"))
        await use(app.applicationDockMenu(NSApp), "Dock", "Ask…", "the bar opens") { NSApp.windows.contains { $0 is KeyPanel && $0.isVisible } }
        key(53, "\u{1b}"); await wait(0.5)
        for _ in 0..<2 { let was = dockTitle; await use(app.applicationDockMenu(NSApp), "Dock", was, "the dock follows") { dockTitle != was } }
        ready(app.applicationDockMenu(NSApp), "Dock", "Go Live")

        say("== the menu bar: " + bar.items.map(\.title).joined(separator: " · "))
        c.show(); await wait(0.6)
        let own = menu(me), file = menu("File"), edit = menu("Edit"), view = menu("View"), agents = menu("Agents"), win = menu("Window"), help = menu("Help")
        await use(own, me, "About \(me)", "the panel opens") { NSApp.windows.contains { $0.isVisible && $0 !== window && $0.className.contains("About") || $0.isVisible && $0.title.contains("About") || $0.isVisible && $0.className == "NSPanel" } }
        for w in NSApp.windows where w.isVisible && w !== window && w.className == "NSPanel" { w.close() }
        await use(own, me, "Check for Updates…", "it looks") { Updater.shared.phase != .idle }
        await use(own, me, "Settings…", "they open") { c.route == .settings }
        for t in ["Hide \(me)", "Hide Others", "Show All", "Quit \(me)"] { ready(own, me, t) }

        let pages: [(String, MainRoute)] = [("Board", .dashboard), ("Chat", .chat), ("Connectors", .connectors), ("Tasks", .tasks), ("Memory", .memory), ("Activity", .activity)]
        for (t, r) in pages { await use(view, "View", t, "the page opens") { c.route == r } }
        await use(view, "View", "In the Background", "the list opens") { c.over == .background }; c.over = nil
        await use(view, "View", "About This Agent", "the details open") { c.over == .details }; c.over = nil
        c.canvasVisible = false; await use(view, "View", "Show Canvas", "it opens") { c.canvasVisible }
        c.go(.tasks); await wait(0.3); await use(view, "View", "Show Canvas", "it comes back from another page") { c.canvasVisible && c.route == .chat }
        await use(view, "View", "Hide Canvas", "it closes") { !c.canvasVisible }
        for _ in 0..<2 { let was = dockTitle; await use(view, "View", was, "the dock follows") { dockTitle != was } }

        await use(file, "File", "New Agent…", "the first questions come") { Welcome.shared.window != nil }; Welcome.shared.cancel(); await wait(0.6)
        await use(file, "File", "New Task", "a task can be written") { c.route == .tasks && things().contains { $0.role == "AXTextField" || $0.role == "AXTextArea" } }
        c.go(.chat); await wait(0.4)
        let talk = Crew.shared.mainSession(of: c.agentID)?.conversationID
        await use(file, "File", "Start Fresh with This Agent", "a new talk begins") { Crew.shared.mainSession(of: c.agentID)?.conversationID != talk || Crew.shared.mainSession(of: c.agentID)?.transcript.isEmpty == true }

        // In the message box, as anyone would: these go to the window in front.
        await Probes.comeForward()
        expect(window?.isKeyWindow == true, "the window is in front")
        c.go(.chat); c.draft = "one two"; c.wantsFocus.toggle(); await wait(0.6)
        let box = NSPasteboard.general
        await use(edit, "Edit", "Select All", "all of it") { (window?.firstResponder as? NSTextView)?.selectedRange().length == 7 }
        await use(edit, "Edit", "Copy", "it is on the clipboard") { box.string(forType: .string) == "one two" }
        await use(edit, "Edit", "Cut", "the box is empty") { c.draft.isEmpty }
        await use(edit, "Edit", "Undo", "it is back") { c.draft == "one two" }
        await use(edit, "Edit", "Redo", "and gone again") { c.draft.isEmpty }
        await use(edit, "Edit", "Paste", "it comes from the clipboard") { c.draft == "one two" }
        c.draft = ""
        let could = UndoJournal.shared.anythingToUndo
        if !could { ready(edit, "Edit", "Undo Last Agent Action", on: false) } else { ready(edit, "Edit", "Undo Last Agent Action") }

        await use(agents, "Agents", "Ask…", "the bar opens") { NSApp.windows.contains { $0 is KeyPanel && $0.isVisible } }
        key(53, "\u{1b}"); await wait(0.5)
        for t in ["Talk", "Go Live", "Watch and Learn", "Record Screen"] { ready(agents, "Agents", t) }
        ready(agents, "Agents", "Stop Everything", on: false)
        for want in [!BackgroundMode.shared.isOn, BackgroundMode.shared.isOn] {
            await use(agents, "Agents", "Background Mode", want ? "on" : "off") { BackgroundMode.shared.isOn == want }
            expect((agents.map(shown)?.first { $0.title == "Background Mode" }?.state == .on) == want, "and its tick says so")
        }
        for want in [!ScreenPrivacy.shared.hideFromCapture, ScreenPrivacy.shared.hideFromCapture] {
            await use(agents, "Agents", "Hide from Screen Sharing", want ? "on" : "off") { ScreenPrivacy.shared.hideFromCapture == want }
            expect((agents.map(shown)?.first { $0.title == "Hide from Screen Sharing" }?.state == .on) == want, "and its tick says so")
        }

        await use(help, "Help", "\(me) Website", "the browser gets it") { outside.contains { $0.contains("squaddive.com") } }
        await Probes.comeForward()
        for t in ["Zoom", "Bring All to Front"] { ready(win, "Window", t) }
        if let to = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_AFTER"] {
            await photograph(icon, to + "/menu-icon.png")
            for i in bar.items { if let m = i.submenu { await photograph(m, to + "/menu-\(i.title.lowercased()).png") } }
        }
        await use(win, "Window", "Zoom", "the size changes") { true }
        await use(win, "Window", "Minimize", "it goes to the Dock") { window?.isMiniaturized == true }
        window?.deminiaturize(nil); await wait(1)
        await use(file, "File", "Close Window", "it closes") { !c.isVisible }

        // Whatever was added to a menu and not to this list.
        for (name, m) in bar.items.compactMap({ i in i.submenu.map { (i.title, $0) } }) + [("Icon", icon)] {
            for i in m.items where !i.isSeparatorItem && !i.isHidden && i.submenu == nil && (i.target === app || i.target === MainMenu.shared) && !tried.contains(name + i.title) && !["Hide Dock", "Show Dock", "Show Canvas", "Hide Canvas"].contains(i.title) { expect(false, "\(name) › \(i.title) was never tried") }
        }
        say("menus: \(tried.count) items tried, \(failed) failed")
    }
    /// Opens a menu over the window for a moment and keeps a picture of it alone.
    private static func photograph(_ m: NSMenu, _ path: String) async {
        guard let v = window?.contentView else { return }
        m.delegate?.menuNeedsUpdate?(m)
        // From the run loop, not from here: an open menu would keep everything that waits for the main actor waiting.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = m.popUp(positioning: nil, at: NSPoint(x: 300, y: 400), in: v) } }
        await wait(0.7)
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let open = all.first { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
        if let n = open?[kCGWindowNumber as String] as? Int { try? await UIDemo.captureWindow(n, to: URL(fileURLWithPath: path)) } else { say("   no picture of \(path)") }
        m.cancelTracking(); await wait(0.4)
    }
    private static var dockTitle: String { (NSApp.delegate as? AppDelegate)?.dock.isVisible == true ? "Hide Dock" : "Show Dock" }

    // MARK: Pressing

    private struct Result { var what: String; var ms: Int; var items: [(title: String, on: Bool)] = [] }

    private static func press(_ t: Thing, line: Int? = nil) async -> Result {
        let before = Look(), shot = picture(); outside = []; menu = nil; slowest = 0; last = Date()
        guard let w = (t.element.value(forKey: "accessibilityWindow") as? NSWindow) ?? window else { return Result(what: "no window", ms: 0) }
        let at = w.convertPoint(fromScreen: NSPoint(x: t.frame.midX, y: t.frame.midY))
        for up in [false, true] {
            if let e = NSEvent.mouseEvent(with: up ? .leftMouseUp : .leftMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: up ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await wait(0.05)
        }
        await wait(0.22)
        if let m = menu {
            let items = m.items.map { (title: $0.hasSubmenu ? "" : $0.title, on: $0.isEnabled && !$0.isSeparatorItem && !$0.hasSubmenu) }
            m.cancelTracking(); await wait(0.15)
            guard let line, items.indices.contains(line) else { return Result(what: "menu: " + m.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: " · ").prefix(160), ms: ms, items: items) }
            let then = Look(); outside = []; slowest = 0; last = Date()
            m.performActionForItem(at: line); await wait(0.5)
            return Result(what: then.difference(Look(), outside), ms: ms)
        }
        var d = before.difference(Look(), outside)
        if d.isEmpty { await wait(0.7); d = before.difference(Look(), outside) }
        if d.isEmpty, t.element.responds(to: NSSelectorFromString("accessibilityPerformPress")) {
            _ = t.element.perform(NSSelectorFromString("accessibilityPerformPress")); await wait(0.5)
            d = before.difference(Look(), outside); if !d.isEmpty { d = "(only with VoiceOver) " + d }
        }
        if d.isEmpty, let a = shot, let b = picture() {
            let n = changed(a, b); if n > 40 { d = "looks different (\(n) points), but VoiceOver can't tell" }
        }
        return Result(what: d, ms: ms)
    }
    private static func picture() -> NSBitmapImageRep? {
        guard let v = window?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: r); return r
    }
    /// How many points differ, right of the rail, on a coarse grid.
    private static func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let p = a.bitmapData, let q = b.bitmapData, a.bytesPerRow == b.bytesPerRow else { return 0 }
        let step = a.bitsPerPixel / 8, scale = a.pixelsWide / max(1, Int(a.size.width)); var n = 0
        for y in stride(from: 0, to: a.pixelsHigh, by: 2 * scale) { for x in stride(from: 90 * scale, to: a.pixelsWide, by: 2 * scale) {
            let i = y * a.bytesPerRow + x * step
            if abs(Int(p[i]) - Int(q[i])) + abs(Int(p[i + 1]) - Int(q[i + 1])) + abs(Int(p[i + 2]) - Int(q[i + 2])) > 36 { n += 1 }
        } }
        return n
    }
    private static var ms: Int { Int(slowest * 1000) }

    /// Back to the page as it was, with nothing open over it.
    private static func settle(_ go: () -> Void) async {
        menu?.cancelTracking()
        let c = ChatWindowController.shared
        let main = window
        for w in NSApp.windows where w.isVisible && w !== main && (w.className.contains("Popover") || w.sheetParent != nil) { if let p = w.sheetParent { p.endSheet(w) } else { w.close() } }
        for _ in 0..<2 { key(53, "\u{1b}"); await wait(0.03) }
        if Welcome.shared.window != nil { Welcome.shared.window?.close(); await wait(0.4) }
        c.over = nil; ExtensionsNav.shared.open(.list)
        c.go(.activity); await wait(0.08); go(); await wait(0.35)
    }
    private static func key(_ code: UInt16, _ ch: String) {
        guard let w = NSApp.keyWindow ?? window, w === window else { return }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
        }
    }

    // MARK: Looking

    private static var window: NSWindow? { NSApp.window(withWindowNumber: ChatWindowController.shared.windowNumber ?? 0) }
    private static func isButton(_ t: Thing) -> Bool { ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXDisclosureTriangle", "AXSwitch"].contains(t.role) }
    private static func onRail(_ t: Thing) -> Bool { t.frame.midX < (window?.frame.minX ?? 0) + 88 }

    static func things(in only: NSWindow? = nil) -> [Thing] {
        guard let w = only ?? window, let v = w.contentView else { return [] }
        var out: [Thing] = [], seen = 0
        func text(_ o: NSObject, _ name: String) -> String { let s = NSSelectorFromString(name); return o.responds(to: s) ? (o.perform(s)?.takeUnretainedValue()).map { "\($0)" } ?? "" : "" }
        func walk(_ e: Any, _ depth: Int) {
            guard depth < 80, seen < 6000, let o = e as? NSObject else { return }
            seen += 1
            let f = (o as? NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .zero, label = ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp"].lazy.map { text(o, $0).components(separatedBy: "{\n")[0].replacingOccurrences(of: "\n", with: " ") }.first { !$0.isEmpty } ?? ""
            let role = text(o, "accessibilityRole"), s = NSSelectorFromString("accessibilityChildren")
            if f.width > 1, f.height > 1, w.frame.contains(NSPoint(x: f.midX, y: f.midY)) {
                out.append(Thing(label: label, role: role, value: text(o, "accessibilityValue"), frame: f, element: o, enabled: (o as? NSAccessibilityProtocol)?.isAccessibilityEnabled() ?? true, chosen: (o as? NSAccessibilityProtocol)?.isAccessibilitySelected() ?? false))
            }
            for c in (o.responds(to: s) ? o.perform(s)?.takeUnretainedValue() as? [Any] : nil) ?? [] { walk(c, depth + 1) }
        }
        walk(v, 0)
        return out
    }

    /// What can be seen, to tell whether a press changed anything.
    @MainActor private struct Look {
        var lines: Set<String> = [], windows: Set<String> = [], clip = NSPasteboard.general.changeCount
        init() {
            for t in PressProbe.things() { lines.insert("\(t.role)|\(t.label)|\(t.value)|\(Int(t.frame.width / 4))|\(t.enabled)|\(t.chosen)") }
            let main = PressProbe.window
            for w in NSApp.windows where w.isVisible && w !== main && w.frame.width > 40 { windows.insert("\(w.className) \(w.title) \(w.windowNumber)") }
        }
        func difference(_ o: Look, _ outside: [String]) -> String {
            var d: [String] = outside
            if o.clip != clip { d.append("copied") }
            let new = o.windows.subtracting(windows); if !new.isEmpty { d.append("opened " + new.map { $0.split(separator: " ").first.map(String.init) ?? "" }.sorted().joined(separator: ", ")) }
            if !windows.subtracting(o.windows).isEmpty { d.append("closed a window") }
            let a = o.lines.subtracting(lines), b = lines.subtracting(o.lines)
            if !a.isEmpty || !b.isEmpty {
                let words = a.compactMap { l -> String? in let p = l.split(separator: "|", omittingEmptySubsequences: false); return p[1].isEmpty ? (p[2].isEmpty ? nil : String(p[2].prefix(28))) : String(p[1].prefix(28)) }.sorted().prefix(3)
                d.append("+\(a.count) −\(b.count)" + (words.isEmpty ? "" : " “\(words.joined(separator: "”, “"))”"))
            }
            return d.joined(separator: "; ").replacingOccurrences(of: "\n", with: " ")
        }
    }

    // MARK: Nothing leaves the app

    private static func hold() {
        let board = NSPasteboard(name: .init("squaddive.press"))
        if let m = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard")) {
            let f: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }; method_setImplementation(m, imp_implementationWithBlock(f))
        }
        func swap(_ c: AnyClass, _ sel: String, _ block: Any) { if let m = class_getInstanceMethod(c, NSSelectorFromString(sel)) { method_setImplementation(m, imp_implementationWithBlock(block)) } }
        func note(_ s: String) { MainActor.assumeIsolated { outside.append(s) } }
        let ws: AnyClass = type(of: NSWorkspace.shared)
        let open: @convention(block) (AnyObject, NSURL) -> Bool = { _, u in note("opens \(u.host ?? u.scheme ?? "")\((u.path ?? "").prefix(40))"); return true }
        swap(ws, "openURL:", open)
        let open2: @convention(block) (AnyObject, NSURL, AnyObject?, AnyObject?) -> Void = { _, u, _, _ in note("opens \(u.absoluteString?.prefix(60) ?? "")") }
        swap(ws, "openURL:configuration:completionHandler:", open2); swap(ws, "openApplicationAtURL:configuration:completionHandler:", open2)
        let show: @convention(block) (AnyObject, NSArray) -> Void = { _, u in note("shows \(u.count) in Finder") }
        swap(ws, "activateFileViewerSelectingURLs:", show)
        let select: @convention(block) (AnyObject, NSString?, NSString?) -> Bool = { _, _, _ in note("shows in Finder"); return true }
        swap(ws, "selectFile:inFileViewerRootedAtPath:", select)
        let modal: @convention(block) (AnyObject) -> Int = { _ in note("asks for a file"); return 0 }
        let begin: @convention(block) (AnyObject, @escaping @convention(block) (Int) -> Void) -> Void = { _, done in note("asks for a file"); done(0) }
        let sheet: @convention(block) (AnyObject, NSWindow, @escaping @convention(block) (Int) -> Void) -> Void = { _, _, done in note("asks for a file"); done(0) }
        for c in [NSSavePanel.self, NSOpenPanel.self] as [AnyClass] { swap(c, "runModal", modal); swap(c, "beginWithCompletionHandler:", begin); swap(c, "beginSheetModalForWindow:completionHandler:", sheet) }
        let alert: @convention(block) (NSAlert) -> Int = { a in note("asks “\(a.messageText.prefix(50))” (\(a.buttons.map(\.title).joined(separator: " / ")))"); return 1001 }
        swap(NSAlert.self, "runModal", alert)
        MCPAuth.openURL = { note("opens \($0.host ?? "") to sign in") }
    }
}

extension Probes {
    /// Puts this copy in front the way a double-click in Finder does.
    static func comeForward() async {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = [Bundle.main.bundlePath]
        try? p.run()
        for _ in 0..<30 where !NSApp.isActive { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(500))
    }
}
