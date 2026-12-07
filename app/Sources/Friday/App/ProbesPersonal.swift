import AppKit
import AVFoundation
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

// MARK: - Wake word

extension Probes {
    /// `--wake-probe`: wake-phrase matching, plus the real pipeline end to end — speech synthesised to a file, cut into
    /// utterances by the voice-activity detector, transcribed by the on-device model, wake phrase found.
    static func wake() async {
        let names = ["friday", "maya", "atlas", "fred"]
        func hit(_ s: String) -> (String, String)? {
            WakeWord.findWake(in: s, names: names).map { ($0.key, String(s[$0.end...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))) }
        }
        check(hit("Hey Friday, what time is it?")?.0 == "friday" && hit("Hey Friday, what time is it?")?.1 == "what time is it", "“Hey Friday, …” splits wake and request")
        check(hit("hey, Maya. Open my notes")?.0 == "maya", "punctuation between hey and the name is ignored")
        check(hit("Hey Maia check the weather")?.0 == "maya", "one-letter mishearing of a name still matches")
        check(hit("Okay fry day play music")?.0 == "friday", "“fry day” heard as two words matches")
        check(hit("Friday, set a timer for ten minutes")?.0 == "friday", "a leading “Friday, …” addresses the chief")
        check(hit("I think Friday is a good day") == nil, "the name inside a sentence doesn't trigger")
        check(hit("hey fred") != nil && hit("hey ted") == nil, "short names need an exact match")

        // End to end through the real model.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("friday-wake-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("say.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-o", file.path, "[[slnc 600]] Hey Friday, what's the weather like tomorrow? [[slnc 1200]]"]
        try? p.run(); p.waitUntilExit()
        guard let f = try? AVAudioFile(forReading: file),
              let pcm = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: pcm)) != nil else { check(false, "synthesised a test utterance"); return }
        let tap = WakeTap()
        var utterances: [([Float], Double)] = []
        tap.onUtterance = { s, r in utterances.append((s, r)) }
        tap.configure(rate: f.processingFormat.sampleRate)
        tap.enabled = true
        // Feed it as the mic would: 2048-frame buffers.
        let total = Int(pcm.frameLength)
        var off = 0
        while off < total {
            let n = min(2048, total - off)
            guard let chunk = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { break }
            chunk.frameLength = AVAudioFrameCount(n)
            memcpy(chunk.floatChannelData![0], pcm.floatChannelData![0].advanced(by: off), n * MemoryLayout<Float>.size)
            tap.process(chunk)
            off += n
        }
        check(utterances.count == 1, "voice-activity detector cut exactly one utterance (got \(utterances.count))")
        guard let u = utterances.first else { return }
        do {
            let t0 = Date()
            let text = try await VoiceEngine.shared.transcribe(u.0, rate: u.1)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            print("  transcript (\(ms) ms): \(text)")
            let h = WakeWord.findWake(in: text, names: names)
            check(h?.key == "friday", "on-device model heard the wake phrase")
            if let h { check(String(text[h.end...]).lowercased().contains("weather"), "request after the wake phrase survives") }
        } catch { check(false, "transcription: \(error.localizedDescription)") }
    }
}

// MARK: - Markdown rendering

extension Probes {
    /// `--render-probe`: the block Markdown parser used by chat, canvas and dashboard.
    static func render() async {
        let md = """
        # Title
        Some **bold** and `code`.
        Next line kept.

        - one
          - nested
        - [x] done
        - [ ] todo
        1. first
        2. second

        > quoted

        | Name | Qty |
        |:-----|----:|
        | a | 1 |
        | b | 2 |

        ```swift
        let x = 1
        ```
        ---
        ```python
        print("streaming…")
        """
        let b = MD.parse(md)
        check(b.first == .heading(1, "Title"), "heading")
        check(b.contains(.paragraph("Some **bold** and `code`.\nNext line kept.")), "paragraph keeps line breaks")
        if case .list(let items)? = b.first(where: { if case .list = $0 { return true }; return false }) {
            check(items.count == 6, "list items parsed (\(items.count))")
            check(items[1].indent == 1, "nested list indent")
            check(items[2].task == true && items[3].task == false, "task list checkboxes")
            check(items[4].marker == "1.", "ordered list marker")
        } else { check(false, "list parsed") }
        check(b.contains(.quote("quoted")), "block quote")
        check(b.contains(.table(header: ["Name", "Qty"], rows: [["a", "1"], ["b", "2"]], align: [.leading, .trailing])), "table with alignment")
        check(b.contains(.code(lang: "swift", text: "let x = 1", closed: true)), "fenced code with language")
        check(b.contains(.rule), "horizontal rule")
        check(b.last == .code(lang: "python", text: "print(\"streaming…\")", closed: false), "unclosed fence while streaming still renders as code")
        check(MD.languageName("py") == "Python" && MD.languageName("bash") == "Shell", "fence language aliases")
        check(!MD.highlighted("let x = \"s\"", fence: "swift").characters.isEmpty, "code highlighting produces text")

        // Replies, pills and speech.
        let j = MD.jsonAsCode(#"{"_blocked": "LinkedIn is signed out", "n": 2}"#)
        check(j.hasPrefix("```json\n{") && j.contains("\"n\" : 2"), "a bare JSON reply renders as a formatted json code block")
        check(MD.jsonAsCode("{not json") == "{not json", "…but only when it really is JSON")
        let long = (1...40).map { "- item \($0)" }.joined(separator: "\n")
        let (ex, cut) = MD.excerpt(long)
        check(cut && ex.components(separatedBy: "\n").count == 16, "long replies are cut for the HUD pill")
        let (ex2, cut2) = MD.excerpt("Intro\n```swift\n" + (1...30).map { "let a\($0) = \($0)" }.joined(separator: "\n") + "\n```")
        check(cut2 && ex2.hasSuffix("```") && MD.parse(ex2).contains(where: { if case .code(_, _, true) = $0 { return true }; return false }), "…without leaving a code block open")
        let spoken = Speaker.speakable("**Done.** Top files:\n\n- `a.dmg` (779 MB)\n- [Docker](https://x.y) (560 MB)\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```sh\nls -la\n```")
        check(!spoken.contains("*") && !spoken.contains("`") && !spoken.contains("|") && !spoken.contains("ls -la") && !spoken.contains("https"),
              "speech drops markdown, tables, code and URLs (\(spoken.replacingOccurrences(of: "\n", with: " / ")))")
        check(spoken.contains("Done.") && spoken.contains("a.dmg (779 MB)") && spoken.contains("Docker (560 MB)"), "…and keeps the words")
        // Chat trace (tool calls, reasoning) survives saving and old transcripts still load.
        let pretty = Step.pretty(["path": "~/Downloads", "limit": 3], cap: 4000) ?? ""
        check(pretty.contains("\"limit\" : 3") && ToolCallView.looksJSON(pretty), "tool parameters are pretty JSON")
        check((Step.pretty(String(repeating: "x", count: 50), cap: 10) ?? "").contains("40 more characters"), "tool output is capped")
        let rec = ChatItem.StepRecord(icon: "terminal", title: "Ran ls", ok: true, ms: 12, kind: "tool", tool: "run_shell", input: pretty, output: "a\nb")
        let round = try? JSONDecoder().decode(ChatItem.StepRecord.self, from: JSONEncoder().encode(rec))
        check(round == rec, "tool call details are saved with the chat")
        let old = try? JSONDecoder().decode(ChatItem.StepRecord.self, from: Data(#"{"icon":"terminal","title":"Ran ls","ok":true,"ms":5}"#.utf8))
        check(old != nil && TraceStep(old!, index: 0).kind == .tool, "older transcripts still load")
        let th = TraceStep(ChatItem.StepRecord(icon: "brain", title: "Thought for 3s", ok: true, ms: 3000, kind: "thought", detail: "Plan: …"), index: 1)
        check(th.kind == .thought && th.detail == "Plan: …", "reasoning is kept as a thought step")
        check(ToolCallView.toolLabel("mcp__linear__list_issues") == "linear · list_issues", "MCP tool names read cleanly")
        check(!Prompt.base.contains("plain text, no headers") && Prompt.base.contains("rendered as Markdown"), "reply rules allow Markdown")
    }
}

// MARK: - Connections, offers, background mode

extension Probes {
    /// `--connect-probe`: one-click fixes, offer buttons, widget suggestions, background mode, show_ui, MCP OAuth discovery.
    static func connect() async {
        Crew.shared.load()
        Dashboard.shared.load()
        let chief = Crew.shared.chief
        let s = Crew.shared.session(for: chief)
        let ctx = ToolContext(agent: chief, isSubtask: false)
        ctx.session = s

        // Dead ends → fixes.
        let ae = Offers.fromError(tool: "run_applescript", text: "execution error: Not authorized to send Apple events to Calendar. (-1743)")
        check(ae?.actions.first?.kind == "settings" && ae?.actions.first?.value == "automation", "Apple Events -1743 → Automation settings button")
        check(ae?.title.contains("Calendar") == true, "…names the blocked app (\(ae?.title ?? "nil"))")
        let si = Offers.fromError(tool: "mcp__linear__list_issues", text: "needs sign-in (401) — connect it")
        check(si?.actions.first?.kind == "sign_in" && si?.actions.first?.value == "linear", "MCP 401 → Sign in to linear button")
        let cal = Offers.fromError(tool: "calendar", text: NativePIM.Denied(what: "Calendars").localizedDescription)
        check(cal?.actions.first?.value == "calendars", "Calendar denied → Calendars privacy button")
        check(Offers.fromError(tool: "bash", text: "file not found") == nil, "ordinary errors don't produce cards")

        // offer_options.
        var r = Tools.runOffer(["title": "Track it?", "options": [["label": "Add widget", "do": "add_widget"]]], ctx: ctx)
        check(r.isError, "add_widget without a spec is refused")
        let spec: [String: Any] = ["title": "NVDA watch", "kind": "metric", "data": ["value": "138.81", "label": "NVDA"]]
        r = Tools.runOffer(["title": "Want NVDA on your dashboard?", "options": [["label": "Add to dashboard", "do": "add_widget", "widget": spec],
                                                                                 ["label": "No thanks", "do": "prompt", "value": "No widget, thanks"]]], ctx: ctx)
        check(!r.isError && s.offers.count == 1 && s.offers[0].actions.count == 2, "offer_options attaches buttons to the run")
        let before = Dashboard.shared.widgets.count
        let res = await Offers.perform(s.offers[0].actions[0], offer: s.offers[0], session: s)
        check(Dashboard.shared.widgets.count == before + 1 && Dashboard.shared.widgets.contains { $0.title == "NVDA watch" }, "clicking “Add to dashboard” adds the widget (\(res))")
        s.resolveOffer(s.offers[0].id, with: "Add to dashboard")
        check(s.offers[0].resolved == "Add to dashboard", "the choice is recorded on the card")
        let item = ChatItem(role: .assistant, text: "x", offers: s.offers)
        let round = try? JSONDecoder().decode(ChatItem.self, from: JSONEncoder().encode(item))
        check(round?.offers?.first?.actions.count == 2, "offers persist with the conversation")
        let old = try? JSONDecoder().decode(ChatItem.self, from: Data(#"{"id":"1","role":"assistant","text":"hi","at":0,"steps":[],"attachments":[],"costUSD":0,"seconds":0,"failed":false}"#.utf8))
        check(old != nil && old?.offers == nil, "older saved conversations still load")

        // Background mode + show_ui.
        BackgroundMode.shared.set(false)
        check(BackgroundMode.mayInterrupt(s), "foreground: a user run may bring Friday forward")
        s.origin = "Heartbeat"
        check(!BackgroundMode.mayInterrupt(s), "proactive runs never grab the screen")
        s.origin = ""
        BackgroundMode.shared.set(true)
        check(!BackgroundMode.mayInterrupt(s), "background mode blocks pop-ups")
        r = Tools.showUI(["view": "dashboard"], ctx: ctx)
        check(!r.isError && (r.content as? String ?? "").contains("Background mode"), "show_ui respects background mode")
        check(HUDController.shownSessions.isEmpty, "HUD shows no agent pills in background mode")
        BackgroundMode.shared.set(false)
        r = Tools.showUI(["view": "warp drive"], ctx: ctx)
        check(r.isError, "show_ui rejects unknown views")

        // Native calendar date parsing.
        check(NativePIM.date("2026-12-24T09:30") != nil && NativePIM.date("tomorrow") != nil && NativePIM.date("+3d") != nil, "calendar date parsing (ISO, tomorrow, +3d)")

        // MCP OAuth discovery helpers.
        check(MCPAuth.param("resource_metadata", in: #"Bearer error="invalid_token", resource_metadata="https://x.dev/.well-known/oauth-protected-resource", scope="read write""#) == "https://x.dev/.well-known/oauth-protected-resource", "WWW-Authenticate resource_metadata parsed")
        check(MCPAuth.protectedResourceCandidates(URL(string: "https://mcp.example.com/v1/mcp")!, hinted: nil).first?.absoluteString == "https://mcp.example.com/.well-known/oauth-protected-resource/v1/mcp", "protected-resource metadata path for a server with a path")
        check(MCPAuth.authServerCandidates(URL(string: "https://auth.example.com/tenant")!).first?.absoluteString == "https://auth.example.com/.well-known/oauth-authorization-server/tenant", "authorization-server metadata path insertion")

        // Live discovery against a real OAuth-protected MCP server (read-only: no registration, no sign-in).
        let mcp = URL(string: "https://mcp.linear.app/mcp")!
        var found = false
        for u in MCPAuth.protectedResourceCandidates(mcp, hinted: nil) {
            if let (d, resp) = try? await URLSession.shared.data(from: u), (resp as? HTTPURLResponse)?.statusCode == 200,
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let a = (o["authorization_servers"] as? [String])?.first,
               let issuer = URL(string: a) {
                for m in MCPAuth.authServerCandidates(issuer) {
                    if let (d2, r2) = try? await URLSession.shared.data(from: m), (r2 as? HTTPURLResponse)?.statusCode == 200,
                       let meta = (try? JSONSerialization.jsonObject(with: d2)) as? [String: Any], meta["authorization_endpoint"] != nil {
                        found = meta["registration_endpoint"] != nil && (meta["code_challenge_methods_supported"] as? [String])?.contains("S256") != false
                        print("  live: \(mcp.host!) → \(a) (registration: \(meta["registration_endpoint"] != nil))")
                        break
                    }
                }
                break
            }
        }
        check(found, "live OAuth discovery: protected resource → auth server → registration + PKCE")
    }
}
