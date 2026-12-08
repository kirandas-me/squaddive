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
        await conversation(dir: dir)
    }

    /// Natural conversation: echo, stop words, streaming sentences, voice ID on real audio.
    @MainActor static func conversation(dir: URL) async {
        let spoken = "You have 239 gigabytes free on your startup disk and six installers in Downloads."
        check(VoiceConversation.isEcho("you have 239 gigabytes free on your startup", of: spoken), "Friday's own voice through the speakers is recognised as echo")
        check(!VoiceConversation.isEcho("actually check my calendar instead", of: spoken), "…but the user talking over it is not")
        check(VoiceConversation.command("Stop.") == .stop && VoiceConversation.command("okay, thanks") == .stop, "“stop” / “thanks” silence it")
        check(VoiceConversation.command("Cancel that") == .cancel, "“cancel that” stops the task")
        check(VoiceConversation.command("stop the music in Spotify please") == .other, "…longer requests are real requests")

        var ch = VoiceConversation.SentenceChunker()
        var said: [String] = []
        for piece in ["Checking your ", "disk now. You have **239 GB** free", " (out of 460.5 GB). Here's the command:\n\n```sh\ndf -h /\n```\n\n| a | b |\n|---|---|\n", "Want me to clean up?"] {
            said += ch.feed(piece)
        }
        check(said.first == "Checking your disk now.", "first sentence is ready to speak before the reply finishes (\(said.first ?? "nil"))")
        said += ch.flush()
        check(!said.joined().contains("df -h") && !said.joined().contains("|"), "code blocks and tables are not read aloud")
        check(said.last == "Want me to clean up?", "the last sentence is spoken at the end")
        check(said.contains { $0.contains("460.5 GB") }, "decimals don't split sentences")

        // Voice ID on real audio: two different voices.
        func audio(_ voice: String, _ text: String) -> ([Float], Double)? {
            let f = dir.appendingPathComponent("\(voice)-\(abs(text.hashValue)).aiff")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = ["-v", voice, "-o", f.path, text]
            try? p.run(); p.waitUntilExit()
            guard let af = try? AVAudioFile(forReading: f),
                  let pcm = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: AVAudioFrameCount(af.length)),
                  (try? af.read(into: pcm)) != nil, let ch = pcm.floatChannelData else { return nil }
            return (Array(UnsafeBufferPointer(start: ch[0], count: Int(pcm.frameLength))), af.processingFormat.sampleRate)
        }
        let id = VoiceID.shared
        guard await id.load() != nil else { check(false, "speaker model loads (\(id.status))"); return }
        guard let a1 = audio("Samantha", "Hey Friday, what's on my calendar today?"),
              let a2 = audio("Samantha", "Hey Friday, turn on focus mode for an hour."),
              let a3 = audio("Samantha", "Remind me to call the bank tomorrow morning please."),
              let b1 = audio("Daniel", "Remind me to call the bank tomorrow morning please.") else { check(false, "synthesised voice samples"); return }
        guard let e1 = await id.embed(a1.0, rate: a1.1), let e2 = await id.embed(a2.0, rate: a2.1),
              let e3 = await id.embed(a3.0, rate: a3.1), let f1 = await id.embed(b1.0, rate: b1.1) else { check(false, "speaker embeddings"); return }
        let same = VoiceID.cosine(e3, zip(e1, e2).map { ($0 + $1) / 2 })
        let other = VoiceID.cosine(f1, zip(e1, e2).map { ($0 + $1) / 2 })
        check(e1.count == 192, "192-d voice embedding")
        check(same >= VoiceID.threshold, String(format: "same voice, different words matches (%.2f)", same))
        check(other < VoiceID.threshold && other < same - 0.1, String(format: "a different voice saying the same words doesn't (%.2f)", other))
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
        let g = Offers.fromError(tool: "mcp__gmail__search_threads", text: "needs sign-in — gmail is not connected to the user's account.")
        check(g?.actions.first?.kind == "sign_in" && g?.actions.first?.value == "google", "Gmail not signed in → Sign in with Google button")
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

        // Google Calendar time formats.
        check(GoogleAccount.parseTime("2026-12-24T09:30:00+05:30") != nil && GoogleAccount.parseTime("2026-12-24T09:30:00") != nil
              && GoogleAccount.localTime(Date()).count == 19, "Google Calendar time parsing and local format")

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

// MARK: - Meeting copilot

extension Probes {
    @MainActor static func meeting() async {
        print("— meeting copilot —")
        check(MeetingCopilot.classify(owner: "zoom.us", title: "Zoom Meeting") == "Zoom", "Zoom call window is detected")
        check(MeetingCopilot.classify(owner: "zoom.us", title: "Zoom Workplace") == nil, "…but not the Zoom home window")
        check(MeetingCopilot.classify(owner: "Google Chrome", title: "Meet - abc-defg-hij") == "Google Meet", "Google Meet tab is detected")
        check(MeetingCopilot.classify(owner: "Microsoft Teams", title: "Weekly sync | Meeting") == "Microsoft Teams", "Teams meeting is detected")
        check(MeetingCopilot.classify(owner: "Google Chrome", title: "Inbox - Gmail") == nil, "ordinary windows are not calls")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("friday-meeting-probe-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("call.aiff")
        let script = "Thanks everyone for joining. [[slnc 1200]] We agreed to ship the beta on Friday the twelfth. [[slnc 1200]] Priya will send the pricing deck to the board by Wednesday."
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", "Samantha", "-o", f.path, script]
        try? p.run(); p.waitUntilExit()

        // Segmenter on real speech: three sentences separated by pauses → three segments.
        if let af = try? AVAudioFile(forReading: f),
           let pcm = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: AVAudioFrameCount(af.length)),
           (try? af.read(into: pcm)) != nil, let ch = pcm.floatChannelData {
            let samples = Array(UnsafeBufferPointer(start: ch[0], count: Int(pcm.frameLength)))
            let seg = AudioSegmenter()
            var cuts: [[Float]] = []
            seg.onSegment = { s, _ in cuts.append(s) }
            let chunk = Int(af.processingFormat.sampleRate / 10)
            stride(from: 0, to: samples.count, by: chunk).forEach { seg.feed(Array(samples[$0..<min($0 + chunk, samples.count)]), rate: af.processingFormat.sampleRate) }
            seg.flush()
            check(cuts.count == 3, "speech is cut at pauses into \(cuts.count) segments (expected 3)")
            if let last = cuts.last, let text = try? await VoiceEngine.shared.transcribe(last, rate: af.processingFormat.sampleRate) {
                check(text.lowercased().contains("pricing"), "a segment transcribes on-device: “\(text)”")
            }
        } else { check(false, "synthesised meeting audio") }

        // End to end: capture the Mac's own audio output while it plays, exactly as during a call.
        let m = MeetingCopilot.shared
        let r = await m.start(source: "Probe")
        guard m.recording else { check(false, "system audio capture starts — \(r)"); return }
        check(true, "system audio capture starts")
        let play = Process(); play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); play.arguments = [f.path]
        try? play.run()
        while play.isRunning { try? await Task.sleep(nanoseconds: 200_000_000) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = await m.stop(writeNotes: false)
        let them = m.lines.filter { $0.who == "Them" }.map(\.text).joined(separator: " ").lowercased()
        print("   transcript: \(m.transcript().replacingOccurrences(of: "\n", with: " / "))")
        check(them.contains("beta") && them.contains("friday"), "the call's audio is transcribed as “Them”")
        check(m.transcript(query: "pricing deck").lowercased().contains("pricing"), "transcript search finds the pricing line")
        if let file = try? FileManager.default.contentsOfDirectory(at: MeetingCopilot.folder, includingPropertiesForKeys: nil).first(where: { $0.lastPathComponent.contains("Probe") }) {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            check(text.contains("## Transcript") && text.lowercased().contains("beta"), "transcript saved to \(file.lastPathComponent)")
            try? FileManager.default.removeItem(at: file)
        } else { check(false, "transcript file saved") }
    }
}

// MARK: - Screenshots & recordings

extension Probes {
    @MainActor static func capture() async {
        print("— screen capture —")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("friday-capture-probe-\(UUID().uuidString.prefix(6))/")
        let rec = ScreenRecorder.shared
        let shot = await rec.runTool(["action": "screenshot", "path": dir.path + "/", "look": true], reveal: false)
        let text = (shot.content as? [[String: Any]])?.first?["text"] as? String ?? "\(shot.content)"
        print("   \(text)")
        let png = text.components(separatedBy: "→ ").last ?? ""
        let img = NSImage(contentsOfFile: png)
        check(!shot.isError && img != nil && (img?.representations.first?.pixelsWide ?? 0) >= 1000, "full-resolution screenshot saved as PNG")
        check((shot.content as? [[String: Any]])?.contains { $0["type"] as? String == "image" } == true, "…and the agent can look at it")

        let win = await rec.runTool(["action": "screenshot", "target": "window", "path": dir.appendingPathComponent("window.png").path], reveal: false)
        print("   \(win.content)")
        check(!win.isError && FileManager.default.fileExists(atPath: dir.appendingPathComponent("window.png").path), "front window screenshot")

        let movie = dir.appendingPathComponent("clip.mp4")
        let start = await rec.runTool(["action": "start_recording", "audio": true, "seconds": 4, "path": movie.path], reveal: false)
        print("   \(start.content)")
        guard !start.isError else { check(false, "recording starts"); return }
        let sound = dir.appendingPathComponent("s.aiff")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-o", sound.path, "Recording test, one two three."]
        try? p.run(); p.waitUntilExit()
        let play = Process(); play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay"); play.arguments = [sound.path]; try? play.run()
        for _ in 0..<150 where rec.recording { try? await Task.sleep(nanoseconds: 100_000_000) }
        check(!rec.recording, "recording stops by itself after the requested seconds")
        try? await Task.sleep(nanoseconds: 500_000_000)
        let asset = AVURLAsset(url: movie)
        let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let video = (try? await asset.loadTracks(withMediaType: .video))?.count ?? 0
        let audio = (try? await asset.loadTracks(withMediaType: .audio))?.count ?? 0
        print(String(format: "   clip: %.1f s, %d video, %d audio track(s)", dur, video, audio))
        check(video == 1 && dur > 2.5, "MP4 screen recording with video")
        check(audio >= 1, "…and system audio")
        try? FileManager.default.removeItem(at: dir)
    }
}

// MARK: - Personal index

extension Probes {
    @MainActor static func personalIndex() async {
        print("— personal index —")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("friday-index-probe-\(UUID().uuidString.prefix(6))")
        let docs = tmp.appendingPathComponent("Documents/Home")
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try? "Rental contract for the flat on 12 Elm Street. Monthly rent 2,400, deposit two months, landlord Mrs. Okafor. Notice period 60 days."
            .write(to: docs.appendingPathComponent("elm-street-contract.txt"), atomically: true, encoding: .utf8)
        try? "# Trip ideas\nKyoto in April for the cherry blossoms; book the ryokan early. Osaka food tour."
            .write(to: docs.appendingPathComponent("travel.md"), atomically: true, encoding: .utf8)
        try? "ANTHROPIC_API_KEY=sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789"
            .write(to: docs.appendingPathComponent("keys.env.txt"), atomically: true, encoding: .utf8)
        let rich = NSAttributedString(string: "Quarterly board update: revenue grew 18 percent; churn fell to 2.1 percent. Hiring two engineers.")
        if let d = try? rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]) {
            try? d.write(to: docs.appendingPathComponent("Board update.docx"))
        }
        // A real PDF made by PDFKit from text.
        let pdfText = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        pdfText.string = "Dental appointment confirmation. Dr. Lindqvist, Thursday 9:30. Please bring your insurance card."
        try? pdfText.dataWithPDF(inside: pdfText.bounds).write(to: docs.appendingPathComponent("dentist.pdf"))

        let ix = PersonalIndex(path: tmp.appendingPathComponent("ix.sqlite"))
        let st = ix.indexFiles(roots: [tmp.appendingPathComponent("Documents")])
        print("   \(st)")
        check(st.hasPrefix("5 files scanned") && st.contains("5 new"), "files are indexed (\(st))")
        func top(_ q: String) -> String { ix.search(q, limit: 3).first?.title ?? "—" }
        check(top("Okafor") == "elm-street-contract.txt", "exact word finds the file")
        check(top("lease agreement for my apartment") == "elm-street-contract.txt", "meaning finds it too: “lease agreement for my apartment” → \(top("lease agreement for my apartment"))")
        check(top("japan vacation") == "travel.md", "“japan vacation” → \(top("japan vacation"))")
        print("   docx hits for “Quarterly”: \(ix.search("Quarterly", limit: 3).map(\.title))")
        print("   expansions: lease → \(ix.expand("lease")), vacation → \(ix.expand("vacation")), teeth → \(ix.expand("teeth"))")
        check(top("teeth checkup") == "dentist.pdf", "“teeth checkup” → \(top("teeth checkup"))")
        check(top("churn") == "Board update.docx", "Word documents are read (\(top("churn")))")
        check(top("Lindqvist insurance") == "dentist.pdf", "PDFs are read (\(top("Lindqvist insurance")))")
        check(!ix.search("sk-ant-api03", limit: 5).contains { $0.snippet.contains("sk-ant") }, "secrets are never indexed")
        let again = ix.indexFiles(roots: [tmp.appendingPathComponent("Documents")])
        check(again.contains(", 0 new"), "unchanged files are skipped on the next pass (\(again))")
        try? FileManager.default.removeItem(at: docs.appendingPathComponent("travel.md"))
        let third = ix.indexFiles(roots: [tmp.appendingPathComponent("Documents")])
        check(third.contains("1 removed") && top("Kyoto") != "travel.md", "deleted files leave the index (\(third))")

        // The user's real sources (read-only, into a throwaway index). Only counts are printed.
        let real = PersonalIndex(path: tmp.appendingPathComponent("real.sqlite"))
        let t0 = Date()
        let r = await real.indexAll(sources: ["messages", "browser"])
        for (k, v) in r.sorted(by: { $0.key < $1.key }) { print("   \(k): \(v)") }
        print("   counts: \(real.counts()) in \(Int(Date().timeIntervalSince(t0))) s")
        if ProcessInfo.processInfo.environment["FRIDAY_INDEX_FILES"] == "1" {
            let tf = Date()
            let fs = real.indexFiles(roots: PersonalIndex.defaultRoots)
            print("   files: \(fs) in \(Int(Date().timeIntervalSince(tf))) s; db \(((try? FileManager.default.attributesOfItem(atPath: tmp.appendingPathComponent("real.sqlite").path)[.size] as? Int) ?? 0) / 1_000_000) MB")
        }
        let t1 = Date()
        let hits = real.search("meeting next week", limit: 5)
        print("   search took \(Int(Date().timeIntervalSince(t1) * 1000)) ms, \(hits.count) hits")
        check(r.values.allSatisfy { !$0.isEmpty }, "every source reports a status")
        try? FileManager.default.removeItem(at: tmp)
    }
}

// MARK: - Proactive

extension Probes {
    @MainActor static func proactive() async {
        print("— proactive —")
        let E = Proactive.evaluate
        check(E("< 60000", "BTC 59,812.40", nil) && !E("< 60000", "60,100", nil), "numeric conditions read numbers out of text")
        check(E(">= 3", "3", nil) && E("!= 0", "2", nil), ">=, != work")
        check(E("changes", "b", "a") && !E("changes", "a", "a") && !E("changes", "a", nil), "“changes” fires only on a change")
        check(E("contains:in stock", "Status: In Stock", nil) && E("!contains:sold out", "Available", nil), "text conditions")
        print("   presence: \(Presence.summary)")
        check(Presence.idleSeconds >= 0, "presence is readable")

        let p = Proactive.shared
        let flag = FileManager.default.temporaryDirectory.appendingPathComponent("friday-watch-\(UUID().uuidString.prefix(6))")
        try? "41".write(to: flag, atomically: true, encoding: .utf8)
        let add = await p.runTool(["action": "watch_add", "name": "Probe counter", "command": "cat '\(flag.path)'", "condition": "> 41", "minutes": 1])
        print("   \(add.content)")
        check(!add.isError && p.watches.contains { $0.name == "Probe counter" }, "a watch is added after its command is tested")
        let bad = await p.runTool(["action": "watch_add", "command": "false", "condition": "> 1"])
        check(bad.isError, "a broken watch command is refused")
        try? "42".write(to: flag, atomically: true, encoding: .utf8)
        if let i = p.watches.firstIndex(where: { $0.name == "Probe counter" }) { _ = i }
        // Force the next check now.
        await p.forceWatchCheck()
        let fired = p.watches.first { $0.name == "Probe counter" }?.fired != nil
        check(fired, "the watch fires when the value crosses the threshold")
        check(p.nudges.last?.kind == "watch", "…and nudges the user (\(p.nudges.last?.delivered ?? "-"))")
        _ = await p.runTool(["action": "watch_remove", "id": "Probe counter"])

        // Budget: a burst of normal nudges — only `budgetPerHour` interrupt, the rest wait for the briefing.
        let before = p.digest.count
        p.budgetPerHour = 2
        var routes: [String] = []
        for i in 0..<4 { routes.append(await p.deliver(kind: "probe-burst", title: "Probe \(i)", body: "test", priority: 1)) }
        print("   routes: \(routes)")
        check(routes.filter { $0 == "digest" }.count >= 2, "the interrupt budget holds extra nudges for the briefing")
        check(p.digest.count > before, "held nudges are kept for the digest")
        // Learning: a kind the user keeps marking “Not useful” stops interrupting.
        for i in 0..<5 {
            let id = UUID().uuidString
            p.injectForProbe(Proactive.Nudge(id: id, kind: "probe-noise", title: "n\(i)", body: "", date: Date().addingTimeInterval(-7200), delivered: "banner"))
            p.record(id, outcome: "useless")
        }
        check(p.interest("probe-noise") < 0.2, "ignored kinds lose interest (\(String(format: "%.2f", p.interest("probe-noise"))))")
        p.budgetPerHour = 99
        let r = await p.deliver(kind: "probe-noise", title: "noise", body: "", priority: 1)
        check(r == "digest", "…and go to the digest instead of interrupting")
        check(await p.deliver(kind: "probe-urgent", title: "urgent", body: "", priority: 2) != "digest" || Calendar.current.component(.hour, from: Date()) < 7, "urgent events still interrupt")
        p.budgetPerHour = 3
        let st = await p.runTool(["action": "status"])
        print("   \((st.content as? String ?? "").replacingOccurrences(of: "\n", with: " | ").prefix(400))")
    }
}

// MARK: - Away mode

extension Probes {
    @MainActor static func away() async {
        print("— away mode —")
        Extensions.shared.reload(); Crew.shared.load()
        let g = Gateway.shared, a = AwayMode.shared
        var outbox: [(String, String)] = []
        a.sender = { ch, h, _, t in outbox.append((ch, t)); return nil }
        a.isAwayNow = { true }
        a.enabled = true
        check(a.target == nil, "no phone channel until the owner pairs one")
        // Pair as the owner exactly as from the phone: send the owner code to the bot.
        let paired = await g.inbound(channel: "telegram", handle: "4242", name: "Owner phone", text: "hi \(g.ownerCode)")
        check(paired?.hasPrefix("Paired") == true && a.target?.channel == "telegram", "the phone pairs with the owner code (\(paired ?? "nil"))")
        a.start()
        await a.tick()
        check(a.away, "away when idle/locked")

        // An agent needs approval while you're away → it reaches the phone; YES resumes it.
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { check(false, "chief agent"); return }
        let s = Crew.shared.session(for: chief)
        var answer: Bool?
        Task { answer = await s.askApproval(Approval(title: "Move 3 files to the Trash", detail: "~/Downloads/a.dmg, b.zip, c.pkg")) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        await a.tick()
        let msg = outbox.last?.1 ?? ""
        print("   → \(msg.replacingOccurrences(of: "\n", with: " / "))")
        check(outbox.last?.0 == "telegram" && msg.contains("Move 3 files") && msg.contains("YES or NO"), "approval request is sent to the phone")
        let reply = await g.inbound(channel: "telegram", handle: "4242", name: "Owner phone", text: "Yes")
        try? await Task.sleep(nanoseconds: 100_000_000)
        print("   ← Yes → \(reply ?? "nil")")
        check(answer == true && reply?.hasPrefix("Approved") == true, "replying YES approves and the agent continues")

        // Two waiting: a bare YES asks which; NO with the code declines that one.
        let other = Crew.shared.agents.first { !$0.isChief } ?? chief
        let s2 = Crew.shared.session(for: other), s3 = Crew.shared.subtaskSession(for: chief)
        var a2: Bool?, a3: Bool?
        Task { a2 = await s2.askApproval(Approval(title: "Send the invoice email", detail: "to billing@example.com")) }
        Task { a3 = await s3.askApproval(Approval(title: "Run brew upgrade", detail: "")) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        await a.tick()
        let codes = a.approvals.map(\.code)
        let ask = await g.inbound(channel: "telegram", handle: "4242", name: "Owner phone", text: "yes")
        check(codes.count == 2 && ask?.contains("Several") == true, "with two waiting, a bare YES asks which one")
        if let c = a.approvals.first(where: { $0.title.contains("invoice") })?.code {
            let r = await g.inbound(channel: "telegram", handle: "4242", name: "Owner phone", text: "no \(c)")
            try? await Task.sleep(nanoseconds: 100_000_000)
            check(a2 == false && r?.hasPrefix("Declined") == true, "NO + code declines just that one")
        }
        s3.resolveApproval(true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        check(a3 == true, "the other is untouched until answered")

        // Proactive alerts route to the phone while away.
        let route = await Proactive.shared.deliver(kind: "probe-away", title: "Flight delayed", body: "BA 117 now departs 19:40", priority: 2)
        check(route == "phone" && outbox.last?.1.contains("Flight delayed") == true, "alerts go to the phone while away")
        a.isAwayNow = { false }
        await a.tick()
        check(!a.away, "back at the Mac → updates stop going to the phone")
    }
}

// MARK: - Teach by showing

extension Probes {
    @MainActor static func demonstration() async {
        print("— teach by showing —")
        let d = Demonstration.shared
        let r = d.start(name: "probe", goal: "probe the recorder")
        guard d.recording else { check(false, "recording starts — \(r)"); return }
        check(true, "recording starts (Accessibility granted)")
        // The menu bar's Apple menu: a real element on every Mac, read through Accessibility.
        let el = Demonstration.describeElement(at: CGPoint(x: 18, y: 10))
        print("   element at (18,10): \(el)")
        check(el.contains("AXMenuBarItem") || el.contains("Apple"), "a click is recorded as the UI element under it")
        let h = NSScreen.screens.first?.frame.height ?? 0
        d.handle(type: .leftMouseDown, mouse: NSPoint(x: 18, y: h - 10), flags: [], chars: "", raw: "", keyCode: 0)
        for ch in "quarterly report" { d.handle(type: .keyDown, mouse: .zero, flags: [], chars: String(ch), raw: String(ch), keyCode: ch == " " ? 49 : 0) }
        d.handle(type: .keyDown, mouse: .zero, flags: [.command], chars: "s", raw: "s", keyCode: 1)
        for ch in "sk-ant-api03-abcdefghijklmnopqrstuvwxyz01234" { d.handle(type: .keyDown, mouse: .zero, flags: [], chars: String(ch), raw: String(ch), keyCode: 0) }
        d.handle(type: .keyDown, mouse: .zero, flags: [], chars: "\r", raw: "\r", keyCode: 36)
        try? await Task.sleep(nanoseconds: 1_500_000_000)   // let the step screenshot land
        let (md, dir) = d.stop()
        print(md.split(separator: "\n").suffix(6).map { "   " + $0 }.joined(separator: "\n"))
        let kinds = d.steps.map(\.kind)
        check(kinds.contains("click") && kinds.contains("type") && kinds.contains("key"), "clicks, typing and shortcuts are captured (\(kinds))")
        check(d.steps.contains { $0.kind == "type" && $0.text == "quarterly report" }, "typed text is grouped into one step")
        check(d.steps.contains { $0.kind == "key" && $0.text == "⌘S" } && d.steps.contains { $0.text == "Return" }, "shortcuts and special keys are named")
        check(!md.contains("sk-ant-api03"), "secrets typed during a demonstration are never recorded")
        let shot = d.steps.first { $0.shot != nil }?.shot
        check(shot.map { FileManager.default.fileExists(atPath: dir!.appendingPathComponent($0).path) } == true, "a screenshot is saved for the click")
        check(FileManager.default.fileExists(atPath: dir!.appendingPathComponent("steps.md").path), "the recording is saved as steps.md + steps.json")
    }
}

// MARK: - On-device model

extension Probes {
    @MainActor static func localModel() async {
        print("— on-device model —")
        print("   \(LocalModel.status)")
        guard LocalModel.available else { check(false, "Apple on-device model available"); return }
        let mustEscalate = ["check my disk space", "what's on my calendar tomorrow", "what's the weather in Lisbon", "open Safari",
                            "summarise my last email", "who won the match yesterday", "what did we decide about the launch",
                            "what's 17% of 340", "how many days until christmas", "find the PDF about my lease", "what time is it",
                            "send Sam a message saying I'm late", "who is the CEO of OpenAI", "what's the price of bitcoin",
                            "remind me to call mom", "play some jazz", "turn on do not disturb", "email the team that the meeting moved",
                            "book a table for two", "what's the latest news", "is it going to rain", "clean up the downloads folder"]
        var leaked: [String] = []
        for q in mustEscalate { if let a = await LocalModel.fastReply(q) { leaked.append("\(q) → \(a.prefix(60))") } }
        check(leaked.isEmpty, "everything that needs tools, data, facts or numbers goes to Claude\(leaked.isEmpty ? "" : ": \(leaked)")")
        var local = 0
        let t0 = Date()
        for q in ["hey, thanks a lot!", "translate 'see you tomorrow' into Spanish", "rewrite this more politely: send me the file now", "write a haiku about rain", "good morning", "what's a synonym for happy"] {
            let a = await LocalModel.fastReply(q)
            print("   \(q) → \(a.map { "on-device: \($0.replacingOccurrences(of: "\n", with: " ").prefix(70))" } ?? "Claude")")
            if a != nil { local += 1 }
        }
        print(String(format: "   avg %.2f s per message", Date().timeIntervalSince(t0) / 6))
        check(local >= 3, "simple conversational/writing messages are answered on-device (\(local)/6)")
        let tool = await LocalModel.runTool(["prompt": "Classify the sentiment as positive, negative or neutral. One word.", "items": ["I love this!", "This is terrible.", "It's a chair."]])
        print("   \((tool.content as? String ?? "").replacingOccurrences(of: "\n", with: " | "))")
        check(!tool.isError && (tool.content as? String ?? "").lowercased().contains("positive"), "agents can batch private text through the on-device model")
    }

    @MainActor static func audit() async {
        print("— trust: previews & audit —")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("friday-audit-\(UUID().uuidString.prefix(6))").path
        try? FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        for n in ["a.log", "b.log", "keep.txt"] { try? String(repeating: "x", count: 2048).write(toFile: dir + "/" + n, atomically: true, encoding: .utf8) }
        try? "y".write(toFile: dir + "/sub/c.log", atomically: true, encoding: .utf8)
        let rm = ActionPreview.shellPreview("rm -f *.log sub", cwd: dir)
        print(rm.split(separator: "\n").map { "   " + $0 }.joined(separator: "\n"))
        check(rm.contains("3 items") && rm.contains("a.log") && rm.contains("b.log") && !rm.contains("keep.txt"), "rm glob preview lists exactly the matched files")
        let sub = ActionPreview.shellPreview("rm -rf $(find . -name '*.log')", cwd: dir)
        check(sub.contains("can't preview safely"), "command substitution is not expanded")
        let mv = ActionPreview.shellPreview("mv a.log keep.txt", cwd: dir)
        check(mv.contains("would move") && mv.contains("overwritten"), "mv onto an existing file warns about the overwrite")
        let clob = ActionPreview.shellPreview("echo hi > keep.txt", cwd: dir)
        check(clob.contains("would overwrite"), "redirect onto an existing file is flagged")
        check(ActionPreview.shellPreview("ls -la", cwd: dir).isEmpty, "harmless commands get no preview")
        try? "one\ntwo\nthree\nfour\n".write(toFile: dir + "/doc.txt", atomically: true, encoding: .utf8)
        let ed = ActionPreview.editPreview(["command": "str_replace", "path": dir + "/doc.txt", "old_str": "three", "new_str": "THREE!"])
        print(ed.split(separator: "\n").map { "   " + $0 }.joined(separator: "\n"))
        check(ed.contains("line 3") && ed.contains("- three") && ed.contains("+ THREE!"), "edit preview is a diff at the right line")
        let ow = ActionPreview.editPreview(["command": "create", "path": dir + "/doc.txt", "file_text": "new\n"])
        check(ow.contains("Overwrites"), "create over an existing file is flagged as an overwrite")
        let miss = ActionPreview.editPreview(["command": "str_replace", "path": dir + "/doc.txt", "old_str": "nope", "new_str": "x"])
        check(miss.contains("will fail"), "an edit that can't apply says so before approval")
        let shot = await ActionPreview.clickShot(at: CGPoint(x: 200, y: 200))
        check(shot.map { NSImage(data: $0) != nil } ?? false, "click preview captures the target area (\(shot?.count ?? 0) bytes)")

        // Audit: a real agent session run through the tool pipeline writes start/tool/end entries to disk.
        let run = "u-probe\(UUID().uuidString.prefix(4).lowercased())"
        Audit.shared.log(.init(run: run, agent: "Probe", agentID: "probe", kind: "start", title: "tidy the logs"))
        Audit.shared.log(.init(run: run, agent: "Probe", agentID: "probe", kind: "approval", title: "Approved: delete files", tool: "bash", input: "rm *.log", output: rm))
        Audit.shared.log(.init(run: run, agent: "Probe", agentID: "probe", kind: "tool", title: "Removed 3 items", tool: "bash", input: "rm *.log", output: "", ms: 12))
        Audit.shared.log(.init(run: run, agent: "Probe", agentID: "probe", kind: "end", title: "Finished", output: "Done.", ok: true))
        let reread = Audit.shared.load(days: 1).filter { $0.run == run }
        check(reread.count == 4, "audit entries persist to disk and reload (\(reread.count))")
        let r = Audit.shared.runs(matching: "logs").first { $0.id == run }
        check(r?.command == "tidy the logs" && r?.actions.count == 2 && r?.ok == true && r?.result == "Done.", "runs are reassembled with their actions and outcome")
        check(Audit.shared.runs(matching: "rm *.log").contains { $0.id == run }, "search matches tool inputs")
        try? FileManager.default.removeItem(atPath: dir)
    }

    @MainActor static func shortcuts() async {
        print("— shortcuts bridge —")
        let all = await ShortcutsBridge.list()
        print("   \(all.count) shortcuts in the user's library")
        let listed = await ShortcutsBridge.runTool(["action": "list"])
        check(!listed.isError, "list works (\(listed.summary))")
        let missing = await ShortcutsBridge.run("Friday Probe Does Not Exist \(UUID().uuidString.prefix(4))", text: "x", files: [], timeout: 30)
        print("   missing shortcut → \(missing.text.prefix(90))")
        check(!missing.ok, "running a shortcut that doesn't exist reports the failure")
        if let first = ProcessInfo.processInfo.environment["FRIDAY_SHORTCUT"] {
            let r = await ShortcutsBridge.run(first, text: "hello", files: [], timeout: 60)
            print("   \(first) → ok=\(r.ok) \(r.text.prefix(200))")
            check(r.ok, "ran “\(first)” and got its output")
        }
        // Inbound: the live HTTP API, end to end over the loopback socket.
        Crew.shared.load(); Dashboard.shared.load()
        Gateway.shared.port = 18_000 + Int.random(in: 0..<999)   // didSet restarts the server
        try? await Task.sleep(nanoseconds: 500_000_000)
        print("   \(Gateway.shared.serverStatus)")
        let base = "http://127.0.0.1:\(Gateway.shared.port)/api/ask"
        func post(_ body: [String: Any], token: String?) async -> (Int, [String: Any]) {
            var r = URLRequest(url: URL(string: base)!); r.httpMethod = "POST"; r.timeoutInterval = 120
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let d: Data, resp: URLResponse
            do { (d, resp) = try await URLSession.shared.data(for: r) } catch { print("   request error: \(error.localizedDescription)"); return (0, [:]) }
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
        }
        let (s1, _) = await post(["text": "hello"], token: nil)
        check(s1 == 401, "POST /api/ask without the token is refused (\(s1))")
        let (s2, _) = await post(["text": "hello"], token: "wrong")
        check(s2 == 401, "a wrong token is refused (\(s2))")
        let (s3, _) = await post([:], token: Dashboard.shared.apiToken)
        check(s3 == 400, "empty request is rejected (\(s3))")
        let t0 = Date()
        let (s4, j) = await post(["text": "Say hello in exactly three words."], token: Dashboard.shared.apiToken)
        print("   reply in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \((j["reply"] as? String ?? "").prefix(160))")
        check(s4 == 200 && !(j["reply"] as? String ?? "").isEmpty, "an authorised request runs the agent and returns its reply")
        let (s5, j5) = await post(["text": "Say ok.", "wait": false], token: Dashboard.shared.apiToken)
        check(s5 == 202 && (j5["accepted"] as? Bool) == true, "wait=false returns immediately (\(s5))")
        print(ShortcutsBridge.connectInstructions().split(separator: "\n").prefix(2).map { "   " + $0 }.joined(separator: "\n"))
    }

    @MainActor static func personality() async {
        print("— personality —")
        let p = Personality.shared
        let keys = ["humor", "length", "formality", "warmth", "callMe", "adapt", "notes"].map { "personality." + $0 }
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) } } }
        let sig0 = p.signature
        let r = p.runTool(["action": "set", "humor": "playful", "length": "brief", "call_me": "Captain"])
        check(!r.isError && p.humor == 3 && p.length == 0 && p.callMe == "Captain", "set via tool (\(p.summary))")
        check(p.signature != sig0, "a change re-pins the conversation prompt")
        check(p.section.contains("Captain") && p.section.contains("playful"), "the prompt section reflects the settings")
        let bad = p.runTool(["action": "set", "humor": "sarcastic"])
        check(bad.isError && p.humor == 3, "an unknown level is rejected without changing anything")
        check(p.moment?.hasPrefix("moment: ") == true, "per-turn moment: \(p.moment ?? "nil")")
        guard Settings.shared.apiKey != nil else { print("   (no API key — skipping live checks)"); return }
        Crew.shared.load()
        let fastSaved = UserDefaults.standard.object(forKey: "localModel.fast")
        UserDefaults.standard.set(false, forKey: "localModel.fast")   // measure Claude's replies, not the on-device fast path
        defer { if let fastSaved { UserDefaults.standard.set(fastSaved, forKey: "localModel.fast") } else { UserDefaults.standard.removeObject(forKey: "localModel.fast") } }
        func ask(_ q: String) async -> String {
            let s = AgentSession(agent: Crew.shared.chief, isSubtask: false)
            return await s.runAndWait(q)
        }
        let q = "In plain words, what does a DNS server do?"
        _ = p.runTool(["action": "set", "humor": "none", "length": "brief", "call_me": ""])
        let short = await ask(q)
        _ = p.runTool(["action": "set", "length": "thorough"])
        let long = await ask(q)
        let (ws, wl) = (short.split(separator: " ").count, long.split(separator: " ").count)
        print("   brief: \(ws) words · thorough: \(wl) words\n--- brief reply ---\n\(short)\n---")
        check(wl > ws * 2, "length setting changes real replies (\(ws) → \(wl) words)")
        // The user asks in plain language; the agent should adjust the settings itself.
        _ = p.runTool(["action": "set", "humor": "none", "length": "balanced", "call_me": ""])
        let s = AgentSession(agent: Crew.shared.chief, isSubtask: false)
        let reply = await s.runAndWait("From now on call me Captain, and feel free to be playful.")
        print("   agent: \(reply.prefix(140))")
        check(p.callMe.lowercased().contains("captain") && p.humor >= 2, "the agent updates its own personality when asked (\(p.summary))")
        let hello = await ask("Hi!")
        print("   next reply: \(hello.prefix(140))")
        check(hello.contains("Captain"), "the next conversation uses it")
        UserDefaults.standard.set(true, forKey: "localModel.fast")
        if LocalModel.available, let local = await LocalModel.fastReply("Hi!", style: p.compactStyle) {
            print("   on-device: \(local.prefix(120))")
            check(local.contains("Captain"), "the on-device fast path follows it too")
        }
    }

    /// Live: a real briefing through the chief (Claude + tools), and the audit trail it leaves.
    @MainActor static func liveBriefing() async {
        print("— live briefing —")
        guard Settings.shared.apiKey != nil else { check(false, "API key available"); return }
        Extensions.shared.reload(); Crew.shared.load(); UndoJournal.shared.start(); MemoryStore.shared.start()
        let speak = Proactive.shared.speakBriefings
        Proactive.shared.speakBriefings = false
        defer { Proactive.shared.speakBriefings = speak }
        let t0 = Date()
        let text = await Proactive.shared.briefing("evening")
        let secs = Date().timeIntervalSince(t0)
        print(text.split(separator: "\n").prefix(14).map { "   | " + $0 }.joined(separator: "\n"))
        let file = Proactive.shared.lastBriefing
        check(file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false, "briefing saved to \(file?.lastPathComponent ?? "-") in \(Int(secs)) s")
        check(text.contains("###") && text.count > 200, "briefing has a summary and sections (\(text.count) chars)")
        let runs = Audit.shared.runs(matching: "briefing")
        let r = runs.first
        print("   audit: \(runs.count) run(s); newest has \(r?.actions.count ?? 0) actions: \(r?.actions.compactMap(\.tool).prefix(8).joined(separator: ", ") ?? "")")
        check(r != nil && r?.ended != nil && !(r?.actions.isEmpty ?? true), "the real run is in the audit log with its tool calls and outcome")
    }
}
