import Foundation
import os

/// OpenAI Responses API client. It takes the same Messages-shaped request the rest of SquadDive builds
/// (system, messages with content blocks, tools, output_config) and returns the same Messages-shaped reply
/// (content blocks, stop_reason, usage), emitting the same stream events. So every agent, chat, group, heartbeat
/// and background job runs on OpenAI models without knowing the difference.
///
/// Runs stateless (`store: false`): reasoning comes back encrypted and is replayed with the conversation, so
/// a reasoning model keeps its chain of thought across tool calls.
final class OpenAIClient: @unchecked Sendable {
    typealias Event = AnthropicClient.Event
    typealias APIError = AnthropicClient.APIError

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 900
        return URLSession(configuration: c)
    }()

    private var session: URLSession { Self.session }

    /// Optional request features, turned off for the rest of the process if the API rejects them.
    private var useSummaries = true
    private var useEncryptedReasoning = true
    private var effortCap: String?

    // MARK: Request translation

    func translate(_ body: [String: Any], stream: Bool) -> [String: Any] {
        let model = body["model"] as? String ?? "gpt-6.2-sol"
        var out: [String: Any] = ["model": model, "store": false, "parallel_tool_calls": true]
        if let s = body["system"] as? String { out["instructions"] = s }
        else if let blocks = body["system"] as? [[String: Any]] {
            out["instructions"] = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n\n")
        }
        out["input"] = Self.input(from: body["messages"] as? [[String: Any]] ?? [], model: model)
        let tools = Self.tools(from: body["tools"] as? [[String: Any]] ?? [])
        if !tools.isEmpty { out["tools"] = tools }
        if let max = body["max_tokens"] as? Int { out["max_output_tokens"] = Swift.max(16, max) }

        let config = body["output_config"] as? [String: Any] ?? [:]
        var reasoning: [String: Any] = [:]
        if var effort = config["effort"] as? String {
            if !["none", "minimal", "low", "medium", "high", "xhigh", "max"].contains(effort) { effort = "medium" }
            if let cap = effortCap, ["xhigh", "max"].contains(effort) { effort = cap }
            reasoning["effort"] = effort
        }
        if useSummaries { reasoning["summary"] = "auto" }
        if !reasoning.isEmpty { out["reasoning"] = reasoning }
        if useEncryptedReasoning { out["include"] = ["reasoning.encrypted_content"] }
        if let format = config["format"] as? [String: Any], format["type"] as? String == "json_schema",
           let schema = format["schema"] as? [String: Any] {
            out["text"] = ["format": ["type": "json_schema", "name": "output", "schema": schema, "strict": false]]
        }
        if stream { out["stream"] = true }
        return out
    }

    /// Messages → Responses input items. Handles content from either provider, so a chat can switch models mid-way.
    static func input(from messages: [[String: Any]], model: String) -> [[String: Any]] {
        // Server-side compaction (Claude) leaves a summary block; everything before it is dropped, as the API would.
        var start = 0
        var summary: String?
        for (i, m) in messages.enumerated() where m["role"] as? String == "assistant" {
            for b in m["content"] as? [[String: Any]] ?? [] where b["type"] as? String == "compaction" {
                start = i; summary = (b["content"] as? String) ?? Self.text(of: b["content"])
            }
        }
        var items: [[String: Any]] = []
        if let summary, !summary.isEmpty {
            items.append(["role": "user", "content": [["type": "input_text", "text": "\(summaryStart)\n\(summary)"]]])
        }
        for m in messages[start...] {
            let role = m["role"] as? String ?? "user"
            if let s = m["content"] as? String {
                items.append(role == "assistant" ? assistantText(s) : ["role": "user", "content": [["type": "input_text", "text": s]]])
                continue
            }
            var blocks = m["content"] as? [[String: Any]] ?? []
            if m["role"] as? String == "assistant", let c = blocks.firstIndex(where: { $0["type"] as? String == "compaction" }) {
                blocks = Array(blocks[(c + 1)...])
            }
            if role == "user" {
                var parts: [[String: Any]] = []
                for b in blocks {
                    if b["type"] as? String == "tool_result" {
                        items.append(["type": "function_call_output", "call_id": b["tool_use_id"] as? String ?? "",
                                      "output": toolOutput(b)])
                    } else if let p = userPart(b) { parts.append(p) }
                }
                if !parts.isEmpty { items.append(["role": "user", "content": parts]) }
            } else {
                var pendingText = ""
                var out: [[String: Any]] = []
                func flush() { if !pendingText.isEmpty { out.append(assistantText(pendingText)); pendingText = "" } }
                for b in blocks {
                    switch b["type"] as? String {
                    case "text":
                        pendingText += (pendingText.isEmpty ? "" : "\n") + (b["text"] as? String ?? "")
                    case "tool_use":
                        flush()
                        let args = (try? JSONSerialization.data(withJSONObject: b["input"] as? [String: Any] ?? [:], options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                        out.append(["type": "function_call", "call_id": b["id"] as? String ?? "", "name": b["name"] as? String ?? "", "arguments": args])
                    case "openai_reasoning":
                        flush()
                        // Encrypted reasoning only replays on the model that wrote it.
                        if b["model"] as? String == model, var item = b["item"] as? [String: Any] {
                            item.removeValue(forKey: "status")
                            out.append(item)
                        }
                    default:
                        break // thinking, server tool blocks, citations: provider-specific, not replayable here
                    }
                }
                flush()
                // A reasoning item must be followed by the item it led to; drop a trailing one.
                while out.last?["type"] as? String == "reasoning" { out.removeLast() }
                items += out
            }
        }
        return items
    }

    private static func assistantText(_ t: String) -> [String: Any] {
        ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": t]]]
    }

    private static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    /// A user-side content block as an input part (text, image, PDF).
    private static func userPart(_ b: [String: Any]) -> [String: Any]? {
        switch b["type"] as? String {
        case "text":
            return ["type": "input_text", "text": b["text"] as? String ?? ""]
        case "image":
            let src = b["source"] as? [String: Any] ?? [:]
            if src["type"] as? String == "url", let u = src["url"] as? String { return ["type": "input_image", "image_url": u] }
            guard let data = src["data"] as? String else { return nil }
            return ["type": "input_image", "image_url": "data:\(src["media_type"] as? String ?? "image/png");base64,\(data)"]
        case "document":
            let src = b["source"] as? [String: Any] ?? [:]
            if src["type"] as? String == "text" { return ["type": "input_text", "text": src["data"] as? String ?? ""] }
            guard let data = src["data"] as? String else { return nil }
            let mime = src["media_type"] as? String ?? "application/pdf"
            return ["type": "input_file", "filename": b["title"] as? String ?? "document.pdf", "file_data": "data:\(mime);base64,\(data)"]
        default:
            return nil
        }
    }

    /// A tool result as a function_call_output `output`: plain text, or a list of parts when it carries images.
    private static func toolOutput(_ b: [String: Any]) -> Any {
        let isError = b["is_error"] as? Bool == true
        if let s = b["content"] as? String { return isError ? "Error: \(s)" : s }
        let blocks = b["content"] as? [[String: Any]] ?? []
        if blocks.allSatisfy({ $0["type"] as? String == "text" }) {
            let t = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return isError ? "Error: \(t)" : t
        }
        var parts = blocks.compactMap { userPart($0) }
        if isError { parts.insert(["type": "input_text", "text": "Error:"], at: 0) }
        return parts
    }

    /// Tool definitions → Responses tools. Claude's built-in tools (bash, the file editor, the computer toolset)
    /// become function tools with the same names and inputs, so the same executors run them.
    static func tools(from defs: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var webSearch = false
        func fn(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String] = []) {
            out.append(["type": "function", "name": name, "description": desc, "strict": false,
                        "parameters": ["type": "object", "properties": props, "required": required]])
        }
        for d in defs {
            let type = d["type"] as? String ?? ""
            if let schema = d["input_schema"] as? [String: Any], let name = d["name"] as? String {
                var params = schema
                if params["type"] == nil { params["type"] = "object" }
                if params["properties"] == nil { params["properties"] = [String: Any]() }
                out.append(["type": "function", "name": name, "description": d["description"] as? String ?? "",
                            "parameters": params, "strict": false])
            } else if type.hasPrefix("bash_") {
                fn("bash", "Run a command in a persistent shell session on the user's Mac. Working directory and environment persist between calls. Returns stdout and stderr. Set restart to true to start a fresh session.",
                   ["command": ["type": "string"], "restart": ["type": "boolean"]])
            } else if type.hasPrefix("text_editor_") {
                fn("str_replace_based_edit_tool",
                   "View, create and edit files. view: show a file with line numbers (optionally view_range [start, end]) or list a directory. create: write file_text to path. str_replace: replace old_str (must match exactly once) with new_str. insert: insert insert_text after line insert_line (0 = top).",
                   ["command": ["type": "string", "enum": ["view", "create", "str_replace", "insert"]],
                    "path": ["type": "string", "description": "absolute path"],
                    "file_text": ["type": "string"], "old_str": ["type": "string"], "new_str": ["type": "string"],
                    "insert_line": ["type": "integer"], "insert_text": ["type": "string"],
                    "view_range": ["type": "array", "items": ["type": "integer"]]],
                   ["command", "path"])
            } else if type.hasPrefix("computer_toolset_") {
                let configs = d["configs"] as? [String: Any] ?? [:]
                for (name, desc, props, req) in computerTools {
                    if (configs[name] as? [String: Any])?["enabled"] as? Bool == false { continue }
                    fn(name, desc, props, req)
                }
            } else if type.hasPrefix("web_search_") {
                if !webSearch { out.append(["type": "web_search"]); webSearch = true }
            }
            // web_fetch: OpenAI's web_search also opens pages, so it covers both.
        }
        return out
    }

    private static let point: [String: Any] = ["type": "array", "items": ["type": "integer"], "description": "[x, y] in pixels of the latest screenshot"]
    private static let mods: [String: Any] = ["type": "string", "description": "modifier keys to hold, e.g. \"shift\" or \"cmd+shift\""]
    static let computerTools: [(String, String, [String: Any], [String])] = [
        ("screenshot", "Capture the screen. Coordinates for other computer actions are pixels in this image.", [:], []),
        ("zoom", "Capture a region of the screen at full resolution.", ["region": ["type": "array", "items": ["type": "integer"], "description": "[x0, y0, x1, y1] in screenshot pixels"]], ["region"]),
        ("left_click", "Click at a point (or where the pointer is).", ["coordinate": point, "text": mods], []),
        ("right_click", "Right-click at a point.", ["coordinate": point, "text": mods], []),
        ("middle_click", "Middle-click at a point.", ["coordinate": point, "text": mods], []),
        ("double_click", "Double-click at a point.", ["coordinate": point, "text": mods], []),
        ("triple_click", "Triple-click at a point.", ["coordinate": point, "text": mods], []),
        ("left_click_drag", "Drag from start_coordinate to coordinate.", ["start_coordinate": point, "coordinate": point, "text": mods], ["start_coordinate", "coordinate"]),
        ("mouse_move", "Move the pointer.", ["coordinate": point], ["coordinate"]),
        ("left_mouse_down", "Press the left mouse button.", [:], []),
        ("left_mouse_up", "Release the left mouse button.", [:], []),
        ("cursor_position", "Report the pointer position.", [:], []),
        ("scroll", "Scroll at a point.", ["coordinate": point, "scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                                          "scroll_amount": ["type": "integer"]], ["scroll_direction"]),
        ("type", "Type text with the keyboard.", ["text": ["type": "string"]], ["text"]),
        ("key", "Press a key or combination, e.g. \"Return\", \"cmd+c\", \"cmd+shift+t\".", ["text": ["type": "string"], "repeat": ["type": "integer"]], ["text"]),
        ("hold_key", "Hold a key for a duration in seconds.", ["text": ["type": "string"], "duration": ["type": "number"]], ["text", "duration"]),
        ("wait", "Wait a number of seconds.", ["duration": ["type": "number"]], ["duration"]),
    ]

    // MARK: Response translation

    /// A finished output item as a Messages content block (nil for items with no history value).
    private static func block(from item: [String: Any], model: String) -> (block: [String: Any], invalid: Bool)? {
        switch item["type"] as? String {
        case "message":
            let parts = item["content"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }.joined()
            let refusal = parts.compactMap { $0["type"] as? String == "refusal" ? $0["refusal"] as? String : nil }.joined()
            if !refusal.isEmpty { return (["type": "text", "text": refusal, "_refusal": true], false) }
            return (["type": "text", "text": text], false)
        case "function_call":
            let raw = (item["arguments"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var input: [String: Any] = [:]
            var invalid = false
            if !raw.isEmpty {
                if let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] { input = obj } else { invalid = true }
            }
            return (["type": "tool_use", "id": item["call_id"] as? String ?? item["id"] as? String ?? UUID().uuidString,
                     "name": item["name"] as? String ?? "", "input": input, "_p": "openai"], invalid)
        case "reasoning":
            guard item["encrypted_content"] != nil else { return nil }
            return (["type": "openai_reasoning", "item": item, "model": model], false)
        default:
            return nil // web_search_call etc.: shown live, not replayed
        }
    }

    private static func message(from response: [String: Any], blocks: [[String: Any]], model: String) -> [String: Any] {
        let output = response["output"] as? [[String: Any]] ?? []
        var content = blocks
        if content.isEmpty, !output.isEmpty { content = output.compactMap { block(from: $0, model: model)?.block } }
        let searches = output.filter { $0["type"] as? String == "web_search_call" }.count
        var stop = "end_turn"
        if content.contains(where: { $0["type"] as? String == "tool_use" }) { stop = "tool_use" }
        else if content.contains(where: { $0["_refusal"] as? Bool == true }) { stop = "refusal" }
        else if response["status"] as? String == "incomplete" {
            let reason = (response["incomplete_details"] as? [String: Any])?["reason"] as? String ?? ""
            stop = reason == "content_filter" ? "refusal" : "max_tokens"
        }
        content = content.map { var b = $0; b.removeValue(forKey: "_refusal"); return b }
        let u = response["usage"] as? [String: Any] ?? [:]
        let total = u["input_tokens"] as? Int ?? 0
        let cached = (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        var usage: [String: Any] = ["input_tokens": max(0, total - cached), "cache_read_input_tokens": cached,
                                    "cache_creation_input_tokens": 0, "output_tokens": u["output_tokens"] as? Int ?? 0]
        if searches > 0 { usage["server_tool_use"] = ["web_search_requests": searches] }
        return ["role": "assistant", "model": model, "_model": model, "content": content, "stop_reason": stop, "usage": usage]
    }

    // MARK: Fitting

    /// How much a model takes, by our own count: learned when it turned something down as too long, since OpenAI's list of models
    /// doesn't say.
    private static let limits = OSAllocatedUnfairLock(initialState: [String: Int]())

    static func isTooLong(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["context_length", "context length", "context window", "maximum context"].contains { m.contains($0) }
    }

    /// Everything a request carries, by our own count.
    private static func size(_ request: [String: Any]) -> Int { CompatibleClient.tokens([request["input"] ?? [], request["tools"] ?? [], request["instructions"] ?? ""] as [Any]) }

    /// Makes a conversation fit as `CompatibleClient.shorten` does: older results shrink to a line, then the oldest exchanges go,
    /// then the oldest steps of a single long one. A call and its result, and a thought and what it led to, stay or go together.
    static func shorten(_ items: [[String: Any]], to budget: Int) -> [[String: Any]] {
        var m = items, size = CompatibleClient.tokens(m)
        guard size > budget else { return m }
        let isResult = { (i: [String: Any]) in i["type"] as? String == "function_call_output" }
        for (n, i) in m.indices.filter({ isResult(m[$0]) }).dropLast(3).enumerated() {
            if size <= budget * 7 / 10, n % 4 == 0 { break }
            let before = CompatibleClient.tokens(m[i])
            m[i]["output"] = "[Older result left out to save space. Run the tool again if you need it.]"
            size -= before - CompatibleClient.tokens(m[i])
        }
        let isUser = { (i: [String: Any]) in i["role"] as? String == "user" }
        let summary = ((m.first?["content"] as? [[String: Any]])?.first?["text"] as? String)?.hasPrefix(summaryStart) == true ? 1 : 0
        while CompatibleClient.tokens(m) > budget {
            let starts = m.indices.filter { $0 >= summary && isUser(m[$0]) }
            guard starts.count > 1 else { break }
            m.removeSubrange(summary..<starts[1])
        }
        while CompatibleClient.tokens(m) > budget, let ask = m.indices.first(where: { $0 >= summary && isUser(m[$0]) }) {
            guard let next = m.indices.first(where: { $0 > ask + 1 && isResult(m[$0 - 1]) && !isResult(m[$0]) }) else { break }
            m.removeSubrange((ask + 1)..<next)
        }
        return m
    }

    private static let summaryStart = "Summary of the earlier conversation:"

    /// The request as it is sent, cut to what the model is known to take.
    private func fitted(_ body: [String: Any], stream: Bool) -> (request: [String: Any], cut: Bool) {
        var out = translate(body, stream: stream)
        guard let limit = Self.limits.withLock({ $0[out["model"] as? String ?? ""] }), Self.size(out) > limit else { return (out, false) }
        let items = out["input"] as? [[String: Any]] ?? [], whole = Self.size(out)
        out["input"] = Self.shorten(items, to: limit - (whole - CompatibleClient.tokens(items)))
        return (out, Self.size(out) < whole)
    }

    /// The model turned `sent` down as too long: from now on it gets less. False when there was nothing left to cut.
    private func cutShorter(_ sent: [String: Any], body: [String: Any], stream: Bool) -> Bool {
        let size = Self.size(sent)
        Self.limits.withLock { $0[sent["model"] as? String ?? ""] = size * 3 / 4 }
        return Self.size(fitted(body, stream: stream).request) < size
    }

    // MARK: HTTP

    private func request(_ translated: [String: Any], apiKey: String) throws -> URLRequest {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "authorization")
        // Sorted keys: both providers reuse a cached prompt only when the same request is written byte for byte the same.
        req.httpBody = try JSONSerialization.data(withJSONObject: translated, options: .sortedKeys)
        return req
    }

    /// Turns off an optional feature a 400 names. Returns true if the request should be retried.
    private func adapt(to message: String) -> Bool {
        let m = message.lowercased()
        if effortCap == nil, m.contains("effort") || m.contains("xhigh") || m.contains("'max'") { effortCap = "high"; return true }
        if useSummaries, m.contains("summary") { useSummaries = false; return true }
        if useEncryptedReasoning, m.contains("encrypted_content") || m.contains("include") { useEncryptedReasoning = false; return true }
        return false
    }

    private static func errorMessage(_ data: Data, status: Int) -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((json["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: data.prefix(500), as: UTF8.self).ifEmpty("HTTP \(status)")
    }

    func stream(_ body: [String: Any], apiKey: String, onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        let model = body["model"] as? String ?? ""
        var attempt = 0, told = false
        while true {
            attempt += 1
            let (sent, cut) = fitted(body, stream: true)
            if cut, !told { told = true; await onEvent(.notice("Left out older parts of this chat to fit \(model)")) }
            var req = try request(sent, apiKey: apiKey)
            // It says less while it thinks than Claude does, so silence is given longer.
            req.timeoutInterval = max(120, AnthropicClient.patience(attempt))
            var emittedAny = false
            do {
                let (bytes, resp) = try await session.bytes(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 {
                    var raw = Data()
                    for try await b in bytes { raw.append(b); if raw.count > 20_000 { break } }
                    let msg = Self.errorMessage(raw, status: status)
                    if status == 400, Self.isTooLong(msg) { throw APIError(status: status, message: msg) }
                    if status == 400, adapt(to: msg) { continue }
                    let retryAfter = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? "")
                    let err = APIError(status: status, message: msg)
                    if err.retryable, attempt < 4 { try await backoff(attempt, retryAfter); continue }
                    throw err
                }
                var done: [Int: [String: Any]] = [:]
                var final: [String: Any] = [:]
                for try await line in bytes.lines {
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let ev = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { continue }
                    switch ev["type"] as? String ?? "" {
                    case "response.output_item.added":
                        let item = ev["item"] as? [String: Any] ?? [:]
                        switch item["type"] as? String {
                        case "function_call":
                            await onEvent(.toolStarted(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? ""))
                            emittedAny = true
                        case "web_search_call":
                            await onEvent(.serverTool(name: "web_search"))
                        default: break
                        }
                    case "response.output_text.delta":
                        let t = ev["delta"] as? String ?? ""
                        if !t.isEmpty { await onEvent(.textDelta(t)); emittedAny = true }
                    case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                        let t = ev["delta"] as? String ?? ""
                        if !t.isEmpty { await onEvent(.thinkingDelta(t)); emittedAny = true }
                    case "response.reasoning_summary_part.added":
                        if (ev["summary_index"] as? Int ?? 0) > 0 { await onEvent(.thinkingDelta("\n\n")) }
                    case "response.output_item.done":
                        let item = ev["item"] as? [String: Any] ?? [:]
                        let i = ev["output_index"] as? Int ?? done.count
                        if let (b, invalid) = Self.block(from: item, model: model) {
                            done[i] = b
                            await onEvent(.blockDone(block: b, invalidJSON: invalid))
                        }
                    case "response.completed", "response.incomplete":
                        final = ev["response"] as? [String: Any] ?? [:]
                    case "response.failed":
                        let r = ev["response"] as? [String: Any] ?? [:]
                        let e = r["error"] as? [String: Any] ?? [:]
                        throw APIError(status: (e["code"] as? String) == "server_error" ? 500 : 0,
                                       message: "\(e["code"] as? String ?? "failed"): \(e["message"] as? String ?? "response failed")")
                    case "error":
                        let msg = ev["message"] as? String ?? ((ev["error"] as? [String: Any])?["message"] as? String) ?? "stream error"
                        let code = ev["code"] as? String ?? ((ev["error"] as? [String: Any])?["code"] as? String) ?? ""
                        throw APIError(status: code.contains("rate_limit") ? 429 : (code.contains("server") ? 500 : 0), message: msg)
                    default:
                        break
                    }
                }
                let blocks = done.keys.sorted().compactMap { done[$0] }
                return Self.message(from: final, blocks: blocks, model: model)
            } catch let e as APIError {
                if Self.isTooLong(e.message), !emittedAny, cutShorter(sent, body: body, stream: true) { attempt -= 1; continue }
                if e.retryable, !emittedAny, attempt < 4 { try await backoff(attempt, nil); continue }
                throw e
            } catch {
                if (error as? URLError) != nil, !emittedAny, attempt < 4 { try await backoff(attempt, nil); continue }
                throw error
            }
        }
    }

    func send(_ body: [String: Any], apiKey: String) async throws -> [String: Any] {
        let model = body["model"] as? String ?? ""
        // A zero-token request is a Claude cache keep-alive; OpenAI caches prompts on its own.
        if (body["max_tokens"] as? Int) == 0 { return ["content": [], "usage": [:], "_model": model] }
        var attempt = 0
        while true {
            attempt += 1
            let sent = fitted(body, stream: false).request
            let (data, resp) = try await session.data(for: request(sent, apiKey: apiKey))
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let blocks = (json["output"] as? [[String: Any]] ?? []).compactMap { Self.block(from: $0, model: model)?.block }
                return Self.message(from: json, blocks: blocks, model: model)
            }
            let msg = Self.errorMessage(data, status: status)
            if status == 400, Self.isTooLong(msg), cutShorter(sent, body: body, stream: false) { attempt -= 1; continue }
            if status == 400, adapt(to: msg) { continue }
            let err = APIError(status: status, message: msg)
            if err.retryable, attempt < 3 { try await backoff(attempt, nil); continue }
            throw err
        }
    }

    private func backoff(_ attempt: Int, _ retryAfter: Double?) async throws {
        let wait = retryAfter ?? pow(2, Double(attempt))
        try await Task.sleep(nanoseconds: UInt64(min(wait, 20) * 1_000_000_000))
    }
}
