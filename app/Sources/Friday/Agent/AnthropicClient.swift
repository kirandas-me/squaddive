import Foundation

/// Messages API client over raw HTTPS (Swift has no official Anthropic SDK), with SSE streaming.
/// Content blocks are rebuilt verbatim from the stream (incl. thinking signatures) so they can be echoed back unchanged.
final class AnthropicClient: @unchecked Sendable {
    struct APIError: Error, LocalizedError {
        let status: Int; let message: String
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
        /// A content block finished streaming. For tool_use blocks, `input` is parsed; `invalidJSON` flags a bad input.
        case blockDone(block: [String: Any], invalidJSON: Bool)
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 900
        return URLSession(configuration: c)
    }()

    /// Optional features turned off for the rest of the process if the API rejects them.
    private(set) var useFallbacks = true
    private(set) var useProgressUpdates = true
    private(set) var useCompaction = true

    private func request(_ body: [String: Any], apiKey: String, stream: Bool) throws -> URLRequest {
        var b = body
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
        // Server-side compaction: once the context nears the trigger, the API summarizes older turns into a
        // `compaction` block. We echo the full content back; the API drops everything before that block.
        let structured = (b["output_config"] as? [String: Any])?["format"] != nil
        if useCompaction, !structured, b["context_management"] == nil {
            b["context_management"] = ["edits": [["type": "compact_20260112"]]]
            betas.append("compact-2026-01-12")
        }
        if stream { b["stream"] = true }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if !betas.isEmpty { req.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = try JSONSerialization.data(withJSONObject: b)
        return req
    }

    /// Disables an optional feature if a 400 names it. Returns true if the request should be retried.
    private func adapt(to message: String) -> Bool {
        let m = message.lowercased()
        if useFallbacks, m.contains("fallback") { useFallbacks = false; return true }
        if useProgressUpdates, m.contains("display") || m.contains("thinking-display") { useProgressUpdates = false; return true }
        if useCompaction, m.contains("context_management") || m.contains("compact") { useCompaction = false; return true }
        return false
    }

    // MARK: Streaming

    /// Streams one Messages request. `onEvent` fires as text, thinking and tool blocks arrive.
    /// Returns the complete message (content, stop_reason, usage) once the stream ends.
    func stream(_ body: [String: Any], apiKey: String, onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        var attempt = 0
        // Test hook: FRIDAY_TEST_OVERLOAD=<model> makes that model answer 529 (exercises the fallback chain).
        if let m = ProcessInfo.processInfo.environment["FRIDAY_TEST_OVERLOAD"], m == body["model"] as? String {
            throw APIError(status: 529, message: "overloaded_error: Overloaded (test)")
        }
        while true {
            attempt += 1
            let req = try request(body, apiKey: apiKey, stream: true)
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
                            partialJSON[i, default: ""] += delta["partial_json"] as? String ?? ""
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
    func send(_ body: [String: Any], apiKey: String) async throws -> [String: Any] {
        let req = try request(body, apiKey: apiKey, stream: false)
        let (data, resp) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw APIError(status: status, message: ((json["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)")
        }
        return json
    }

    private func backoff(_ attempt: Int, _ retryAfter: Double?) async throws {
        let wait = retryAfter ?? pow(2, Double(attempt))
        try await Task.sleep(nanoseconds: UInt64(min(wait, 20) * 1_000_000_000))
    }
}
