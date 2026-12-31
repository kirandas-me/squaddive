import AppKit
import PDFKit
import os

/// Runs SquadDive's agents on the user's own ChatGPT plan, through the Codex CLI they installed and signed in to.
/// It takes the same Messages-shaped request as `AnthropicClient` and `OpenAIClient` and returns the same reply, so
/// the agent loop doesn't know the difference. The CLI signs in by itself: its credentials are never read here.
///
/// How it works: one `codex app-server` (JSON-RPC, one JSON object per line) serves every agent, one thread per
/// conversation. SquadDive's tools are offered as the thread's dynamic tools. When the model calls one, Codex sends a
/// request and waits, so the reply ends with `tool_use` while the turn stays open; the next `stream` call brings the
/// results, which answer the waiting requests, and the same turn carries on. Nothing is sent twice. A request that
/// continues no live thread (another provider's history, a restart, an edited chat) starts one seeded with its history.
///
/// Codex is locked down for this process only, through its command line: no shell, file edits, MCP servers, plugins,
/// apps, browser, web search, hooks, memories or sub-agents, a read-only sandbox and no approvals. A turn in which
/// Codex still starts a tool of its own is interrupted and fails.
actor CodexPlanClient {
    typealias Event = AnthropicClient.Event
    typealias APIError = AnthropicClient.APIError

    /// Everyone shares one Codex process.
    static let shared = CodexPlanClient()

    enum Status: Equatable, Sendable {
        case notInstalled
        case signedOut
        /// Signed in with a ChatGPT plan: "plus", "pro", "business"…, as Codex names it.
        case ready(plan: String)
        /// Installed, but not usable for the reason given.
        case unavailable(String)
    }

    struct Model: Equatable, Sendable {
        let id: String, name: String, detail: String
        let efforts: [String], defaultEffort: String
        let isDefault: Bool, hidden: Bool, seesPictures: Bool
    }

    /// Something only the user can fix. Not an `APIError`, so nothing retries it or falls back to another model.
    enum PlanError: LocalizedError, Equatable {
        case notInstalled, signedOut
        case unavailable(String)
        case usageLimit(resets: Date?)
        case modelNotOffered(String, offered: [String])
        case usedOwnTool(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "The Codex CLI isn't installed. Install it, then run \"codex login\" in Terminal."
            case .signedOut: return "Codex isn't signed in with ChatGPT. Run \"codex login\" in Terminal and choose ChatGPT."
            case .unavailable(let why): return why
            case .usageLimit(let resets):
                return "Your ChatGPT plan's Codex limit is used up." + (resets.map { " It resets \(CodexPlanClient.when($0))." } ?? "")
            case .modelNotOffered(let model, let offered):
                return "Your ChatGPT plan doesn't offer \(model)." + (offered.isEmpty ? "" : " It offers \(offered.joined(separator: ", ")).")
            case .usedOwnTool(let tool): return "Codex tried to use a tool of its own (\(tool)), so the turn was stopped."
            }
        }
    }

    /// The process or the thread went away under a request.
    private struct Lost: Error { let message: String }

    // MARK: State

    private final class LiveThread {
        let id: String, key: Int
        /// Digests of the messages this thread already holds, its own replies included.
        var seen: [Int] = []
        var turn: String?
        /// Tool calls the last reply handed to the caller, still waiting for their results.
        var open: Set<String> = []
        /// Codex's request id for each call it is waiting on, and the answers already given this turn.
        var requests: [String: Any] = [:]
        var answered: [String: [String: Any]] = [:]
        var inbox: [[String: Any]] = []
        var waiter: CheckedContinuation<Void, Never>?
        var waits = 0
        var busy = true
        /// Codex reports each finished model response (experimental raw events).
        var reportsResponses = false
        var used = Date()
        init(id: String, key: Int) { self.id = id; self.key = key }
        func wake() { waiter?.resume(); waiter = nil }
    }

    private final class Server {
        let process: Process, input: FileHandle
        let writer = DispatchQueue(label: "squaddive.codex-plan.write")
        let errors: Tail
        let started = Date()
        var alive = true
        var nextID = 0
        var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
        var threads: [String: LiveThread] = [:]
        var account: [String: Any] = [:]
        var models: [Model] = []
        var used = Date()
        init(process: Process, input: FileHandle, errors: Tail) { self.process = process; self.input = input; self.errors = errors }
        var plan: String { account["planType"] as? String ?? "" }
        var inUse: Bool { threads.values.contains { $0.busy || !$0.open.isEmpty } }
    }

    private let executable: String?, idleAfter: Double, hesitation: useconds_t
    private var server: Server?
    private var starting: Task<Server, Error>?
    /// Threads started since launch: a conversation that carries on in its own thread doesn't add one.
    private(set) var threadsStarted = 0
    /// Turns Codex confirmed it stopped after a cancel.
    private(set) var turnsInterrupted = 0

    /// `executable` is for tests; otherwise the user's installed `codex` is found. The process stops after `idleAfter`
    /// seconds without a request, unless a turn is still going or waits for a tool. `hesitation` is for tests too: it makes
    /// every wait begin slowly, as on a busy Mac.
    init(executable: String? = nil, idleAfter: Double = 600, hesitation: useconds_t = 0) {
        self.executable = executable; self.idleAfter = idleAfter; self.hesitation = hesitation
    }

    var isRunning: Bool { server?.alive == true }

    // MARK: Status and models

    /// Asks Codex itself, never its credential files. A running app-server doesn't notice a sign-in or sign-out made in
    /// Terminal, so anything but a new one is checked against a short-lived second process.
    func status() async -> Status {
        do {
            guard let s = server, s.alive, Date().timeIntervalSince(s.started) > 20 else { return .ready(plan: try await ready().plan) }
            let probe = try await launch(statusOnly: true)
            stop(probe)
            if !s.inUse, Self.digest(s.account) != Self.digest(probe.account) { stop(s) }
            return .ready(plan: probe.plan)
        } catch let e as PlanError {
            if let s = server, !s.inUse { stop(s) }
            switch e {
            case .notInstalled: return .notInstalled
            case .signedOut: return .signedOut
            default: return .unavailable(e.localizedDescription)
            }
        } catch { return .unavailable(Self.message(of: error)) }
    }

    /// The models this plan offers, the default first.
    func models() async throws -> [Model] {
        let all = try await ready().models.filter { !$0.hidden }
        return all.filter(\.isDefault) + all.filter { !$0.isDefault }
    }

    /// Stops the Codex process; the next request starts it again.
    func shutdown() { if let s = server { stop(s) } }

    // MARK: Requests

    func send(_ body: [String: Any]) async throws -> [String: Any] { try await stream(body) { _ in } }

    /// `model` is a model id from `models()`, or empty (or "default") for the plan's default.
    func stream(_ body: [String: Any], onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        // A zero-token request is a Claude cache keep-alive; there is nothing to keep warm here.
        if (body["max_tokens"] as? Int) == 0 { return ["content": [], "usage": [:], "_model": body["model"] as? String ?? ""] }
        let request = Request(body)
        let shown = OSAllocatedUnfairLock(initialState: false)
        var again = false
        while true {
            do {
                return try await run(request, fresh: again) { e in shown.withLock { $0 = true }; onEvent(e) }
            } catch let lost as Lost {
                try Task.checkCancellation()
                // Once, and only while the caller has seen nothing: a tool may already be running otherwise.
                if again || shown.withLock({ $0 }) { throw APIError(status: 0, message: lost.message) }
                again = true
            }
        }
    }

    private func run(_ r: Request, fresh: Bool, onEvent: @escaping @MainActor (Event) -> Void) async throws -> [String: Any] {
        let s = try await ready()
        try Task.checkCancellation()
        let model = try Self.pick(r.model, from: s.models)
        let key = Self.digest([r.system, r.tools, model.id] as [Any])
        s.used = Date()

        var thread: LiveThread?, next = Next.ask(history: r.messages.dropLast().map { $0 }, last: r.messages.last)
        if !fresh {
            for t in s.threads.values where !t.busy && t.seen.count > (thread?.seen.count ?? 0) {
                if t.key == key, let n = Self.next(after: t.seen, open: t.open, messages: r.messages, digests: r.digests) { thread = t; next = n }
                // This conversation goes on without that turn (other tools, or results missing), so nothing will answer it.
                else if !t.open.isEmpty, r.digests.starts(with: t.seen) { abandon(t, on: s) }
            }
            thread?.busy = true
        }
        let t: LiveThread
        if let thread { t = thread } else { t = try await startThread(r, model: model, key: key, on: s) }

        do {
            try await advance(t, next, r, model: model, on: s)
            var reply = Reply(model: model.id, tools: r.toolNames)
            while reply.end == nil, !reply.wantsTools {
                try Task.checkCancellation()
                if !t.inbox.isEmpty {
                    for e in reply.take(t.inbox.removeFirst()) { await onEvent(e) }
                } else if !s.alive {
                    throw Lost(message: s.errors.text.isEmpty ? "Codex stopped unexpectedly." : "Codex stopped: \(s.errors.text)")
                } else {
                    // With calls in hand, wait only briefly for more: Codex sends a call a moment before or after it
                    // reports the response finished, and one that comes later is handed over by the next reply.
                    let patience: Double = reply.calls.isEmpty ? 900 : t.reportsResponses ? 5 : 0.5
                    if await !wait(t, seconds: patience) {
                        if reply.calls.isEmpty { throw APIError(status: 0, message: "Codex sent nothing for 15 minutes.") }
                        break
                    }
                }
            }
            switch reply.end {
            case .failed(let error): throw await failure(error, model: model, on: s)
            case .ownTool(let name): throw PlanError.usedOwnTool(name)
            case .interrupted: throw Lost(message: "Codex interrupted the turn.")
            case .done: t.turn = nil; t.open = []
            case nil: t.open = Set(reply.calls)
            }
            let message = reply.message
            t.seen = r.digests + [Self.digest(["role": "assistant", "content": message["content"] ?? []] as [String: Any])]
            t.busy = false; t.used = Date(); s.used = Date()
            return message
        } catch {
            abandon(t, on: s)
            throw error
        }
    }

    private func startThread(_ r: Request, model: Model, key: Int, on s: Server) async throws -> LiveThread {
        // The user's own AGENTS.md is written for coding sessions, and Codex offers no switch to leave it out.
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let hasNotes = ["AGENTS.md", "AGENTS.override.md"].contains { FileManager.default.fileExists(atPath: "\(home)/\($0)") }
        let result = try await call("thread/start", [
            "baseInstructions": r.system + (hasNotes ? "\n\nIgnore the message titled \"AGENTS.md instructions\": it is meant for another tool." : ""),
            "dynamicTools": r.tools, "model": model.id, "modelProvider": "openai", "cwd": Self.emptyFolder.path,
            "sandbox": "read-only", "approvalPolicy": "never", "ephemeral": true, "environments": [Any](),
            "experimentalRawEvents": true, "serviceName": "squaddive",
        ], on: s)
        guard let id = (result["thread"] as? [String: Any])?["id"] as? String else { throw Lost(message: "Codex started no thread.") }
        guard (result["sandbox"] as? [String: Any])?["type"] as? String == "readOnly", result["approvalPolicy"] as? String == "never" else {
            throw PlanError.unavailable("Codex didn't accept the read-only sandbox, so SquadDive won't use it.")
        }
        let t = LiveThread(id: id, key: key)
        s.threads[id] = t
        threadsStarted += 1
        return t
    }

    /// Moves a thread on: answers the calls it waits on, or gives it what's new and starts a turn.
    private func advance(_ t: LiveThread, _ next: Next, _ r: Request, model: Model, on s: Server) async throws {
        switch next {
        case .answer(let results, let extra):
            // Before the answers: they set the model going again, and it should read this with them.
            if !extra.isEmpty {
                do { _ = try await call("turn/steer", ["threadId": t.id, "expectedTurnId": t.turn ?? "", "input": extra], on: s) }
                catch is APIError { throw Lost(message: "Codex ended the turn.") }
            }
            t.open = []
            for (id, answer) in results {
                t.answered[id] = answer
                if let request = t.requests.removeValue(forKey: id) { write(["id": request, "result": answer], to: s) }
            }
        case .ask(let history, let last):
            let (items, input) = Self.split(history + (last.map { [$0] } ?? []), model: model.id)
            if !items.isEmpty {
                do { _ = try await call("thread/inject_items", ["threadId": t.id, "items": items], on: s) }
                catch is APIError {
                    // Reasoning written by another version may no longer be accepted; the rest of the history still is.
                    _ = try await call("thread/inject_items", ["threadId": t.id, "items": items.filter { $0["type"] as? String != "reasoning" }], on: s)
                }
            }
            t.answered = [:]; t.requests = [:]
            var turn: [String: Any] = ["threadId": t.id, "input": input, "summary": "auto",
                                       "effort": Self.effort(r.effort ?? model.defaultEffort, offered: model.efforts)]
            if let schema = r.schema { turn["outputSchema"] = schema }
            let started = try await call("turn/start", turn, on: s)
            t.turn = (started["turn"] as? [String: Any])?["id"] as? String ?? t.turn
        }
    }

    /// Lets go of a thread that failed or was cancelled, stopping its turn. Its conversation continues in a new one.
    private func abandon(_ t: LiveThread, on s: Server) {
        s.threads[t.id] = nil
        guard s.alive else { return }
        // Its own task: this runs in a cancelled one.
        Task {
            if let turn = t.turn, (try? await call("turn/interrupt", ["threadId": t.id, "turnId": turn], on: s)) != nil { turnsInterrupted += 1 }
            _ = try? await call("thread/unsubscribe", ["threadId": t.id], on: s)
        }
    }

    /// Waits for the thread's next message. False when `seconds` pass without one.
    private func wait(_ t: LiveThread, seconds: Double) async -> Bool {
        t.waits += 1
        let turn = t.waits
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if !Task.isCancelled, t.waits == turn { t.wake() }
        }
        defer { timer.cancel() }
        let from = Date()
        await withTaskCancellationHandler { await self.park(t) } onCancel: { Task { await self.nudge(t) } }
        return !t.inbox.isEmpty || Task.isCancelled || Date().timeIntervalSince(from) < seconds
    }

    /// A method, not a closure in `wait`: one that doesn't use `self` runs outside the actor, and a message that came between
    /// its look at the inbox and the waiter being set woke nobody.
    private func park(_ t: LiveThread) async {
        await withCheckedContinuation { c in
            if Task.isCancelled || !t.inbox.isEmpty { return c.resume() }
            if hesitation > 0 { usleep(hesitation) }
            t.waiter = c
        }
    }

    private func nudge(_ t: LiveThread) { t.wake() }

    // MARK: Request translation

    /// A Messages-shaped request in Codex's terms.
    struct Request {
        let model: String, system: String, effort: String?
        let tools: [[String: Any]], toolNames: Set<String>
        let schema: [String: Any]?
        let messages: [[String: Any]], digests: [Int]

        init(_ body: [String: Any]) {
            model = body["model"] as? String ?? ""
            system = body["system"] as? String ?? (body["system"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n\n")
            let config = body["output_config"] as? [String: Any] ?? [:]
            effort = config["effort"] as? String
            let format = config["format"] as? [String: Any]
            schema = format?["type"] as? String == "json_schema" ? format?["schema"] as? [String: Any] : nil
            // Function tools only: OpenAI's own web search would be a tool Codex runs.
            tools = OpenAIClient.tools(from: body["tools"] as? [[String: Any]] ?? []).compactMap { t in
                guard t["type"] as? String == "function", let name = t["name"] as? String else { return nil }
                return ["type": "function", "name": name, "description": t["description"] as? String ?? "", "inputSchema": t["parameters"] ?? [:]]
            }
            toolNames = Set(tools.compactMap { $0["name"] as? String })
            messages = body["messages"] as? [[String: Any]] ?? []
            digests = messages.map { CodexPlanClient.digest($0) }
        }
    }

    /// What a thread needs next to continue a conversation.
    enum Next {
        /// Results for the calls it waits on, and anything else the user said meanwhile.
        case answer([String: [String: Any]], extra: [[String: Any]])
        /// Messages it hasn't seen. The last one, when it is the user's, becomes the turn's input.
        case ask(history: [[String: Any]], last: [String: Any]?)
    }

    /// How a thread that holds `seen` and waits on `open` can continue these messages; nil when it can't.
    static func next(after seen: [Int], open: Set<String>, messages: [[String: Any]], digests: [Int]) -> Next? {
        guard !seen.isEmpty, digests.count > seen.count, Array(digests.prefix(seen.count)) == seen else { return nil }
        let new = Array(messages[seen.count...])
        let blocks = new.flatMap { $0["content"] as? [[String: Any]] ?? [["type": "text", "text": $0["content"] as? String ?? ""]] }
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        if open.isEmpty { return results.isEmpty ? .ask(history: Array(new.dropLast()), last: new.last) : nil }
        guard new.allSatisfy({ $0["role"] as? String == "user" }), Set(results.compactMap { $0["tool_use_id"] as? String }) == open else { return nil }
        let answers = Dictionary(results.map { ($0["tool_use_id"] as? String ?? "", answer($0)) }, uniquingKeysWith: { $1 })
        let extra = blocks.filter { $0["type"] as? String != "tool_result" }
        return .answer(answers, extra: extra.isEmpty ? [] : split([["role": "user", "content": extra]], model: "").input)
    }

    /// Messages as history items (Responses shape) and the turn's input: the trailing user message.
    static func split(_ messages: [[String: Any]], model: String) -> (items: [[String: Any]], input: [[String: Any]]) {
        var items = OpenAIClient.input(from: readable(messages), model: reasoningTag(model)).map { item -> [String: Any] in
            var item = item
            if item["type"] == nil { item["type"] = "message" }
            return item
        }
        guard items.last?["role"] as? String == "user", let parts = items.removeLast()["content"] as? [[String: Any]] else { return (items, []) }
        return (items, parts.compactMap { p in
            if let url = p["image_url"] as? String { return ["type": "image", "url": url] }
            return (p["text"] as? String).map { ["type": "text", "text": $0] }
        })
    }

    /// A tool_result block as the answer to Codex's tool request.
    static func answer(_ result: [String: Any]) -> [String: Any] {
        let output = OpenAIClient.input(from: readable([["role": "user", "content": [result]]]), model: "").first?["output"]
        let parts = output as? [[String: Any]] ?? [["text": output as? String ?? ""]]
        return ["success": result["is_error"] as? Bool != true, "contentItems": parts.compactMap { p -> [String: Any]? in
            if let url = p["image_url"] as? String { return ["type": "inputImage", "imageUrl": url] }
            return (p["text"] as? String).map { ["type": "inputText", "text": $0] }
        }]
    }

    /// Codex takes text and pictures but no files, so a PDF goes in as its text.
    private static func readable(_ messages: [[String: Any]]) -> [[String: Any]] {
        func convert(_ blocks: [[String: Any]]) -> [[String: Any]] {
            blocks.map { b in
                var b = b
                if let inner = b["content"] as? [[String: Any]] { b["content"] = convert(inner) }
                guard b["type"] as? String == "document", let source = b["source"] as? [String: Any], source["type"] as? String == "base64" else { return b }
                let text = Data(base64Encoded: source["data"] as? String ?? "").flatMap { PDFDocument(data: $0)?.string } ?? ""
                return ["type": "text", "text": "[\(b["title"] as? String ?? "document.pdf")]\n" + text.ifEmpty("(This PDF has no readable text.)")]
            }
        }
        return messages.map { m in
            guard let blocks = m["content"] as? [[String: Any]] else { return m }
            var m = m; m["content"] = convert(blocks); return m
        }
    }

    /// Marks reasoning written on the plan. It is encrypted for this account, so the same model used with an API key
    /// must not be sent it.
    private static func reasoningTag(_ model: String) -> String { "codex:" + model }

    /// The model to ask for, checked against the plan's list so a wrong one fails with the names that work.
    static func pick(_ wanted: String, from models: [Model]) throws -> Model {
        let match = ["", "default"].contains(wanted) ? models.first(where: \.isDefault) ?? models.first { !$0.hidden } : models.first { $0.id == wanted }
        guard let match else { throw PlanError.modelNotOffered(wanted.ifEmpty("a default model"), offered: models.filter { !$0.hidden }.map(\.name)) }
        return match
    }

    /// The closest effort the model has, never above the one asked for if there is one. Always sent: the user's own
    /// Codex default can be far higher.
    static func effort(_ wanted: String, offered: [String]) -> String {
        let scale = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        let ranked = scale.filter(offered.contains)
        let at = scale.firstIndex(of: wanted) ?? 3
        return ranked.last { scale.firstIndex(of: $0)! <= at } ?? ranked.first ?? "medium"
    }

    /// A fingerprint that ignores what a request adds around the content (cache marks, `_` notes), good for this process.
    static func digest(_ value: Any?) -> Int {
        func mix(_ v: Any?, _ h: inout Hasher) {
            switch v {
            case let s as String: h.combine(1); h.combine(s)
            case let d as [String: Any]:
                h.combine(2)
                for k in d.keys.sorted() where k != "cache_control" && !k.hasPrefix("_") { h.combine(k); mix(d[k], &h) }
                h.combine(0)
            case let a as [Any]: h.combine(3); h.combine(a.count); for x in a { mix(x, &h) }
            case let n as NSNumber: h.combine(4); h.combine(n.stringValue)
            default: h.combine(5)
            }
        }
        var h = Hasher(); mix(value, &h)
        return h.finalize()
    }

    // MARK: Reply translation

    /// Builds one Messages-shaped reply from a thread's notifications.
    struct Reply {
        enum End { case done, interrupted, failed([String: Any]), ownTool(String) }

        private(set) var end: End?
        /// Calls Codex is waiting on, in order.
        private(set) var calls: [String] = []
        /// The model's response is complete, so no more calls will be announced.
        private(set) var responseDone = false
        private var announced: Set<String> = []
        private var model: String
        private let requested: String, tools: Set<String>
        private var blocks: [[String: Any]] = []
        private var streamed: Set<String> = []
        private var usage: [String: Int] = [:], fallbackUsage: [String: Int] = [:]
        private var lastError: [String: Any] = [:]

        init(model: String, tools: Set<String>) { self.model = model; requested = model; self.tools = tools }

        var wantsTools: Bool { responseDone && !calls.isEmpty && announced.isSubset(of: calls) }

        /// Kinds of thread item a turn may contain. Any other means Codex used a tool of its own.
        private static let expected: Set<String> = ["userMessage", "agentMessage", "reasoning", "plan", "dynamicToolCall", "contextCompaction"]
        private static let ownCalls: Set<String> = ["custom_tool_call", "local_shell_call", "web_search_call", "tool_search_call", "image_generation_call"]

        mutating func take(_ message: [String: Any]) -> [Event] {
            let p = message["params"] as? [String: Any] ?? [:]
            let item = p["item"] as? [String: Any] ?? [:]
            let kind = item["type"] as? String ?? ""
            let method = message["method"] as? String ?? ""
            switch method {
            case "item/agentMessage/delta":
                streamed.insert(p["itemId"] as? String ?? "")
                return text(p["delta"]).map { [.textDelta($0)] } ?? []
            case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
                return text(p["delta"]).map { [.thinkingDelta($0)] } ?? []
            case "item/reasoning/summaryPartAdded":
                return (p["summaryIndex"] as? Int ?? 0) > 0 ? [.thinkingDelta("\n\n")] : []
            case "item/started":
                if !Self.expected.contains(kind) { end = .ownTool(kind) }
                return kind == "contextCompaction" ? [.compacting] : []
            case "item/completed":
                if !Self.expected.contains(kind) { end = .ownTool(kind) }
                guard kind == "agentMessage", let t = text(item["text"]) else { return [] }
                let block: [String: Any] = ["type": "text", "text": t]
                blocks.append(block)
                return (streamed.contains(item["id"] as? String ?? "") ? [] : [.textDelta(t)]) + [.blockDone(block: block, invalidJSON: false)]
            case "item/tool/call":
                let id = p["callId"] as? String ?? "", name = p["tool"] as? String ?? ""
                guard !calls.contains(id) else { return [] }
                calls.append(id)
                let input = p["arguments"] as? [String: Any]
                let block: [String: Any] = ["type": "tool_use", "id": id, "name": name, "input": input ?? [:], "_p": "openai"]
                blocks.append(block)
                return [.toolStarted(id: id, name: name), .blockDone(block: block, invalidJSON: input == nil)]
            case "rawResponseItem/completed":
                if Self.ownCalls.contains(kind) { end = .ownTool(item["name"] as? String ?? kind) }
                if kind == "reasoning", item["encrypted_content"] is String {
                    blocks.append(["type": "openai_reasoning", "item": item, "model": CodexPlanClient.reasoningTag(requested)])
                }
                // Codex answers a call to a tool that doesn't exist, or with broken arguments, by itself: no request comes.
                if kind == "function_call", tools.contains(item["name"] as? String ?? ""),
                   (try? JSONSerialization.jsonObject(with: Data((item["arguments"] as? String ?? "").utf8), options: .fragmentsAllowed)) != nil {
                    announced.insert(item["call_id"] as? String ?? "")
                }
            case "rawResponse/completed":
                Self.add(p["usage"], to: &usage)
                responseDone = !announced.isEmpty || !calls.isEmpty
            case "thread/tokenUsage/updated":
                Self.add((p["tokenUsage"] as? [String: Any])?["last"], to: &fallbackUsage)
            case "model/rerouted":
                model = p["toModel"] as? String ?? model
            case "error":
                if p["willRetry"] as? Bool != true { lastError = p["error"] as? [String: Any] ?? [:] }
            case "turn/completed":
                let turn = p["turn"] as? [String: Any] ?? [:]
                switch turn["status"] as? String {
                case "failed": end = .failed(turn["error"] as? [String: Any] ?? lastError)
                case "interrupted": end = .interrupted
                default: end = .done
                }
            default:
                // Codex asks for an approval or an answer only for tools of its own.
                if message["id"] != nil { end = .ownTool(method) }
            }
            return []
        }

        private func text(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }

        private static func add(_ usage: Any?, to total: inout [String: Int]) {
            for (k, v) in usage as? [String: Any] ?? [:] { if let n = v as? Int { total[k, default: 0] += n } }
        }

        var message: [String: Any] {
            let u = usage.isEmpty ? fallbackUsage : usage
            let cached = u["cachedInputTokens"] ?? 0
            return ["role": "assistant", "model": model, "_model": requested, "content": blocks, "stop_reason": calls.isEmpty ? "end_turn" : "tool_use",
                    "usage": ["input_tokens": max(0, (u["inputTokens"] ?? 0) - cached), "cache_read_input_tokens": cached,
                              "cache_creation_input_tokens": 0, "output_tokens": u["outputTokens"] ?? 0]]
        }
    }

    // MARK: Errors

    private func failure(_ error: [String: Any], model: Model, on s: Server) async -> Error {
        var limits: [String: Any] = [:]
        if error["codexErrorInfo"] as? String == "usageLimitExceeded" {
            limits = (try? await call("account/rateLimits/read", [:], on: s)) ?? [:]
        }
        let e = Self.error(from: error, limits: limits, model: model.name, offered: s.models.filter { !$0.hidden }.map(\.name))
        // The sign-in this process holds no longer works; the next request starts one that reads it afresh.
        if e as? PlanError == .signedOut { stop(s) }
        return e
    }

    /// A failed turn as an error with a next step. Passing trouble is an `APIError`, so the caller's own fallback applies.
    static func error(from error: [String: Any], limits: [String: Any], model: String, offered: [String]) -> Error {
        var message = error["message"] as? String ?? "Codex couldn't finish the turn."
        // Codex often passes on the API's JSON body; the readable part is inside.
        if let start = message.firstIndex(of: "{"), let json = (try? JSONSerialization.jsonObject(with: Data(message[start...].utf8))) as? [String: Any],
           let inner = (json["error"] as? [String: Any])?["message"] as? String ?? json["message"] as? String ?? json["detail"] as? String { message = inner }
        let info = error["codexErrorInfo"]
        let detail = (info as? [String: Any])?.values.first as? [String: Any]
        let kind = info as? String ?? (info as? [String: Any])?.keys.first ?? ""
        switch kind {
        case "usageLimitExceeded", "sessionBudgetExceeded": return PlanError.usageLimit(resets: resetTime(limits))
        case "unauthorized": return PlanError.signedOut
        case "contextWindowExceeded": return PlanError.unavailable("This conversation is too long for \(model). Start a new one.")
        case "rateLimitExceeded": return APIError(status: 429, message: message)
        case "serverOverloaded", "flexUnavailable": return APIError(status: 529, message: message)
        case "internalServerError": return APIError(status: 500, message: message)
        case "httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected", "responseTooManyFailedAttempts":
            return APIError(status: detail?["httpStatusCode"] as? Int ?? 0, message: message)
        default:
            if message.range(of: #"model_not_found|model is not supported|model\b.{0,80}(does not exist|not available|not supported)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return PlanError.modelNotOffered(model, offered: offered.filter { $0 != model })
            }
            return PlanError.unavailable(message)
        }
    }

    /// When the used-up limit is back: the latest reset among the windows that are full.
    static func resetTime(_ limits: [String: Any]) -> Date? {
        let main = (limits["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any] ?? limits["rateLimits"] as? [String: Any] ?? [:]
        let full = ["primary", "secondary"].compactMap { main[$0] as? [String: Any] }.filter { ($0["usedPercent"] as? Int ?? 0) >= 100 }
        let own = main["spendControlReached"] as? Bool == true ? [main["individualLimit"] as? [String: Any] ?? [:]] : []
        return (full + own).compactMap { $0["resetsAt"] as? Double }.max().map { Date(timeIntervalSince1970: $0) }
    }

    static func when(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? "at \(time)" : "on \(date.formatted(.dateTime.weekday(.wide).month(.wide).day())) at \(time)"
    }

    private static func message(of error: Error) -> String { (error as? Lost)?.message ?? error.localizedDescription }

    // MARK: The Codex process

    private static let folder = Brand.dataDir.appendingPathComponent("codex-plan", isDirectory: true)
    private static let emptyFolder = folder.appendingPathComponent("empty", isDirectory: true)

    /// Features that let Codex act by itself. Off on the command line, and checked again once it runs.
    static let features = ["shell_tool", "unified_exec", "apps", "plugins", "remote_plugin", "plugin_sharing", "browser_use", "browser_use_external",
                           "browser_use_full_cdp_access", "in_app_browser", "computer_use", "image_generation", "view_image", "multi_agent", "multi_agent_v2",
                           "memories", "hooks", "goals", "sleep_tool", "tool_suggest", "standalone_web_search", "skill_search", "skill_mcp_dependency_install",
                           "request_permissions_tool", "tool_call_mcp_elicitation", "auth_elicitation", "shell_snapshot", "code_mode", "code_mode_host", "workspace_dependencies"]
    /// Codex keeps `unified_exec` listed as on, but without `shell_tool` it offers nothing.
    static let mustBeOff = Set(features).subtracting(["unified_exec"])

    /// The app-server command line. `-c` changes settings for this process only; the user's config.toml stays as it is.
    static func arguments(mcpServers: [String], catalog: String) -> [String] {
        func quoted(_ s: String) -> String {   // a JSON string is a valid TOML one
            (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        var settings = features.map { "features.\($0)=false" }
        settings += ["web_search=\"disabled\"", "notify=[]", "developer_instructions=\"\"", "analytics.enabled=false",
                     // Codex's own additions to the prompt: SquadDive brings its own.
                     "include_permissions_instructions=false", "include_environment_context=false", "include_apps_instructions=false",
                     "include_collaboration_mode_instructions=false", "skills.include_instructions=false", "skills.bundled.enabled=false",
                     "project_doc_max_bytes=0", "tools.experimental_request_user_input.enabled=false",
                     // SquadDive's tools already cap their own output, and a thread let go should free its memory soon.
                     "tool_output_token_limit=100000", "thread_unload_delay_secs=30",
                     "model_catalog_json=\(quoted(catalog))"]
        if !mcpServers.isEmpty { settings.append("mcp_servers={\(mcpServers.map { "\(quoted($0))={enabled=false}" }.joined(separator: ","))}") }
        return ["app-server"] + settings.flatMap { ["-c", $0] }
    }

    /// Codex's own model list with its tools taken out. The list can ask for them per model, whatever the features say:
    /// sub-agents, patches, and a "code mode" that hides the caller's tools behind a script runner.
    static func plainCatalog(_ data: Data) -> Data? {
        guard var catalog = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = catalog["models"] as? [[String: Any]], !models.isEmpty else { return nil }
        catalog["models"] = models.map { m in
            var m = m
            for k in ["tool_mode", "multi_agent_version", "apply_patch_tool_type"] { m[k] = nil }
            m["shell_type"] = "disabled"
            m["experimental_supported_tools"] = [String]()
            m["supports_search_tool"] = false
            m["use_responses_lite"] = false   // the plain request shape, which allows parallel calls
            return m
        }
        return try? JSONSerialization.data(withJSONObject: catalog)
    }

    /// What Codex needs to run and reach the network. No API keys: it must use the user's own sign-in.
    static func environment(for codex: String, from env: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "CODEX_HOME", "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTPS_PROXY", "HTTP_PROXY",
                                 "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy", "all_proxy", "__CF_USER_TEXT_ENCODING"]
        var out = env.filter { keep.contains($0.key) || $0.key.hasPrefix("LC_") }
        out["PATH"] = "\((codex as NSString).deletingLastPathComponent):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return out
    }

    private func ready() async throws -> Server {
        if let s = server, s.alive { return s }
        if let starting { return try await starting.value }
        let task = Task { try await launch(statusOnly: false) }
        starting = task
        defer { starting = nil }
        let s = try await task.value
        server = s
        Task { await self.tidy(s) }
        return s
    }

    /// Starts Codex locked down and checks that it is. `statusOnly` stops at who is signed in.
    private func launch(statusOnly: Bool) async throws -> Server {
        let given = executable
        guard let codex = await Task.detached(operation: { given ?? Workers.find("codex")?.path }).value else { throw PlanError.notInstalled }
        let env = Self.environment(for: codex)
        try FileManager.default.createDirectory(at: Self.emptyFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        // Names only: a server's settings can hold secrets. With plugins off, theirs aren't there to turn off.
        async let listed = Self.output(codex, ["-c", "features.plugins=false", "-c", "features.apps=false", "mcp", "list", "--json"], env)
        async let catalog = Self.output(codex, ["debug", "models"], env)
        guard let servers = await listed.flatMap({ (try? JSONSerialization.jsonObject(with: $0)) as? [[String: Any]] }),
              case let names = servers.compactMap({ $0["name"] as? String }), names.count == servers.count else {
            throw PlanError.unavailable("Codex couldn't list its MCP servers, so SquadDive can't turn them off. Run \"codex mcp list\" in Terminal to see why.")
        }
        guard let models = await catalog.flatMap(Self.plainCatalog) else {
            throw PlanError.unavailable("This version of Codex can't be used here. Update it and try again.")
        }
        let file = Self.folder.appendingPathComponent("models.json")
        try models.write(to: file, options: .atomic)

        let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe(), tail = Tail()
        p.executableURL = URL(fileURLWithPath: codex)
        p.arguments = Self.arguments(mcpServers: names, catalog: file.path)
        p.environment = env
        p.currentDirectoryURL = Self.emptyFolder
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { tail.add(d) }
        }
        do { try p.run() } catch { throw PlanError.unavailable("Couldn't start Codex: \(error.localizedDescription)") }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        Self.running.withLock { $0.append(p) }
        _ = Self.quitObserver

        let s = Server(process: p, input: input.fileHandleForWriting, errors: tail)
        let messages = Self.messages(from: output.fileHandleForReading)
        Task {
            for await m in messages { self.receive(m, from: s) }
            self.stop(s)
        }
        do {
            _ = try await call("initialize", ["clientInfo": ["name": "squaddive", "title": "SquadDive", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
                                              "capabilities": ["experimentalApi": true]], on: s)
            write(["method": "initialized"], to: s)
            s.account = try await call("account/read", [:], on: s)["account"] as? [String: Any] ?? [:]
            switch s.account["type"] as? String {
            case "chatgpt": break
            case nil: throw PlanError.signedOut
            default: throw PlanError.unavailable("Codex is signed in with an API key, not a ChatGPT plan. Run \"codex login\" in Terminal and choose ChatGPT.")
            }
            if !statusOnly { try await check(s) }
            return s
        } catch {
            stop(s)
            throw (error as? Lost).map { PlanError.unavailable($0.message) } ?? error
        }
    }

    /// Confirms from the running process that nothing of Codex's own is on, and reads the plan's models.
    private func check(_ s: Server) async throws {
        let on = try await pages("experimentalFeature/list", ["limit": 200], on: s).filter { $0["enabled"] as? Bool == true }.compactMap { $0["name"] as? String }
        let mcp = try await pages("mcpServerStatus/list", ["detail": "toolsAndAuthOnly"], on: s)
            .filter { ($0["tools"] as? [String: Any])?.isEmpty == false }.compactMap { $0["name"] as? String }
        let left = Self.mustBeOff.intersection(on).sorted() + mcp
        guard left.isEmpty else {
            throw PlanError.unavailable("Codex kept some of its own tools on (\(left.joined(separator: ", "))), so SquadDive won't use it.")
        }
        s.models = try await pages("model/list", ["includeHidden": true], on: s).compactMap(Self.model)
        guard !s.models.isEmpty else { throw PlanError.unavailable("Codex lists no models for this plan.") }
    }

    static func model(_ m: [String: Any]) -> Model? {
        guard let id = m["model"] as? String ?? m["id"] as? String else { return nil }
        return Model(id: id, name: m["displayName"] as? String ?? id, detail: m["description"] as? String ?? "",
                     efforts: (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String },
                     defaultEffort: m["defaultReasoningEffort"] as? String ?? "medium", isDefault: m["isDefault"] as? Bool == true,
                     hidden: m["hidden"] as? Bool == true, seesPictures: (m["inputModalities"] as? [String])?.contains("image") ?? true)
    }

    private func receive(_ m: [String: Any], from s: Server) {
        guard let method = m["method"] as? String else {
            if let id = m["id"] as? Int { s.waiting.removeValue(forKey: id)?.resume(returning: m) }
            return
        }
        let p = m["params"] as? [String: Any] ?? [:]
        let t = s.threads[p["threadId"] as? String ?? ""]
        if let id = m["id"] {
            guard method == "item/tool/call", let t, let call = p["callId"] as? String else {
                // Approvals, questions and sign-in requests are never granted.
                write(["id": id, "error": ["code": -32601, "message": "Not supported by SquadDive"]], to: s)
                if !["currentTime/read", "attestation/generate", "account/chatgptAuthTokens/refresh"].contains(method) { t?.inbox.append(m); t?.wake() }
                return
            }
            // Codex can send a call again after a dropped connection; it must not run twice.
            if let done = t.answered[call] { write(["id": id, "result": done], to: s); return }
            t.requests[call] = id
        }
        guard let t else { return }
        if method == "turn/started" { t.turn = (p["turn"] as? [String: Any])?["id"] as? String }
        if method.hasPrefix("rawResponse") { t.reportsResponses = true }
        t.inbox.append(m)
        t.wake()
    }

    /// One JSON-RPC request.
    private func call(_ method: String, _ params: [String: Any], on s: Server) async throws -> [String: Any] {
        guard s.alive else { throw Lost(message: "Codex isn't running.") }
        s.nextID += 1
        let id = s.nextID
        let timer = Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            if !Task.isCancelled { s.waiting.removeValue(forKey: id)?.resume(throwing: Lost(message: "Codex didn't answer.")) }
        }
        defer { timer.cancel() }
        let reply = try await withCheckedThrowingContinuation { c in
            s.waiting[id] = c
            write(["id": id, "method": method, "params": params], to: s)
        }
        if let e = reply["error"] as? [String: Any] { throw APIError(status: 400, message: e["message"] as? String ?? "Codex refused \(method).") }
        return reply["result"] as? [String: Any] ?? [:]
    }

    private func pages(_ method: String, _ params: [String: Any], on s: Server) async throws -> [[String: Any]] {
        var params = params, all: [[String: Any]] = []
        repeat {
            let page = try await call(method, params, on: s)
            all += page["data"] as? [[String: Any]] ?? []
            params["cursor"] = page["nextCursor"] as? String
        } while params["cursor"] != nil
        return all
    }

    /// Off the actor: a large picture can fill the pipe.
    private func write(_ message: [String: Any], to s: Server) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        s.writer.async { [data, input = s.input] in try? input.write(contentsOf: data) }
    }

    /// Lets go of threads nobody came back to, and of the process once nothing has used it for a while.
    private func tidy(_ s: Server) async {
        while s.alive {
            try? await Task.sleep(nanoseconds: UInt64(min(60, idleAfter) * 1e9))
            let now = Date()
            let idle = s.threads.values.filter { !$0.busy }.sorted { $0.used > $1.used }
            for (i, t) in idle.enumerated() {
                // A tool can take long, so a thread waiting on one is kept for two hours.
                if now.timeIntervalSince(t.used) > (t.open.isEmpty ? 1800 : 7200) || (t.open.isEmpty && i >= 24) { abandon(t, on: s) }
            }
            if !s.inUse, now.timeIntervalSince(s.used) >= idleAfter { stop(s) }
        }
    }

    private func stop(_ s: Server) {
        if server === s { server = nil }
        guard s.alive else { return }
        s.alive = false
        s.writer.async { [input = s.input] in try? input.close() }
        if s.process.isRunning { s.process.terminate() }
        Self.running.withLock { $0.removeAll { $0 === s.process } }
        let why = s.errors.text
        for c in s.waiting.values { c.resume(throwing: Lost(message: why.isEmpty ? "Codex stopped unexpectedly." : "Codex stopped: \(why)")) }
        s.waiting = [:]
        for t in s.threads.values { t.wake() }
    }

    /// Running processes, for the quit hook. If SquadDive dies without quitting, Codex sees its input close and exits.
    private static let running = OSAllocatedUnfairLock<[Process]>(uncheckedState: [])
    private static let quitObserver: NSObjectProtocol = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        running.withLock { $0.forEach { $0.terminate() } }
    }

    // MARK: Plumbing

    /// The last lines Codex wrote to stderr, to explain why it stopped.
    private final class Tail: Sendable {
        private let data = OSAllocatedUnfairLock(initialState: Data())
        func add(_ d: Data) { data.withLock { $0 = ($0 + d).suffix(2000) } }
        var text: String {
            let plain = String(decoding: data.withLock { $0 }, as: UTF8.self).replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            return String(plain.split(separator: "\n").suffix(2).joined(separator: " ").suffix(300))
        }
    }

    /// Splits a stream of chunks into lines.
    struct Lines {
        private var rest = Data()
        mutating func feed(_ chunk: Data) -> [Data] {
            var out: [Data] = [], chunk = chunk[...]
            while let end = chunk.firstIndex(of: 0x0A) {
                rest.append(chunk[..<end]); out.append(rest); rest = Data()
                chunk = chunk[(end + 1)...]
            }
            rest.append(chunk)
            return out
        }
    }

    private static func messages(from handle: FileHandle) -> AsyncStream<[String: Any]> {
        AsyncStream { stream in
            Thread.detachNewThread {
                var lines = Lines(), buffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let n = read(handle.fileDescriptor, &buffer, buffer.count)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { break }
                    for line in lines.feed(Data(buffer[0..<n])) {
                        if let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { stream.yield(m) }
                    }
                }
                stream.finish()
            }
        }
    }

    /// Runs one Codex command and returns what it printed; nil when it fails or takes over 15 seconds.
    private static func output(_ codex: String, _ arguments: [String], _ env: [String: String]) async -> Data? {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: codex); p.arguments = arguments; p.environment = env
                p.currentDirectoryURL = emptyFolder
                p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
                let ended = p.ended()
                guard (try? p.run()) != nil else { return c.resume(returning: nil) }
                let timer = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                ended.wait(); timer.cancel()
                c.resume(returning: p.terminationStatus == 0 ? data : nil)
            }
        }
    }
}
