import AppKit

// MARK: - Window awareness: two agents in overlapping windows of one browser, and a user who gets in the way (no model calls)

extension Probes {
    /// Opens its own scratch pages in the user's browser, plays both agents and the user, and closes the pages again.
    @MainActor static func windows() async {
        print("— agents keep to their own window —")
        NSApp.setActivationPolicy(.accessory)
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "✓" : "✗") \(what)"); if !ok { fails += 1 } }
        guard let t = Browser.target("chrome"), !t.safari, let app = UserApps.running(bundleID: t.bundleID), let bin = app.executableURL else {
            print("Open Google Chrome first."); exit(1)
        }
        let pid = app.processIdentifier
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-windows-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Each page counts its clicks and keys in its title, so any window can be read from outside.
        for n in ["Aspen", "Birch", "Cedar"] {
            try? """
            <!doctype html><title>\(n) 0 -</title><body style="margin:0;height:100vh;font:60px system-ui;display:grid;place-items:center;background:\(n == "Aspen" ? "#dff" : n == "Birch" ? "#fdf" : "#ffd")">\(n)
            <script>let c=0,k='';const s=()=>document.title='\(n) '+c+' '+(k||'-');addEventListener('mousedown',()=>{c++;s()});addEventListener('keydown',e=>{k+=e.key;s()})</script>
            """.write(to: dir.appendingPathComponent("\(n).html"), atomically: true, encoding: .utf8)
        }
        func page(_ n: String) -> String { dir.appendingPathComponent("\(n).html").absoluteString }
        func all() -> [AppWindows.Window] { AppWindows.open(pid: pid) }
        func title(_ id: CGWindowID?) -> String { all().first { $0.id == id }.map { $0.title.components(separatedBy: " - ").first ?? $0.title } ?? "closed" }
        func openWindow(_ n: String) async -> CGWindowID? {
            let before = Set(all().map(\.id))
            let p = Process(); p.executableURL = bin; p.arguments = ["--new-window", page(n)]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run()
            for _ in 0..<50 { try? await Task.sleep(nanoseconds: 100_000_000); if let w = all().first(where: { $0.title.hasPrefix("\(n) ") && !before.contains($0.id) }) { return w.id } }
            return nil
        }
        let user = NSWorkspace.shared.frontmostApplication
        let a = await openWindow("Aspen"), b = await openWindow("Birch")
        guard let a, let b else { check(false, "opened two scratch windows"); exit(1) }
        func bounds(_ id: CGWindowID, _ r: CGRect) {
            guard let w = AppWindows.element(id, pid: pid) else { return }
            var p = r.origin, s = r.size
            if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
            if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
        }
        // Exactly on top of each other: Birch hides Aspen completely.
        let place = CGRect(x: 160, y: 120, width: 1000, height: 640)
        bounds(a, place); bounds(b, place)
        user?.activate()
        try? await Task.sleep(nanoseconds: 900_000_000)

        let crew = Crew.shared.chief
        let one = Hand(key: "probe-1", agentID: "atlas", name: "Atlas", color: "green"), two = Hand(key: "probe-2", agentID: "maya", name: "Maya", color: "purple")
        func run(_ h: Hand, _ tool: String, _ input: [String: Any]) async -> (text: String, ok: Bool) {
            let o = await Hand.$current.withValue(h) { await Tools.run(tool, input, ctx: ToolContext(agent: crew, isSubtask: true)) }
            let s = o.content as? String ?? (o.content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
            try? await Task.sleep(nanoseconds: 350_000_000)
            return (s, !o.isError)
        }
        func act(_ h: Hand, _ steps: [[String: Any]], window: String? = nil, look: Bool = true) async -> (text: String, ok: Bool) {
            var i: [String: Any] = ["app": t.bundleID, "steps": steps, "look": look]
            if let window { i["window"] = window }
            return await run(h, "act", i)
        }
        /// Closes the tabs showing this run's scratch pages, and nothing else. Closing one shifts the rest, so one at a time.
        func clean() {
            for _ in 0..<20 {
                let r = ScriptRunner.run("tell application id \"\(t.bundleID)\"\nrepeat with w in windows\nrepeat with x in tabs of w\nif URL of x contains \"\(dir.lastPathComponent)\" then\nclose x\nreturn \"closed\"\nend if\nend repeat\nend repeat\nreturn \"none\"\nend tell", language: .appleScript)
                if !r.ok || r.output != "closed" { return }
            }
        }
        let mid: [Double] = [700, 520]

        var r = await act(one, [], window: "Aspen")
        check(r.ok && r.text.contains("window “Aspen"), "Atlas looks at Aspen by name, behind Birch")
        check(r.text.contains("Other windows of it:") && r.text.contains("Birch"), "…and is told which other windows there are")
        r = await act(one, [], window: "Nowhere")
        check(r.text.contains("no window “Nowhere”") && !r.text.contains("Picture:"), "a window that isn't there is an answer, not a guess")
        _ = await act(two, [], window: "Birch")

        r = await act(one, [["click": mid]])
        check(title(a) == "Aspen 1 -" && title(b) == "Birch 0 -", "Atlas's click lands in Aspen although Birch covers it (\(title(a)) / \(title(b)))")
        r = await act(two, [["click": mid], ["wait": 200], ["click": mid]])
        check(title(a) == "Aspen 1 -" && title(b) == "Birch 2 -", "Maya's clicks land in Birch (\(title(a)) / \(title(b)))")
        // Both at once, as two sessions would.
        var both = (one: (text: "", ok: false), two: (text: "", ok: false)), left = 2
        Task { @MainActor in both.one = await act(one, [["type": "ab"]]); left -= 1 }
        Task { @MainActor in both.two = await act(two, [["type": "yz"]]); left -= 1 }
        while left > 0 { try? await Task.sleep(nanoseconds: 50_000_000) }
        check(title(a) == "Aspen 1 ab" && title(b) == "Birch 2 yz", "both type at the same time, each in their own window (\(title(a)) / \(title(b))) \(both.one.ok && both.two.ok ? "" : both.one.text + both.two.text)")
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == user?.processIdentifier, "your front app stayed in front")

        bounds(a, place.offsetBy(dx: 180, dy: 60)); try? await Task.sleep(nanoseconds: 400_000_000)
        r = await act(one, [["click": mid]], look: false)
        check(title(a) == "Aspen 2 ab", "the window was moved: the click goes along with it (\(title(a)))")
        bounds(a, CGRect(x: 160, y: 120, width: 820, height: 560)); try? await Task.sleep(nanoseconds: 400_000_000)
        r = await act(one, [["click": mid]])
        check(!r.ok && r.text.contains("changed size") && title(a) == "Aspen 2 ab", "it was resized: old coordinates are refused (\(title(a)))")

        // The user goes to another page in Atlas's window.
        func go(_ id: CGWindowID, _ from: String, _ to: String) {
            _ = ScriptRunner.run("tell application id \"\(t.bundleID)\"\nrepeat with w in windows\nif URL of active tab of w contains \"\(from).html\" then set URL of active tab of w to \"\(page(to))\"\nend repeat\nend tell", language: .appleScript)
        }
        try? await Task.sleep(nanoseconds: 3_200_000_000)
        go(a, "Aspen", "Cedar"); try? await Task.sleep(nanoseconds: 900_000_000)
        r = await act(one, [["type": "oops"], ["click": [400.0, 300.0]]])
        check(!r.ok && r.text.contains("now shows Cedar.html") && title(a) == "Cedar 0 -", "you opened another page there: nothing is typed or clicked (\(title(a)))")
        check(r.text.contains("Picture:"), "…and Atlas gets a fresh picture to decide from")
        r = await act(one, [["click": [400.0, 400.0]]])
        check(title(a) == "Cedar 1 -", "after that look, Atlas can go on (\(title(a)))")

        // The agent itself opens a window, types there, closes it, and is back where it was.
        r = await act(one, [["key": "cmd+n"], ["wait": 900], ["key": "escape"]])
        check(r.text.contains("that opened"), "a window Atlas opens itself is followed")
        r = await act(one, [["key": "cmd+w"], ["wait": 700]])
        check(r.ok && r.text.contains("window “Cedar"), "closing it brings Atlas back to the window before")

        // Tabs: the user switches tabs in Maya's window; her page tools stay where they were.
        var listed = await run(two, "browser_tabs", ["action": "list", "browser": "chrome"])
        check(listed.text.contains("Birch 2 yz") && listed.text.contains("Cedar 1"), "the tab list covers every window")
        func number(_ n: String) -> Int { listed.text.components(separatedBy: "\n").first { $0.contains("\(n).html") }.flatMap { $0.components(separatedBy: "tab ").last?.prefix { $0.isNumber } }.flatMap { Int($0) } ?? 0 }
        let birch = number("Birch")
        r = await run(two, "browser_js", ["code": "return document.title", "tab": birch, "browser": "chrome"])
        let scripting = r.ok
        if scripting {
            check(r.text.hasPrefix("Birch"), "Maya scripts her page by its number (\(r.text))")
            _ = ScriptRunner.run("tell application id \"\(t.bundleID)\" to repeat with w in windows\nif URL of active tab of w contains \"Birch.html\" then\ntell w to make new tab with properties {URL:\"\(page("Aspen"))\"}\nexit repeat\nend if\nend repeat", language: .appleScript)
            try? await Task.sleep(nanoseconds: 900_000_000)
            r = await run(two, "browser_js", ["code": "return document.title", "browser": "chrome"])
            check(r.text.hasPrefix("Birch") && title(b).hasPrefix("Aspen"), "you switch to another tab: she still reads her own (\(r.text), you see \(title(b)))")
            let before = await run(one, "browser_js", ["code": "return document.title", "browser": "chrome"])
            check(before.text.hasPrefix("Cedar"), "Atlas's page tools start in the window Atlas is in (\(before.text))")
        } else {
            print("– page scripts skipped: \(r.text.prefix(160))")
            _ = ScriptRunner.run("tell application id \"\(t.bundleID)\" to repeat with w in windows\nif URL of active tab of w contains \"Birch.html\" then\ntell w to make new tab with properties {URL:\"\(page("Aspen"))\"}\nexit repeat\nend if\nend repeat", language: .appleScript)
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        r = await act(two, [["click": mid]])
        check(!r.ok && r.text.contains("now shows Aspen.html") && title(b) == "Aspen 0 -", "the tab in front of Maya changed: her click is held back (\(title(b)))")
        listed = await run(two, "browser_tabs", ["action": "list", "browser": "chrome"])
        r = await run(two, "browser_tabs", ["action": "close", "index": number("Cedar"), "browser": "chrome"])
        try? await Task.sleep(nanoseconds: 500_000_000)
        check(r.ok && title(a) == "closed" && title(b) != "closed", "closing a tab by number closes that one, not one in the front window")
        r = await act(one, [["click": mid]])
        check(!r.ok && r.text.contains("has closed") && title(b) == "Aspen 0 -", "Atlas's window is gone: no click anywhere else (\(title(b)))")

        // SquadDive's own browser: a tab each, and neither sees the other's.
        let x1 = await run(one, "browser_navigate", ["url": page("Aspen"), "browser": "agent"])
        if x1.ok {
            _ = await run(two, "browser_navigate", ["url": page("Birch"), "browser": "agent"])
            let m1 = await run(one, "browser_js", ["code": "return document.title", "browser": "agent"]), m2 = await run(two, "browser_js", ["code": "return document.title", "browser": "agent"])
            check(m1.text.hasPrefix("Aspen") && m2.text.hasPrefix("Birch"), "in SquadDive's own browser each has a tab (\(m1.text) / \(m2.text))")
            let r1 = await run(one, "browser_read", ["browser": "agent"])
            check(r1.text.contains("Aspen") && !r1.text.contains("Birch"), "…and reads only its own page")
            for h in [one, two] {
                let l = await run(h, "browser_tabs", ["action": "list", "browser": "agent"]).text.components(separatedBy: "\n")
                let n = h == one ? "Aspen" : "Birch"
                if let i = l.first(where: { $0.contains(page(n)) })?.components(separatedBy: "tab ").last.flatMap({ Int($0.prefix { $0.isNumber }) }) { _ = await run(h, "browser_tabs", ["action": "close", "index": i, "browser": "agent"]) }
            }
        } else { print("– SquadDive's own browser skipped: \(x1.text.prefix(160))") }

        // Read ids: one agent's can never name another's element.
        let s1 = await run(one, "ax_snapshot", ["app": "Finder", "scope": "menubar", "max_nodes": 12]), s2 = await run(two, "ax_snapshot", ["app": "Finder", "scope": "menubar", "max_nodes": 12])
        func ids(_ s: String) -> Set<Int> { Set(s.components(separatedBy: "[").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }) }
        check(!ids(s1.text).isEmpty && ids(s1.text).isDisjoint(with: ids(s2.text)) && ids(s1.text).allSatisfy { AX.element(id: $0) != nil }, "two agents' element numbers never overlap, and both stay valid")

        // Only the scratch pages are closed.
        clean()
        try? FileManager.default.removeItem(at: dir)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
