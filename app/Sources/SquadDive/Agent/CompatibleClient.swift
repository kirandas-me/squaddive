import Foundation
import PDFKit

/// Chat-completions client for Gemini, OpenRouter and the user's own servers (see `ModelCatalog`). Like `OpenAIClient`, it takes
/// the Messages-shaped request the rest of SquadDive builds and returns the same reply and stream events.
///
/// Ollama is spoken to in its own API: only that one can set the context size, and its default (4,000 tokens on most Macs)
/// doesn't hold an agent's instructions. Its messages are turned into the same chunks, so one parser reads every server.
final class CompatibleClient: @unchecked Sendable {
    typealias Event = AnthropicClient.Event
    typealias APIError = AnthropicClient.APIError
    typealias Provider = Settings.Provider
    typealias Model = ModelCatalog.Model

    /// Optional request features a model's server has rejected, and what was learned about it. Kept until the app quits.
    struct Quirks: Equatable {
        /// 0 = max_tokens, 1 = max_completion_tokens, 2 = leave the limit to the server.
        var limitField = 0
        /// 0 = json_schema, 1 = json_object, 2 = only asked for in words.
        var format = 0
        var noEffort = false, noUsageOption = false, noTools = false, noPictures = false, noSearch = false, plainSchemas = false
        /// Real tokens per estimated token, from the last reply.
        var ratio = 1.0
    }

    /// A request ready to send, with what the user should know about it.
    struct Built { var body: [String: Any]; var notices: [String]; var estimate: Int }

    private static let lock = NSLock()
    private static var learned: [String: Quirks] = [:]
    static func quirks(_ id: String) -> Quirks { lock.withLock { learned[id] ?? Quirks() } }
    private static func learn(_ id: String, _ q: Quirks) { lock.withLock { learned[id] = q } }

    /// Notices already shown in this conversation.
    private var said: Set<String> = []

    // MARK: Request

    /// Messages request → chat completions. `id` is the full model id, `info` what its server says about it.
    static func build(_ body: [String: Any], id: String, info: Model?, quirks q: Quirks) throws -> Built {
        let p = Settings.provider(of: id), model = ModelCatalog.bare(id), name = ModelCatalog.shared.name(id)
        var notices: [String] = []
        let config = body["output_config"] as? [String: Any] ?? [:]
        let limit = body["max_tokens"] as? Int ?? 8000
        var out: [String: Any] = ["model": model, "stream": true]

        // Tools
        let asked = body["tools"] as? [[String: Any]] ?? []
        let blind = info?.vision == false || q.noPictures, toolless = info?.tools == false || q.noTools
        // Clicking at coordinates needs a picture of the screen, so a model that can't see isn't offered it.
        var tools = OpenAIClient.tools(from: asked.filter { !(blind && ($0["type"] as? String ?? "").hasPrefix("computer_toolset_")) }).compactMap { t -> [String: Any]? in
            guard t["type"] as? String == "function" else {
                return p == .openrouter && !q.noSearch ? ["type": "openrouter:web_search"] : nil   // the only hosted search among these
            }
            var f = t; f.removeValue(forKey: "type"); f.removeValue(forKey: "strict")
            if q.plainSchemas, let s = f["parameters"] as? [String: Any] { f["parameters"] = plainSchema(s) }
            return ["type": "function", "function": f]
        }
        if toolless, !tools.isEmpty {
            tools = []
            notices.append("\(name) can't use tools, so it can only chat")
        }
        if !tools.isEmpty { out["tools"] = tools }

        // System prompt
        var system = (body["system"] as? String) ?? (body["system"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n\n")
        if toolless, !asked.isEmpty {
            system += "\n\nImportant: the model running now can't use tools, so ignore every instruction about them. Answer from the conversation alone, never claim to have done something, and if the request needs an action on the Mac, say that this model can only chat and that another one can be picked in the model menu."
        }
        if let format = config["format"] as? [String: Any], format["type"] as? String == "json_schema", let schema = format["schema"] as? [String: Any] {
            if p == .ollama { out["format"] = schema }
            else if q.format == 0 { out["response_format"] = ["type": "json_schema", "json_schema": ["name": "output", "schema": schema]] }
            else if q.format == 1 { out["response_format"] = ["type": "json_object"] }
            if q.format > 0 { system += "\n\nReply with only a JSON object that fits this schema:\n\(json(schema))" }
        }

        // Effort
        if let effort = config["effort"] as? String, !q.noEffort {
            switch p {
            case .gemini: out["reasoning_effort"] = geminiEffort(effort, model)
            case .openrouter:
                guard info?.thinks != false else { break }
                let known = info?.efforts
                if let e = [effort, "high"].first(where: { known?.contains($0) ?? true }) { out["reasoning"] = ["effort": e] }
            case .ollama:
                // Thinking is slow on a Mac, so the fastest setting goes without.
                if info?.thinks == true { out["think"] = effort != "low" && effort != "none" }
            case .custom: out["reasoning_effort"] = effort
            default: break
            }
        }

        // Length of the reply
        let context = info?.context
        var room = limit
        if let c = context { room = min(room, max(1000, c / 4)) }
        if let m = info?.maxOutput { room = min(room, m) }
        switch q.limitField {
        case 0: out["max_tokens"] = room
        case 1: out["max_completion_tokens"] = room
        default: break
        }
        if !q.noUsageOption { out["stream_options"] = ["include_usage": true] }

        // Conversation
        var history = body["messages"] as? [[String: Any]] ?? []
        if toolless { history = AnthropicClient.forClaude(allForeign(history)) }   // earlier tool calls become text
        var messages = chatMessages(from: history, id: id, pictures: !blind, files: p == .openrouter)
        if !system.isEmpty { messages.insert(["role": "system", "content": system], at: 0) }

        // Fit
        let fixed = tokens(tools, q.ratio)
        var size = fixed + tokens(messages, q.ratio)
        if let c = context {
            let budget = c - min(room, 4000)
            if size > budget {
                let cut = shorten(messages, to: budget - fixed, ratio: q.ratio)
                messages = cut.messages; size = fixed + cut.size
                guard size <= budget else {
                    let how = p == .lmstudio ? " Load it in LM Studio with a longer context, or pick another model." : " Pick a model with a larger context."
                    throw APIError(status: APIError.plain, message: "\(name) can hold about \(short(c)) tokens, and this needs about \(short(size + min(room, 4000))).\(how)")
                }
                notices.append("Left out older parts of this chat to fit \(name)'s \(short(c)) token context")
            }
        }
        out["messages"] = messages
        if p == .ollama { out = ollama(out, context: contextSize(size + min(room, 4000), limit: context)) }
        return Built(body: out, notices: notices, estimate: max(1, Int(Double(size) / q.ratio)))
    }

    /// The nearest thinking level a Gemini model has: only some go past high, and only some below low.
    static func geminiEffort(_ effort: String, _ model: String) -> String {
        switch effort {
        case "xhigh", "max": return ["neon", "helium", "hydrogen"].contains(where: model.contains) ? "xhigh" : "high"
        case "minimal", "none": return ["helium", "lite", "3.6-flash"].contains(where: model.contains) ? "minimal" : "low"
        default: return effort
        }
    }

    private static func short(_ n: Int) -> String { n >= 1000 ? "\(Int((Double(n) / 1000).rounded()))k" : "\(n)" }

    /// Context to ask Ollama for. Changing it reloads the model, so it moves in big steps and starts where an agent has room to work.
    static func contextSize(_ needed: Int, limit: Int?) -> Int {
        min([32_768, 65_536, 131_072, 262_144].first { $0 >= needed } ?? 262_144, limit ?? 262_144)
    }

    private static func json(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Every tool call marked as another provider's, so `forClaude` writes it out as text.
    private static func allForeign(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { m in
            guard let blocks = m["content"] as? [[String: Any]] else { return m }
            var m = m
            m["content"] = blocks.map { b in var b = b; if b["type"] as? String == "tool_use" { b["_p"] = "text" }; return b }
            return m
        }
    }

    /// Messages history → chat messages. `OpenAIClient.input` does the reading (either provider's blocks, compaction), so both agree.
    static func chatMessages(from history: [[String: Any]], id: String, pictures: Bool = true, files: Bool = false) -> [[String: Any]] {
        // What this same model attached to its tool calls (thought signatures, reasoning) goes back with them.
        var extras: [String: [String: Any]] = [:]
        for m in history { for b in m["content"] as? [[String: Any]] ?? [] {
            if let x = b["_x"] as? [String: Any], x["model"] as? String == id, let call = b["id"] as? String { extras[call] = x }
        } }
        let gemini3 = Settings.provider(of: id) == .gemini && !id.contains("gemini-2")

        func part(_ c: [String: Any]) -> [String: Any] {
            switch c["type"] as? String {
            case "input_image":
                guard pictures else { return ["type": "text", "text": "[A picture was here. This model can't see pictures.]"] }
                return ["type": "image_url", "image_url": ["url": c["image_url"] as? String ?? ""]]
            case "input_file":
                let name = c["filename"] as? String ?? "document.pdf", data = c["file_data"] as? String ?? ""
                if files { return ["type": "file", "file": ["filename": name, "file_data": data]] }
                // Most servers take no files, so the text is read here.
                let text = Data(base64Encoded: data.components(separatedBy: "base64,").last ?? "").flatMap { PDFDocument(data: $0)?.string }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return ["type": "text", "text": text.isEmpty ? "[\(name) has no text in it that can be read]" : "[Text of \(name)]\n\(text.prefix(60_000))"]
            default: return ["type": "text", "text": c["text"] as? String ?? ""]
            }
        }
        /// Text alone goes as a plain string: some servers accept nothing else.
        func content(_ parts: [[String: Any]]) -> Any {
            parts.allSatisfy { $0["type"] as? String == "text" } ? parts.compactMap { $0["text"] as? String }.joined(separator: "\n") : parts
        }

        var out: [[String: Any]] = []
        var shown: [[String: Any]] = []   // pictures from tool results, which only a user message may carry
        func flush() {
            if !shown.isEmpty { out.append(["role": "user", "content": [["type": "text", "text": "Pictures from the tool results above:"]] + shown]); shown = [] }
        }
        for item in OpenAIClient.input(from: history, model: id) {
            switch item["type"] as? String {
            case "function_call_output":
                let parts = (item["output"] as? [[String: Any]])?.map(part)
                var text = item["output"] as? String ?? (parts ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                let images = (parts ?? []).filter { $0["type"] as? String != "text" }
                if !images.isEmpty { text += (text.isEmpty ? "" : "\n") + "(The picture follows below.)"; shown += images }
                out.append(["role": "tool", "tool_call_id": item["call_id"] as? String ?? "", "content": text])
            case "function_call", "message":
                flush()
                // One reply is one message: its text and all its calls.
                var m = out.last?["role"] as? String == "assistant" ? out.removeLast() : ["role": "assistant"]
                if item["type"] as? String == "message" {
                    let t = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                    m["content"] = [m["content"] as? String, t].compactMap { $0 }.joined(separator: "\n")
                } else {
                    let call = item["call_id"] as? String ?? "", x = extras[call]
                    var calls = m["tool_calls"] as? [[String: Any]] ?? []
                    var c: [String: Any] = ["id": call, "type": "function", "function": ["name": item["name"] ?? "", "arguments": item["arguments"] ?? "{}"]]
                    if let e = x?["extra_content"] { c["extra_content"] = e }
                    // Gemini refuses a call without its signature; this is Google's stand-in for calls another model made.
                    else if gemini3, calls.isEmpty { c["extra_content"] = ["google": ["thought_signature": "skip_thought_signature_validator"]] }
                    for k in ["reasoning_details", "reasoning_content"] { if let r = x?[k] { m[k] = r } }
                    calls.append(c); m["tool_calls"] = calls
                }
                out.append(m)
            case "reasoning": break
            default:
                let parts = (item["content"] as? [[String: Any]] ?? []).map(part)
                if shown.isEmpty { out.append(["role": "user", "content": content(parts)]) }
                else { let s = shown; shown = []; out.append(["role": "user", "content": [["type": "text", "text": "Pictures from the tool results above:"]] + s + parts]) }
            }
        }
        flush()
        return out
    }

    /// Chat-completions request → Ollama's own `/api/chat`.
    static func ollama(_ body: [String: Any], context: Int) -> [String: Any] {
        var out = body
        ["max_tokens", "max_completion_tokens", "stream_options"].forEach { out.removeValue(forKey: $0) }
        var options: [String: Any] = ["num_ctx": context]
        if let n = body["max_tokens"] ?? body["max_completion_tokens"] { options["num_predict"] = n }
        out["options"] = options
        out["truncate"] = false   // an error instead of silently losing the start of the conversation
        var names: [String: String] = [:]
        out["messages"] = (body["messages"] as? [[String: Any]] ?? []).map { m -> [String: Any] in
            var m = m
            if let parts = m["content"] as? [[String: Any]] {
                m["content"] = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                let images = parts.compactMap { (($0["image_url"] as? [String: Any])?["url"] as? String)?.components(separatedBy: "base64,") }.filter { $0.count == 2 }.map { $0[1] }
                if !images.isEmpty { m["images"] = images }
            } else if m["content"] == nil { m["content"] = "" }
            if let calls = m["tool_calls"] as? [[String: Any]] {
                m["tool_calls"] = calls.map { c -> [String: Any] in
                    let f = c["function"] as? [String: Any] ?? [:], id = c["id"] as? String ?? "", name = f["name"] as? String ?? ""
                    names[id] = name
                    let args = (try? JSONSerialization.jsonObject(with: Data((f["arguments"] as? String ?? "").utf8))) as? [String: Any] ?? [:]
                    return ["id": id, "function": ["name": name, "arguments": args]]
                }
            }
            if let r = m.removeValue(forKey: "reasoning_content") { m["thinking"] = r }
            m.removeValue(forKey: "reasoning_details")
            if let id = m["tool_call_id"] as? String, let n = names[id] { m["tool_name"] = n }
            return m
        }
        return out
    }

    /// The parts of JSON Schema every server understands.
    static func plainSchema(_ s: [String: Any]) -> [String: Any] {
        var out = s.filter { ["description", "enum", "required", "type"].contains($0.key) }
        if let types = s["type"] as? [String] { out["type"] = types.first { $0 != "null" } ?? "string" }
        if let e = s["enum"] as? [Any], !e.allSatisfy({ $0 is String }) { out.removeValue(forKey: "enum") }
        if let p = s["properties"] as? [String: Any] { out["properties"] = p.mapValues { plainSchema($0 as? [String: Any] ?? [:]) } }
        if let i = s["items"] as? [String: Any] { out["items"] = plainSchema(i) }
        if let any = (s["anyOf"] ?? s["oneOf"] ?? s["allOf"]) as? [[String: Any]], out["type"] == nil,
           let first = any.first(where: { $0["type"] as? String != "null" }) { out.merge(plainSchema(first)) { a, _ in a } }
        if out["type"] == nil { out["type"] = out["properties"] != nil ? "object" : "string" }
        if out["type"] as? String == "array", out["items"] == nil { out["items"] = ["type": "string"] }
        return out
    }

    // MARK: Fitting a small context

    /// Rough size in tokens: text by its length, a picture as a fixed amount.
    static func tokens(_ v: Any, _ ratio: Double = 1) -> Int {
        var bytes = 0, pictures = 0
        func walk(_ v: Any) {
            if let s = v as? String { if s.hasPrefix("data:image/") { pictures += 1 } else { bytes += s.utf8.count + 3 } }
            else if let d = v as? [String: Any] { for (k, x) in d { bytes += k.utf8.count + 4; walk(x) } }
            else if let a = v as? [Any] { a.forEach(walk) }
            else { bytes += 4 }
        }
        walk(v)
        return Int(Double(bytes) / 3.6 * ratio) + pictures * 1200
    }

    /// Makes a conversation fit: older tool results shrink to a line, then the oldest exchanges go. The system prompt, the latest
    /// request and the last results stay. It cuts well below the limit and in steps, so the server can reuse most of what it read.
    static func shorten(_ messages: [[String: Any]], to budget: Int, ratio: Double) -> (messages: [[String: Any]], size: Int) {
        var m = messages
        let goal = budget * 7 / 10
        var size = tokens(m, ratio)
        let results = m.indices.filter { m[$0]["role"] as? String == "tool" || Self.isPictures(m[$0]) }.dropLast(3)
        for (n, i) in results.enumerated() {
            if size <= goal, n % 4 == 0 { break }
            let before = tokens(m[i], ratio)
            m[i]["content"] = m[i]["role"] as? String == "tool" ? "[Older result left out to save space. Run the tool again if you need it.]" : "[Older pictures left out to save space.]"
            size -= max(0, before - tokens(m[i], ratio))
        }
        let first = m.first?["role"] as? String == "system" ? 1 : 0
        while size > budget {
            // An exchange runs from one real user message to the next.
            let starts = m.indices.filter { $0 >= first && m[$0]["role"] as? String == "user" && !Self.isPictures(m[$0]) }
            guard starts.count > 1 else { break }
            size -= m[first..<starts[1]].reduce(0) { $0 + tokens($1, ratio) }
            m.removeSubrange(first..<starts[1])
        }
        return (m, tokens(m, ratio))
    }

    private static func isPictures(_ m: [String: Any]) -> Bool {
        m["role"] as? String == "user" && ((m["content"] as? [[String: Any]])?.first?["text"] as? String)?.hasPrefix("Pictures from the tool results") == true
            && (m["content"] as? [[String: Any]] ?? []).dropFirst().allSatisfy { $0["type"] as? String != "text" }
    }

    // MARK: Reply

    /// Rebuilds a reply from its chunks and says what to show as they come.
    struct Reply {
        let id: String
        /// The caller asked for JSON: whatever a model wraps around it goes.
        var structured = false

        private enum Part { case text(String), call(Int) }
        private struct Call { var id: String, named: Bool, index: Int?, name = "", args = "", extra: Any?, started = false, done = false }
        private var parts: [Part] = []
        private var calls: [Call] = []
        private var usage: [String: Any] = [:]
        private var finish: String?
        private var thought = "", details: [[String: Any]] = []
        /// Some servers leave a model's thinking in the text, between <think> tags. nil = no text yet.
        private var inThink: Bool?
        private var held = ""

        init(id: String, structured: Bool = false) { self.id = id; self.structured = structured }

        mutating func feed(_ chunk: [String: Any]) throws -> [Event] {
            if let e = chunk["error"], !(e is NSNull) { throw CompatibleClient.streamError(e) }
            if let u = chunk["usage"] as? [String: Any] { usage.merge(u) { _, new in new } }
            guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { return [] }
            if let e = choice["error"], !(e is NSNull) { throw CompatibleClient.streamError(e) }
            if let f = choice["finish_reason"] as? String, !f.isEmpty { finish = f }
            var out: [Event] = []
            let d = (choice["delta"] ?? choice["message"]) as? [String: Any] ?? [:]
            if let r = (d["reasoning_content"] ?? d["reasoning"]) as? String, !r.isEmpty { thought += r; out.append(.thinkingDelta(r)) }
            for x in d["reasoning_details"] as? [[String: Any]] ?? [] { add(detail: x) }
            if let s = d["content"] as? String { out += text(s) }
            else { for p in d["content"] as? [[String: Any]] ?? [] { if let s = p["text"] as? String { out += text(s) } } }
            for c in d["tool_calls"] as? [[String: Any]] ?? [] { out += call(c) }
            return out
        }

        private mutating func text(_ s: String) -> [Event] {
            guard !s.isEmpty else { return [] }
            var out: [Event] = []
            func say(_ t: String) {
                guard !t.isEmpty else { return }
                if case .text(let old)? = parts.last { parts[parts.count - 1] = .text(old + t) } else { parts.append(.text(t)) }
                out.append(.textDelta(t))
            }
            if inThink == false { say(s); return out }
            held += s
            if inThink == nil {
                let t = held.drop(while: \.isWhitespace)
                if t.hasPrefix("<think>") { inThink = true; held = String(t.dropFirst(7)) }
                else if "<think>".hasPrefix(t) { return [] }   // could still be the tag
                else { inThink = false; let h = held; held = ""; say(h); return out }
            }
            if let end = held.range(of: "</think>") {
                let inside = String(held[..<end.lowerBound]), after = String(held[end.upperBound...].drop(while: \.isWhitespace))
                inThink = false; held = ""
                if !inside.isEmpty { thought += inside; out.append(.thinkingDelta(inside)) }
                say(after)
            } else if held.count > 8 {
                let now = String(held.dropLast(8))   // the closing tag may be arriving
                held = String(held.suffix(8)); thought += now; out.append(.thinkingDelta(now))
            }
            return out
        }

        /// Consecutive pieces of one reasoning block are joined; whole blocks keep their order.
        private mutating func add(detail x: [String: Any]) {
            guard var last = details.last, last["type"] as? String == x["type"] as? String, last["index"] as? Int == x["index"] as? Int, x["index"] is Int else { details.append(x); return }
            for (k, v) in x where !(v is NSNull) {
                if ["text", "summary", "data"].contains(k), let more = v as? String { last[k] = (last[k] as? String ?? "") + more } else { last[k] = v }
            }
            details[details.count - 1] = last
        }

        private mutating func call(_ c: [String: Any]) -> [Event] {
            var out: [Event] = []
            let f = c["function"] as? [String: Any] ?? [:]
            let sent = (c["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }, index = (c["index"] ?? f["index"]) as? Int
            let name = f["name"] as? String ?? ""
            // Which call a piece belongs to: by its id, else by its place. Some servers give every parallel call place 0, or no id.
            var i: Int?
            if let sent { i = calls.lastIndex { $0.id == sent } ?? calls.lastIndex { !$0.named && $0.index == index && !$0.done } }
            else if let index { i = calls.lastIndex { $0.index == index } }
            else if name.isEmpty || !(calls.last.map { CompatibleClient.object($0.args) != nil } ?? true) { i = calls.indices.last }
            if i == nil {
                // The next call began, so the ones before it are complete and can start running.
                for k in calls.indices where CompatibleClient.object(calls[k].args) != nil { out += close(k) }
                calls.append(Call(id: sent ?? "call_" + UUID().uuidString.prefix(12).lowercased(), named: sent != nil, index: index, extra: nil))
                i = calls.count - 1
                parts.append(.call(i!))
            }
            let k = i!
            if calls[k].name.isEmpty { calls[k].name = name }
            if let e = c["extra_content"], !(e is NSNull) { calls[k].extra = e }
            if !calls[k].started, !calls[k].name.isEmpty { calls[k].started = true; out.append(.toolStarted(id: calls[k].id, name: calls[k].name)) }
            let piece = f["arguments"] as? String ?? (f["arguments"] as? [String: Any]).map(CompatibleClient.json) ?? ""
            if !piece.isEmpty, !calls[k].done { calls[k].args += piece; out.append(.toolInputDelta(id: calls[k].id, json: piece)) }
            return out
        }

        private func block(_ k: Int) -> (block: [String: Any], invalid: Bool) {
            let c = calls[k], raw = c.args.trimmingCharacters(in: .whitespacesAndNewlines)
            let input = raw.isEmpty || raw == "null" ? [:] : CompatibleClient.object(raw)
            var b: [String: Any] = ["type": "tool_use", "id": c.id, "name": c.name, "input": input ?? [:], "_p": Settings.provider(of: id).rawValue]
            if let e = c.extra { b["_x"] = ["model": id, "extra_content": e] }
            return (b, input == nil)
        }

        private mutating func close(_ k: Int) -> [Event] {
            guard !calls[k].done, !calls[k].name.isEmpty else { return [] }
            calls[k].done = true
            let (b, invalid) = block(k)
            return [.blockDone(block: b, invalidJSON: invalid)]
        }

        /// The end of the stream. `done` is the server's own end mark; without one or a reason to stop, the connection was cut.
        mutating func end(done: Bool) throws -> (events: [Event], message: [String: Any]) {
            guard done || finish != nil else { throw APIError(status: 0, message: "The connection ended before the reply was complete.") }
            var out: [Event] = []
            if !held.isEmpty {
                if inThink == true { thought += held; out.append(.thinkingDelta(held)) } else { parts.append(.text(held)); out.append(.textDelta(held)) }
                held = ""
            }
            for k in calls.indices { out += close(k) }
            var content: [[String: Any]] = []
            var first = true
            for p in parts {
                switch p {
                case .text(var t):
                    if structured, let a = t.firstIndex(of: "{"), let z = t.lastIndex(of: "}"), a < z, CompatibleClient.object(String(t[a...z])) != nil { t = String(t[a...z]) }
                    guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let b: [String: Any] = ["type": "text", "text": t]
                    content.append(b); out.append(.blockDone(block: b, invalidJSON: false))
                case .call(let k):
                    guard !calls[k].name.isEmpty else { continue }
                    var b = block(k).block
                    // Reasoning goes back with the calls it led to.
                    if first, !details.isEmpty || !thought.isEmpty {
                        var x = b["_x"] as? [String: Any] ?? ["model": id]
                        if details.isEmpty { x["reasoning_content"] = thought } else { x["reasoning_details"] = details }
                        b["_x"] = x
                    }
                    first = false
                    content.append(b)
                }
            }
            var stop = "end_turn"
            if content.contains(where: { $0["type"] as? String == "tool_use" }) { stop = "tool_use" }
            else if finish == "length" { stop = "max_tokens" }
            else if finish == "content_filter" { stop = "refusal" }
            return (out, ["role": "assistant", "model": id, "_model": id, "content": content, "stop_reason": stop, "usage": tally()])
        }

        private func tally() -> [String: Any] {
            guard !usage.isEmpty else { return [:] }
            let prompt = usage["prompt_tokens"] as? Int ?? 0, d = usage["prompt_tokens_details"] as? [String: Any] ?? [:]
            let cached = d["cached_tokens"] as? Int ?? 0, written = d["cache_write_tokens"] as? Int ?? 0
            // Gemini counts its thinking only in the total.
            let output = max(usage["completion_tokens"] as? Int ?? 0, (usage["total_tokens"] as? Int ?? 0) - prompt)
            var u: [String: Any] = ["input_tokens": max(0, prompt - cached - written), "cache_read_input_tokens": cached,
                                    "cache_creation_input_tokens": written, "output_tokens": output]
            if let c = usage["cost"] as? Double { u["cost_usd"] = c }   // OpenRouter says what it charged
            if let n = (usage["server_tool_use_details"] as? [String: Any])?["web_search_requests"] as? Int, n > 0 { u["server_tool_use"] = ["web_search_requests": n] }
            return u
        }
    }

    static func object(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }

    /// One line of Ollama's stream as a chat-completions chunk.
    static func chunk(fromOllama line: [String: Any]) -> [String: Any] {
        if line["error"] != nil { return line }
        let m = line["message"] as? [String: Any] ?? [:]
        var delta: [String: Any] = ["content": m["content"] as? String ?? ""]
        if let t = m["thinking"] as? String { delta["reasoning_content"] = t }
        if let calls = m["tool_calls"] { delta["tool_calls"] = calls }
        var choice: [String: Any] = ["delta": delta]
        var out: [String: Any] = [:]
        if line["done"] as? Bool == true {
            choice["finish_reason"] = line["done_reason"] as? String ?? "stop"
            out["usage"] = ["prompt_tokens": line["prompt_eval_count"] as? Int ?? 0, "completion_tokens": line["eval_count"] as? Int ?? 0,
                            "prompt_tokens_details": ["cached_tokens": line["prompt_eval_cached_count"] as? Int ?? 0]]
        }
        out["choices"] = [choice]
        return out
    }

    // MARK: Errors

    /// The words in an error reply, whichever way the server wraps them (Ollama puts JSON inside a string, Gemini an array around it).
    static func errorMessage(_ data: Data, status: Int) -> String {
        func words(_ v: Any?) -> String? {
            if let s = v as? String { return (s.hasPrefix("{") ? words(try? JSONSerialization.jsonObject(with: Data(s.utf8))) : nil) ?? s.ifEmpty("HTTP \(status)") }
            if let a = v as? [Any] { return words(a.first) }
            guard let d = v as? [String: Any] else { return nil }
            // OpenRouter's own message is often just "Provider returned error"; the provider's words are underneath.
            if let raw = (d["metadata"] as? [String: Any])?["raw"] as? String, !raw.isEmpty { return "\(d["message"] as? String ?? "Error"): \(words(raw) ?? raw)" }
            return words(d["error"]) ?? words(d["message"]) ?? words(d["detail"])
        }
        return words(try? JSONSerialization.jsonObject(with: data)) ?? String(decoding: data.prefix(500), as: UTF8.self).ifEmpty("HTTP \(status)")
    }

    private static func streamError(_ e: Any) -> APIError {
        let code = (e as? [String: Any])?["code"] as? Int ?? 0
        let data = (try? JSONSerialization.data(withJSONObject: ["error": e])) ?? Data()
        return APIError(status: code, message: errorMessage(data, status: code))
    }

    /// Turns off the feature an error names, if this request used it. Returns true if the request should be tried again.
    static func adapt(_ q: inout Quirks, to message: String, sent: [String: Any], estimate: Int) -> Bool {
        let m = message.lowercased()
        func says(_ words: String...) -> Bool { words.contains(where: m.contains) }
        let tools = sent["tools"] as? [[String: Any]] ?? []
        let format = sent["response_format"] != nil
        let limit = sent["max_tokens"] != nil || sent["max_completion_tokens"] != nil

        // Too long: servers that count for us make the next estimate right, so the conversation is cut to fit.
        if says("context size", "context length", "context_length", "context window", "maximum context") {
            if limit, says("completion", "max_tokens") { q.limitField = 2; return true }
            let real = m.firstMatch(of: #/(\d+) tokens\)|n_prompt_tokens"?: ?(\d+)|requested (\d+)|resulted in (\d+)/#).flatMap { Int($0.1 ?? $0.2 ?? $0.3 ?? $0.4 ?? "") }
            if let real, Double(real) / Double(estimate) > q.ratio * 1.03 { q.ratio = min(4, Double(real) / Double(estimate) * 1.02); return true }
            return false
        }
        if tools.contains(where: { $0["type"] as? String != "function" }), says("web_search", "openrouter:", "server tool") { q.noSearch = true; return true }
        if !q.noTools, !tools.isEmpty, says("not support tool", "support tool use", "support tools", "tool choice requires", "tool-call-parser", "not support function", "tools is not supported", "tools are not supported") {
            q.noTools = true; return true
        }
        if !q.noPictures, says("image", "vision", "multimodal", "mmproj"), json(sent["messages"] ?? []).contains("image_url") || json(sent["messages"] ?? []).contains("\"images\"") {
            q.noPictures = true; return true
        }
        if !q.noEffort, sent["reasoning_effort"] != nil || sent["reasoning"] != nil || sent["think"] != nil, says("reasoning", "effort", "think") { q.noEffort = true; return true }
        if !q.noUsageOption, sent["stream_options"] != nil, says("stream_options", "include_usage") { q.noUsageOption = true; return true }
        if limit, says("max_completion_tokens", "max_tokens", "maxoutputtokens", "max output") {
            q.limitField = sent["max_tokens"] != nil && says("max_completion_tokens") ? 1 : 2; return true
        }
        if format, says("response_format", "json_schema", "json_object", "structured", "schema") { q.format += 1; return true }
        if !q.plainSchemas, !tools.isEmpty, says("schema", "parameters", "function_declarations", "properties", "unknown name") { q.plainSchemas = true; return true }
        return false
    }

    // MARK: HTTP

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        // A model on this Mac may first have to load and then read a long prompt before its first word.
        c.timeoutIntervalForRequest = 600
        c.timeoutIntervalForResource = 3600
        return URLSession(configuration: c, delegate: ModelCatalog.NoRedirects(), delegateQueue: nil)
    }()

    private static func request(_ body: [String: Any], _ p: Provider, base: String, key: String) throws -> URLRequest {
        guard let url = URL(string: p == .ollama ? "\(base)/api/chat" : p == .lmstudio ? "\(base)/v1/chat/completions" : "\(base)/chat/completions") else { throw URLError(.badURL) }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        r.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)   // see OpenAIClient.request
        return r
    }

    func stream(_ body: [String: Any], key: String, onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        let (id, info) = await ModelCatalog.shared.info(body["model"] as? String ?? "")
        // A zero-token request is a Claude cache keep-alive.
        if body["max_tokens"] as? Int == 0 { return ["content": [], "usage": [:], "_model": id] }
        let p = Settings.provider(of: id)
        guard let base = ModelCatalog.shared.base(p), !ModelCatalog.bare(id).isEmpty, !["smart", "balanced", "cheap"].contains(ModelCatalog.bare(id)) else {
            throw APIError(status: APIError.plain, message: "\(p.label) hasn't listed its models yet. Press Check in Settings › General › Brain.")
        }
        let structured = (body["output_config"] as? [String: Any])?["format"] != nil
        var attempt = 0, changes = 0
        while true {
            attempt += 1
            var q = Self.quirks(id)
            let built = try Self.build(body, id: id, info: info, quirks: q)
            var emittedAny = false
            do {
                let (bytes, resp) = try await Self.session.bytes(for: Self.request(built.body, p, base: base, key: key))
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 {
                    var raw = Data()
                    for try await b in bytes { raw.append(b); if raw.count > 20_000 { break } }
                    let msg = Self.errorMessage(raw, status: status)
                    if changes < 8, status != 401, status != 429, Self.adapt(&q, to: msg, sent: built.body, estimate: built.estimate) {
                        Self.learn(id, q); changes += 1; attempt -= 1; continue
                    }
                    if status == 404, p == .ollama { throw APIError(status: APIError.plain, message: "\(ModelCatalog.bare(id)) isn't installed in Ollama. Pick another model, or add it there first.") }
                    throw APIError(status: status, message: msg, retryAfter: Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? ""))
                }
                for n in built.notices where said.insert(n).inserted { await onEvent(.notice(n)) }
                var reply = Reply(id: id, structured: structured)
                var done = false
                // Some servers quietly drop the start of a prompt that doesn't fit, the agent's instructions first. How much they
                // read comes last, so tools wait for it: nothing may act on the Mac without its instructions.
                let mayCut = p.hasOwnAddress && p != .ollama
                var waiting: [Event] = []
                func pass(_ ev: Event) async {
                    switch ev {
                    case .toolInputDelta where mayCut, .blockDone where mayCut: waiting.append(ev)
                    default: await onEvent(ev); emittedAny = true
                    }
                }
                for try await line in bytes.lines {
                    var payload = line
                    if p != .ollama {
                        guard line.hasPrefix("data:") else { continue }   // also skips OpenRouter's ": PROCESSING" lines
                        payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { done = true; break }
                    }
                    guard let json = Self.object(payload) else { continue }
                    for ev in try reply.feed(p == .ollama ? Self.chunk(fromOllama: json) : json) { await pass(ev) }
                }
                let (events, message) = try reply.end(done: done)
                for ev in events { await pass(ev) }
                let u = message["usage"] as? [String: Any] ?? [:]
                let read = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                if mayCut, read > 0, built.estimate > 4000, Double(read) < Double(built.estimate) * 0.4 {
                    throw APIError(status: APIError.plain, message: "\(p.label) read only about \(Self.short(read)) of \(Self.short(built.estimate)) tokens: its context is too small for agents, so nothing was done. Start it with a context of 32k or more.")
                }
                for ev in waiting { await onEvent(ev) }
                if read > 1000 { q.ratio = min(4, max(0.5, Double(read) / Double(built.estimate))); Self.learn(id, q) }
                return message
            } catch let e as APIError {
                if e.retryable, !emittedAny, attempt < 4 { try await backoff(attempt, e.retryAfter); continue }
                throw e
            } catch let e as URLError {
                if e.code == .cancelled { throw e }
                // A server on this Mac that refuses the connection isn't running; waiting won't start it.
                let off = p.hasOwnAddress && [.cannotConnectToHost, .cannotFindHost].contains(e.code)
                if !off, !emittedAny, attempt < 4 { try await backoff(attempt, nil); continue }
                throw p.hasOwnAddress ? APIError(status: APIError.plain, message: ModelCatalog.unreachable(p, base: base, e)) : e
            }
        }
    }

    private func backoff(_ attempt: Int, _ retryAfter: Double?) async throws {
        let wait = retryAfter ?? pow(2, Double(attempt))
        try await Task.sleep(nanoseconds: UInt64(min(wait, 20) * 1_000_000_000))
    }
}
