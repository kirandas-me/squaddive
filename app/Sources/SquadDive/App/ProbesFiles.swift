import AppKit
import SwiftUI

extension Probes {
    /// `--files-probe`: the file history end to end. A file-system watch around a script, the filters, a real agent
    /// writing files three ways (a script via the shell, the file editor, an artifact) and each landing in the history
    /// with its chat, persistence, the `files` tool, and rebuilding the history from saved chats.
    /// Run with SQUADDIVE_DATA_DIR pointing at a scratch folder; it writes a test folder in the home folder and removes it.
    @MainActor static func files() async {
        print("— File history —")
        Crew.shared.load()
        ConversationStore.shared.reloadIndex()
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("SquadDiveFilesProbe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // 1. The watch sees a file a separate process writes.
        let watch = FileWatch()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf 'a,b\\n1,2\\n' > '\(dir.path)/direct.csv'; mkdir -p '\(dir.path)/node_modules'; echo x > '\(dir.path)/node_modules/skip.js'"]
        try? p.run(); p.waitUntilExit()
        let seen = watch.stop()
        check(seen.contains { $0.path == dir.appendingPathComponent("direct.csv").path && $0.created }, "a file written by another process is seen as new")
        check(!seen.contains { $0.path.contains("/node_modules/") }, "dependency folders are ignored")

        // 2. Filters.
        let home = NSHomeDirectory()
        check(FileHistory.interesting(home + "/Documents/report.pdf"), "ordinary documents count")
        check(!FileHistory.interesting(home + "/Library/Caches/x.db") && !FileHistory.interesting(home + "/.config/x.json")
              && !FileHistory.interesting(home + "/p/.git/HEAD") && !FileHistory.interesting(home + "/a/.DS_Store")
              && !FileHistory.interesting("/private/tmp/x.txt") && !FileHistory.interesting(home + "/a/x.swp"),
              "app data, hidden, temporary and lock files are not")
        check(FileHistory.interesting(Brand.dataDir.appendingPathComponent("artifacts/x.html").standardizedFileURL.path), "artifacts count")

        // 3. Unrelated activity during a command isn't attributed.
        let h = FileHistory.shared
        let probeSession = AgentSession(agent: Crew.shared.chief)
        let other = home + "/Desktop/someone-else-\(UUID().uuidString.prefix(4)).txt"
        h.collect(session: probeSession, outcome: Tools.Outcome(content: "done", summary: ""), input: ["command": "echo hi"], since: Date(),
                  ops: [], watched: [(other, true)], roots: [dir.path])
        check(!h.records.contains { $0.path == other }, "a file outside the command's folder that it never names is not claimed")

        // 4. A real agent writes files three ways.
        guard Settings.shared.hasAnyKey, let atlas = Crew.shared.agent(named: "atlas") else { line("· no API key or no Atlas: skipping the live part"); return }
        let session = AgentSession(agent: atlas)
        session.modelOverride = Settings.shared.resolve("cheap")
        let reply = await session.runAndWait("""
            In \(dir.path), do these three things:
            1. With one shell command, run a python3 one-liner that writes sales.csv with a header row and three data rows.
            2. With your file editor tool, create notes.md containing one sentence about the sales.
            3. Create a markdown artifact titled "Probe summary" with a one-line summary.
            Then reply DONE.
            """)
        let cid = session.conversationID
        let mine = h.records(conversation: cid)
        let names = Set(mine.map(\.name))
        line("  agent replied: \(reply.prefix(60)) · files: \(names.sorted().joined(separator: ", "))")
        let csv = mine.first { $0.name == "sales.csv" }
        check(csv != nil && csv!.created && csv!.exists, "a file a script wrote through the shell is in the history as new")
        check(mine.contains { $0.name == "notes.md" && $0.created }, "a file the editor created is in the history")
        check(mine.contains { $0.path.contains("/artifacts/") && $0.path.hasSuffix(".md") }, "the artifact is in the history")
        check(mine.allSatisfy { $0.agentID == atlas.id && $0.agentName == atlas.name }, "each is tied to Atlas and this chat")
        let tool = h.runTool(["query": dir.lastPathComponent])
        check((tool.content as? String ?? "").contains("sales.csv"), "the files tool finds them")

        // 5. Survives a restart.
        h.save()
        let reloaded = FileHistory()
        check(reloaded.records(conversation: cid).count == mine.count, "the history is saved and reloads (\(mine.count) files)")

        // 6. Rebuilt from saved chats when there's no history file (files made before this feature).
        try? fm.removeItem(at: Brand.dataDir.appendingPathComponent("files.json"))
        ConversationStore.shared.reloadIndex()
        let rebuilt = FileHistory()
        await rebuilt.backfillIfNeeded()
        let back = Set(rebuilt.records(conversation: cid).map(\.name))
        check(back.contains("notes.md") && back.contains("sales.csv"), "earlier chats are scanned for their files (\(back.sorted().joined(separator: ", ")))")
        h.save()

        // 7. Render Activity › Files with one file open in its canvas, for a look.
        let c = ChatWindowController.shared
        c.canvasVisible = true
        CanvasModel.shared.open(dir.appendingPathComponent("sales.csv").path, reveal: false)
        let view = NSHostingView(rootView: ChatRootView(controller: c).frame(width: 1400, height: 820))
        c.route = .activity; c.activityTab = .files
        let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1400, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = view
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let out = Brand.dataDir.appendingPathComponent("files-page.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
            line("  rendered \(out.path)")
        }

        // 8. The chat's own Files button and its list (with files, and empty).
        @MainActor func render<V: View>(_ v: V, _ size: NSSize, _ name: String) async {
            let hv = NSHostingView(rootView: v.frame(width: size.width, height: size.height).background(Color(white: 0.11)).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = hv; w.appearance = NSAppearance(named: .darkAqua)
            hv.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 800_000_000); hv.layoutSubtreeIfNeeded()
            if let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds) {
                hv.cacheDisplay(in: hv.bounds, to: rep)
                let out = Brand.dataDir.appendingPathComponent(name)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
                line("  rendered \(out.path)")
            }
        }
        c.canvasVisible = false
        c.openChat(agentID: atlas.id, conversation: cid)
        c.route = .chat
        await render(ChatRootView(controller: c), NSSize(width: 1200, height: 300), "chat-header.png")
        c.canvasVisible = true
        CanvasModel.shared.items.removeAll()
        await render(ChatRootView(controller: c), NSSize(width: 1400, height: 620), "chat-canvas-files.png")
        CanvasModel.shared.open(dir.appendingPathComponent("sales.csv").path, reveal: false)
        await render(ChatRootView(controller: c), NSSize(width: 1400, height: 620), "chat-canvas-open.png")
    }
}

extension Probes {
    /// `--files-backfill-probe`: runs the backfill over whatever chats and logs SQUADDIVE_DATA_DIR holds (point it at a
    /// copy of real data) and prints what it found.
    @MainActor static func filesBackfill() async {
        print("— Files backfill —")
        Crew.shared.load()
        UndoJournal.shared.start()
        try? FileManager.default.removeItem(at: Brand.dataDir.appendingPathComponent("files.json"))
        UserDefaults.standard.removeObject(forKey: FileHistory.backfillKey)
        defer { UserDefaults.standard.removeObject(forKey: FileHistory.backfillKey) }
        let t = Date()
        await FileHistory.shared.backfillIfNeeded()
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        for r in FileHistory.shared.records {
            print("  \(f.string(from: r.lastAt))  \(r.agentName.padding(toLength: 6, withPad: " ", startingAt: 0)) \((r.path as NSString).abbreviatingWithTildeInPath)  ·  \(r.chatTitle.prefix(50))\(r.conversationID == nil ? "  (no chat)" : "")")
        }
        line("· \(FileHistory.shared.records.count) files in \(String(format: "%.1f", Date().timeIntervalSince(t)))s")
    }
}
