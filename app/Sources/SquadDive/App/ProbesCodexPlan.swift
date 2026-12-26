import AppKit

extension Probes {
    /// `--codex-plan-probe`: agents on the user's ChatGPT plan, through the real Codex CLI. Free checks first (status,
    /// models, lockdown, a model the plan doesn't offer), then a few tiny turns: streamed text, two threads at once,
    /// SquadDive's real tools with parallel calls and a picture answered across two `stream` calls, a follow-up in the
    /// same thread, a cancel, structured output, and a conversation that outlives the process. About 8 short turns of
    /// the plan's usage. Run with SQUADDIVE_DATA_DIR pointing at a scratch folder.
    @MainActor static func codexPlan() async {
        print("— ChatGPT plan through Codex —")
        Crew.shared.load()
        let client = CodexPlanClient()
        var failed = 0
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "✓" : "✗") \(what)"); if !ok { failed += 1 } }
        func text(_ r: [String: Any]) -> String { (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ") }
        func calls(_ r: [String: Any]) -> [[String: Any]] { (r["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" } }
        func user(_ t: String) -> [String: Any] { ["role": "user", "content": [["type": "text", "text": t]]] }
        func reply(_ r: [String: Any]) -> [String: Any] { ["role": "assistant", "content": r["content"] ?? []] }

        var t0 = Date()
        func took() -> String { String(format: "%.1fs", Date().timeIntervalSince(t0)) }
        let status = await client.status()
        guard case .ready(let plan) = status, let models = try? await client.models(), let model = models.first(where: { $0.id.contains("luna") }) ?? models.first else {
            print("✗ not ready: \(status)"); await client.shutdown(); return
        }
        check(true, "ready in \(took()), plan \(plan); models: \(models.map { $0.id + ($0.isDefault ? " (default)" : "") }.joined(separator: ", "))")
        func body(_ messages: [[String: Any]], system: String = "You are a terse assistant.", tools: [[String: Any]] = [], extra: [String: Any] = [:]) -> [String: Any] {
            ["model": model.id, "max_tokens": 2000, "system": system, "tools": tools, "messages": messages, "output_config": ["effort": "low"]].merging(extra) { $1 }
        }
        do {
            _ = try await client.send(body([user("hi")]).merging(["model": "gpt-nope"]) { $1 }); check(false, "an unknown model should fail")
        } catch { check(error is CodexPlanClient.PlanError, "unknown model: \(error.localizedDescription)") }

        do {
            // 1. Streamed text, and two threads at the same time on one process.
            t0 = Date()
            var deltas = 0, spans: [(Date, Date)] = []
            @Sendable @MainActor func one(_ word: String) async throws -> String {
                let from = Date()
                let r = try await client.stream(body([user("Reply with exactly: \(word)")])) { if case .textDelta = $0 { deltas += 1 } }
                spans.append((from, Date()))
                print("  · \(word): stop=\(r["stop_reason"] ?? "") usage=\(r["usage"] ?? "")")
                return text(r)
            }
            async let a = one("ALPHA ONE"), b = one("BRAVO TWO")
            let both = try await (a, b)
            check(both == ("ALPHA ONE", "BRAVO TWO") && deltas > 1, "two threads at once in \(took()): \(both), \(deltas) text deltas")
            check(spans.count == 2 && spans[0].1 > spans[1].0 && spans[1].1 > spans[0].0, "the two overlapped")

            // 2. SquadDive's own tool definitions, plus two that this probe answers.
            let look: [String: Any] = ["name": "probe_picture", "description": "Returns a picture of the wall.", "input_schema": ["type": "object", "properties": [String: Any]()]]
            let code: [String: Any] = ["name": "probe_code", "description": "Returns the secret code of a door.",
                                       "input_schema": ["type": "object", "properties": ["door": ["type": "string"]], "required": ["door"]]]
            let tools = Tools.definitions(for: ToolContext(agent: Crew.shared.chief, isSubtask: false), screenshots: true) + [look, code]
            var chat = [user("Call probe_code for door \"north\" and probe_picture, both in one go. Then say the code and the wall's colour.")]
            t0 = Date()
            var started: [String] = []
            let r1 = try await client.stream(body(chat, tools: tools)) { if case .toolStarted(_, let name) = $0 { started.append(name) } }
            let asked = calls(r1)
            check(r1["stop_reason"] as? String == "tool_use" && Set(started) == ["probe_code", "probe_picture"],
                  "\(tools.count) tools accepted; reply ended with tool_use in \(took()): \(asked.map { "\($0["name"] ?? "") \($0["input"] ?? "")" })")
            chat += [reply(r1), ["role": "user", "content": asked.map { c -> [String: Any] in
                ["type": "tool_result", "tool_use_id": c["id"] ?? "", "content": c["name"] as? String == "probe_code" ? "KIWI-42"
                    : [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": redSquarePNG()]]] as Any]
            }]]
            let threads = await client.threadsStarted
            try await Task.sleep(nanoseconds: 2_000_000_000)   // a tool that takes a moment, with the turn held open
            t0 = Date()
            let r2 = try await client.send(body(chat, tools: tools))
            check(text(r2).contains("KIWI-42") && text(r2).lowercased().contains("red"), "results answered in \(took()): \(text(r2))")
            chat += [reply(r2), user("Which door was it? One word.")]
            let r3 = try await client.send(body(chat, tools: tools))
            let after = await client.threadsStarted
            check(text(r3).lowercased().contains("north") && threads == after, "follow-up in the same thread: \(text(r3)) usage=\(r3["usage"] ?? "")")

            // 3. Cancel mid-turn.
            var heard = 0
            let long = Task { try await client.stream(body([user("Count from 1 to 400 in words, separated by commas.")])) { if case .textDelta = $0 { heard += 1 } } }
            while heard < 5, !long.isCancelled { try await Task.sleep(nanoseconds: 20_000_000) }
            t0 = Date(); long.cancel()
            let result = await long.result
            var stopped = false
            if case .failure(let e) = result { stopped = e is CancellationError }
            for _ in 0..<100 { if await client.turnsInterrupted == 1 { break }; try await Task.sleep(nanoseconds: 20_000_000) }
            let interrupted = await client.turnsInterrupted
            check(stopped && interrupted == 1, "cancelled after \(heard) deltas; Codex confirmed the interrupt in \(took())")

            // 4. A new process continues the same conversation from its history, tool calls, picture and reasoning included.
            await client.shutdown()
            t0 = Date()
            chat += [reply(r3), user("Repeat the code and the wall's colour as JSON.")]
            let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["code", "colour"],
                                         "properties": ["code": ["type": "string"], "colour": ["type": "string"]]]
            let r4 = try await client.send(body(chat, tools: tools, extra: ["output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]]]))
            let json = (try? JSONSerialization.jsonObject(with: Data(text(r4).utf8))) as? [String: String] ?? [:]
            check(json["code"] == "KIWI-42" && json["colour"]?.lowercased() == "red", "after a restart, structured, in \(took()): \(text(r4))")
        } catch { check(false, "\(error)") }
        await client.shutdown()
        print(failed == 0 ? "all good" : "\(failed) failed")
    }
}
