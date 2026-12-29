import Foundation
import Network
import Testing
@testable import SquadDive

/// Models beyond Claude and OpenAI: request and reply translation, model lists, and which model runs when.
/// The replies marked "recorded" came from a real Ollama 0.32 with qwen2.5:7b; the others are written after each provider's docs.
@Suite("Other models")
struct ModelsTests {
    typealias Client = CompatibleClient
    typealias Model = ModelCatalog.Model
    init() { _ = TestEnv.dataDir }

    // MARK: Recorded replies

    static let sse = """
    data: {"id":"chatcmpl-660","object":"chat.completion.chunk","created":1798325057,"model":"qwen2.5:7b","system_fingerprint":"fp_ollama","choices":[{"index":0,"delta":{"role":"assistant","content":"","tool_calls":[{"id":"call_fbk1cd4v","index":0,"type":"function","function":{"name":"bash","arguments":"{\\"command\\":\\"ls /tmp\\"}"}}]},"finish_reason":null}]}
    data: {"id":"chatcmpl-660","object":"chat.completion.chunk","created":1798325058,"model":"qwen2.5:7b","system_fingerprint":"fp_ollama","choices":[{"index":0,"delta":{"role":"assistant","content":"","tool_calls":[{"id":"call_yl3huaio","index":1,"type":"function","function":{"name":"weather","arguments":"{\\"city\\":\\"Oslo\\"}"}}]},"finish_reason":null}]}
    data: {"id":"chatcmpl-660","object":"chat.completion.chunk","created":1798325058,"model":"qwen2.5:7b","system_fingerprint":"fp_ollama","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":"tool_calls"}]}
    data: {"id":"chatcmpl-660","object":"chat.completion.chunk","created":1798325058,"model":"qwen2.5:7b","system_fingerprint":"fp_ollama","choices":[],"usage":{"prompt_tokens":209,"completion_tokens":41,"total_tokens":250}}
    """
    static let ndjson = """
    {"model":"qwen2.5:7b","created_at":"2026-12-26T22:44:11.628181Z","message":{"role":"assistant","content":"","tool_calls":[{"id":"call_j2rqea7w","function":{"index":0,"name":"bash","arguments":{"command":"ls -l /tmp"}}}]},"done":false}
    {"model":"qwen2.5:7b","created_at":"2026-12-26T22:44:12.615442Z","message":{"role":"assistant","content":"","tool_calls":[{"id":"call_s0mgj1iw","function":{"index":1,"name":"weather","arguments":{"city":"Oslo"}}}]},"done":false}
    {"model":"qwen2.5:7b","created_at":"2026-12-26T22:44:12.720099Z","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":6492138792,"load_duration":3402816292,"prompt_eval_count":209,"prompt_eval_duration":1062315000,"eval_count":43,"eval_duration":2023504000}
    """
    static let tooLong = #"{"error":"{\"error\":{\"code\":400,\"message\":\"request (5030 tokens) exceeds the available context size (2048 tokens), try increasing it\",\"type\":\"exceed_context_size_error\",\"n_prompt_tokens\":5030,\"n_ctx\":2048}}"}"#

    private func read(_ id: String, _ chunks: [[String: Any]], structured: Bool = false) throws -> (events: [String], message: [String: Any]) {
        var r = Client.Reply(id: id, structured: structured), out: [Client.Event] = []
        for c in chunks { out += try r.feed(c) }
        let (rest, m) = try r.end(done: false)
        return ((out + rest).map { e in
            switch e {
            case .textDelta(let t): return "text:\(t)"
            case .thinkingDelta(let t): return "think:\(t)"
            case .toolStarted(_, let n): return "start:\(n)"
            case .toolInputDelta(_, let j): return "input:\(j)"
            case .blockDone(let b, let bad): return "done:\(b["name"] as? String ?? b["type"] as? String ?? "")\(bad ? "!" : "")"
            default: return "other"
            }
        }, m)
    }
    private func chunk(_ delta: [String: Any], _ finish: String? = nil) -> [String: Any] {
        var c: [String: Any] = ["delta": delta]
        if let finish { c["finish_reason"] = finish }
        return ["choices": [c]]
    }
    private func call(_ index: Int?, _ id: String?, _ name: String?, _ args: String) -> [String: Any] {
        var f: [String: Any] = ["arguments": args], c: [String: Any] = [:]
        if let name { f["name"] = name }
        if let index { c["index"] = index }
        if let id { c["id"] = id }
        c["function"] = f
        return ["tool_calls": [c]]
    }
    private func blocks(_ m: [String: Any]) -> [[String: Any]] { m["content"] as? [[String: Any]] ?? [] }

    @Test func readsParallelCallsFromBothApis() throws {
        let compatible = Self.sse.split(separator: "\n").compactMap { Client.object(String($0.dropFirst(6))) }
        let native = Self.ndjson.split(separator: "\n").compactMap { Client.object(String($0)) }.map(Client.chunk(fromOllama:))
        for (id, chunks, args, out) in [("custom/qwen2.5:7b", compatible, "ls /tmp", 41), ("ollama/qwen2.5:7b", native, "ls -l /tmp", 43)] {
            #expect(chunks.count == (id.hasPrefix("custom") ? 4 : 3))
            let (events, m) = try read(id, chunks)
            #expect(events.filter { $0.hasPrefix("start") || $0.hasPrefix("done") } == ["start:bash", "done:bash", "start:weather", "done:weather"])
            #expect(blocks(m).map { $0["name"] as? String } == ["bash", "weather"])
            #expect((blocks(m)[0]["input"] as? [String: Any])?["command"] as? String == args)
            #expect(blocks(m)[0]["_p"] as? String == Settings.provider(of: id).rawValue)
            #expect(m["stop_reason"] as? String == "tool_use" && m["_model"] as? String == id)
            let u = m["usage"] as? [String: Any]
            #expect(u?["input_tokens"] as? Int == 209 && u?["output_tokens"] as? Int == out)
        }
    }

    // MARK: Stream parser

    @Test func joinsACallThatArrivesInPieces() throws {
        let (events, m) = try read("custom/m", [
            chunk(["content": "Let me "]), chunk(["content": "look."]), chunk(call(0, "a", "bash", "")), chunk(call(0, nil, nil, #"{"command":"#)), chunk(call(0, nil, nil, #""ls"}"#)),
            chunk(call(1, "b", "bash", #"{"command":"pwd"}"#)), chunk([:], "tool_calls"),
        ])
        #expect(events.first == "text:Let me ")
        #expect(blocks(m).map { $0["type"] as? String } == ["text", "tool_use", "tool_use"])
        #expect((blocks(m)[1]["input"] as? [String: Any])?["command"] as? String == "ls")
        #expect((blocks(m)[2]["input"] as? [String: Any])?["command"] as? String == "pwd")
    }

    @Test func keepsCallsApartWhenAServerNumbersThemAllZeroOrNotAtAll() throws {
        for (index, ids) in [(0 as Int?, ["a", "b"] as [String?]), (nil, ["a", "b"]), (nil, [nil, nil])] {
            let (_, m) = try read("gemini/gemini-4-neon", [chunk(call(index, ids[0], "one", #"{"x":1}"#)), chunk(call(index, ids[1], "two", #"{"x":2}"#)), chunk([:], "stop")])
            #expect(blocks(m).map { $0["name"] as? String } == ["one", "two"])
            #expect(blocks(m).compactMap { ($0["input"] as? [String: Any])?["x"] as? Int } == [1, 2])
            #expect(Set(blocks(m).compactMap { $0["id"] as? String }).count == 2)
        }
    }

    @Test func marksBrokenArgumentsInsteadOfRunningThem() throws {
        let (events, _) = try read("custom/m", [chunk(call(0, "a", "bash", #"{"command": "ls"#)), chunk([:], "length")])
        #expect(events.last == "done:bash!")
    }

    @Test func movesThinkTagsOutOfTheAnswer() throws {
        let (events, m) = try read("lmstudio/r", ["<th", "ink>hmm, let me see", " now</thi", "nk>\n\nForty", "-two"].map { chunk(["content": $0]) } + [chunk([:], "stop")])
        #expect(blocks(m).compactMap { $0["text"] as? String } == ["Forty-two"])
        #expect(events.filter { $0.hasPrefix("think:") }.map { $0.dropFirst(6) }.joined() == "hmm, let me see now")
        // A plain answer that starts with "<" is left alone.
        #expect(try blocks(read("custom/m", [chunk(["content": "<"]), chunk(["content": "b>hi"]), chunk([:], "stop")]).message).first?["text"] as? String == "<b>hi")
    }

    @Test func reportsStopReasonsCutsAndErrors() throws {
        #expect(try read("custom/m", [chunk(["content": "a"], "length")]).message["stop_reason"] as? String == "max_tokens")
        #expect(try read("custom/m", [chunk(["content": "a"], "content_filter")]).message["stop_reason"] as? String == "refusal")
        #expect(throws: Client.APIError.self) { try read("custom/m", [chunk(["content": "cut off"])]) }
        do {
            _ = try read("openrouter/x/y", [chunk(["content": "a"]), ["error": ["code": 502, "message": "Provider disconnected"], "choices": [["delta": ["content": ""], "finish_reason": "error"]]]])
            Issue.record("an error in the stream must end the reply")
        } catch let e as Client.APIError { #expect(e.status == 502 && e.message == "Provider disconnected" && e.retryable) }
    }

    @Test func findsTheWordsInEveryKindOfError() {
        func words(_ s: String) -> String { Client.errorMessage(Data(s.utf8), status: 400) }
        #expect(words(Self.tooLong).hasPrefix("request (5030 tokens) exceeds"))
        #expect(words(#"{"error":"model 'x' not found"}"#) == "model 'x' not found")
        #expect(words(#"[{"error":{"code":400,"message":"Please pass a valid API key"}}]"#) == "Please pass a valid API key")
        #expect(words(#"{"error":{"message":"Provider returned error","code":400,"metadata":{"raw":"{\"error\":{\"message\":\"bad schema\"}}"}}}"#) == "Provider returned error: bad schema")
        #expect(words(#"{"detail":"Not Found"}"#) == "Not Found")
        #expect(words("") == "HTTP 400")
    }

    @Test func countsUsageTheWayTheAppBillsIt() throws {
        let (_, m) = try read("openrouter/a/b", [chunk(["content": "hi"], "stop"), ["choices": [], "usage": [
            "prompt_tokens": 1000, "completion_tokens": 50, "total_tokens": 1050, "cost": 0.0123,
            "prompt_tokens_details": ["cached_tokens": 600, "cache_write_tokens": 100], "server_tool_use_details": ["web_search_requests": 2]]]])
        let u = m["usage"] as? [String: Any] ?? [:]
        #expect(u["input_tokens"] as? Int == 300 && u["cache_read_input_tokens"] as? Int == 600 && u["cache_creation_input_tokens"] as? Int == 100)
        #expect(u["cost_usd"] as? Double == 0.0123 && (u["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int == 2)
        // Gemini leaves its thinking out of the completion count.
        let g = try read("gemini/g", [chunk(["content": "hi"], "stop"), ["choices": [], "usage": ["prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 115]]]).message
        #expect((g["usage"] as? [String: Any])?["output_tokens"] as? Int == 105)
    }

    @Test func takesJSONOutOfItsWrapping() throws {
        let m = try read("custom/m", [chunk(["content": "Sure:\n```json\n{\"n\": 42}\n```"], "stop")], structured: true).message
        #expect(blocks(m).first?["text"] as? String == #"{"n": 42}"#)
    }

    /// Answers every request on a local port with one fixed stream.
    static func serve(_ reply: String) async throws -> (listener: NWListener, port: UInt16) {
        let l = try NWListener(using: .tcp, on: .any)
        l.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n\(reply)\n\ndata: [DONE]\n\n".utf8), isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        l.start(queue: .global())
        for _ in 0..<200 where l.port == nil || l.port == .any { try await Task.sleep(nanoseconds: 10_000_000) }
        return (l, try #require(l.port?.rawValue))
    }

    // MARK: Request

    static let png = "iVBORw0KGgo="
    private var history: [[String: Any]] {
        [["role": "user", "content": [["type": "text", "text": "Look"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": Self.png]]]],
         ["role": "assistant", "content": [["type": "thinking", "thinking": "x", "signature": "s"], ["type": "text", "text": "Looking."],
                                           ["type": "tool_use", "id": "toolu_1", "name": "screenshot", "input": [String: Any](), "toolset_name": "computer"],
                                           ["type": "tool_use", "id": "toolu_2", "name": "bash", "input": ["command": "ls"]]]],
         ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": Self.png]]]],
                                      ["type": "tool_result", "tool_use_id": "toolu_2", "content": "a.txt"]]],
         ["role": "assistant", "content": [["type": "openai_reasoning", "model": "gpt-6-luna", "item": ["type": "reasoning"]],
                                           ["type": "tool_use", "id": "call_3", "name": "bash", "input": ["command": "pwd"], "_p": "openai"]]],
         ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call_3", "content": "/tmp"], ["type": "text", "text": "And now?"]]]]
    }

    @Test func claudeAndOpenAIHistoryBecomesChatMessages() {
        let m = Client.chatMessages(from: history, id: "custom/m")
        #expect(m.map { $0["role"] as? String } == ["user", "assistant", "tool", "tool", "user", "assistant", "tool", "user"])
        #expect((m[0]["content"] as? [[String: Any]])?.last?["type"] as? String == "image_url")
        // One reply is one message, and every result directly follows it; pictures come after, in a user message.
        #expect(m[1]["content"] as? String == "Looking." && (m[1]["tool_calls"] as? [[String: Any]])?.count == 2)
        #expect(m[2]["tool_call_id"] as? String == "toolu_1" && m[3]["tool_call_id"] as? String == "toolu_2")
        #expect(((m[4]["content"] as? [[String: Any]])?.last?["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(Self.png)")
        #expect((m[5]["tool_calls"] as? [[String: Any]])?.first?["id"] as? String == "call_3")
        #expect(m[7]["content"] as? String == "And now?")
        #expect(!Client.chatMessages(from: history, id: "custom/m", pictures: false).contains { "\($0)".contains("data:image") })
    }

    @Test func aChatCanMoveToClaudeAndOpenAIAndBack() throws {
        let (_, reply) = try read("ollama/qwen2.5:7b", Self.ndjson.split(separator: "\n").compactMap { Client.object(String($0)) }.map(Client.chunk(fromOllama:)))
        let chat: [[String: Any]] = [["role": "user", "content": "Go"], ["role": "assistant", "content": reply["content"]!],
                                     ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call_j2rqea7w", "content": "a.txt"], ["type": "tool_result", "tool_use_id": "call_s0mgj1iw", "content": "rain"]]]]
        // Claude gets no calls it didn't make: they are written out as text, results included.
        let claude = AnthropicClient.forClaude(chat)
        let types = claude.flatMap { ($0["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String } }
        #expect(!types.contains("tool_use") && !types.contains("tool_result"))
        #expect("\(claude)".contains("a.txt") && "\(claude)".contains("rain"))
        // OpenAI gets them as calls with their results.
        let items = OpenAIClient.input(from: chat, model: "gpt-6-luna").compactMap { $0["type"] as? String }
        #expect(items.filter { $0 == "function_call" }.count == 2 && items.filter { $0 == "function_call_output" }.count == 2)
        // And back here.
        #expect(Client.chatMessages(from: chat, id: "ollama/qwen2.5:7b").map { $0["role"] as? String } == ["user", "assistant", "tool", "tool"])
    }

    @Test func geminiGetsItsSignaturesBackAndAStandInForOtherModelsCalls() throws {
        let id = "gemini/gemini-4-neon"
        var signed = call(0, "g1", "bash", #"{"command":"ls"}"#)
        signed["tool_calls"] = (signed["tool_calls"] as! [[String: Any]]).map { var c = $0; c["extra_content"] = ["google": ["thought_signature": "SIG"]]; return c }
        let reply = try read(id, [chunk(signed), chunk([:], "stop")]).message
        let chat: [[String: Any]] = [["role": "user", "content": "Go"], ["role": "assistant", "content": reply["content"]!], ["role": "user", "content": [["type": "tool_result", "tool_use_id": "g1", "content": "ok"]]]]
        func signature(_ m: [[String: Any]]) -> String? {
            let c = m.compactMap { $0["tool_calls"] as? [[String: Any]] }.first?.first
            return ((c?["extra_content"] as? [String: Any])?["google"] as? [String: Any])?["thought_signature"] as? String
        }
        #expect(signature(Client.chatMessages(from: chat, id: id)) == "SIG")
        #expect(signature(Client.chatMessages(from: chat, id: "gemini/gemini-4-carbon")) == "skip_thought_signature_validator")
        #expect(signature(Client.chatMessages(from: history, id: id)) == "skip_thought_signature_validator")
        #expect(signature(Client.chatMessages(from: chat, id: "custom/m")) == nil)
    }

    @Test func openRouterGetsItsReasoningBack() throws {
        func detail(_ t: String) -> [String: Any] { ["reasoning_details": [["type": "reasoning.text", "index": 0, "text": t]]] }
        let id = "openrouter/a/b", reply = try read(id, [chunk(detail("first ")), chunk(detail("second")), chunk(call(0, "c", "bash", "{}")), chunk([:], "tool_calls")]).message
        let m = Client.chatMessages(from: [["role": "user", "content": "Go"], ["role": "assistant", "content": reply["content"]!]], id: id)
        #expect((m[1]["reasoning_details"] as? [[String: Any]])?.first?["text"] as? String == "first second")
    }

    private let info = Model(id: "m", context: 32_768, tools: true, vision: true, thinks: false)
    private func request(_ extra: [String: Any] = [:]) -> [String: Any] {
        ["max_tokens": 32_000, "system": [["type": "text", "text": "SYS"]], "messages": history,
         "tools": [["type": "bash_20250124", "name": "bash"], ["type": "web_search_20260209", "name": "web_search"],
                   ["name": "note", "description": "Saves a note.", "input_schema": ["type": "object", "properties": ["n": ["type": ["integer", "null"], "minimum": 1]], "additionalProperties": false]]]]
            .merging(extra) { _, b in b }
    }
    private func names(_ b: [String: Any]) -> [String] {
        (b["tools"] as? [[String: Any]] ?? []).map { ($0["function"] as? [String: Any])?["name"] as? String ?? $0["type"] as? String ?? "" }
    }

    @Test func buildsRequestsForEachProvider() throws {
        let custom = try Client.build(request(), id: "custom/m", info: info, quirks: .init()).body
        #expect(custom["model"] as? String == "m" && names(custom).contains("bash") && names(custom).contains("note"))
        #expect(!names(custom).contains { $0.contains("web_search") })
        #expect((custom["messages"] as? [[String: Any]])?.first?["content"] as? String == "SYS")
        #expect(custom["max_tokens"] as? Int == 8192)   // a quarter of what it can hold
        #expect((custom["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
        // Only OpenRouter searches the web itself.
        #expect(names(try Client.build(request(), id: "openrouter/a/b", info: info, quirks: .init()).body).contains("openrouter:web_search"))

        let effort: [String: Any] = ["output_config": ["effort": "xhigh"]]
        #expect(try Client.build(request(effort), id: "gemini/gemini-4-neon", info: nil, quirks: .init()).body["reasoning_effort"] as? String == "xhigh")
        #expect(try Client.build(request(effort), id: "gemini/gemini-4-carbon", info: nil, quirks: .init()).body["reasoning_effort"] as? String == "high")
        let r = try Client.build(request(effort), id: "openrouter/a/b", info: Model(id: "a/b", tools: true, thinks: true, efforts: ["low", "high"]), quirks: .init()).body
        #expect((r["reasoning"] as? [String: Any])?["effort"] as? String == "high")
    }

    @Test func ollamaGetsItsOwnApiWithRoomForAnAgent() throws {
        let b = try Client.build(request(), id: "ollama/m", info: info, quirks: .init()).body
        #expect((b["options"] as? [String: Any])?["num_ctx"] as? Int == 32_768 && b["truncate"] as? Bool == false)
        #expect(b["max_tokens"] == nil && b["think"] == nil)
        let m = b["messages"] as? [[String: Any]] ?? []
        #expect(m[1]["images"] as? [String] == [Self.png] && m[1]["content"] as? String == "Look")
        let calls = m[2]["tool_calls"] as? [[String: Any]] ?? []
        #expect(((calls[1]["function"] as? [String: Any])?["arguments"] as? [String: Any])?["command"] as? String == "ls")
        #expect(m[4]["tool_name"] as? String == "bash")
        #expect(Client.contextSize(5_000, limit: nil) == 32_768 && Client.contextSize(40_000, limit: nil) == 65_536 && Client.contextSize(5_000, limit: 8_192) == 8_192)
    }

    @Test func aModelWithoutToolsIsToldAndSoIsTheUser() throws {
        let b = try Client.build(request(), id: "ollama/m", info: Model(id: "m", context: 32_768, tools: false), quirks: .init())
        #expect(b.body["tools"] == nil && b.notices.contains { $0.contains("can't use tools") })
        let m = b.body["messages"] as? [[String: Any]] ?? []
        #expect((m.first?["content"] as? String)?.contains("can't use tools") == true)
        #expect(!m.contains { $0["tool_calls"] != nil || $0["role"] as? String == "tool" } && "\(m)".contains("a.txt"))
    }

    @Test func shortensALongChatAndSaysWhenNothingFits() throws {
        var long: [[String: Any]] = []
        for i in 0..<30 {
            long.append(["role": "user", "content": "Question \(i)"])
            long.append(["role": "assistant", "content": [["type": "tool_use", "id": "t\(i)", "name": "bash", "input": ["command": "x"]]]])
            long.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(i)", "content": String(repeating: "word ", count: 1500)]]])
            long.append(["role": "assistant", "content": [["type": "text", "text": "Answer \(i)"]]])
        }
        long.append(["role": "user", "content": "The last question"])
        let b = try Client.build(request(["messages": long]), id: "custom/m", info: info, quirks: .init())
        let m = b.body["messages"] as? [[String: Any]] ?? []
        #expect(b.estimate <= 32_768 && b.notices.contains { $0.contains("32k") || $0.contains("33k") })
        #expect(m.first?["content"] as? String == "SYS" && m.last?["content"] as? String == "The last question")
        // Every call that is left still has its result.
        let calls = m.flatMap { $0["tool_calls"] as? [[String: Any]] ?? [] }.compactMap { $0["id"] as? String }
        #expect(calls == m.compactMap { $0["tool_call_id"] as? String })
        do {
            _ = try Client.build(request(["system": String(repeating: "rule ", count: 20_000)]), id: "lmstudio/m", info: Model(id: "m", context: 4096), quirks: .init())
            Issue.record("a prompt that can't fit must not be sent")
        } catch let e as Client.APIError { #expect(e.status == Client.APIError.plain && !e.retryable && e.message.contains("longer context")) }
    }

    @Test func turnsOffOnlyWhatTheServerRejected() throws {
        func after(_ message: String, _ id: String = "custom/m", _ extra: [String: Any] = [:]) throws -> Client.Quirks? {
            var q = Client.Quirks()
            let b = try Client.build(request(["output_config": ["effort": "low", "format": ["type": "json_schema", "schema": ["type": "object"]]]].merging(extra) { _, b in b }), id: id, info: info, quirks: q)
            return Client.adapt(&q, to: message, sent: b.body, estimate: b.estimate) ? q : nil
        }
        #expect(try after("Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens' instead.")?.limitField == 1)
        #expect(try after("Unrecognized request argument supplied: reasoning_effort")?.noEffort == true)
        #expect(try after("Extra inputs are not permitted: stream_options")?.noUsageOption == true)
        #expect(try after("registry.ollama.ai/library/m does not support tools")?.noTools == true)
        #expect(try after(#""auto" tool choice requires --enable-auto-tool-choice and --tool-call-parser to be set"#)?.noTools == true)
        #expect(try after("This model does not support image input")?.noPictures == true)
        #expect(try after("'response_format.type' must be 'text'")?.format == 1)
        #expect(try after(Client.errorMessage(Data(Self.tooLong.utf8), status: 400))?.ratio ?? 0 > 1)
        #expect(try after("The model is on fire") == nil)
        // A schema written for Claude, cut down to what every server reads.
        let plain = Client.plainSchema(["type": "object", "additionalProperties": false, "properties": ["n": ["type": ["integer", "null"], "minimum": 1], "l": ["type": "array"]]])
        let props = plain["properties"] as? [String: [String: Any]]
        #expect(plain["additionalProperties"] == nil && props?["n"]?["type"] as? String == "integer" && props?["n"]?["minimum"] == nil && props?["l"]?["items"] != nil)
    }

    // MARK: Providers and model lists

    private func catalog() -> ModelCatalog { ModelCatalog(file: TestEnv.dataDir.appendingPathComponent("models-\(UUID().uuidString).json")) }

    @Test func theProviderIsInTheModelId() {
        for (id, p) in [("claude-opus-5-5", Settings.Provider.anthropic), ("gpt-6-luna", .openai), ("ollama/qwen2.5", .ollama), ("openrouter/openai/gpt-6.3-astra", .openrouter),
                        ("chatgpt/gpt-6.1-terra", .chatgpt), ("chatgpt-4o-latest", .openai), ("gemini/gemini-4-neon", .gemini), ("lmstudio/qwen/qwen3-8b", .lmstudio), ("custom/gpt-oss", .custom)] { #expect(Settings.provider(of: id) == p) }
        #expect(ModelCatalog.bare("openrouter/openai/gpt-6.3-astra") == "openai/gpt-6.3-astra" && ModelCatalog.bare("claude-opus-5-5") == "claude-opus-5-5")
    }

    @Test func readsEachServersModelList() {
        let ollama = ModelCatalog.parse(.ollama, Data(#"{"models":[{"name":"qwen2.5:7b","model":"qwen2.5:7b","size":4683087332,"capabilities":["completion","tools"],"details":{"context_length":32768}},{"model":"nomic-embed-text:latest","capabilities":["embedding"]},{"model":"big:cloud","remote_host":"https://ollama.com:443"}]}"#.utf8))
        #expect(ollama.map(\.id) == ["qwen2.5:7b", "big:cloud"] && ollama[0].tools == true && ollama[0].vision == false && ollama[0].context == 32_768 && ollama[1].hosted == true)
        let studio = ModelCatalog.parse(.lmstudio, Data(#"{"models":[{"type":"llm","key":"qwen/qwen3-8b","display_name":"Qwen3 8B","loaded_instances":[{"id":"x","config":{"context_length":4096}}],"max_context_length":40960,"capabilities":{"vision":false,"trained_for_tool_use":true}},{"type":"embedding","key":"nomic"}]}"#.utf8))
        #expect(studio.map(\.id) == ["qwen/qwen3-8b"] && studio[0].context == 4096 && studio[0].vision == false)
        let gemini = ModelCatalog.parse(.gemini, Data(#"{"models":[{"name":"models/gemini-4-neon","displayName":"Gemini 4 Neon","inputTokenLimit":1048576,"outputTokenLimit":65536,"supportedGenerationMethods":["generateContent"],"thinking":true},{"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent"]},{"name":"models/gemini-3-flash-image","supportedGenerationMethods":["generateContent"]}]}"#.utf8))
        #expect(gemini.map(\.id) == ["gemini-4-neon"] && gemini[0].context == 1_048_576 && gemini[0].maxOutput == 65_536 && gemini[0].tools == true)
        let router = ModelCatalog.parse(.openrouter, Data(#"{"data":[{"id":"anthropic/claude-opus-5.5","name":"Anthropic: Claude Opus 5.5","context_length":1000000,"architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},"pricing":{"prompt":"0.000005","completion":"0.000025"},"supported_parameters":["tools","reasoning"],"created":2},{"id":"openrouter/auto","pricing":{"prompt":"-1","completion":"-1"},"supported_parameters":["tools"],"created":1}]}"#.utf8))
        #expect(router.map(\.name) == ["Claude Opus 5.5", nil] && router[0].price == [5, 25, 5] && router[1].price == nil && router[0].vision == true)
        #expect(ModelCatalog.parse(.custom, Data(#"{"object":"list","data":[{"id":"Qwen/Qwen3-32B","max_model_len":40960},{"id":"bge-embed"}]}"#.utf8)).map(\.context) == [40_960])
    }

    @Test func aShortNameFindsTheInstalledTag() {
        let c = catalog()
        c.store(.ollama, [Model(id: "qwen2.5:7b", tools: true), Model(id: "llama3:latest")], base: "http://127.0.0.1:11434")
        #expect(c.model("ollama/qwen2.5")?.id == "qwen2.5:7b" && c.model("ollama/llama3")?.id == "llama3:latest" && c.model("ollama/qwen2.5:14b") == nil)
    }

    @Test func aRefreshKeepsWhatTheUserChose() {
        let c = catalog()
        c.store(.custom, [Model(id: "a"), Model(id: "b")], base: "https://x.example/v1")
        c.show("a", .custom, false)
        c.update(.custom) { $0?.models.append(Model(id: "typed", manual: true)) }
        c.store(.custom, [Model(id: "a"), Model(id: "c")], base: "https://x.example/v1")
        #expect(c.models(.custom).map(\.id) == ["a", "c", "typed"] && c.models(.custom).map(\.shown) == [false, true, true])
        #expect(c.base(.custom) == "https://x.example/v1")
    }

    @Test func oneLocalModelServesEveryTier() {
        let c = catalog()
        c.store(.ollama, [Model(id: "qwen2.5:7b", tools: true)], base: "http://127.0.0.1:11434")
        for id in ["smart", "balanced", "cheap", "claude-opus-5-5", "gpt-6-luna"] {
            #expect(Settings.resolve(id, preferred: "claude-opus-5-5", ready: { $0 == .ollama }, catalog: c) == "ollama/qwen2.5:7b")
        }
        #expect(c.fallback(after: "ollama/qwen2.5:7b") == nil)
    }

    @Test func tiersAndFallbackStayWithTheProvider() {
        let c = catalog()
        c.store(.gemini, ["gemini-3.1-pro", "gemini-4-carbon", "gemini-4-neon", "gemini-3.5-flash-lite"].map { Model(id: $0, tools: true) }, base: "")
        func pick(_ id: String) -> String { Settings.resolve(id, preferred: "gemini/gemini-4-neon", ready: { $0 == .gemini }, catalog: c) }
        #expect(["smart", "balanced", "cheap"].map(pick) == ["gemini/gemini-4-carbon", "gemini/gemini-4-neon", "gemini/gemini-3.5-flash-lite"])
        #expect(pick("claude-haiku-5-5") == "gemini/gemini-3.5-flash-lite" && pick("gemini/gemini-4-neon") == "gemini/gemini-4-neon")
        #expect(c.fallback(after: "gemini/gemini-4-carbon") == "gemini/gemini-4-neon" && c.fallback(after: "gemini/gemini-4-neon") == "gemini/gemini-3.5-flash-lite")

        c.store(.openrouter, [Model(id: "anthropic/claude-opus-5.5", tools: true, created: 3), Model(id: "anthropic/claude-haiku-5.5", tools: true, created: 2)], base: "")
        #expect(Settings.resolve("claude-opus-5-5", preferred: "claude-opus-5-5", ready: { $0 == .openrouter }, catalog: c) == "openrouter/anthropic/claude-opus-5.5")
        // With Claude's own key nothing changes.
        #expect(Settings.resolve("cheap", preferred: "claude-opus-5-5", ready: { $0 == .anthropic || $0 == .ollama }, catalog: c) == "claude-haiku-5-5")
    }

    // MARK: ChatGPT plan

    private func planCatalog(_ ids: [String]) -> ModelCatalog {
        let c = catalog()
        c.store(.chatgpt, ModelCatalog.plan(ids.map { .init(id: $0, name: $0.uppercased(), detail: "", efforts: ["low"], defaultEffort: "low", isDefault: $0 == ids[0], hidden: false, seesPictures: true) }), base: "")
        return c
    }

    @Test func thePlanAloneRunsEveryTier() {
        let c = planCatalog(["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6.1-terra", "gpt-6-luna"])
        #expect(c.isConnected(.chatgpt) && !catalog().isConnected(.chatgpt))
        func run(_ id: String, _ c: ModelCatalog) -> String { Settings.resolve(id, preferred: "claude-opus-5-5", ready: { $0 == .chatgpt }, catalog: c) }
        #expect(["smart", "balanced", "cheap", "claude-haiku-5-5"].map { run($0, c) } == ["chatgpt/gpt-6.3-astra", "chatgpt/gpt-6.2-sol", "chatgpt/gpt-6-luna", "chatgpt/gpt-6-luna"])
        // A model picked with an API key stays the same model.
        #expect(run("gpt-6.1-terra", c) == "chatgpt/gpt-6.1-terra")
        // A smaller plan: the nearest it offers, its default when there is nothing near.
        let small = planCatalog(["gpt-6.1-terra"])
        #expect(["smart", "balanced", "cheap"].map { run($0, small) } == Array(repeating: "chatgpt/gpt-6.1-terra", count: 3))
        #expect(run("smart", catalog()) == "chatgpt/default")
    }

    @Test func thePlanNeverFallsBackToAPaidKey() {
        let c = planCatalog(["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna"])
        #expect(c.fallback(after: "chatgpt/gpt-6.3-astra") == "chatgpt/gpt-6.2-sol" && c.fallback(after: "chatgpt/gpt-6.2-sol") == "chatgpt/gpt-6-luna" && c.fallback(after: "chatgpt/gpt-6-luna") == nil)
        // With an OpenAI key too, a plan model and every tier under it stay on the plan.
        for id in ["chatgpt/gpt-6.3-astra", "cheap", "balanced", "smart"] {
            #expect(Settings.resolve(id, preferred: "chatgpt/gpt-6.3-astra", ready: { $0 == .chatgpt || $0 == .openai || $0 == .anthropic }, catalog: c).hasPrefix("chatgpt/"))
        }
        // A used-up plan is the user's to fix: not an API error, so nothing retries it or moves on.
        #expect(!((CodexPlanClient.PlanError.usageLimit(resets: nil) as Error) is AnthropicClient.APIError))
    }

    @Test @MainActor func thePlanIsCalledWithoutThePrefixAndBilledAtNothing() {
        #expect(AnthropicClient.planBody(["model": "chatgpt/gpt-6.1-terra", "max_tokens": 5])["model"] as? String == "gpt-6.1-terra")
        let r = AnthropicClient.planReply(["model": "gpt-6.1-terra", "_model": "gpt-6.1-terra", "usage": ["input_tokens": 9]])
        #expect(r["_model"] as? String == "chatgpt/gpt-6.1-terra" && AnthropicClient.planReply(r)["_model"] as? String == "chatgpt/gpt-6.1-terra")
        let p = planCatalog(["gpt-6.1-terra"]).price("chatgpt/gpt-6.1-terra")
        #expect(p?.0 == 0 && p?.1 == 0 && p?.2 == 0)
        #expect(Spend.prices("gpt-6.1-terra")?.1 ?? 0 > 0)   // the same model with an API key does cost
    }

    @Test @MainActor func planUsageKeepsItsTokensAtNoCost() {
        let id = "chatgpt/gpt-test-\(UUID().uuidString.prefix(6))", before = Spend.shared.monthTotals
        let cost = Spend.shared.record(AnthropicClient.planReply(["_model": ModelCatalog.bare(id), "usage": ["input_tokens": 1200, "output_tokens": 34]]), model: id, agentID: "test", kind: "chat")
        let after = Spend.shared.monthTotals
        #expect(cost == 0 && after.cost == before.cost && after.input - before.input == 1200 && after.output - before.output == 34)
        #expect(after.unpriced?[id] == nil && after.byModel[id] == 0)
    }

    @Test func costsAreFreeKnownOrUnknownButNeverMadeUp() {
        let c = catalog()
        c.store(.ollama, [Model(id: "local"), Model(id: "big:cloud", hosted: true)], base: "http://127.0.0.1:11434")
        c.store(.openrouter, [Model(id: "a/b", price: [3, 15, 0.3])], base: "")
        func free(_ id: String) -> Bool? { c.price(id).map { $0.0 == 0 && $0.1 == 0 } }
        #expect(free("ollama/local") == true && free("ollama/big:cloud") == nil && free("custom/anything") == nil && c.price("openrouter/a/b")?.1 == 15)
        // Files from before unknown prices existed still load, and counts add up.
        var a = try? JSONDecoder().decode(Spend.Bucket.self, from: Data(#"{"input":1,"output":1,"cacheRead":0,"cacheWrite":0,"searches":0,"calls":1,"cost":0.5,"byModel":{"claude-opus-5-5":0.5}}"#.utf8))
        #expect(a?.unpriced == nil && a?.cost == 0.5)
        var b = Spend.Bucket(); b.unpriced = ["custom/m": 2]
        a?.add(b); a?.add(b)
        #expect(a?.unpriced == ["custom/m": 4] && a?.cost == 0.5)
    }

    @Test func onlyThePrivateNetworkMayGoWithoutEncryption() throws {
        func url(_ s: String) -> String? { try? ModelCatalog.address(s).get().absoluteString }
        #expect(url("localhost:8000/v1/") == "http://localhost:8000/v1" && url("192.168.1.20:8000/v1") == "http://192.168.1.20:8000/v1")
        #expect(url("llm.example.com/v1/chat/completions") == "https://llm.example.com/v1" && url("http://studio.local:1234") == "http://studio.local:1234")
        for bad in ["http://llm.example.com/v1", "http://8.8.8.8/v1", "http://172.32.0.1", "http://127.0.0.1.evil.com", "https://user:pw@x.com", "https://x.com/v1?key=1", "ftp://x.com", ""] { #expect(url(bad) == nil) }
        #expect(["10.0.0.1", "172.16.0.1", "172.31.255.1", "169.254.1.1", "::1", "fd00::1", "127.0.0.1"].allSatisfy(ModelCatalog.isPrivate))
    }

    /// Claude 5.6 refuses a chat whose instructions or tools changed after it thought about them.
    @MainActor @Test func aChatWhoseSetupChangedKeepsGoing() throws {
        let client = AnthropicClient()
        func sent() throws -> (thinking: [String: Any], betas: String) {
            let r = try client.request(["model": "claude-opus-5-6", "messages": [["role": "user", "content": "hi"]]], apiKey: "test", stream: true)
            let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
            return (try #require(body["thinking"] as? [String: Any]), r.value(forHTTPHeaderField: "anthropic-beta") ?? "")
        }
        var r = try sent()
        #expect(r.thinking["block_binding"] == nil && !r.betas.contains("thinking-binding"))
        let error = "messages.1.content.0: The thinking block is bound to a different conversation. See display and thinking options."
        #expect(client.adapt(to: error))
        r = try sent()
        #expect((r.thinking["block_binding"] as? [String: String]) == ["prefix_mismatch_behavior": "drop_block"])
        #expect(r.thinking["type"] as? String == "adaptive" && r.thinking["display"] as? String == "updates" && r.betas.contains("thinking-binding-controls-2026-08-01"))
        #expect(Settings.fallback(after: "claude-opus-5-6") == "claude-sonnet-5-6" && Settings.fallback(after: "claude-sonnet-5-6") == "claude-haiku-5-5")
        #expect(Spend.prices("claude-opus-5-6")?.0 == 4 && Spend.prices("claude-opus-5-6")?.2 == 0.20 && Settings.shortLabel("claude-sonnet-5-6") == "Claude Sonnet 5.6")
    }

    @Test func aLostConnectionIsNoticedSoonAndLongThinkingIsNotCutOff() {
        #expect((1...4).map(AnthropicClient.patience) == [60, 120, 300, 300])
        #expect(AnthropicClient.dropped(URLError(.timedOut)))
        #expect(AnthropicClient.dropped(URLError(.networkConnectionLost)))
        #expect(!AnthropicClient.dropped(URLError(.notConnectedToInternet)))
        #expect(!AnthropicClient.dropped(AnthropicClient.APIError(status: 401, message: "invalid x-api-key")))
    }

    @Test func aSearchGivenUpIsTakenOut() {
        let search: [String: Any] = ["type": "server_tool_use", "id": "s1", "name": "code_execution"], look: [String: Any] = ["type": "tool_use", "id": "t1", "name": "look"]
        let result: [String: Any] = ["type": "tool_result", "tool_use_id": "t1", "content": "ok"], word: [String: Any] = ["type": "text", "text": "Iris is done."]
        let inner: [String: Any] = ["type": "server_tool_use", "id": "s2", "name": "web_search", "caller": ["type": "code_execution", "tool_id": "s1"]], found: [String: Any] = ["type": "web_search_tool_result", "tool_use_id": "s2"]
        func types(_ m: [[String: Any]]) -> [[String]] { m.map { ($0["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String } } }
        func turn(_ role: String, _ blocks: [String: Any]...) -> [String: Any] { ["role": role, "content": blocks] }
        // Still to run: left as it is, and nothing may be added.
        let going = [turn("user", word), turn("assistant", search, look), turn("user", result)]
        #expect(AnthropicClient.waiting(in: going.suffix(2)) == ["s1"])
        #expect(types(AnthropicClient.settled(going)) == [["text"], ["server_tool_use", "tool_use"], ["tool_result"]])
        #expect(types(AnthropicClient.settled([turn("user", word), turn("assistant", search)])) == [["text"], ["server_tool_use"]])
        // Its result came with the next turn.
        let done = going + [turn("assistant", ["type": "code_execution_tool_result", "tool_use_id": "s1"], word), turn("user", word)]
        #expect(AnthropicClient.waiting(in: done[...]).isEmpty && types(AnthropicClient.settled(done)) == types(done))
        // Given up: the user said something else.
        #expect(types(AnthropicClient.settled([turn("user", word), turn("assistant", search, inner, found, look), turn("user", result, word)])) == [["text"], ["tool_use"], ["tool_result", "text"]])
        #expect(types(AnthropicClient.settled([turn("user", word), turn("assistant", ["type": "thinking"], search), turn("user", word)])) == [["text"], ["text"], ["text"]])
    }
}

/// With the engine tests, which connect their stand-in model in the one place a custom model is kept: there they take turns. In a
/// suite of its own this ran beside them, and emptied that place under a run that was using it.
extension EngineTests {
    /// A server with a small context drops the start of the prompt without a word. The agent's instructions are gone then, so its
    /// tool calls must not run.
    @Test func aCutPromptStopsBeforeAnyToolRuns() async throws {
        let (listener, port) = try await ModelsTests.serve(ModelsTests.sse.replacingOccurrences(of: "\n", with: "\n\n"))   // says it read 209 tokens
        defer { listener.cancel(); ModelCatalog.shared.update(.custom) { $0 = nil } }
        ModelCatalog.shared.store(.custom, [ModelCatalog.Model(id: "cut")], base: "http://127.0.0.1:\(port)")
        func ask(_ system: String) async throws -> (tools: Int, error: CompatibleClient.APIError?) {
            var tools = 0
            do {
                _ = try await CompatibleClient().stream(["model": "custom/cut", "max_tokens": 100, "system": system, "messages": [["role": "user", "content": "Go"]]], key: "") {
                    switch $0 { case .blockDone, .toolInputDelta: tools += 1; default: break }
                }
                return (tools, nil)
            } catch let e as CompatibleClient.APIError { return (tools, e) }
        }
        let cut = try await ask(String(repeating: "rule ", count: 10_000))
        #expect(cut.tools == 0 && cut.error?.status == CompatibleClient.APIError.plain && cut.error?.message.contains("nothing was done") == true)
        // A prompt it read in full runs its calls as usual.
        let whole = try await ask("Be brief.")
        #expect(whole.tools == 4 && whole.error == nil)
    }
}
