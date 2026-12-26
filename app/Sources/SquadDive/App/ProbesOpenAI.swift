import AppKit

extension Probes {
    /// `--openai-probe`: OpenAI models end to end. Offline: request/reply translation, history that crosses providers,
    /// key-based model resolution, pricing. Live (needs OPENAI_API_KEY): plain, structured, image, PDF and web-search
    /// calls; a real agent doing a multi-step tool task on an OpenAI model; and switching a chat between providers both
    /// ways. Run with SQUADDIVE_DATA_DIR pointing at a scratch folder.
    @MainActor static func openAI() async {
        print("— OpenAI models —")
        Crew.shared.load()
        let s = Settings.shared

        // 1. Translation of a Messages-shaped request.
        let png = redSquarePNG()
        let history: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": "hi"],
                                         ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png]],
                                         ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": "JVBERi0="], "title": "a.pdf"]]],
            ["role": "assistant", "content": [["type": "thinking", "thinking": "x", "signature": "sig"],
                                              ["type": "text", "text": "Let me look."],
                                              ["type": "tool_use", "id": "toolu_1", "name": "screenshot", "input": [String: Any](), "toolset_name": "computer"]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1",
                                          "content": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png]]]]]],
        ]
        let ctx = ToolContext(agent: Crew.shared.chief, isSubtask: false)
        let defs = Tools.definitions(for: ctx, screenshots: true) + Tools.webTools(model: "claude-opus-5-5")
        let body: [String: Any] = ["model": "gpt-6-luna", "max_tokens": 4000,
                                   "system": [["type": "text", "text": "SYS", "cache_control": ["type": "ephemeral"]]],
                                   "tools": defs, "output_config": ["effort": "low"], "messages": history]
        let t = OpenAIClient().translate(body, stream: true)
        check(t["instructions"] as? String == "SYS" && t["store"] as? Bool == false && t["stream"] as? Bool == true, "system prompt becomes instructions; stateless streaming request")
        let tools = t["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        check(names.isSuperset(of: ["bash", "str_replace_based_edit_tool", "screenshot", "left_click", "key", "run_applescript", "ax_snapshot"]),
              "Claude's built-in tools (bash, editor, computer) and every custom tool become functions (\(tools.count) tools)")
        check(tools.filter { $0["type"] as? String == "web_search" }.count == 1, "web search + fetch become OpenAI's hosted web_search")
        check(!names.contains("hold_key"), "disabled computer actions stay off")
        let items = t["input"] as? [[String: Any]] ?? []
        let kinds = items.map { ($0["type"] as? String) ?? ($0["role"] as? String ?? "?") }
        check(kinds == ["user", "message", "function_call", "function_call_output"], "history maps to user / assistant / function_call / function_call_output (\(kinds))")
        let userParts = (items.first?["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        check(userParts == ["input_text", "input_image", "input_file"], "text, image and PDF become input parts")
        let out = items.last?["output"] as? [[String: Any]]
        check(out?.first?["type"] as? String == "input_image", "a screenshot in a tool result goes back as an image")
        check((t["reasoning"] as? [String: Any])?["effort"] as? String == "low", "effort carries over")

        // Compaction: earlier turns are dropped, the summary stays.
        let compacted: [[String: Any]] = [["role": "user", "content": "old"], ["role": "assistant", "content": [["type": "compaction", "content": "SUMMARY"], ["type": "text", "text": "after"]]],
                                          ["role": "user", "content": "new"]]
        let ci = OpenAIClient.input(from: compacted, model: "gpt-6-luna")
        check(ci.count == 3 && "\(ci[0])".contains("SUMMARY") && !"\(ci)".contains("old"), "a compacted Claude chat continues on OpenAI from its summary")
        // Reasoning replays only on the model that wrote it, and never dangling.
        let r: [String: Any] = ["type": "openai_reasoning", "model": "gpt-6-luna", "item": ["type": "reasoning", "id": "rs_1", "encrypted_content": "E", "summary": []]]
        let withR: [[String: Any]] = [["role": "user", "content": "q"], ["role": "assistant", "content": [r, ["type": "text", "text": "a"]]]]
        check(OpenAIClient.input(from: withR, model: "gpt-6-luna").contains { $0["type"] as? String == "reasoning" }, "encrypted reasoning replays on the same model")
        check(!OpenAIClient.input(from: withR, model: "gpt-6.2-sol").contains { $0["type"] as? String == "reasoning" }, "…but not on a different one")
        check(!OpenAIClient.input(from: [["role": "assistant", "content": [r]]], model: "gpt-6-luna").contains { $0["type"] as? String == "reasoning" }, "…and never as a dangling last item")

        // 2. OpenAI history made valid for Claude.
        let mixed: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": "count files"]]],
            ["role": "assistant", "content": [r, ["type": "tool_use", "id": "call_9", "name": "bash", "input": ["command": "ls | wc -l"], "_p": "openai"]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call_9", "content": "7"]]],
            ["role": "assistant", "content": [r, ["type": "text", "text": "7 files"]]],
        ]
        let fc = AnthropicClient.forClaude(mixed)
        let flat = "\(fc)"
        check(!flat.contains("openai_reasoning") && !flat.contains("tool_use") && !flat.contains("tool_result") && !flat.contains("_p"),
              "for Claude: OpenAI reasoning dropped, its tool calls and results become text")
        check(flat.contains("[Called bash") && flat.contains("7 files") && fc.map { $0["role"] as? String ?? "" } == ["user", "assistant", "user", "assistant"],
              "nothing is lost and turns still alternate")
        check(AnthropicClient.forClaude(history).count == history.count, "a pure Claude history passes through unchanged")

        // 3. Resolution and pricing.
        check(Settings.provider(of: "gpt-6.2-sol") == .openai && Settings.provider(of: "claude-opus-5-5") == .anthropic, "provider from model id")
        check(Settings.fallback(after: "gpt-6.3-astra") == "gpt-6.2-sol" && Settings.fallback(after: "gpt-6-luna") == nil, "OpenAI fallback chain Astra → Sol → Terra → Luna")
        check(Spend.prices("gpt-6.3-astra")?.0 == 8 && Spend.prices("gpt-6-luna")?.1 == 0.5, "OpenAI prices")
        let hasA = s.hasAPIKey, hasO = s.hasOpenAIKey
        line("· keys: Anthropic \(hasA ? "yes" : "no"), OpenAI \(hasO ? "yes" : "no")")
        if hasA && !hasO {
            check(s.resolve("gpt-6.2-sol") == "claude-sonnet-5-5" && s.resolve("gpt-6.3-astra") == "claude-opus-5-5", "without an OpenAI key, GPT picks run on the same Claude tier")
            check(Settings.models.allSatisfy { Settings.provider(of: $0.id) == .anthropic }, "pickers show only Claude models")
        }
        if hasO && !hasA {
            check(s.resolve("claude-haiku-5-5") == "gpt-6-luna" && s.resolve("cheap") == "gpt-6-luna", "without an Anthropic key, Claude picks run on the same GPT tier")
        }
        if hasA && hasO {
            check(Settings.models.count == Settings.allModels.count, "with both keys, every model is offered")
            check(s.resolve("gpt-6.2-sol") == "gpt-6.2-sol" && s.resolve("claude-haiku-5-5") == "claude-haiku-5-5", "each model runs on its own provider")
        }

        guard hasO else { line("· no OpenAI key (OPENAI_API_KEY in .env, or Settings › Brain): skipping the live OpenAI checks"); return }

        // 4. Live calls.
        let client = AnthropicClient()
        let cheap = "gpt-6-luna"
        do {
            var text = ""
            let resp = try await client.stream(["model": cheap, "max_tokens": 2000, "messages": [["role": "user", "content": "Reply with exactly: PONG"]]]) { ev in
                if case .textDelta(let d) = ev { text += d }
            }
            check(text.contains("PONG") && (resp["usage"] as? [String: Any])?["output_tokens"] as? Int ?? 0 > 0, "streams a reply (\(text.prefix(20)))")
            check(resp["_model"] as? String == cheap && resp["stop_reason"] as? String == "end_turn", "reports the model and stop reason")
            let cost = Spend.shared.record(resp, model: cheap, agentID: "probe", kind: "probe")
            check(cost > 0, String(format: "cost recorded ($%.6f)", cost))
        } catch { check(false, "plain call: \(error.localizedDescription)") }

        // The same instructions and tools twice: the second call must read them from the cache, at a tenth of the price.
        do {
            let filler = (0..<400).map { "Rule \($0): keep entry \($0 * 7 % 101) in column \($0 % 13)." }.joined(separator: " ")
            var read = 0
            for i in 0..<3 where read == 0 {
                let resp = try await client.send(["model": cheap, "max_tokens": 200, "system": filler,
                                                  "tools": [["name": "note", "description": "Saves a note.", "input_schema": ["type": "object", "required": ["text", "tag"],
                                                             "properties": ["text": ["type": "string", "description": "The note"], "tag": ["type": "string", "description": "A label"]]]]],
                                                  "messages": [["role": "user", "content": "Reply with the number \(i)."]]])
                read = (resp["usage"] as? [String: Any])?["cache_read_input_tokens"] as? Int ?? 0
            }
            check(read > 1024, "the second call reuses the cached prompt (\(read) tokens)")
        } catch { check(false, "cache call: \(error.localizedDescription)") }

        do {
            let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["verdict", "n"],
                                         "properties": ["verdict": ["type": "string", "enum": ["yes", "no"]], "n": ["type": "integer"]]]
            let resp = try await client.send(["model": cheap, "max_tokens": 2000, "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
                                              "messages": [["role": "user", "content": "Is 17 prime? n = 17 + 25."]]])
            let txt = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            let obj = (try? JSONSerialization.jsonObject(with: Data(txt.utf8))) as? [String: Any]
            check(obj?["verdict"] as? String == "yes" && obj?["n"] as? Int == 42, "structured JSON output (\(txt.prefix(60)))")
        } catch { check(false, "structured call: \(error.localizedDescription)") }

        do {
            let resp = try await client.send(["model": cheap, "max_tokens": 2000, "messages": [["role": "user", "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png]],
                ["type": "text", "text": "What single color fills this image? One word."]]]]])
            let txt = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined().lowercased()
            check(txt.contains("red"), "sees an attached image (\(txt.prefix(30)))")
        } catch { check(false, "image call: \(error.localizedDescription)") }

        if let pdf = makePDF("The secret code word is PINEAPPLE-42.") {
            do {
                let resp = try await client.send(["model": cheap, "max_tokens": 2000, "messages": [["role": "user", "content": [
                    ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": pdf.base64EncodedString()], "title": "code.pdf"],
                    ["type": "text", "text": "What is the code word in the PDF? Reply with it only."]]]]])
                let txt = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                check(txt.contains("PINEAPPLE-42"), "reads an attached PDF (\(txt.prefix(30)))")
            } catch { check(false, "PDF call: \(error.localizedDescription)") }
        } else { check(false, "made a test PDF") }

        do {
            var searched = false
            let resp = try await client.stream(["model": cheap, "max_tokens": 4000, "tools": Tools.webTools(model: cheap),
                                                "messages": [["role": "user", "content": "Search the web: what is the flagship model named on developers.openai.com/api/docs/models? Answer in a few words."]]]) { ev in
                if case .serverTool = ev { searched = true }
            }
            let txt = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            let n = ((resp["usage"] as? [String: Any])?["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int ?? 0
            check(searched && n > 0 && !txt.isEmpty, "hosted web search (\(n) searches): \(txt.prefix(80))")
        } catch { check(false, "web search call: \(error.localizedDescription)") }

        do {
            let shot: [[String: Any]] = [["role": "user", "content": "Take a screenshot."], history[1],
                                         ["role": "user", "content": (history[2]["content"] as? [[String: Any]] ?? []) + [["type": "text", "text": "What color filled the screenshot? One word."]]]]
            let resp = try await client.send(["model": cheap, "max_tokens": 2000, "tools": Tools.definitions(for: ctx, screenshots: true), "messages": shot])
            let txt = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined().lowercased()
            check(txt.contains("red"), "reads an image returned by a tool (\(txt.prefix(30)))")
        } catch { check(false, "tool-image call: \(error.localizedDescription)") }

        // 5. A real agent on an OpenAI model: shell + file editor over several steps.
        let dir = Brand.dataDir.appendingPathComponent("openai-probe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...5 { try? "x".write(to: dir.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8) }
        guard let atlas = Crew.shared.agent(named: "atlas") else { check(false, "crew has Atlas"); return }
        let session = AgentSession(agent: atlas)
        session.modelOverride = "gpt-6.1-terra"
        let reply = await session.runAndWait("In \(dir.path): count the .txt files with a shell command, then use your file editor tool to create count.md containing only that number. Reply with the number.")
        let written = (try? String(contentsOf: dir.appendingPathComponent("count.md"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = Set(session.steps.map(\.title))
        check(session.phase == .done && written == "5" && reply.contains("5"), "agent on GPT-6.1 Terra counted with bash and wrote count.md (\(written ?? "nil")) — \(reply.prefix(60))")
        check(session.lastModel == "gpt-6.1-terra", "the turn ran on the chosen OpenAI model (\(session.lastModel))")
        line("  steps: \(used.sorted().joined(separator: " | ").prefix(300))")

        guard hasA else { line("· no Anthropic key: skipping the cross-provider checks"); return }
        // 6. Switch the same chat to Claude, then back.
        session.modelOverride = "claude-haiku-5-5"
        let r2 = await session.runAndWait("Which file did you just create, and what number is in it? One short sentence.")
        check(session.phase == .done && r2.contains("count.md") && r2.contains("5") && session.lastModel == "claude-haiku-5-5",
              "the chat continues on Claude Haiku with the OpenAI turns intact: \(r2.prefix(80))")
        let r3 = await session.runAndWait("Now append a second line with the word DONE to count.md using a shell command, then reply OK.")
        let after = (try? String(contentsOf: dir.appendingPathComponent("count.md"), encoding: .utf8)) ?? ""
        check(after.contains("DONE"), "Claude keeps working with tools in that chat (\(r3.prefix(30)))")
        session.modelOverride = "gpt-6-luna"
        let r4 = await session.runAndWait("What are the two lines in count.md now? Check the file, then answer.")
        check(session.phase == .done && r4.contains("5") && r4.uppercased().contains("DONE") && session.lastModel == "gpt-6-luna",
              "and back on GPT-6 Luna, Claude's tool calls replay as OpenAI function calls: \(r4.prefix(80))")
    }

    private static func redSquarePNG() -> String {
        let img = NSImage(size: NSSize(width: 64, height: 64))
        img.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 64, height: 64).fill(); img.unlockFocus()
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else { return "" }
        return png.base64EncodedString()
    }

    private static func makePDF(_ text: String) -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        (text as NSString).draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }
}
