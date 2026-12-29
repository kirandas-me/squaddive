import AppKit
import CryptoKit

extension Probes {
    /// `SquadDive --clipboard` with a scratch SQUADDIVE_DATA_DIR and a free SQUADDIVE_BROWSER_PORT: two agents copy and paste at the same
    /// moment, in TextEdit and in a Chrome of the run's own, without a model. Each has to paste its own, with its formatting, and the
    /// user's clipboard has to be the same after as before. Only a fingerprint of that is looked at.
    /// SQUADDIVE_CLIP=ask has two real agents do it, billed to your key: one copies for the user, the other for itself.
    @MainActor static func clipboard() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment, edit = "com.apple.TextEdit"
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"]?.isEmpty == false, env["SQUADDIVE_BROWSER_PORT"] != nil else { check(false, "a scratch SQUADDIVE_DATA_DIR and a SQUADDIVE_BROWSER_PORT are set"); return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: edit).isEmpty else { check(false, "TextEdit is closed, so the user's documents aren't touched"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        if #available(macOS 15.4, *) { line("    access to the clipboard: \(NSPasteboard.general.accessBehavior.rawValue)") }
        func print() -> String {
            var h = SHA256(), n = 0
            for i in NSPasteboard.general.pasteboardItems ?? [] {
                for t in i.types.sorted(by: { $0.rawValue < $1.rawValue }) { n += 1; h.update(data: Data(t.rawValue.utf8)); h.update(data: i.data(forType: t) ?? Data()) }
            }
            return "\(n) forms, \(h.finalize().prefix(4).map { String(format: "%02x", $0) }.joined())"
        }
        let users = print()

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-clipboard-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let front = NSWorkspace.shared.frontmostApplication
        func file(_ name: String, _ text: String) -> URL {
            let u = folder.appendingPathComponent(name + ".rtf")
            let s = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
            try? s.rtf(from: NSRange(location: 0, length: s.length))?.write(to: u); return u
        }
        let docs = [file("maya-from", "Maya wrote this"), file("atlas-from", "Atlas wrote that"), file("maya-to", " "), file("atlas-to", " ")]
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: edit)!
        let quiet = NSWorkspace.OpenConfiguration(); quiet.activates = false
        _ = try? await NSWorkspace.shared.open(docs, withApplicationAt: app, configuration: quiet)
        await wait(2.5)

        Crew.shared.load()
        if Crew.shared.agents.isEmpty { for n in ["Maya", "Atlas"] { _ = Crew.shared.add(n) }; Crew.shared.load() }
        let hands = ["maya", "atlas"].compactMap { Crew.shared.agent(named: $0) }.map { (agent: $0, hand: Crew.shared.session(for: $0).hand) }
        func act(_ i: Int, _ tool: String, _ input: [String: Any]) async -> String {
            let o = await Hand.$current.withValue(hands[i].hand) { await Tools.run(tool, input, ctx: ToolContext(agent: hands[i].agent, isSubtask: true)) }
            return (o.isError ? "! " : "") + String("\(o.content)".prefix(160)).replacingOccurrences(of: "\n", with: " ")
        }
        func text(_ name: String) -> (String, bold: Bool) {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: edit).first?.processIdentifier,
                  let w = (AX.attr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as [AXUIElement]?)?.first(where: { (AX.attr($0, kAXTitleAttribute) as String?)?.hasPrefix(name) == true }),
                  let area = find(w) else { return ("", false) }
            let t: String = AX.attr(area, kAXValueAttribute) ?? ""
            var r = CFRange(location: 0, length: max(0, min(4, (t as NSString).length))), out: CFTypeRef?
            if let v = AXValueCreate(.cfRange, &r) { AXUIElementCopyParameterizedAttributeValue(area, kAXAttributedStringForRangeParameterizedAttribute as CFString, v, &out) }
            return (t, out.map { "\($0)".contains("Bold") } ?? false)
        }
        func find(_ el: AXUIElement) -> AXUIElement? {
            if (AX.attr(el, kAXRoleAttribute) as String?) == kAXTextAreaRole { return el }
            for k in (AX.attr(el, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { if let f = find(k) { return f } }
            return nil
        }

        func close() async {
            // Nothing in these documents is worth asking about.
            NSRunningApplication.runningApplications(withBundleIdentifier: edit).first?.forceTerminate()
            await wait(0.5)
            try? FileManager.default.removeItem(at: folder)
            front?.activate()
        }
        if env["SQUADDIVE_CLIP"] == "ask" {
            // The user's own isn't sent anywhere: something else is there meanwhile.
            guard let theirs = await AgentClipboard.users() else { check(false, "the clipboard can be read"); await close(); return }
            await AgentClipboard.give(.init(text: "a note from earlier"))
            for h in hands { var a = h.agent; a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }
            Crew.shared.load(); Extensions.importsClaudeSkills = false; Extensions.shared.reload()
            for (n, say) in [("maya", "Copy the text in the TextEdit window maya-from to my clipboard."),
                             ("atlas", "Copy everything in the TextEdit window atlas-from and paste it into the window atlas-to, with its formatting.")] {
                CommandRouter.handle(say, explicitAgent: Crew.shared.agent(named: n), viaVoice: false)
            }
            let end = Date().addingTimeInterval(45)
            await wait(1.5)
            while Date() < end, !Crew.shared.busySessions.isEmpty { await wait(0.3) }
            check(Crew.shared.busySessions.isEmpty, "both finished")
            for s in Crew.shared.busySessions { s.cancel() }
            let got = NSPasteboard.general.string(forType: .string) ?? "", to = text("atlas-to")
            await AgentClipboard.give(theirs)
            for h in hands { line("    \(h.agent.name): \(Crew.shared.session(for: h.agent).finalText.replacingOccurrences(of: "\n", with: " ").prefix(200))") }
            check(got.trimmingCharacters(in: .whitespacesAndNewlines) == "Maya wrote this", "what the user asked for is on their clipboard: “\(got)”")
            check(to.0.contains("Atlas wrote that") && to.bold, "the other agent pasted its own, with its formatting: “\(to.0)”")
            check(print() == users, "the user's clipboard from before is back")
            await close(); return
        }

        // From one document into another, both agents at once, several times over.
        var right = 0, bold = 0, slow = 0.0
        for round in 1...4 {
            let t0 = Date()
            await withTaskGroup(of: Void.self) { g in
                for (i, who) in ["maya", "atlas"].enumerated() {
                    g.addTask { @MainActor in
                        let a = await act(i, "act", ["app": "TextEdit", "window": who + "-from", "look": false, "steps": [["key": "cmd+a"], ["key": "cmd+c"]]])
                        let b = await act(i, "act", ["app": "TextEdit", "window": who + "-to", "look": false, "steps": [["key": "cmd+a"], ["key": "cmd+v"]]])
                        if round == 1 || a.hasPrefix("!") || b.hasPrefix("!") { line("    \(who): \(a) / \(b)") }
                    }
                }
            }
            slow = max(slow, Date().timeIntervalSince(t0))
            await wait(0.4)
            let m = text("maya-to"), a = text("atlas-to")
            if m.0.contains("Maya wrote this"), !m.0.contains("Atlas"), a.0.contains("Atlas wrote that"), !a.0.contains("Maya") { right += 1 } else { line("    round \(round): “\(m.0)” / “\(a.0)”") }
            if m.bold, a.bold { bold += 1 }
        }
        check(right == 4, "both agents pasted their own, \(right) of 4 rounds (the slowest took \(String(format: "%.1f", slow)) s)")
        check(bold == 4, "with its formatting, \(bold) of 4")
        check(print() == users, "the user's clipboard is what it was (\(users))")

        // Menu commands.
        _ = await act(0, "act", ["app": "TextEdit", "window": "maya-from", "look": false, "steps": [["key": "cmd+a"]]])
        await wait(0.3)
        let m1 = await act(0, "menu", ["app": "TextEdit", "path": ["Edit", "Copy"]])
        check(m1.hasPrefix("OK") && print() == users, "Edit › Copy copies for the agent: \(m1)")

        // Into a web page, and from a Copy button on one.
        let b = AgentBrowser.shared
        do {
            try await b.ensureRunning(visible: true)
            let page = folder.appendingPathComponent("page.html")
            try "<title>Clip</title><textarea id=a rows=4 cols=40></textarea><button onclick=\"navigator.clipboard.writeText('from the button')\">Copy link</button>".write(to: page, atomically: true, encoding: .utf8)
            _ = await Hand.$current.withValue(hands[1].hand) { await b.navigate(page.absoluteString) }
            await wait(1)
            _ = await act(1, "browser_read", ["browser": "agent"])
            let name = await Hand.$current.withValue(hands[1].hand) { await b.window() }
            let list = await Hand.$current.withValue(hands[1].hand) { await b.js("return JSON.stringify([...document.querySelectorAll('[data-squaddive-id]')].map(e=>e.tagName+e.dataset.squaddiveId))").0 }
            line("    the page: \(list)")
            func id(_ tag: String) -> Int { list.components(separatedBy: "\"").first { $0.hasPrefix(tag) }.flatMap { Int($0.dropFirst(tag.count)) } ?? 0 }
            _ = await act(1, "browser_act", ["browser": "agent", "id": id("TEXTAREA"), "action": "click"])
            if let name {
                let sent = await Hand.$current.withValue(hands[1].hand) { () -> Bool in
                    guard let run = NSRunningApplication(processIdentifier: name.pid) else { return false }
                    await WindowKeys.wake(run, name.id)
                    // A press on the text box itself, as in any other app: the page's own click doesn't give the window the keyboard.
                    let at = await b.js("var r=document.getElementById('a').getBoundingClientRect(); return [screenX+r.left+60, screenY+outerHeight-innerHeight+r.top+20].join()").0.split(separator: ",").compactMap { Double($0) }
                    if at.count == 2 { Act.press(at: CGPoint(x: at[0], y: at[1]), pid: name.pid, window: name.id); await wait(0.4) }
                    return await AgentClipboard.press("cmd+v", toPid: name.pid).ok
                }
                await wait(0.3)
                let got = await Hand.$current.withValue(hands[1].hand) { await b.js("return document.getElementById('a').value").0 }
                check(sent && got == "Atlas wrote that", "pasted into the page: “\(got)”")
            }
            _ = await act(1, "browser_act", ["browser": "agent", "id": id("BUTTON"), "action": "click"])
            let own = await act(1, "clipboard", ["action": "read"])
            check(own == "from the button", "the page's Copy button copied for the agent: “\(own)”")
            let other = await act(0, "clipboard", ["action": "read"])
            check(other == "Maya wrote this", "the other agent still holds its own: “\(other)”")
        } catch { check(false, "the run's browser opened: \(error.localizedDescription)") }
        check(print() == users, "the user's clipboard is what it was (\(print()))")

        await b.shutdown()
        await close()
    }
}
