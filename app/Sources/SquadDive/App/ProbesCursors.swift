import AppKit
import ScreenCaptureKit
import SwiftUI

// MARK: - Agent cursors: several agents working in real apps at once (no model calls)

extension Probes {
    /// Three agents act in three apps in the background at the same time. With SQUADDIVE_CURSOR_FRAMES set to a folder,
    /// frames of those apps and the cursors (nothing else on the screen) are saved there.
    @MainActor static func cursors() async {
        print("— agent cursors —")
        NSApp.setActivationPolicy(.accessory)
        if let mode = ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_MODES"] { NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua) }
        DashboardGreeting.nameOverride = "Alex"
        let onDashboard = ProcessInfo.processInfo.environment["SQUADDIVE_CURSOR_STAGE"] != "0"
        Crew.shared.load()
        let c = AgentCursors.shared
        c.enabled = true
        let dock = DockController()
        dock.snap(to: .bottom); dock.show()
        c.homeOf = { [weak dock] in dock?.orbCenter($0) }
        let jobs: [(agent: String, bundle: String, app: String, steps: [[String: Any]])] = [
            ("friday", "com.apple.calculator", "Calculator", [["click": "5"], ["wait": 500], ["click": "add"], ["wait": 500], ["click": "7"], ["wait": 500], ["click": "equals"], ["wait": 900], ["click": "2"]]),
            ("maya", "com.apple.Dictionary", "Dictionary", [["type": "serendipity", "into": "Search"], ["wait": 900], ["key": "return"], ["wait": 900], ["scroll": "down"]]),
            ("iris", "com.apple.FontBook", "Font Book", [["click": "search field"], ["wait": 400], ["type": "Helvetica"], ["wait": 900], ["key": "cmd+a"]]),
        ]
        let before = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        for j in jobs { if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: j.bundle) { _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: cfg) } }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        // The dashboard shows the same agents at work, live.
        Dashboard.shared.load()
        if onDashboard { ChatWindowController.shared.go(.dashboard) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        // SQUADDIVE_PROBE_FOREGROUND=1: the three windows side by side in front, so nothing covers them.
        let wasFront = NSWorkspace.shared.frontmostApplication
        if ProcessInfo.processInfo.environment["SQUADDIVE_PROBE_FOREGROUND"] == "1" {
            for (j, x) in zip(jobs, [40.0, 290, 880]) {
                guard let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == j.bundle }) else { continue }
                if let w = (AX.attr(AXUIElementCreateApplication(a.processIdentifier), kAXWindowsAttribute) as [AXUIElement]?)?.first {
                    var p = CGPoint(x: x, y: 190), s = CGSize(width: x > 800 ? 900 : 560, height: 560)
                    if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
                    if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
                }
                let show = NSWorkspace.OpenConfiguration(); show.activates = true
                if let u = a.bundleURL { _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: show) }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pointer = Input.cursor

        let frames = ProcessInfo.processInfo.environment["SQUADDIVE_CURSOR_FRAMES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        var most = 0, seen: Set<String> = [], apps: Set<String> = []
        let watcher = Task { @MainActor in
            var i = 0
            while !Task.isCancelled {
                most = max(most, c.cursors.count); seen.formUnion(c.cursors.values.map(\.hand.name)); apps.formUnion(c.places.values.map(\.appName))
                if let frames { await frame(i, to: frames, bundles: jobs.map(\.bundle)) }
                i += 1
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
        var tasks: [Task<String, Never>] = [], sessions: [AgentSession] = []
        for j in jobs {
            guard let a = Crew.shared.agent(named: j.agent) else { check(false, "agent \(j.agent)"); continue }
            let s = Crew.shared.session(for: a)
            s.steps = [Step(icon: "cursorarrow.rays", title: "Acting in \(j.app)", state: .running, kind: .tool, tool: "act")]
            s.phase = .acting; s.hudVisible = false
            sessions.append(s)
            let hand = s.hand
            tasks.append(Task { @MainActor in
                let out = await Hand.$current.withValue(hand) { await Tools.run("act", ["app": j.app, "steps": j.steps, "look": false], ctx: ToolContext(agent: a, isSubtask: false)) }
                return "\(j.app): \((out.content as? String ?? "").prefix(160))"
            })
        }
        for t in tasks { print("   " + (await t.value)) }
        try? await Task.sleep(nanoseconds: 600_000_000)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if onDashboard { check(LiveEyes.shared.pictures.count == 3 || !ChatWindowController.shared.isOnScreen, "the dashboard has a live picture of each window (\(LiveEyes.shared.pictures.count))") }
        if let frames, let n = ChatWindowController.shared.windowNumber { try? await UIDemo.captureWindow(n, to: frames.appendingPathComponent("stage.png")) }
        if onDashboard {
            // A window beside SquadDive's keeps its cursor; only one that would sit on top of SquadDive's must hide.
            let own = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(ChatWindowController.shared.windowNumber ?? 0)) as? [[String: Any]])?.first?[kCGWindowBounds as String]
            let frame = (own as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null
            check(!frame.isNull && c.cursors.values.allSatisfy { $0.model.hidden || !frame.contains($0.pos) }, "no cursors float over SquadDive's own window")
        }
        else { check(most == 3, "three agents, three cursors at once (\(most): \(seen.sorted().joined(separator: ", ")))") }
        if let d = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.Dictionary" }) {
            let field: AXUIElement? = AX.attr(AXUIElementCreateApplication(d.processIdentifier), kAXFocusedUIElementAttribute)
            let v: String = field.flatMap { AX.attr($0, kAXValueAttribute) } ?? "nothing"
            check(v == "serendipity", "typed text went in exactly once (\(v))")
        }
        check(apps.isSuperset(of: ["Calculator", "Dictionary", "Font Book"]), "each knows the app it is in (\(apps.sorted().joined(separator: ", ")))")
        for (_, cur) in c.cursors.sorted(by: { $0.value.hand.name < $1.value.hand.name }) {
            let place = c.places[cur.hand.key]
            print("   \(cur.hand.name): \(place?.appName ?? "?") at \(cur.pos) · covered \(cur.model.covered) · hidden \(cur.model.hidden)")
            check(place.map { $0.frame.insetBy(dx: -2, dy: -2).contains(cur.pos) } ?? false, "\(cur.hand.name)'s cursor is inside its own app's window")
        }
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "the app in front stayed in front")
        check(hypot(Input.cursor.x - pointer.x, Input.cursor.y - pointer.y) < 2, "the user's own pointer never moved")
        // SquadDive's overlay must not get in the way of finding what is under a point.
        if let cur = c.cursors.values.first(where: { !$0.model.covered && !$0.model.hidden }) {
            var el: AXUIElement?
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(cur.pos.x), Float(cur.pos.y), &el)
            let owner = el.flatMap { AX.pid(of: $0) }
            check(owner != ProcessInfo.processInfo.processIdentifier, "looking up the element under a cursor finds the app, not the cursor")
        }
        for s in sessions { s.phase = .done }
        try? await Task.sleep(nanoseconds: 3_200_000_000)
        check(c.cursors.isEmpty, "finished agents' cursors went home (\(c.cursors.count) left)")
        // A shortcut with nowhere to point makes no cursor up.
        AgentCursors.shared.act(Hand(key: "x", agentID: "iris", name: "Iris", color: "#FF9F45"), .menu("File › Save"), at: nil, pid: front, label: "")
        check(c.cursors.isEmpty, "a menu pick with no pointer or caret shows no cursor")
        check(LiveEyes.shared.pictures.isEmpty, "pictures are dropped when the work ends")
        watcher.cancel(); ChatWindowController.shared.close()
        dock.hide()
        if ProcessInfo.processInfo.environment["SQUADDIVE_PROBE_FOREGROUND"] == "1" { wasFront?.activate() }
        for j in jobs where !before.contains(j.bundle) { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == j.bundle }?.terminate() }
        try? await Task.sleep(nanoseconds: 500_000_000)
        fflush(stdout)
    }

    @MainActor static func frame(_ i: Int, to dir: URL, bundles: [String], also: [pid_t] = []) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        // Not a SquadDive the user has open themselves.
        let mine = Bundle.main.bundleIdentifier
        let shown = content.windows.filter { $0.owningApplication?.processID == me || also.contains($0.owningApplication?.processID ?? 0) || $0.owningApplication?.bundleIdentifier != mine && bundles.contains($0.owningApplication?.bundleIdentifier ?? "") }
        let cfg = SCStreamConfiguration()
        cfg.width = d.width; cfg.height = d.height; cfg.showsCursor = false
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, including: shown), configuration: cfg) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?
            .write(to: dir.appendingPathComponent(String(format: "f%03d.jpg", i)))
    }
}
