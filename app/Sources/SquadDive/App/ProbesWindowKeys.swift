import AppKit

// MARK: - A keyboard for each window

extension Probes {
    /// Types into several windows at the same moment, two of them of one app, and none of them in front, and sees that every key
    /// arrives where it was meant to and that the front never changes. All of it in new copies of the apps, never the user's own.
    @MainActor static func windowKeys() async {
        NSApp.setActivationPolicy(.accessory)
        line("— A keyboard for each window (no model, nothing comes to the front) —")
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let ws = NSWorkspace.shared, folder = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-windows-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var mine: [NSRunningApplication] = []
        defer { mine.forEach { $0.forceTerminate() }; try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ text: String) -> URL { let u = folder.appendingPathComponent(name); try? text.write(to: u, atomically: true, encoding: .utf8); return u }

        // Who is in front, all the time.
        var others: Set<String> = []
        let watcher = Task { @MainActor in
            while !Task.isCancelled { if let f = ws.frontmostApplication, mine.contains(where: { $0.processIdentifier == f.processIdentifier }) { others.insert(f.localizedName ?? "?") }; await wait(0.008) }
        }
        defer { watcher.cancel() }

        struct Win { let pid: pid_t; let id: CGWindowID; let el: AXUIElement }
        func open(_ bundle: String, _ files: [URL]) async -> [Win] {
            guard let app = ws.urlForApplication(withBundleIdentifier: bundle) else { return [] }
            let before = Set(ws.runningApplications.map(\.processIdentifier))
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false; cfg.createsNewApplicationInstance = true; cfg.addsToRecentItems = false
            cfg.arguments = ["-ApplePersistenceIgnoreState", "YES"]
            guard let a = try? await ws.open(files, withApplicationAt: app, configuration: cfg) else { return [] }
// Only a copy that wasn't there before is ours to type into, and to close.
            guard !before.contains(a.processIdentifier) else { line("   \(bundle): macOS gave the user's own copy, left alone"); return [] }
            mine.append(a)
            for _ in 0..<100 where AppWindows.list(pid: a.processIdentifier).filter({ !$0.title.isEmpty }).count < files.count { await wait(0.1) }
            return AppWindows.list(pid: a.processIdentifier).sorted { $0.title < $1.title }.compactMap { w in AppWindows.element(w.id, pid: a.processIdentifier).map { Win(pid: a.processIdentifier, id: w.id, el: $0) } }
        }
        func field(_ e: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
            if [kAXTextAreaRole, "AXLayoutArea"].contains(AX.attr(e, kAXRoleAttribute) as String? ?? "") { return e }
            return depth > 6 ? nil : ((AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? []).lazy.compactMap { field($0, depth + 1) }.first
        }
        func text(_ w: Win) -> String { field(w.el).flatMap { AX.attr($0, kAXValueAttribute) as String? } ?? "?" }
        // Everybody works through the tools the agents have, all at the same moment.
        let docs = await open("com.apple.TextEdit", [file("A.txt", ""), file("B.txt", ""), file("C.txt", "")])
        guard docs.count == 3 else { check(false, "three TextEdit windows opened in the background (\(docs.count))"); return }
        let pages = await open("com.apple.iWork.Pages", [file("Note.txt", "Note\n")]).first { (AppWindows.frame(of: $0.id)?.width ?? 0) > 400 }
        let numbers = await open("com.apple.iWork.Numbers", [file("List.csv", "Item,Price\n" + String(repeating: ",\n", count: 8))]).first { (AppWindows.frame(of: $0.id)?.width ?? 0) > 400 }
        await wait(2)
        var most = 0, said: [String] = []
        let counter = Task { @MainActor in while !Task.isCancelled { most = max(most, OwnHands.typing.count); await wait(0.01) } }
        defer { counter.cancel() }
        let lent = Front.times, t0 = Date()
        func agent(_ i: Int, _ w: Win?, _ calls: [[[String: Any]]]) -> Task<Void, Never> {
            Task { @MainActor in
                guard let w else { return }
                let a = Crew.shared.chief, hand = Hand(key: "keys-\(i)", agentID: a.id, name: "Agent \(i)", color: a.color)
                await Hand.$current.withValue(hand) {
                    let title = AppWindows.list(pid: w.pid).first { $0.id == w.id }?.title ?? "", f = AppWindows.frame(of: w.id) ?? .zero
                    HeldWindows.set(w.pid, .init(id: w.id, title: title, page: AppWindows.page(w.id, pid: w.pid), picture: (f.origin, 1, f)))
                    for steps in calls {
                        let r = Act.Run(app: NSRunningApplication(processIdentifier: w.pid), appName: "app \(i)")
                        for s in steps { guard await Act.perform(s, r) else { said.append("agent \(i): \(r.failed ?? "stopped") at \(s)"); break } }
                        if !r.notes.isEmpty { line("   agent \(i): \(r.notes.joined(separator: "; ").prefix(260))") }
                        await wait(0.1)
                    }
                }
            }
        }
        let texts = ["The quick brown fox jumps over the lazy dog, and then it does so again.", "Pack my box with five dozen liquor jugs before the ship leaves at noon!", "How vexingly quick daft zebras jump; nobody in the harbour saw them go."]
        var jobs = zip(docs, texts).enumerated().map { n, x in agent(n + 1, x.0, stride(from: 0, to: 71, by: 24).map { k in [["type": String(Array(x.1)[k..<min(71, k + 24)])]] }) }
        jobs.append(agent(4, pages, [[["click": [300, 400]], ["type": "Typed behind everything."]], [["key": "cmd+a"], ["key": "cmd+b"]]]))
        jobs.append(agent(5, numbers, [[["click": [58, 212]], ["type": "Desk\t340\n"], ["type": "Lamp\t45\n"]]]))
        for j in jobs { await j.value }
        let took = Date().timeIntervalSince(t0)
        await wait(0.6)
        for (d, t) in zip(docs, texts) { check(text(d) == t, "every letter in its own window: “\(text(d))”") }
        check(said.isEmpty, "every step went through \(said.joined(separator: " | ").prefix(500))")
        check(most >= 3, "\(most) were typing at the same moment, \(String(format: "%.1f", took)) s in all")
        check(Front.times == lent, "nobody needed the front (\(Front.times - lent) times)")
        // Menu commands and shortcuts, on a window behind.
        if let d = docs.first {
            HeldWindows.set(d.pid, .init(id: d.id, title: "A"))
            let app = NSRunningApplication(processIdentifier: d.pid)
            func selected() -> Int { field(d.el).flatMap { AX.attr($0, kAXSelectedTextAttribute) as String? }?.count ?? -1 }
            let r = Act.Run(app: app, appName: "TextEdit")
            _ = await Act.perform(["key": "cmd+a"], r); await wait(0.3)
            check(selected() == 71, "⌘A selected everything in the window behind (\(selected()))")
            _ = await Act.perform(["key": "delete"], r); await wait(0.3)
            check(text(d).isEmpty && text(docs[1]) == texts[1], "Delete cleared that window only")
            _ = await Act.perform(["key": "cmd+z"], r); await wait(0.3)
            check(text(d) == texts[0], "⌘Z brought it back: “\(text(d))”")
            check(Front.times == lent, "none of that needed the front (\(Front.times - lent) times)")
        }
        if let out = ProcessInfo.processInfo.environment["SQUADDIVE_CURSOR_FRAMES"].map({ URL(fileURLWithPath: $0) }) {
            if let pages { await frame(0, to: out, bundles: [], also: [pages.pid]) }
            if let numbers { await frame(1, to: out, bundles: [], also: [numbers.pid]) }
        }
        check(others.isEmpty, "none of them came to the front (\(others.sorted().joined(separator: ", ")))")
        fflush(stdout)
    }
}
