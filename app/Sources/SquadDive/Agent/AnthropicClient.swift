import Foundation
import os

/// Messages API client over raw HTTPS (Swift has no official Anthropic SDK), with SSE streaming.
/// Content blocks are rebuilt verbatim from the stream (incl. thinking signatures) so they can be echoed back unchanged.
/// This is also the one entry point for every model call: OpenAI models are routed to `OpenAIClient` and the other providers'
/// to `CodexPlanClient` (the user's ChatGPT plan) or `CompatibleClient`, which speak the same request/reply shape. Model ids are resolved against the keys present (see `Settings.resolve`).
final class AnthropicClient: @unchecked Sendable {
    struct APIError: Error, LocalizedError {
        /// Status of an error whose message is already a full sentence for the user, and that trying again won't fix.
        static let plain = -1
        let status: Int; let message: String
        var retryAfter: Double?
        var errorDescription: String? { status > 0 ? "API \(status): \(message)" : message }
        var retryable: Bool { status == 429 || status == 529 || status >= 500 || status == 0 || message.contains("overloaded") }
    }

    enum Event {
        case textDelta(String)
        case thinkingDelta(String)
        case toolStarted(id: String, name: String)
        case serverTool(name: String)
        /// The server began summarizing older context (compaction).
        case compacting
        /// Something the user should know about how this model is being used.
        case notice(String)
        /// A content block finished streaming. For tool_use blocks, `input` is parsed; `invalidJSON` flags a bad input.
        case blockDone(block: [String: Any], invalidJSON: Bool)
        /// The next piece of a tool call's input JSON, as it streams.
        case toolInputDelta(id: String, json: String)
    }

    /// One for the whole squad: agents that start together share the connection that was opened for the first of them.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 900
        return URLSession(configuration: c)
    }()

    private var session: URLSession { Self.session }

    private static let lastWarm = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])
    /// Opens the connection to the API ahead of a request (DNS, TCP, TLS), so the request that follows starts
    /// streaming sooner. Free: it carries no key and no tokens.
    static func preconnect(openAI: Bool = false) {
        let host = openAI ? "api.openai.com" : "api.anthropic.com"
        let due = lastWarm.withLock { w in
            guard Date().timeIntervalSince(w[host] ?? .distantPast) > 20 else { return false }
            w[host] = Date()
            return true
        }
        guard due else { return }
        var req = URLRequest(url: URL(string: "https://\(host)/")!)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 5
        (openAI ? OpenAIClient.session : session).dataTask(with: req).resume()
    }

    /// Optional features turned off for the rest of the process if the API rejects them.
    private(set) var useFallbacks = true
    private(set) var useProgressUpdates = true
    private(set) var useCompaction = true
    private(set) var useToolClearing = true
    /// Set when this chat's instructions or tools changed after Claude thought about them (an app was connected, SquadDive was
    /// restarted). Claude refuses such thinking unless asked to leave it out.
    private(set) var dropsStaleThinking = false
    private let openai = OpenAIClient()
    private let compatible = CompatibleClient()

    private enum Route { case anthropic(key: String), openai(key: String), plan, compatible(key: String) }

    /// Resolves the model and finds which client runs it, with the provider's key.
    private func route(_ body: inout [String: Any], apiKey: String?) throws -> Route {
        let s = Settings.shared
        let model = s.resolve(body["model"] as? String ?? s.model)
        body["model"] = model
        let p = Settings.provider(of: model)
        if p == .openai {
            guard let k = s.openAIKey else { throw APIError(status: 401, message: "No OpenAI API key. Add one in Settings › AI model.") }
            return .openai(key: k)
        }
        if p.isOther {
            guard let k = s.key(for: p) else { throw APIError(status: APIError.plain, message: "\(p.label) isn't set up. Add it in Settings › AI model.") }
            return p == .chatgpt ? .plan : .compatible(key: k)
        }
        guard let k = (apiKey?.isEmpty == false ? apiKey : nil) ?? s.apiKey else {
            throw APIError(status: 401, message: "No Anthropic API key. Add one in Settings › AI model.")
        }
        return .anthropic(key: k)
    }

    /// The API refuses `is_error` on a result that carries a picture, and a failed `act` step sends one so the agent
    /// can see what went wrong. The text already says what failed, so only the flag goes.
    static func withoutPictureErrors(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { m in
            guard let blocks = m["content"] as? [[String: Any]] else { return m }
            var m = m
            m["content"] = blocks.map { b -> [String: Any] in
                guard b["type"] as? String == "tool_result", b["is_error"] as? Bool == true, let parts = b["content"] as? [[String: Any]],
                      parts.contains(where: { $0["type"] as? String != "text" }) else { return b }
                var b = b; b.removeValue(forKey: "is_error"); return b
            }
            return m
        }
    }

    /// A call on the ChatGPT plan. Codex knows its models without our prefix; the reply gets it back, so the plan's usage is
    /// never counted at the price of the same model with an API key.
    private static func plan(_ body: [String: Any], onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        planReply(try await CodexPlanClient.shared.stream(planBody(body), onEvent: onEvent))
    }
    static func planBody(_ body: [String: Any]) -> [String: Any] {
        var b = body; b["model"] = ModelCatalog.bare(body["model"] as? String ?? ""); return b
    }
    static func planReply(_ reply: [String: Any]) -> [String: Any] {
        var r = reply
        for k in ["model", "_model"] { if let m = r[k] as? String, !m.hasPrefix("chatgpt/") { r[k] = "chatgpt/\(m)" } }
        return r
    }

    /// The server tools (a search, its code) in `messages` that have no result yet. They run with the next request, and until
    /// then the user's side may hold nothing but the results of the other tools.
    static func waiting(in messages: ArraySlice<[String: Any]>) -> Set<String> {
        var open: Set<String> = []
        for b in messages.flatMap({ $0["content"] as? [[String: Any]] ?? [] }) {
            if b["type"] as? String == "server_tool_use", let id = b["id"] as? String { open.insert(id) }
            else if let id = b["tool_use_id"] as? String { open.remove(id) }
        }
        return open
    }

    /// Takes out server tools whose turn was given up before they ran: something else was said after them. With one left in,
    /// every later request in the thread would be refused.
    static func settled(_ messages: [[String: Any]]) -> [[String: Any]] {
        let open = waiting(in: messages[...])
        guard !open.isEmpty else { return messages }
        var out = messages
        for (i, m) in messages.enumerated() where m["role"] as? String == "assistant" && i + 1 < messages.count {
            guard let blocks = m["content"] as? [[String: Any]] else { continue }
            let said = messages[(i + 1)...].contains { n in
                n["role"] as? String == "user" && (n["content"] as? [[String: Any]]).map { $0.contains { $0["type"] as? String != "tool_result" } } ?? true
            }
            var gone = Set(blocks.compactMap { $0["id"] as? String }).intersection(open)
            guard said, !gone.isEmpty else { continue }
            // What its code had called goes with it.
            for b in blocks where gone.contains((b["caller"] as? [String: Any])?["tool_id"] as? String ?? "") { if let id = b["id"] as? String { gone.insert(id) } }
            var kept = blocks.filter { b in !["id", "tool_use_id"].contains { gone.contains(b[$0] as? String ?? "") } }
            if kept.allSatisfy({ ["thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }) { kept = [["type": "text", "text": "[Stopped before this was done.]"]] }
            out[i]["content"] = kept
        }
        return out
    }

    /// History written by another provider's model, made valid for Claude: encrypted OpenAI reasoning is dropped, and its
    /// tool calls (which Claude never issued) become plain text, with their results, so nothing is lost.
    static func forClaude(_ messages: [[String: Any]]) -> [[String: Any]] {
        guard messages.contains(where: { m in (m["content"] as? [[String: Any]])?.isEmpty == true || (m["content"] as? [[String: Any]] ?? []).contains { $0["_p"] != nil || $0["type"] as? String == "openai_reasoning" } })
        else { return messages }
        var foreign: [String: String] = [:]
        var out: [[String: Any]] = []
        for m in messages {
            guard var blocks = m["content"] as? [[String: Any]] else { out.append(m); continue }
            blocks = blocks.flatMap { b -> [[String: Any]] in
                switch b["type"] as? String {
                case "openai_reasoning": return []
                case "tool_use" where b["_p"] != nil:
                    let id = b["id"] as? String ?? "", name = b["name"] as? String ?? ""
                    foreign[id] = name
                    let args = (try? JSONSerialization.data(withJSONObject: b["input"] as? [String: Any] ?? [:], options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    return [["type": "text", "text": "[Called \(name) \(args.prefix(4000))]"]]
                case "tool_result" where foreign[b["tool_use_id"] as? String ?? ""] != nil:
                    let name = foreign[b["tool_use_id"] as? String ?? ""] ?? "tool"
                    let err = b["is_error"] as? Bool == true ? " (error)" : ""
                    if let s = b["content"] as? String { return [["type": "text", "text": "[Result of \(name)\(err)]\n\(s)"]] }
                    return [["type": "text", "text": "[Result of \(name)\(err)]"]] + (b["content"] as? [[String: Any]] ?? [])
                default:
                    var c = b; c.removeValue(forKey: "_p"); return [c]
                }
            }
            if blocks.isEmpty { continue }
            if var last = out.last, last["role"] as? String == m["role"] as? String, var lc = last["content"] as? [[String: Any]] {
                lc += blocks; last["content"] = lc; out[out.count - 1] = last
            } else {
                var n = m; n["content"] = blocks; out.append(n)
            }
        }
        return out
    }

    func request(_ body: [String: Any], apiKey: String, stream: Bool) throws -> URLRequest {
        var b = body
        if let m = b["messages"] as? [[String: Any]] { b["messages"] = Self.withoutPictureErrors(Self.settled(Self.forClaude(m))) }
        var betas: [String] = []
        let model = b["model"] as? String ?? ""
        if useFallbacks, !model.contains("haiku") {
            b["fallbacks"] = "default"
            betas.append("server-side-fallback-2026-07-01")
        }
        if useProgressUpdates, !model.contains("haiku") {
            b["thinking"] = ["type": "adaptive", "display": "updates"]
            betas.append("thinking-display-updates-2026-08-18")
        } else {
            b["thinking"] = ["type": "adaptive"]
        }
        if dropsStaleThinking, var t = b["thinking"] as? [String: Any] {
            t["block_binding"] = ["prefix_mismatch_behavior": "drop_block"]
            b["thinking"] = t
            betas.append("thinking-binding-controls-2026-08-01")
        }
        // Server-side compaction: once the context nears the trigger, the API summarizes older turns into a
        // `compaction` block. We echo the full content back; the API drops everything before that block.
        let structured = (b["output_config"] as? [String: Any])?["format"] != nil
        // `_clearOldTools` (Live mode): once the context passes 30k tokens, the API drops old tool results, mostly
        // screenshots, at least 10k tokens at a time so the prompt cache is rebuilt rarely.
        let clearOld = b.removeValue(forKey: "_clearOldTools") as? Bool == true && useToolClearing
        if !structured, b["context_management"] == nil, clearOld || useCompaction {
            var edits: [[String: Any]] = []
            if clearOld {
                edits.append(["type": "clear_tool_uses_20250919",
                              "trigger": ["type": "input_tokens", "value": 30_000],
                              "keep": ["type": "tool_uses", "value": 6],
                              "clear_at_least": ["type": "input_tokens", "value": 10_000]])
                betas.append("context-management-2025-06-27")
            }
            if useCompaction {
                edits.append(["type": "compact_20260112"])
                betas.append("compact-2026-01-12")
            }
            b["context_management"] = ["edits": edits]
        }
        if stream { b["stream"] = true }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if !betas.isEmpty { req.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = try JSONSerialization.data(withJSONObject: b, options: .sortedKeys)   // see OpenAIClient.request
        return req
    }

    /// Disables an optional feature if a 400 names it. Returns true if the request should be retried.
    func adapt(to message: String) -> Bool {
        let m = message.lowercased()
        Logger(subsystem: "com.agentos.shell", category: "agent").info("api 400, adapting: \(message.prefix(300), privacy: .public)")
        if !dropsStaleThinking, m.contains("bound to a different conversation") { dropsStaleThinking = true; return true }
        if useFallbacks, m.contains("fallback") { useFallbacks = false; return true }
        if useProgressUpdates, m.contains("display") || m.contains("thinking-display") { useProgressUpdates = false; return true }
        if useToolClearing, m.contains("clear_tool_uses") || m.contains("context-management") || m.contains("context_management") {
            useToolClearing = false; return true
        }
        if useCompaction, m.contains("context_management") || m.contains("compact") { useCompaction = false; return true }
        return false
    }

    // MARK: Streaming

    /// Streams one Messages request. `onEvent` fires as text, thinking and tool blocks arrive.
    /// Returns the complete message (content, stop_reason, usage) once the stream ends.
    func stream(_ body: [String: Any], apiKey: String? = nil, onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        var body = body
        let key: String
        switch try route(&body, apiKey: apiKey) {
        case .openai(let k): return try await openai.stream(body, apiKey: k, onEvent: onEvent)
        case .plan: return try await Self.plan(body, onEvent: onEvent)
        case .compatible(let k): return try await compatible.stream(body, key: k, onEvent: onEvent)
        case .anthropic(let k): key = k
        }
        var attempt = 0
        // Test hook: SQUADDIVE_TEST_OVERLOAD=<model> makes that model answer 529 (exercises the fallback chain).
        if let m = ProcessInfo.processInfo.environment["SQUADDIVE_TEST_OVERLOAD"], m == body["model"] as? String {
            throw APIError(status: 529, message: "overloaded_error: Overloaded (test)")
        }
        while true {
            attempt += 1
            var req = try request(body, apiKey: key, stream: true)
            req.timeoutInterval = Self.patience(attempt)
            var emittedAny = false
            do {
                let (bytes, resp) = try await session.bytes(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 {
                    var raw = Data()
                    for try await b in bytes { raw.append(b); if raw.count > 20_000 { break } }
                    let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
                    let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: raw.prefix(500), as: UTF8.self)
                    if status == 400, adapt(to: msg) { continue }
                    let retryAfter = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? "")
                    let err = APIError(status: status, message: msg)
                    if err.retryable, attempt < 4 { try await backoff(attempt, retryAfter); continue }
                    throw err
                }

                var message: [String: Any] = [:]
                var blocks: [Int: [String: Any]] = [:]
                var partialJSON: [Int: String] = [:]
                var eventName = ""
                for try await line in bytes.lines {
                    if line.hasPrefix("event:") { eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    guard let data = payload.data(using: .utf8),
                          let ev = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                    let type = ev["type"] as? String ?? eventName
                    // Test hook: SQUADDIVE_TEST_DROP=1 loses the connection once, right after the first tool call has streamed.
                    if Self.dropsOnce, type == "message_delta", emittedAny { Self.dropsOnce = false; throw URLError(.networkConnectionLost) }
                    switch type {
                    case "message_start":
                        message = ev["message"] as? [String: Any] ?? [:]
                    case "content_block_start":
                        let i = ev["index"] as? Int ?? blocks.count
                        var block = ev["content_block"] as? [String: Any] ?? [:]
                        if block["type"] as? String == "tool_use" || block["type"] as? String == "server_tool_use" {
                            partialJSON[i] = ""
                            if block["type"] as? String == "server_tool_use" {
                                await onEvent(.serverTool(name: block["name"] as? String ?? "web"))
                            }
                            if block["type"] as? String == "tool_use" {
                                await onEvent(.toolStarted(id: block["id"] as? String ?? "", name: block["name"] as? String ?? ""))
                                emittedAny = true
                            }
                        }
                        if block["type"] as? String == "text", block["text"] == nil { block["text"] = "" }
                        if block["type"] as? String == "compaction" { await onEvent(.compacting) }
                        blocks[i] = block
                    case "content_block_delta":
                        let i = ev["index"] as? Int ?? 0
                        guard var block = blocks[i], let delta = ev["delta"] as? [String: Any] else { continue }
                        switch delta["type"] as? String {
                        case "text_delta":
                            let t = delta["text"] as? String ?? ""
                            block["text"] = (block["text"] as? String ?? "") + t
                            await onEvent(.textDelta(t)); emittedAny = true
                        case "thinking_delta":
                            let t = delta["thinking"] as? String ?? ""
                            block["thinking"] = (block["thinking"] as? String ?? "") + t
                            if !t.isEmpty { await onEvent(.thinkingDelta(t)); emittedAny = true }
                        case "signature_delta":
                            block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
                        case "input_json_delta":
                            let piece = delta["partial_json"] as? String ?? ""
                            partialJSON[i, default: ""] += piece
                            if !piece.isEmpty, block["type"] as? String == "tool_use", let id = block["id"] as? String {
                                await onEvent(.toolInputDelta(id: id, json: piece))
                            }
                        case "citations_delta":
                            var cites = block["citations"] as? [Any] ?? []
                            if let c = delta["citation"] { cites.append(c) }
                            block["citations"] = cites
                        default:
                            // Unknown delta kinds (e.g. compaction): append string fields, set the rest,
                            // so the block can be echoed back verbatim.
                            for (k, v) in delta where k != "type" {
                                if let t = v as? String { block[k] = (block[k] as? String ?? "") + t } else { block[k] = v }
                            }
                        }
                        blocks[i] = block
                    case "content_block_stop":
                        let i = ev["index"] as? Int ?? 0
                        guard var block = blocks[i] else { continue }
                        var invalid = false
                        if let raw = partialJSON[i] {
                            if raw.trimmingCharacters(in: .whitespaces).isEmpty { block["input"] = [String: Any]() }
                            else if let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] { block["input"] = obj }
                            else { block["input"] = [String: Any](); invalid = true }
                        }
                        blocks[i] = block
                        await onEvent(.blockDone(block: block, invalidJSON: invalid))
                    case "message_delta":
                        if let d = ev["delta"] as? [String: Any] {
                            for (k, v) in d where !(v is NSNull) { message[k] = v }
                        }
                        if let u = ev["usage"] as? [String: Any] {
                            var usage = message["usage"] as? [String: Any] ?? [:]
                            for (k, v) in u where !(v is NSNull) { usage[k] = v }
                            message["usage"] = usage
                        }
                    case "error":
                        let e = ev["error"] as? [String: Any] ?? [:]
                        throw APIError(status: 0, message: "\(e["type"] as? String ?? "error"): \(e["message"] as? String ?? "stream error")")
                    default:
                        break // ping, message_stop
                    }
                }
                message["content"] = blocks.keys.sorted().compactMap { blocks[$0] }
                message["_model"] = body["model"]
                return message
            } catch let e as APIError {
                // A mid-stream failure can be retried only if nothing was surfaced (no tool may have started yet).
                if e.retryable, !emittedAny, attempt < 4 { try await backoff(attempt, nil); continue }
                throw e
            } catch {
                if (error as? URLError) != nil, !emittedAny, attempt < 4 { try await backoff(attempt, nil); continue }
                throw error
            }
        }
    }

    /// One non-streaming request (used for max_tokens: 0 cache keep-alives). No retries.
    func send(_ body: [String: Any], apiKey: String? = nil) async throws -> [String: Any] {
        var body = body
        let req: URLRequest
        switch try route(&body, apiKey: apiKey) {
        case .openai(let k): return try await openai.send(body, apiKey: k)
        case .plan: return try await Self.plan(body) { _ in }
        case .compatible(let k): return try await compatible.stream(body, key: k) { _ in }
        case .anthropic(let k): req = try request(body, apiKey: k, stream: false)
        }
        let (data, resp) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw APIError(status: status, message: ((json["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)")
        }
        var out = json; out["_model"] = body["model"]
        return out
    }

    nonisolated(unsafe) private static var dropsOnce = ProcessInfo.processInfo.environment["SQUADDIVE_TEST_DROP"] == "1"

    /// How long a stream may say nothing at all before it counts as dead. Claude pings while it thinks, so silence is
    /// nearly always a lost connection; each retry waits longer, in case it isn't.
    static func patience(_ attempt: Int) -> TimeInterval { [60, 120][safe: attempt - 1] ?? 300 }

    /// A connection that was lost on the way, as opposed to a Mac that is offline or a key that is wrong.
    static func dropped(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotParseResponse, .badServerResponse].contains(e.code)
    }

    /// Lost on the way or not even started because there is no network: both happen when a Mac wakes up.
    static func lost(_ error: Error) -> Bool {
        dropped(error) || [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed]
            .contains((error as? URLError)?.code ?? .unknown)
    }

    private func backoff(_ attempt: Int, _ retryAfter: Double?) async throws {
        let wait = retryAfter ?? pow(2, Double(attempt))
        try await Task.sleep(nanoseconds: UInt64(min(wait, 20) * 1_000_000_000))
    }
}
