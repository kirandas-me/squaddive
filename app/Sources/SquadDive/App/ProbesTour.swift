import AppKit
import SwiftUI

/// `--tour <folder>`: starts the whole app the way a new user meets it and goes through it with real clicks and keys on its own
/// windows, talking to the real model. Run it from a copy with a bundle ID of its own (settings are kept per ID) and a scratch
/// SQUADDIVE_DATA_DIR. `--watch <bundle ID> <file> <seconds>` films such a copy.
@MainActor
final class Tour {
    static let shared = Tour()
    private let pointer = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 32, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var backdrop: NSWindow?
    private var bad = 0

    static func watch(_ bundle: String, _ file: String, _ seconds: Double) async {
        let camera = Probes.Camera()
        await camera.start(to: URL(fileURLWithPath: file), bundles: [bundle], without: [], only: [], self: false)
        if let p = camera.problem { print("film: \(p)") }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first != nil { await wait(0.3) }
        await camera.stop()
    }

    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    func wait(_ s: Double) async { await Self.wait(s) }
    func say(_ s: String) { print(s); fflush(stdout) }
    @discardableResult
    func check(_ ok: Bool, _ what: String) -> Bool { say((ok ? "✓ " : "✗ FAILED ") + what); if !ok { bad += 1 }; return ok }
    func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; await wait(0.1) }
        return true
    }

    // MARK: Hands

    struct Found { var label: String; var frame: NSRect; var role: String }
    /// What a screen reader finds in a window, for its place on screen.
    func all(in w: NSWindow) -> [Found] {
        var out: [Found] = [], seen = 0
        func text(_ o: NSObject, _ name: String) -> String? {
            let sel = NSSelectorFromString(name)
            return o.responds(to: sel) ? o.perform(sel)?.takeUnretainedValue() as? String : nil
        }
        func walk(_ e: Any, _ depth: Int) {
            guard depth < 80, seen < 8000, let o = e as? NSObject else { return }
            seen += 1
            let label = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityPlaceholderValue", "accessibilityHelp"].lazy.compactMap { text(o, $0) }.first { !$0.isEmpty } ?? ""
            let f = (o as? NSAccessibilityElementProtocol)?.accessibilityFrame() ?? (o.responds(to: NSSelectorFromString("accessibilityFrame")) ? (o.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue : nil) ?? .zero
            if f.width > 1, f.height > 1 { out.append(Found(label: label, frame: f, role: text(o, "accessibilityRole") ?? "")) }
            let sel = NSSelectorFromString("accessibilityChildren")
            for c in (o.responds(to: sel) ? o.perform(sel)?.takeUnretainedValue() as? [Any] : nil) ?? [] { walk(c, depth + 1) }
        }
        if let v = w.contentView { walk(v, 0) }
        return out
    }
    /// Whether some text can be read in the window, above the message field.
    func inView(_ text: String) -> Bool {
        guard let w = window else { return false }
        let seen = NSRect(x: w.frame.minX, y: w.frame.minY + 70, width: w.frame.width, height: w.frame.height - 110)
        return all(in: w).contains { $0.label.contains(text) && seen.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }
    var window: NSWindow? { Welcome.shared.window ?? NSApp.window(withWindowNumber: ChatWindowController.shared.windowNumber ?? 0) }

    func move(to p: NSPoint) async {
        let from = pointer.frame.origin, to = NSPoint(x: p.x - 4, y: p.y - 28), far = hypot(to.x - from.x, to.y - from.y)
        let steps = max(8, Int(min(0.55, 0.2 + far / 2600) * 60))
        for i in 1...steps {
            let t = Double(i) / Double(steps), e = t * t * (3 - 2 * t)
            pointer.setFrameOrigin(NSPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e))
            await wait(1.0 / 60)
        }
        pointer.orderFrontRegardless()
    }

    func click(at p: NSPoint, in w: NSWindow) async {
        await move(to: p); await wait(0.12)
        let at = w.convertPoint(fromScreen: p)
        for (t, up) in [(NSEvent.EventType.leftMouseDown, false), (.leftMouseUp, true)] {
            if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: up ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await wait(0.07)
        }
    }

    /// Clicks what is called `label`: a button first, then anything.
    @discardableResult
    func press(_ label: String, within s: Double = 4, part: Bool = false) async -> Bool {
        var hit: (Found, NSWindow)?
        _ = await until(s) {
            guard let w = self.window else { return false }
            let list = self.all(in: w).filter { part ? $0.label.contains(label) : $0.label == label }
            if let f = list.first(where: { $0.role.contains("Button") }) ?? list.last { hit = (f, w) }
            return hit != nil
        }
        guard let (f, w) = hit else {
            check(false, "“\(label)” is there to click")
            if let w = window { say("   there is: " + all(in: w).filter { !$0.label.isEmpty }.map { "\($0.role.replacingOccurrences(of: "AX", with: "")):\($0.label.prefix(40))" }.joined(separator: " | ")) }
            return false
        }
        await wait(0.25)
        await click(at: NSPoint(x: f.frame.midX, y: f.frame.midY), in: w)
        return true
    }

    func type(_ text: String, pace: Double = 0.045) async {
        for ch in text {
            (window?.firstResponder as? NSTextView)?.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(pace)
        }
    }
    func enter() {
        guard let w = window else { return }
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { NSApp.postEvent(e, atStart: false) }
        }
    }

    // MARK: The way through

    /// Something to stand on before the app starts, so the camera knows this app.
    func prepare(_ what: String = "") {
        if what.hasPrefix("film:") { seed() }
        backdrop = UIDemo.showBackdrop()
        pointer.isOpaque = false; pointer.backgroundColor = .clear; pointer.hasShadow = false; pointer.ignoresMouseEvents = true
        pointer.level = .screenSaver
        let i = NSImageView(image: NSCursor.arrow.image); i.imageScaling = .scaleProportionallyUpOrDown; i.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        pointer.contentView = i
        if let s = NSScreen.main { pointer.setFrameOrigin(NSPoint(x: s.frame.midX + 260, y: s.frame.midY - 220)) }
    }

    /// `--tour existing`: opens everything somebody already has, and changes nothing. Counts and times only, never what was said.
    private func lookAround() async {
        let chat = ChatWindowController.shared, crew = Crew.shared
        var slowest = 0.0, last = Date()
        let beat = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { slowest = max(slowest, Date().timeIntervalSince(last)); last = Date() } }
        RunLoop.main.add(beat, forMode: .common); defer { beat.invalidate() }
        await wait(1.5)
        check(!crew.agents.isEmpty && Welcome.shared.window == nil, "\(crew.agents.count) agents, and no first run in their way")
        for a in crew.agents {
            slowest = 0; last = Date()
            let t = Date(); chat.look(at: a.id); let opened = Date().timeIntervalSince(t)
            await wait(1.2)
            check(chat.frame != nil && chat.agentID == a.id && !inView("What should I take care of?") && !inView("Newest message"), "\(a.name) opens at the newest message in \(Int(opened * 1000)) ms, longest wait \(Int(slowest * 1000)) ms")
        }
        for r in GroupChats.shared.rooms { chat.showGroup(r.id); await wait(1); say("   group of \(r.members.count): \(r.messages.count) messages") }
        for r in MainRoute.allCases {
            slowest = 0; last = Date(); chat.go(r); await wait(1)
            check(chat.route == r, "\(r.rawValue) opens, longest wait \(Int(slowest * 1000)) ms")
        }
        say(bad == 0 ? "tour: everything worked" : "tour: \(bad) things didn't work")
    }

    func run(_ folder: String) async {
        pointer.orderFrontRegardless()
        // What else is open on this Mac is nobody's business here.
        WorldState.shared.testUserApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        // SwiftUI only lists what is in a window once a screen reader or the like is there.
        let on = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: on) { NSApp.perform(on, with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString) }
        let chat = ChatWindowController.shared, crew = Crew.shared
        func agent(_ n: String) -> AgentProfile? { crew.agents.first { $0.name == n } }
        func calm(_ n: String, _ s: Double) async -> Bool {
            guard let a = agent(n) else { return false }
            let x = crew.session(for: a)
            _ = await until(6) { x.isBusy }
            return await until(s) { !x.isBusy }
        }

        if folder == "existing" { await lookAround(); return }
        if folder.hasPrefix("film:") { await film(String(folder.dropFirst(5))); return }

        if !crew.agents.isEmpty, UserDefaults.standard.bool(forKey: "setupDone") {
            // The same user, the next day.
            await wait(1.5)
            check(Welcome.shared.window == nil, "no first run the second time")
            check(["Nova", "Maya"].allSatisfy { agent($0) != nil } && crew.agents.count == 2, "both agents are still there")
            check(Dashboard.shared.widgets.count == 1 && Dashboard.shared.widgets.first?.blank == false, "so is the widget, with its numbers")
            check(GroupChats.shared.rooms.first.map { $0.messages.count > 3 && !$0.busy && $0.parts.allSatisfy { $0.state == .done } } == true, "and the group, with what was said and done")
            if let n = agent("Nova") { chat.show(agent: n) }
            await wait(1)
            check(inView("7,940"), "Nova's chat opens where it ended")
            check(!inView("What should I take care of?"), "without a greeting as if for the first time")
            await type("In one word: which supplier went up the most in amount?", pace: 0.02); await wait(0.3); enter()
            check(await calm("Nova", 45), "Nova goes on from there")
            let said = agent("Nova").flatMap { crew.session(for: $0).transcript.last?.text } ?? ""
            check(said.contains("Harbor"), "and still knows: \(said.prefix(80))")
            await wait(0.8)
            check(inView("which supplier went up the most in amount?") && !inView("Newest message"), "the question and its answer are in view")
            await wait(1); say(bad == 0 ? "tour: everything worked" : "tour: \(bad) things didn't work")
            return
        }
        let first = ProcessInfo.processInfo.environment["SQUADDIVE_TOUR_AGENT"] ?? "Nova"
        guard check(await until(8) { Welcome.shared.window != nil }, "a new user is met by the first run") else { return }
        await Probes.comeForward(); check(NSApp.isActive, "it is the app in front")
        check(!chat.isVisible, "a click on the Dock icon comes back to the first questions")
        await wait(1.6)
        await type("Alex", pace: 0.11); await wait(0.5)
        guard await press("Continue") else { return }
        await wait(1.1)
        check(Personality.shared.callMe == "Alex", "it knows the user's name")
        await press("Woman"); await wait(0.5)
        await press("Continue"); await wait(1.2)
        await type(first, pace: 0.13); await wait(1.4)
        await press("Continue"); await wait(1.3)
        if VoiceTeacher.feed == nil { await press("I’ll only type") } else {
            await press("Teach \(first) my voice")
            check(await until(40) { Welcome.shared.teacher.isDone }, "it hears the three lines (\(Welcome.shared.teacher.problem ?? "no problem"))")
            await wait(2)
        }
        await wait(1.3)
        await press("Meet \(first)")
        check(await until(4) { chat.frame != nil && Welcome.shared.window == nil }, "the window opens with the new agent")
        check(agent(first) != nil && crew.agents.count == 1, "\(first) is the only agent there is")
        await wait(1.6)

        // A folder, and a question about it.
        chat.attach([URL(fileURLWithPath: folder)]); await wait(0.9)
        await type("What did we spend in November, and who went up the most?"); await wait(0.4)
        enter()
        check(await calm(first, 60), "\(first) answers")
        let nova = agent(first).map { crew.session(for: $0) }
        say("   Nova: \(nova?.transcript.last?.text.prefix(300) ?? "")")
        if Settings.shared.hasAnyKey { check(nova?.transcript.last?.text.contains("7,940") == true, "with the right total") } else {
            check(nova?.finalText.contains("I need an AI model") == true, "without a model it says so, and makes nothing up")
            await press("Choose one"); await wait(1)
            check(chat.route == .settings && chat.settingsModel.tab == .model, "its button opens the model settings")
            if let a = agent(first) { chat.look(at: a.id) }
        }
        await wait(2.5)

        // The next agent comes the same way as the first.
        await press("New agent"); await wait(1.4)
        check(Welcome.shared.window != nil, "+ starts the same flow as the first agent")
        await type("Maya", pace: 0.13); await wait(1.3)
        await press("Continue"); await wait(1.2)
        await press("I’ll only type")
        check(await until(4) { Welcome.shared.window == nil && agent("Maya") != nil }, "Maya has joined")
        await wait(1.6)

        // The board.
        await press("Board"); await wait(1.4)
        await press("keep an eye on?", part: true); await wait(0.3)
        await type("Chart what each supplier cost us", pace: 0.03)
        // Something else is ready to be shown in the middle of the sentence.
        let other = Brand.dataDir.appendingPathComponent("ready.md"); try? "# Ready".write(to: other, atomically: true, encoding: .utf8)
        CanvasModel.shared.open(other.path)
        await type(" in November, from the Suppliers folder", pace: 0.03); await wait(0.4)
        check(chat.route == .dashboard, "the page stays while the user types")
        let before = Dashboard.shared.widgets.count
        enter()
        check(await until(75) { Dashboard.shared.widgets.count > before }, "an agent makes a widget from the files")
        await wait(4)
        say("   widgets: \(Dashboard.shared.widgets.map { "\($0.title) (\($0.kind))" }.joined(separator: ", "))")

        // A group, and several things at once.
        if let n = agent("Nova"), let m = agent("Maya") {
            let room = GroupChats.shared.start(members: [n, m], target: nil, request: nil, show: true)
            await wait(1.6)
            chat.attach([URL(fileURLWithPath: folder)]); await wait(0.6)
            await type("Write a two-line summary of November for Priya. Check whether any supplier has a gap in its months.", pace: 0.03); await wait(1.2)
            enter()
            _ = await until(6) { room.busy }
            check(await until(90) { !room.busy }, "both do their part")
            for x in room.messages where x.from != "you" { say("   \(crew.agents.first { $0.id == x.from }?.name ?? x.from): \(x.text.prefix(220))") }
            check(room.messages.contains { $0.from == n.id && $0.kind != .notice && $0.text.contains("7,940") }, "the summary itself is in the group")
            check(Set(room.messages.map(\.from)).isSuperset(of: [n.id, m.id]), "and both have said something")
            await wait(2.5)
        }

        await press("In the background"); await wait(1.8)
        await press("Settings"); await wait(1.6)
        await press("Dark", part: false); await wait(2)
        if let n = agent("Nova") { chat.look(at: n.id) }
        await wait(1.8)
        chat.close(); await wait(2.2)
        say(bad == 0 ? "tour: everything worked" : "tour: \(bad) things didn't work")
    }
}
