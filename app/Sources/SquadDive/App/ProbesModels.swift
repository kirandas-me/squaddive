import AppKit

extension Probes {
    /// `--models-probe`: other providers for real and for free, on a local Ollama: finding and connecting it, a streamed reply,
    /// JSON output, history written by Claude and by OpenAI, and one chat that uses tools and moves between Ollama's own API
    /// and the OpenAI-compatible route (the one Gemini, OpenRouter, LM Studio and custom servers use) and back.
    /// Needs a tool-capable model and `OLLAMA_CONTEXT_LENGTH=32768 ollama serve`; run with a scratch SQUADDIVE_DATA_DIR.
    /// `--models-probe plan` checks the user's ChatGPT plan instead, with one short agent task (it counts toward the plan).
    /// `--models-probe claude` checks that a chat goes on after its instructions and tools changed (a few cents).
    @MainActor static func models() async {
        print("— Other models —")
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "✓" : "✗") \(what)"); fflush(stdout) }
        Crew.shared.load()
        if CommandLine.arguments.last == "plan" { await planAgent(check); return }
        if CommandLine.arguments.last == "claude" { await changedChat(check); return }
        guard let found = await ModelCatalog.findLocal() else { print("· no local model server answers: skipping"); return }
        check(true, "found \(found.provider.label) with \(ModelCatalog.name(found.model))")
        let c = ModelCatalog.shared
        for (p, base) in [(Settings.Provider.ollama, ""), (.custom, "127.0.0.1:11434/v1")] {
            switch await c.connect(p, typedBase: base) {
            case .success(let t): check(!Settings.models.filter { Settings.provider(of: $0.id) == p }.isEmpty, "\(p.label) connects and is in the pickers: \(t)")
            case .failure(let f): check(false, "\(p.label): \(f.message)"); return
            }
        }
        let native = "ollama/\(found.model.id)", compatible = "custom/\(found.model.id)"
        let client = AnthropicClient()
        func text(_ r: [String: Any]) -> String { (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined() }
        let schema: [String: Any] = ["type": "object", "required": ["prime", "sum"], "properties": ["prime": ["type": "boolean"], "sum": ["type": "integer"]]]
        let past: [[String: Any]] = [
            ["role": "user", "content": "What is in notes.txt?"],
            ["role": "assistant", "content": [["type": "thinking", "thinking": "read it", "signature": "s"], ["type": "tool_use", "id": "toolu_1", "name": "bash", "input": ["command": "cat notes.txt"]]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": "The code word is PINEAPPLE."]]],
            ["role": "assistant", "content": [["type": "openai_reasoning", "model": "gpt-6-luna", "item": ["type": "reasoning"]], ["type": "tool_use", "id": "call_2", "name": "bash", "input": ["command": "date"], "_p": "openai"]]],
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call_2", "content": "Monday"], ["type": "text", "text": "Which code word did the file contain? One word."]]],
        ]
        for m in [native, compatible] {
            do {
                var pieces = 0
                let r = try await client.stream(["model": m, "max_tokens": 200, "messages": [["role": "user", "content": "Count from one to five in words."]]]) { if case .textDelta = $0 { pieces += 1 } }
                let u = r["usage"] as? [String: Any] ?? [:]
                check(pieces > 3 && text(r).lowercased().contains("five") && u["output_tokens"] as? Int ?? 0 > 0, "\(m) streams (\(pieces) pieces): \(text(r).prefix(60))")
                let j = try await client.send(["model": m, "max_tokens": 200, "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
                                               "messages": [["role": "user", "content": "Is 17 prime, and what is 17 + 25?"]]])
                let o = CompatibleClient.object(text(j))
                check(o?["prime"] as? Bool == true && o?["sum"] as? Int == 42, "\(m) answers in JSON: \(text(j).prefix(60))")
                let h = try await client.send(["model": m, "max_tokens": 100, "messages": past])
                check(text(h).uppercased().contains("PINEAPPLE"), "\(m) reads history written by Claude and OpenAI: \(text(h).prefix(60))")
            } catch { check(false, "\(m): \(error.localizedDescription)") }
        }

        // One chat across providers, with tools.
        let dir = Brand.dataDir.appendingPathComponent("models-probe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...4 { try? "x".write(to: dir.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8) }
        let session = AgentSession(agent: Crew.shared.chief)
        for (m, ask, ok) in [
            (native, "Use the bash tool to run: ls \(dir.path) | wc -l   Then tell me the number.", { (r: String) in r.contains("4") || r.lowercased().contains("four") }),
            (compatible, "Use the bash tool to run: echo moved > \(dir.path)/moved.md", { (_: String) in (try? String(contentsOf: dir.appendingPathComponent("moved.md"), encoding: .utf8))?.contains("moved") == true }),
            (native, "Which file did you just create? Answer with its name only.", { (r: String) in r.contains("moved.md") }),
        ] {
            session.modelOverride = m
            let before = session.steps.count, t0 = Date()
            let r = await session.runAndWait(ask)
            check(session.phase == .done && session.lastModel == m && ok(r), String(format: "the chat on %@ (%.0f s): %@", m, Date().timeIntervalSince(t0), String(r.prefix(120))))
            for s in session.steps.dropFirst(before) { print("    \(s.state == .ok ? "✓" : "✗") \(s.title)") }
        }
        check(session.costUSD == 0, "a local model costs nothing")
        check(Spend.shared.monthTotals.unpriced?[compatible] ?? 0 > 0, "calls to your own server are counted as price unknown, not as free")
    }

    @MainActor private static func planAgent(_ check: (Bool, String) -> Void) async {
        let c = ModelCatalog.shared
        check(!Settings.shared.hasKey(for: .chatgpt), "the plan is off until it is turned on")
        switch await c.connect(.chatgpt) {
        case .success(let t): check(true, "connects: \(t) \(c.rows(.chatgpt).map(\.id).joined(separator: ", "))")
        case .failure(let f): check(false, f.message); return
        }
        let m = c.pick(2, .chatgpt, preferred: ""), file = Brand.dataDir.appendingPathComponent("plan-probe.txt")
        try? FileManager.default.removeItem(at: file)
        let session = AgentSession(agent: Crew.shared.chief)
        session.modelOverride = m
        let r = await session.runAndWait("Use the bash tool to run: echo planned > \(file.path)   Then reply OK.")
        check(session.phase == .done && (try? String(contentsOf: file, encoding: .utf8)) == "planned\n", "an agent on \(m) ran a tool: \(r.prefix(80))")
        for s in session.steps { print("    \(s.state == .ok ? "✓" : "✗") \(s.title)") }
        let used = Spend.shared.monthTotals
        check(session.lastModel == m && session.costUSD == 0 && used.cost == 0 && used.input + used.cacheRead > 0 && used.byModel[m] == 0,
              "\(used.input + used.cacheRead) tokens in, \(used.output) out, counted at $0 under \(used.byModel.keys.joined(separator: ", "))")
        await CodexPlanClient.shared.shutdown()
    }

    /// Claude ties what it thought to the instructions and tools it had. One chat per current model, whose setup changes in between.
    @MainActor private static func changedChat(_ check: (Bool, String) -> Void) async {
        for model in ["claude-opus-5-6", "claude-sonnet-5-6"] {
            let client = AnthropicClient()
            func tool(_ name: String) -> [String: Any] { ["name": name, "description": "Looks something up.", "input_schema": ["type": "object", "properties": ["q": ["type": "string"]]]] }
            var messages: [[String: Any]] = [["role": "user", "content": "How many whole numbers from 1 to 5000 are divisible by 3 or 7, not divisible by 5, and have an odd digit sum? Give only the number."]]
            func ask(_ system: String, _ tools: [[String: Any]]) async throws -> String {
                let r = try await client.stream(["model": model, "max_tokens": 12000, "system": system, "tools": tools, "output_config": ["effort": "high"], "messages": messages]) { _ in }
                let content = r["content"] as? [[String: Any]] ?? []
                messages.append(["role": "assistant", "content": content])
                return content.compactMap { $0["text"] as? String }.joined()
            }
            do {
                let first = try await ask("You are a careful assistant.", [tool("lookup")])
                let thought = (messages.last?["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "thinking" }
                check(!first.isEmpty && thought, "\(model) thinks and answers: \(first.suffix(60))")
                messages.append(["role": "user", "content": "Repeat that number, nothing else."])
                let second = try await ask("You are a careful, brief assistant.", [tool("lookup"), tool("calendar")])
                check(!second.isEmpty && first.contains(second.trimmingCharacters(in: CharacterSet(charactersIn: "* .\n"))), "\(model) goes on after its instructions and tools changed\(client.dropsStaleThinking ? " (older thinking left out)" : ""): \(second.prefix(40))")
            } catch { check(false, "\(model): \(error.localizedDescription)") }
        }
    }
}
