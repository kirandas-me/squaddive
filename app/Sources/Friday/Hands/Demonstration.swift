import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

/// Teach by showing: you do a task once while Friday watches — the apps you switch to, what you click (the actual UI
/// element, not just coordinates), what you type (never into password fields), the shortcuts you press, plus a
/// screenshot at each step. When you stop, the chief turns the recording into a reusable skill the whole crew can run,
/// generalising the specifics into parameters and preferring robust methods (scripts, URLs, menus) over replaying clicks.
@MainActor
final class Demonstration: ObservableObject {
    static let shared = Demonstration()

    struct Step: Codable {
        var t: Double                   // seconds since start
        var kind: String                // click | type | key | app | scroll
        var app: String
        var window: String
        var element: String = ""        // role + label of what was clicked / typed into
        var text: String = ""           // typed text or key combo
        var point: [Double]? = nil
        var url: String? = nil
        var shot: String? = nil         // screenshot file name
    }

    @Published private(set) var recording = false
    @Published private(set) var steps: [Step] = []
    @Published private(set) var started: Date?
    @Published private(set) var status = ""
    private(set) var name = ""
    private(set) var goal = ""
    private(set) var folder: URL?
    private var monitors: [Any] = []
    private var appObserver: Any?
    private var typing: (text: String, app: String, window: String, element: String, t: Double)?
    private var shots = 0
    static let maxShots = 60

    // MARK: Start / stop

    func start(name: String = "", goal: String = "") -> String {
        guard !recording else { return "Already watching (\(steps.count) steps so far)." }
        guard AXIsProcessTrusted() else {
            return "Error: \(Brand.appName) needs Accessibility permission to watch what you do — System Settings › Privacy & Security › Accessibility."
        }
        self.name = name; self.goal = goal
        steps = []; typing = nil; shots = 0; started = Date(); recording = true
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"
        let dir = Brand.dataDir.appendingPathComponent("demonstrations/\(f.string(from: Date()))\(name.isEmpty ? "" : " " + name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folder = dir
        let mon = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { e in
            let loc = NSEvent.mouseLocation, type = e.type, flags = e.modifierFlags, chars = e.characters ?? "", raw = e.charactersIgnoringModifiers ?? "", code = e.keyCode
            Task { @MainActor in Demonstration.shared.handle(type: type, mouse: loc, flags: flags, chars: chars, raw: raw, keyCode: code) }
        }
        if let mon { monitors.append(mon) }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let app = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            Task { @MainActor in Demonstration.shared.appActivated(app) }
        }
        status = "Watching"
        appActivated(NSWorkspace.shared.frontmostApplication)
        return "Watching you now. Do the task as you normally would, then say “done” or press Stop. Passwords are never recorded."
    }

    /// Stops and returns the recording as Markdown (also saved next to the screenshots).
    func stop() -> (markdown: String, folder: URL?) {
        guard recording else { return ("Not watching.", nil) }
        flushTyping()
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors = []
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }; appObserver = nil
        recording = false
        let md = markdown()
        if let folder {
            try? md.write(to: folder.appendingPathComponent("steps.md"), atomically: true, encoding: .utf8)
            let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
            try? enc.encode(steps).write(to: folder.appendingPathComponent("steps.json"))
        }
        status = "Recorded \(steps.count) steps"
        return (md, folder)
    }

    /// Stop and have the chief write the skill.
    func finishAndLearn() async -> String {
        let (md, dir) = stop()
        guard !steps.isEmpty, let dir else { return "Nothing was recorded." }
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { return md }
        status = "Writing the skill…"
        let brief = """
        The user just showed you how to do something on this Mac. The recording is below (screenshots are in \(dir.path) — \
        look at them with your tools if a step is unclear). \(goal.isEmpty ? "Work out what the task was." : "They described it as: \(goal)")
        Turn it into a reusable skill with self_improve skill_write\(name.isEmpty ? "" : " (name: \(name.lowercased().replacingOccurrences(of: " ", with: "-")))"):
        - Generalise: the specific values (names, dates, files, text) become inputs the skill asks for or infers.
        - For each step, use the most robust way you have to do it — not necessarily the way it was shown.
        - Say how to check it worked.
        Then reply in two or three sentences: what the skill does and how to invoke it.

        \(md.suffix(30_000))
        """
        let r = await Crew.shared.subtaskSession(for: chief).runAndWait(brief, origin: "Learned skill")
        status = "Skill saved"
        Tools.notify(title: "New skill learned", body: String(r.prefix(200)), speak: false)
        return r
    }

    // MARK: Events

    private var t: Double { Date().timeIntervalSince(started ?? Date()) }

    private func appActivated(_ app: NSRunningApplication?) {
        guard recording, let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        flushTyping()
        let name = app.localizedName ?? app.bundleIdentifier ?? "?"
        if steps.last?.kind == "app", steps.last?.app == name { return }
        steps.append(Step(t: t, kind: "app", app: name, window: AX.focusedWindowTitle(pid: app.processIdentifier) ?? "", url: WorldState.shared.browserURL(for: app)))
    }

    func handle(type: NSEvent.EventType, mouse: NSPoint, flags: NSEvent.ModifierFlags, chars: String, raw: String, keyCode: UInt16) {
        guard recording, let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let app = front.localizedName ?? "?"
        let window = AX.focusedWindowTitle(pid: front.processIdentifier) ?? ""
        switch type {
        case .leftMouseDown, .rightMouseDown:
            flushTyping()
            // AppKit's mouse location is bottom-left based; AX wants top-left.
            let h = NSScreen.screens.first?.frame.height ?? 0
            let p = CGPoint(x: mouse.x, y: h - mouse.y)
            let el = Self.describeElement(at: p)
            guard !el.hasPrefix("[\(Brand.appName)]") else { return }
            var s = Step(t: t, kind: type == .rightMouseDown ? "right-click" : "click", app: app, window: window, element: el, point: [Double(p.x), Double(p.y)],
                         url: WorldState.shared.browserURL(for: front))
            s.shot = snap(around: p)
            steps.append(s)
        case .scrollWheel:
            if steps.last?.kind != "scroll" { flushTyping(); steps.append(Step(t: t, kind: "scroll", app: app, window: window)) }
        case .keyDown:
            let mods = flags.intersection([.command, .control, .option])
            let special = Self.keyName(keyCode)
            if !mods.isEmpty || (special != nil && special != "space") {
                flushTyping()
                var combo = ""
                if flags.contains(.control) { combo += "⌃" }
                if flags.contains(.option) { combo += "⌥" }
                if flags.contains(.shift) { combo += "⇧" }
                if flags.contains(.command) { combo += "⌘" }
                combo += special ?? raw.uppercased()
                steps.append(Step(t: t, kind: "key", app: app, window: window, text: combo))
                return
            }
            let focus = Self.focusedElement()
            if typing == nil { typing = ("", app, window, focus.label, t) }
            if focus.secure { typing?.text = "•••"; typing?.element = focus.label + " (password field — not recorded)" }
            else if typing?.text != "•••" { typing?.text += special == "space" ? " " : chars }
        default: break
        }
    }

    private func flushTyping() {
        guard let ty = typing else { return }
        typing = nil
        let text = ty.text.trimmingCharacters(in: .newlines)
        guard !text.isEmpty else { return }
        // Even outside password fields, never keep something that looks like a credential.
        let safe = WorldState.looksSecret(text) ? "[something that looked like a secret — not recorded]" : text
        steps.append(Step(t: ty.t, kind: "type", app: ty.app, window: ty.window, element: ty.element, text: safe))
    }

    static func keyName(_ code: UInt16) -> String? {
        [36: "Return", 48: "Tab", 49: "space", 51: "Delete", 53: "Escape", 117: "ForwardDelete", 123: "←", 124: "→", 125: "↓", 126: "↑",
         115: "Home", 119: "End", 116: "PageUp", 121: "PageDown", 76: "Enter",
         122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"][code]
    }

    // MARK: Accessibility

    /// "AXButton “Send” in AXToolbar" — the clicked element's role and label, plus its closest labelled container.
    static func describeElement(at p: CGPoint) -> String {
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return "(unknown element)" }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        if pid == ProcessInfo.processInfo.processIdentifier { return "[\(Brand.appName)]" }
        func label(_ e: AXUIElement) -> String {
            for a in [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel", kAXHelpAttribute, kAXPlaceholderValueAttribute] {
                if let s: String = AX.attr(e, a as String), !s.trimmingCharacters(in: .whitespaces).isEmpty { return String(s.prefix(80)) }
            }
            if let s: String = AX.attr(e, kAXValueAttribute as String), !s.isEmpty, s.count < 80 { return s }
            return ""
        }
        let role: String = AX.attr(el, kAXRoleAttribute as String) ?? "?"
        let sub: String = AX.attr(el, kAXSubroleAttribute as String) ?? ""
        var name = label(el)
        var context = ""
        var cur: AXUIElement? = AX.attr(el, kAXParentAttribute as String)
        for _ in 0..<6 {
            guard let c = cur else { break }
            let l = label(c), r: String = AX.attr(c, kAXRoleAttribute as String) ?? ""
            if name.isEmpty, !l.isEmpty, r != "AXWindow" { name = l }
            else if !l.isEmpty, r != "AXWindow", r != "AXApplication" { context = "\(r) “\(l)”"; break }
            cur = AX.attr(c, kAXParentAttribute as String)
        }
        if sub == "AXSecureTextField" { return "password field" }
        return "\(role)\(sub.isEmpty ? "" : "/\(sub)")\(name.isEmpty ? "" : " “\(name)”")\(context.isEmpty ? "" : " in \(context)")"
    }

    static func focusedElement() -> (label: String, secure: Bool) {
        let sys = AXUIElementCreateSystemWide()
        guard let f: AXUIElement = AX.attr(sys, kAXFocusedUIElementAttribute as String) else { return ("", false) }
        let role: String = AX.attr(f, kAXRoleAttribute as String) ?? ""
        let sub: String = AX.attr(f, kAXSubroleAttribute as String) ?? ""
        var name = ""
        for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            if let s: String = AX.attr(f, a as String), !s.isEmpty { name = s; break }
        }
        return ("\(role)\(name.isEmpty ? "" : " “\(name.prefix(60))”")", sub == "AXSecureTextField")
    }

    // MARK: Screenshots

    private func snap(around p: CGPoint) -> String? {
        guard shots < Self.maxShots, let folder else { return nil }
        shots += 1
        let file = String(format: "step-%03d.jpg", steps.count + 1)
        let url = folder.appendingPathComponent(file)
        Task.detached {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let d = content.displays.first(where: { $0.frame.contains(p) }) ?? content.displays.first else { return }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let cfg = SCStreamConfiguration()
            let scale = min(1, 1280 / max(d.frame.width, d.frame.height))
            cfg.width = Int(d.frame.width * scale); cfg.height = Int(d.frame.height * scale)
            cfg.showsCursor = true
            guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingApplications: me, exceptingWindows: []), configuration: cfg),
                  let jpg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { return }
            try? jpg.write(to: url)
        }
        return file
    }

    // MARK: Output

    func markdown() -> String {
        var out = "# Demonstration\(name.isEmpty ? "" : ": \(name)")\n\n\(goal.isEmpty ? "" : "Goal (user's words): \(goal)\n\n")"
        out += "Recorded \(Date().formatted(date: .abbreviated, time: .shortened)), \(steps.count) steps, \(Int(steps.last?.t ?? 0)) s.\n\n"
        for (i, s) in steps.enumerated() {
            let at = String(format: "%5.1fs", s.t)
            var line = "\(i + 1). [\(at)] "
            switch s.kind {
            case "app": line += "Switched to **\(s.app)**\(s.window.isEmpty ? "" : " — window “\(s.window)”")"
            case "click", "right-click": line += "\(s.kind == "click" ? "Clicked" : "Right-clicked") \(s.element) in \(s.app)\(s.window.isEmpty ? "" : " (“\(s.window)”)")"
            case "type": line += "Typed “\(s.text)” into \(s.element.isEmpty ? "the focused field" : s.element) in \(s.app)"
            case "key": line += "Pressed \(s.text) in \(s.app)"
            case "scroll": line += "Scrolled in \(s.app)"
            default: line += s.kind
            }
            if let u = s.url { line += " · URL \(u)" }
            if let p = s.point { line += " · at (\(Int(p[0])), \(Int(p[1])))" }
            if let shot = s.shot { line += " · screenshot \(shot)" }
            out += line + "\n"
        }
        return out
    }

    // MARK: Tool

    static let toolDefinition: [String: Any] = [
        "name": "learn_by_watching",
        "description": "Learn a task by watching the user do it once. start: begin recording their actions (apps, clicked UI elements, typed text — never passwords — shortcuts, screenshots); optional name and goal. stop: end the recording and turn it into a reusable skill for the whole crew (returns what was learned). status: what's been recorded so far. Use when the user wants to show you how something is done.",
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["start", "stop", "status", "discard"]],
            "name": ["type": "string"], "goal": ["type": "string"],
        ], "required": ["action"]],
    ]

    func runTool(_ input: [String: Any]) async -> Tools.Outcome {
        switch input["action"] as? String ?? "status" {
        case "start":
            let r = start(name: input["name"] as? String ?? "", goal: input["goal"] as? String ?? "")
            return Tools.Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Watching you")
        case "stop":
            let r = await finishAndLearn()
            return Tools.Outcome(content: r, summary: "Learned a skill")
        case "discard":
            _ = stop(); steps = []
            return Tools.Outcome(content: "Discarded.", summary: "Recording discarded")
        default:
            return Tools.Outcome(content: recording ? "Watching — \(steps.count) steps so far:\n\(markdown().suffix(4000))" : "Not watching. \(status)", summary: "Watching · status")
        }
    }
}

struct DemonstrationPill: View {
    @ObservedObject var d = Demonstration.shared
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "eye.circle.fill").foregroundStyle(Palette.mint).font(.system(size: 13))
            Text("Watching you · \(d.steps.count) step\(d.steps.count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.9))
            Button("Done") { Task { _ = await d.finishAndLearn() } }.buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.mint)
            Button { _ = d.stop() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Stop without learning")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glass(Capsule(), tint: Palette.mint)
    }
}
