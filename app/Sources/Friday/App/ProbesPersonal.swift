import AppKit
import Foundation

/// `--personal-probe` (run with FRIDAY_DATA_DIR pointing at a scratch folder): dashboard, API, MCP server, reminders,
/// people, the temporal knowledge graph and self-improvement — everything without spending API tokens.
extension Probes {
    static func personal() async {
        Crew.shared.load()
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { check(false, "crew loaded"); return }
        let ctx = ToolContext(agent: chief, isSubtask: false)

        // Dashboard
        let d = Dashboard.shared
        d.load()
        check(d.widgets.isEmpty, "dashboard starts empty")
        check(!d.apiToken.isEmpty, "API token created")
        var r = await Tools.runDashboard(["action": "add", "title": "Build status", "kind": "metric", "data": ["value": "green", "label": "main"]], ctx: ctx)
        check(!r.isError && d.widgets.count == 1, "agent adds a metric widget")
        r = await Tools.runDashboard(["action": "add", "recipe": "todo"], ctx: ctx)
        check(d.widgets.contains { $0.kind == "checklist" }, "recipe adds a to-do checklist")
        r = await Tools.runDashboard(["action": "add", "recipe": "water"], ctx: ctx)
        check(d.widgets.contains { $0.kind == "counter" } && Alarms.shared.alarms.contains { $0.title == "Drink water" && $0.repeatRule == "every:60" }, "water recipe adds a counter and an hourly reminder")
        r = await Tools.runDashboard(["action": "add", "title": "Disk", "kind": "kv",
                                      "source": ["type": "script", "script": "echo '{\"rows\":[{\"key\":\"probe\",\"value\":\"ok\"}]}'", "every": 600]], ctx: ctx)
        let disk = d.widgets.first { $0.title == "Disk" }!
        _ = await d.refresh(disk.id)
        check((d.widget(disk.id)?.dataObject["rows"] as? [[String: Any]])?.first?["value"] as? String == "ok", "script source refreshes the widget")
        _ = await Tools.runDashboard(["action": "set_data", "id": disk.id, "data": [["key": "a", "value": "1"]]], ctx: ctx)
        check((d.widget(disk.id)?.dataObject["rows"] as? [Any])?.count == 1, "set_data with an array is shaped for the kind")
        _ = await Tools.runDashboard(["action": "update", "id": disk.id, "size": "wide", "data": ["note": "x"]], ctx: ctx)
        check(d.widget(disk.id)?.size == "wide" && d.widget(disk.id)?.dataObject["rows"] != nil, "update merges data and changes size")
        check(Dashboard.extractJSON("Here you go:\n```json\n{\"items\": [1]}\n```") != nil, "JSON is pulled out of a chatty agent reply")
        check((Dashboard.dig(["a": ["b": [10, 20]]], "a.b.1") as? Int) == 20, "JSON path digging")
        let unknown = await Tools.runDashboard(["action": "add", "title": "x", "kind": "nope"], ctx: ctx)
        check(unknown.isError, "unknown kind refused")
        var guest = chief; guest.id = "guest-probe"
        let gctx = ToolContext(agent: guest, isSubtask: false)
        check(!Tools.definitions(for: gctx, screenshots: false).contains { $0["name"] as? String == "dashboard" }, "guests don't get the dashboard tool")
        check(await Tools.run("people", ["action": "list"], ctx: gctx).isError, "guests can't read people")

        // HTTP API + MCP server
        let g = Gateway.shared
        g.start(); g.port = 18_766
        try? await Task.sleep(nanoseconds: 400_000_000)
        func req(_ path: String, _ method: String = "GET", _ body: String = "", token: String? = nil) async -> (Int, String) {
            var q = URLRequest(url: URL(string: "http://127.0.0.1:18766\(path)")!); q.httpMethod = method
            if !body.isEmpty { q.httpBody = Data(body.utf8) }
            if let token { q.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            guard let (data, resp) = try? await URLSession.shared.data(for: q) else { return (0, "") }
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        }
        check(await req("/api/widgets").0 == 401, "API refuses without the token")
        let (lc, lb) = await req("/api/widgets", token: d.apiToken)
        check(lc == 200 && lb.contains("Build status"), "API lists widgets")
        let (ac, _) = await req("/api/widgets", "POST", #"{"title":"From API","kind":"list","data":{"items":[{"title":"hello"}]}}"#, token: d.apiToken)
        check(ac == 201 && d.widgets.contains { $0.title == "From API" }, "API adds a widget")
        let apiW = d.widgets.first { $0.title == "From API" }!
        let (pc, _) = await req("/api/widgets/\(apiW.id)/data", "POST", #"{"data":{"items":[{"title":"pushed"}]}}"#, token: d.apiToken)
        check(pc == 200 && d.widget(apiW.id)?.data.contains("pushed") == true, "webhook-style push updates a widget")
        check(await req("/api/widgets/\(apiW.id)", "DELETE", token: d.apiToken).0 == 200 && d.widget(apiW.id) == nil, "API removes a widget")

        let exe = URL(fileURLWithPath: CommandLine.arguments[0])
        let p = Process(); p.executableURL = exe; p.arguments = ["--mcp"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = FileHandle.nullDevice
        try? p.run()
        let msgs = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"probe","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"dashboard_add","arguments":{"title":"Via MCP","kind":"markdown","data":{"text":"hi"}}}}"#,
        ]
        inPipe.fileHandleForWriting.write(Data((msgs.joined(separator: "\n") + "\n").utf8))
        let out: String = await withCheckedContinuation { c in
            DispatchQueue.global().async {
                var acc = Data()
                let deadline = Date().addingTimeInterval(8)
                while Date() < deadline {
                    let chunk = outPipe.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    acc.append(chunk)
                    if String(decoding: acc, as: UTF8.self).contains("\"id\":3") { break }
                }
                c.resume(returning: String(decoding: acc, as: UTF8.self))
            }
        }
        try? inPipe.fileHandleForWriting.close()
        p.terminate()
        check(out.contains("\"serverInfo\"") && out.contains("dashboard_add"), "Friday --mcp speaks MCP and lists its tools")
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(d.widgets.contains { $0.title == "Via MCP" }, "an outside agent added a widget through MCP")

        // Reminders and alarms
        let now = Date()
        check(Alarms.parseWhen("in 20m", now: now).map { abs($0.timeIntervalSince(now) - 1200) < 2 } == true, "parses \"in 20m\"")
        check(Alarms.parseWhen("tomorrow 9am", now: now).map { Calendar.current.component(.hour, from: $0) == 9 && !Calendar.current.isDateInToday($0) } == true, "parses \"tomorrow 9am\"")
        check(Alarms.parseWhen("2026-12-24T18:30") != nil, "parses ISO without zone")
        let cal = Calendar.current
        let late = cal.date(bySettingHour: 20, minute: 30, second: 0, of: now)!
        let nxt = Alarms.next(after: late, rule: "every:60", window: [9, 21], now: late)!
        check(cal.component(.hour, from: nxt) == 9 && !cal.isDate(nxt, inSameDayAs: late), "repeating reminder skips to the next window (21:30 → 9:00 tomorrow)")
        let wd = Alarms.next(after: cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 9))!, rule: "weekdays", window: nil, now: cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10))!)!
        check(cal.component(.weekday, from: wd) == 2, "weekdays skips the weekend (Fri → Mon)")
        let ar = Tools.runRemindersAction(["action": "add", "title": "Probe ping", "at": "in 1m"], agent: chief)
        check(!ar.isError, "reminder set")
        let ping = Alarms.shared.alarms.first { $0.title == "Probe ping" }!
        Alarms.shared.tick(now: ping.due.addingTimeInterval(1))
        check(Alarms.shared.alarms.first { $0.id == ping.id }?.enabled == false && Activity.shared.items.contains { $0.title == "Probe ping" }, "reminder fires once and notifies")

        // People
        let pr = await Tools.runPeople(["action": "add", "name": "Priya", "relation": "sister", "details": "Lives in Pune. Loves filter coffee.", "aliases": ["Pri"]], ctx: ctx)
        check(!pr.isError && People.shared.find("pri")?.name == "Priya", "person added, found by alias")
        check(MemoryStore.shared.nodes.contains { $0.name == "Priya" && $0.type == "person" }, "person mirrored into the knowledge graph")
        check(Prompt.system(for: chief, isSubtask: false, goalMode: false).contains("Priya (sister)"), "agents' prompt knows the user's people")
        let blank = FileManager.default.temporaryDirectory.appendingPathComponent("friday-noface.png")
        let img = NSImage(size: NSSize(width: 200, height: 200)); img.lockFocus(); NSColor.gray.setFill(); NSRect(x: 0, y: 0, width: 200, height: 200).fill(); img.unlockFocus()
        if let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t) { try? rep.representation(using: .png, properties: [:])?.write(to: blank) }
        let noFace = await People.shared.addPhoto(People.shared.find("Priya")!.id, from: blank)
        check(noFace.hasPrefix("No face"), "a photo without a face is rejected")
        if let dir = ProcessInfo.processInfo.environment["FRIDAY_FACE_DIR"] {
            // Optional: FRIDAY_FACE_DIR/<name>/*.jpg — learns each person from all but one photo, then identifies the held-out one.
            let fm = FileManager.default
            for person in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let photos = ((try? fm.contentsOfDirectory(atPath: "\(dir)/\(person)")) ?? []).filter { !$0.hasPrefix(".") }.sorted()
                guard photos.count >= 2 else { continue }
                _ = await Tools.runPeople(["action": "add", "name": person], ctx: ctx)
                for ph in photos.dropLast() { _ = await People.shared.addPhoto(People.shared.find(person)!.id, from: URL(fileURLWithPath: "\(dir)/\(person)/\(ph)")) }
                let id = await Tools.runPeople(["action": "identify", "path": "\(dir)/\(person)/\(photos.last!)"], ctx: ctx)
                check((id.content as? String ?? "").contains(person), "recognises \(person) in a held-out photo — \(id.content as? String ?? "")")
            }
        }

        // Temporal knowledge graph
        let mem = MemoryStore.shared
        _ = mem.upsert(entities: [["name": "Arjun", "type": "person", "summary": "User's college friend"]],
                       relations: [["from": "Arjun", "relation": "lives in", "to": "Mumbai", "exclusive": true]], by: chief)
        _ = mem.upsert(entities: [], relations: [["from": "Arjun", "relation": "lives in", "to": "Berlin", "exclusive": true]], by: chief)
        let (cur, past) = mem.relations(of: "arjun", viewer: chief)
        check(cur.contains { $0.to == "berlin" } && past.contains { $0.to == "mumbai" && $0.until != nil }, "a new exclusive fact supersedes the old one, which is kept as history")
        check(mem.search("Arjun", viewer: chief).contains("until"), "recall shows what used to be true")
        _ = mem.upsert(entities: [], relations: [["from": "Arjun", "relation": "lives in", "to": "Berlin", "ended": true]], by: chief)
        check(mem.relations(of: "arjun", viewer: chief).current.isEmpty, "ended relations close")
        check(mem.history.contains { $0.op == "superseded" } && mem.history.contains { $0.op == "added" }, "every change lands in the history log")
        _ = mem.upsert(entities: [["name": "Mumbai", "aliases": ["Bombay"]]], relations: [], by: chief)
        _ = mem.upsert(entities: [], relations: [["from": "Priya", "relation": "visited", "to": "Bombay"]], by: chief)
        check(mem.relations(of: "mumbai", viewer: chief).current.contains { $0.from == "priya" }, "aliases resolve to the same entity")

        // Self-improvement
        let before = chief.soul
        let si = Tools.runSelfImprove(["action": "soul_append", "text": "- Probe rule: keep replies under 3 lines."], ctx: ctx)
        let after = Crew.shared.agents.first { $0.id == chief.id }!.soul
        check(!si.isError && after.contains("Probe rule"), "agent edits its own SOUL.md")
        let hist = Tools.runSelfImprove(["action": "history"], ctx: ctx).content as? String ?? ""
        check(hist.contains("SOUL-"), "a backup was made first")
        let skill = Tools.runSelfImprove(["action": "skill_write", "name": "Probe Skill", "description": "probe", "body": "Do the thing."], ctx: ctx)
        check(!skill.isError && Extensions.shared.skills.contains { $0.name == "probe-skill" }, "agent writes a new skill the crew can load")
        _ = Tools.runSelfImprove(["action": "rollback", "name": hist.split(separator: "\n").first.map(String.init) ?? ""], ctx: ctx)
        check(Crew.shared.agents.first { $0.id == chief.id }!.soul == before, "rollback restores the previous SOUL.md")
        if let other = Crew.shared.agents.first(where: { !$0.isChief }) {
            let octx = ToolContext(agent: other, isSubtask: false)
            check(Tools.runSelfImprove(["action": "soul_append", "agent": chief.name, "text": "x"], ctx: octx).isError, "only the chief can edit other agents")
        }
    }
}

extension Probes {
    /// `--live-personal-probe`: the parts that call the API (cheap model): automatic knowledge extraction and an
    /// agent-powered widget refresh.
    static func livePersonal() async {
        Crew.shared.load()
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { return }
        let mem = MemoryStore.shared
        mem.start()
        mem.queueExtraction(agent: chief, text: "[chat] User: My sister Priya just moved from Pune to Bengaluru, she started at Flipkart last week. Remind me her birthday is March 12.\nAgent: Noted — I'll remember Priya's move and her birthday.")
        mem.queueExtraction(agent: chief, text: "[chat] User: I'm vegetarian and I love South Indian breakfast, dosa especially.\nAgent: Got it.")
        let r = await mem.extractPending()
        line("extraction: \(r)")
        check(mem.nodes.contains { $0.name.lowercased().contains("priya") }, "extracted Priya")
        let (cur, _) = mem.relations(of: "priya", viewer: chief)
        line("  Priya now: " + cur.map { "\($0.relation) → \(mem.name(of: $0.to))" }.joined(separator: "; "))
        check(cur.contains { mem.name(of: $0.to).lowercased().contains("bengaluru") || mem.name(of: $0.to).lowercased().contains("bangalore") }, "Priya lives in Bengaluru (current)")
        check(mem.nodes.contains { $0.summary.lowercased().contains("vegetarian") || $0.name.lowercased().contains("vegetarian") || $0.name.lowercased().contains("dosa") }, "food preference learned")
        // A second batch that changes a fact must supersede, not duplicate.
        mem.queueExtraction(agent: chief, text: "[chat] User: Update: Priya moved again, she's in Hyderabad now.\nAgent: Updated.")
        line("extraction 2: \(await mem.extractPending())")
        let (cur2, past2) = mem.relations(of: "priya", viewer: chief)
        line("  Priya now: " + cur2.map { "\($0.relation) → \(mem.name(of: $0.to))" }.joined(separator: "; ") + " | before: " + past2.map { "\($0.relation) → \(mem.name(of: $0.to))" }.joined(separator: "; "))
        check(cur2.contains { mem.name(of: $0.to).lowercased().contains("hyderabad") } && past2.contains { mem.name(of: $0.to).lowercased().contains("beng") || mem.name(of: $0.to).lowercased().contains("bangalore") }, "the move superseded Bengaluru")

        let d = Dashboard.shared
        d.load()
        var w = DashWidget(id: "", title: "Probe metric", kind: "metric")
        w.source = DashSource(type: "agent", prompt: "Count the .swift files under \(FileManager.default.currentDirectoryPath)/Sources with a shell command. value = the count, unit = \"files\", label = \"Swift sources\".", model: "claude-haiku-5-5", every: 3600)
        let added = d.add(w)
        try? await Task.sleep(nanoseconds: 200_000_000)
        while d.refreshing.contains(added.id) { try? await Task.sleep(nanoseconds: 500_000_000) }
        let data = d.widget(added.id)?.dataObject ?? [:]
        line("widget data: \(d.widget(added.id)?.data ?? "") error: \(d.widget(added.id)?.error ?? "none")")
        check(data["value"] != nil && data["unit"] as? String == "files", "an agent refreshed a widget with JSON")
    }
}
