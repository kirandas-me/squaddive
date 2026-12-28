import AppKit
import ApplicationServices

/// `SquadDive --routine-probe`: end-to-end checks for watch-and-learn and routines against a real app (Calculator), all in
/// the background: capture locators from its live accessibility tree the way a recording does, compile them into a
/// routine, replay it without the app in front, and read the result back from the app.
@MainActor
enum TeachProbe {
    static func run() async -> Bool {
        var pass = 0, fail = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")"); fflush(stdout)
            if ok { pass += 1 } else { fail += 1 }
        }

        // 1. Teaching commands in chat and voice.
        let t = Teach.shared
        check("“watch this and learn” starts", t.command(in: "Watch this and learn") == .start(goal: ""))
        check("“hey squaddive, watch me” starts", t.command(in: "Hey SquadDive, watch me") == .start(goal: ""))
        check("“watch how I file receipts” keeps the goal", t.command(in: "watch how I file receipts") == .start(goal: "file receipts"))
        check("ordinary request isn't intercepted", t.command(in: "Watch the stock price of Apple for me") == nil)
        check("name after cue", Teach.nameAfterCue("done, call it Weekly report") == "Weekly report")
        check("name with quotes", Teach.nameAfterCue("that's it — save it as “Expense filer”") == "Expense filer")

        guard AXIsProcessTrusted() else { check("Accessibility permission", false, "grant it to SquadDive first"); return false }

        // 2. A real app, without bringing it forward.
        let bundle = "com.apple.calculator"
        let userFront = NSWorkspace.shared.frontmostApplication
        var calc = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        if calc == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
            calc = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        guard let calc else { check("Calculator available", false); return false }
        let pid = calc.processIdentifier

        // Find buttons the way the recorder sees them (role + label + context), from the live tree.
        func button(_ label: String) -> AXUIElement? {
            AXFinder.find(AXLocator(role: "AXButton", desc: label), pid: pid) ?? AXFinder.find(AXLocator(role: "AXButton", title: label), pid: pid)
        }
        let labels = ["All Clear", "7", "Add", "8", "Equals"]
        var steps: [Demonstration.Step] = []
        var found = 0
        for l in labels {
            let alt = l == "All Clear" ? (button("All Clear") ?? button("Clear")) : button(l)
            guard let el = alt else { continue }
            found += 1
            var s = Demonstration.Step(t: Double(steps.count), kind: "click", app: "Calculator", window: "Calculator")
            s.bundle = bundle
            s.target = AXLocator.capture(el, at: AX.center(of: el))
            steps.append(s)
        }
        check("captured locators for Calculator's buttons", found == labels.count, "\(found)/\(labels.count): " + steps.compactMap { $0.target?.summary }.joined(separator: ", "))

        // A ⌘-shortcut resolves to its menu item, so it can be "pressed" without the app in front; items the app has
        // disabled while in the background (Copy, with nothing focused) are skipped so the runner falls back to the keyboard.
        let convert = AXFinder.menuItem(pid: pid, key: "c", modifiers: ["cmd", "alt"])
        check("⌥⌘C resolves to its menu item", convert != nil, convert.flatMap { AX.attr($0, kAXTitleAttribute) as String? } ?? "")
        check("a disabled shortcut isn't used", AXFinder.menuItem(pid: pid, key: "c", modifiers: ["cmd"]) == nil)

        // 3. Compile and replay.
        let r = Routines.shared.compile(steps, name: "Probe add seven and eight", goal: "probe", folder: nil)
        check("compiled routine", r.steps.count == labels.count + 1 && r.steps.first?.kind == "app", r.steps.map(\.summary).joined(separator: " → "))
        let res = await Routines.shared.run(r)
        check("replayed without errors", res.ok, res.log.joined(separator: " | "))
        check("every step ran in the background", res.usedScreen == 0, "\(res.background) background, \(res.usedScreen) needed the screen")
        check("Calculator stayed in the background", NSWorkspace.shared.frontmostApplication?.processIdentifier == userFront?.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.localizedName ?? "")

        // Read the display back.
        try? await Task.sleep(nanoseconds: 400_000_000)
        var shown = ""
        let app = AXUIElementCreateApplication(pid)
        var stack: [AXUIElement] = (AX.attr(app, kAXWindowsAttribute) as [AXUIElement]?) ?? []
        var seen = 0
        while let el = stack.popLast(), seen < 800 {
            seen += 1
            let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" || role == "AXScrollArea" || role == "AXGroup" {
                if let v: String = AX.attr(el, kAXValueAttribute) ?? AX.attr(el, kAXDescriptionAttribute), v.filter(\.isNumber) == "15" { shown = v; break }
            }
            if let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) { stack.append(contentsOf: kids) }
        }
        check("Calculator shows 15", !shown.isEmpty, shown.isEmpty ? "no element reads 15" : "“\(shown)”")

        // 4. Saved routines round-trip and the tool runs them by name.
        Routines.shared.load()
        Routines.shared.save(r)
        Routines.shared.load()
        check("routine saved and reloaded", Routines.shared.find("probe add seven and eight") != nil)
        let out = await Routines.shared.runTool(["action": "run", "name": "Probe add seven and eight"])
        check("routine tool runs it by name", !out.isError, (out.content as? String)?.components(separatedBy: "\n").first ?? "")
        Routines.shared.delete(r.id)

        // 5. Background hands on a real text editor: write, insert, shortcut — without bringing it forward.
        print("— background hands —"); fflush(stdout)
        // Works only on a scratch file it creates itself, opened in TextEdit without bringing TextEdit forward.
        let userApp = NSWorkspace.shared.frontmostApplication
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-hands-\(UUID().uuidString.prefix(6)).txt")
        try? "".write(to: scratch, atomically: true, encoding: .utf8)
        let docName = scratch.lastPathComponent
        if let te = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
            _ = try? await NSWorkspace.shared.open([scratch], withApplicationAt: te, configuration: cfg)
        }
        var window: AXUIElement?
        var tePid: pid_t = 0
        for _ in 0..<40 where window == nil {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let te = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else { continue }
            tePid = te.processIdentifier
            let wins: [AXUIElement] = AX.attr(AXUIElementCreateApplication(tePid), kAXWindowsAttribute) ?? []
            window = wins.first { (AX.attr($0, kAXTitleAttribute) as String?) == docName }
        }
        if let u = userApp, NSWorkspace.shared.frontmostApplication != u { u.activate(); try? await Task.sleep(nanoseconds: 400_000_000) }
        // The text area inside that window only.
        var area: AXUIElement?
        if let window {
            var st: [AXUIElement] = [window]
            while let el = st.popLast(), area == nil {
                if (AX.attr(el, kAXRoleAttribute) as String?) == "AXTextArea" { area = el }
                if let k: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) { st.append(contentsOf: k) }
            }
        }
        // Register it the way ax_snapshot would, so the real ax_act tool path is exercised.
        var so = AX.SnapshotOptions(); so.scope = "app"; so.maxNodes = 800; so.query = nil
        _ = await AX.snapshot(appQuery: "TextEdit", options: so)
        let areaID: Int? = area.flatMap { a in AX.registryID(of: a) }
        check("found the scratch document's text area in the background", areaID != nil, docName)
        let group = "probe-\(UUID().uuidString.prefix(6))"
        UndoJournal.shared.begin(group, agent: "Probe", title: "Background hands probe")
        let ctx = ToolContext(agent: Crew.shared.chief, isSubtask: true); ctx.undoGroup = group
        if let id = areaID, let el = area {
            let r1 = await Tools.run("ax_act", ["id": id, "action": "set_value", "value": "Hello"], ctx: ctx)
            let v1: String = AX.attr(el, kAXValueAttribute) ?? ""
            check("set_value wrote into the background window", !r1.isError && v1 == "Hello", "“\(v1)”")
            _ = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, [CFRange(location: 5, length: 0)])!)
            let r2 = await Tools.run("ax_act", ["id": id, "action": "insert_text", "value": " world"], ctx: ctx)
            let v2: String = AX.attr(el, kAXValueAttribute) ?? ""
            check("insert_text typed at the cursor", !r2.isError && v2 == "Hello world", "“\(v2)” \(r2.content)")
            let r3 = await Tools.run("ax_act", ["id": id, "action": "keys", "value": "cmd+a"], ctx: ctx)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let sel: String = AX.attr(el, kAXSelectedTextAttribute) ?? ""
            check("⌘A reached the background app", !r3.isError && sel == "Hello world", "\(r3.content) → selected “\(sel)”")
            let r4 = await Tools.run("ax_act", ["id": id, "action": "keys", "value": "cmd+b"], ctx: ctx)
            try? await Task.sleep(nanoseconds: 300_000_000)
            var bold = false
            if let range: AXValue = AX.attr(el, kAXSelectedTextRangeAttribute) {
                var attrStr: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, kAXAttributedStringForRangeParameterizedAttribute as CFString, range, &attrStr) == .success,
                   let a = attrStr as? NSAttributedString, a.length > 0,
                   let f = a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont { bold = f.fontDescriptor.symbolicTraits.contains(.bold) }
                if !bold, let a = attrStr as? NSAttributedString, a.length > 0 { bold = a.attributes(at: 0, effectiveRange: nil).description.lowercased().contains("bold") }
            }
            check("⌘B (needs the app in front) applied, then the user's app came back", !r4.isError && bold, "\(r4.content)")
            check("the user's app stayed in front", NSWorkspace.shared.frontmostApplication?.processIdentifier == userApp?.processIdentifier,
                  NSWorkspace.shared.frontmostApplication?.localizedName ?? "")

            let seen = await Tools.run("see_window", ["app": "TextEdit", "title": docName], ctx: ctx)
            let blocks = seen.content as? [[String: Any]]
            check("see_window pictured the window", blocks?.contains { $0["type"] as? String == "image" } ?? false,
                  (blocks?.first?["text"] as? String) ?? (seen.content as? String ?? ""))

            _ = UndoJournal.shared.undo(group)
            let v3: String = AX.attr(el, kAXValueAttribute) ?? "?"
            check("rewind restored the field", v3 == "", "“\(v3)”")
        }
        // Close the scratch window (TextEdit autosaves the scratch file in place) and delete the file.
        if let window, let close: AXUIElement = AX.attr(window, kAXCloseButtonAttribute) { AXUIElementPerformAction(close, kAXPressAction as CFString) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        try? FileManager.default.removeItem(at: scratch)

        // 7. Folder snapshots and bulk rewrites.
        print("— rewind —"); fflush(stdout)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-rewind-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for (n, t) in [("a.txt", "alpha"), ("b.txt", "bravo"), ("sub/c.txt", "charlie")] { try? t.write(to: tmp.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        let g2 = "probe-\(UUID().uuidString.prefix(6))"
        UndoJournal.shared.begin(g2, agent: "Probe", title: "Rewind probe")
        let c2 = ToolContext(agent: Crew.shared.chief, isSubtask: true); c2.undoGroup = g2; c2.cwd = tmp.path
        let bash = await Tools.run("bash", ["command": "sed -i '' 's/a/X/g' a.txt b.txt sub/c.txt && find . -name 'b.txt' -delete"], ctx: c2)
        let mangled = (try? String(contentsOf: tmp.appendingPathComponent("a.txt"), encoding: .utf8)) ?? ""
        check("bulk rewrite ran (sed -i, find -delete)", !bash.isError && mangled == "XlphX" && !FileManager.default.fileExists(atPath: tmp.appendingPathComponent("b.txt").path), mangled)
        check("…and was snapshotted first", UndoJournal.shared.group(g2)?.ops.contains { $0.kind == .checkpoint } == true)
        let mark = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-inverse-\(UUID().uuidString.prefix(6))").path
        let inv = await Tools.run("rewind", ["action": "register_inverse", "description": "Leave a marker", "tool": "bash", "input": ["command": "touch \(Tools.quote(mark))"]], ctx: c2)
        check("registered a reversing action", !inv.isError, inv.content as? String ?? "")
        let tl = await Tools.run("rewind", ["action": "timeline"], ctx: c2)
        check("timeline lists the run", (tl.content as? String ?? "").contains(g2))
        let u = UndoJournal.shared.undo(g2)
        let back = ["a.txt", "b.txt", "sub/c.txt"].map { (try? String(contentsOf: tmp.appendingPathComponent($0), encoding: .utf8)) ?? "—" }
        check("rewind restored the whole folder", back == ["alpha", "bravo", "charlie"], back.joined(separator: ", ") + " · " + u)
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: mark) { try? await Task.sleep(nanoseconds: 100_000_000) }
        check("rewind ran the reversing action", FileManager.default.fileExists(atPath: mark))
        try? FileManager.default.removeItem(atPath: mark)
        try? FileManager.default.trashItem(at: tmp, resultingItemURL: nil)

        print("\(pass) passed, \(fail) failed"); fflush(stdout)
        return fail == 0
    }
}
