import Foundation

/// One MCP server connection (stdio subprocess or Streamable HTTP). JSON-RPC 2.0.
final class MCPClient: @unchecked Sendable {
    struct Tool {
        let name: String, description: String, schema: [String: Any], readOnly: Bool, destructive: Bool
        var title: String? = nil
        /// The name to show people: the server's own title, else the tool's name in words.
        var label: String {
            if let title, !title.isEmpty { return title }
            let words = name.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces).lowercased()
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    fileprivate(set) var config: Extensions.ServerConfig
    private(set) var tools: [Tool] = []
    private(set) var status: String = "starting"
    private(set) var lastError: String?
    /// True when the server answered 401/403: it needs the user to sign in (MCPAuth) or an auth header.
    private(set) var needsAuth = false

    private var process: Process?
    private var stdin: FileHandle?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private let lock = NSLock()
    private var lineBuffer = Data()
    private var sessionID: String?
    private var retriedAuth = false
    private let http = URLSession(configuration: .ephemeral)

    init(config: Extensions.ServerConfig) { self.config = config }

    // MARK: Lifecycle

    func start() async {
        do {
            if config.isRemote { try await initializeHTTP() } else { try launchStdio(); try await initialize() }
            try await listTools()
            status = "ready"
        } catch {
            status = needsAuth ? "needs sign-in" : "error"
            lastError = error.localizedDescription
            stop()
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        lock.lock(); let waiting = pending; pending.removeAll(); lock.unlock()
        waiting.values.forEach { $0.resume(throwing: MCPError("server stopped")) }
    }

    struct MCPError: Error, LocalizedError { let m: String; init(_ m: String) { self.m = m }; var errorDescription: String? { m } }

    private func launchStdio() throws {
        guard let cmd = config.command, !cmd.isEmpty else { throw MCPError("no command") }
        // Run through a login shell so npx/uvx/node from the user's PATH resolve like they do in Terminal.
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let line = "exec " + ([cmd] + config.args).map(q).joined(separator: " ")
        let level = config.sandbox.map { Sandbox.Level(rawValue: $0) ?? .strict } ?? .off
        guard let (exe, args) = Sandbox.command(line, level: level, cwd: NSHomeDirectory()) else { throw MCPError(Sandbox.unavailable) }
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        for (k, v) in config.live(config.env) { env[k] = v }
        // A key the person pasted stays in the Keychain and is only handed to the server when it starts.
        if let variable = Connector.of(config)?.keyVariable, let key = MCPAuth.token(for: config.name)?.access { env[variable] = key }
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        let logs = Brand.dataDir.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let logURL = logs.appendingPathComponent("mcp-\(MCPHub.sanitize(config.name)).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        p.standardError = (try? FileHandle(forWritingTo: logURL)) ?? FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.consume(h.availableData) }
        p.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.status = "stopped"
            self.lock.lock(); let waiting = self.pending; self.pending.removeAll(); self.lock.unlock()
            waiting.values.forEach { $0.resume(throwing: MCPError("server exited — see \(logURL.path)")) }
        }
        try p.run()
        process = p
        // Writing to a server that has quit fails with an error; it must not end this process with SIGPIPE.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdin = inPipe.fileHandleForWriting
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        lineBuffer.append(data)
        var messages: [[String: Any]] = []
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { messages.append(obj) }
        }
        lock.unlock()
        messages.forEach(deliver)
    }

    private func deliver(_ msg: [String: Any]) {
        guard let id = (msg["id"] as? Int) ?? (msg["id"] as? NSNumber)?.intValue else {
            return // notification or server→client request (not supported yet)
        }
        lock.lock(); let c = pending.removeValue(forKey: id); lock.unlock()
        if let err = msg["error"] as? [String: Any] {
            c?.resume(throwing: MCPError(err["message"] as? String ?? "MCP error"))
        } else {
            c?.resume(returning: msg["result"] as? [String: Any] ?? [:])
        }
    }

    // MARK: RPC

    private func rpc(_ method: String, _ params: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        if config.isRemote { return try await rpcHTTP(method, params) }
        let id = lock.withLock { () -> Int in let v = nextID; nextID += 1; return v }
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        var data = try JSONSerialization.data(withJSONObject: msg); data.append(0x0A)
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { c in
                    self.lock.lock(); self.pending[id] = c; self.lock.unlock()
                    do { try self.stdin?.write(contentsOf: data) } catch {
                        self.lock.lock(); let c2 = self.pending.removeValue(forKey: id); self.lock.unlock()
                        c2?.resume(throwing: error)
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                let c = self.lock.withLock { self.pending.removeValue(forKey: id) }
                c?.resume(throwing: MCPError("\(method) timed out after \(Int(timeout))s"))
                throw MCPError("\(method) timed out")
            }
            let r = try await group.next()!
            group.cancelAll()
            return r
        }
    }

    private func notify(_ method: String) {
        if config.isRemote { Task { _ = try? await postHTTP(["jsonrpc": "2.0", "method": method]) }; return }
        let msg: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if var data = try? JSONSerialization.data(withJSONObject: msg) { data.append(0x0A); try? stdin?.write(contentsOf: data) }
    }

    private func initialize() async throws {
        _ = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                         "clientInfo": ["name": Brand.appName, "version": "0.2"]], timeout: 45)
        notify("notifications/initialized")
    }

    private func listTools() async throws {
        var all: [Tool] = []
        var cursor: String?
        repeat {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let r = try await rpc("tools/list", params)
            for t in r["tools"] as? [[String: Any]] ?? [] {
                let ann = t["annotations"] as? [String: Any] ?? [:]
                all.append(Tool(name: t["name"] as? String ?? "", description: t["description"] as? String ?? "",
                                schema: t["inputSchema"] as? [String: Any] ?? ["type": "object"],
                                readOnly: ann["readOnlyHint"] as? Bool ?? false, destructive: ann["destructiveHint"] as? Bool ?? false,
                                title: t["title"] as? String ?? ann["title"] as? String))
            }
            cursor = r["nextCursor"] as? String
        } while cursor != nil
        tools = all.filter { !$0.name.isEmpty }
    }

    /// A confirmation the server asks for mid-call (form elicitation): the question and the choices (value, label).
    /// The handler returns the chosen value, or nil to decline.
    typealias InputHandler = (_ message: String, _ choices: [(value: String, label: String)]) async -> String?

    func call(_ tool: String, arguments: [String: Any], onInput: InputHandler? = nil) async throws -> (blocks: [[String: Any]], isError: Bool) {
        var params: [String: Any] = ["name": tool, "arguments": arguments,
                                     "_meta": ["io.modelcontextprotocol/clientCapabilities": ["elicitation": ["form": [:] as [String: Any]]]]]
        var r = try await rpc("tools/call", params, timeout: 180)
        // Multi-round-trip input: the server pauses the call until the user answers, then the call is re-sent
        // unchanged with the server's opaque state and the answers.
        var rounds = 0
        while (r["resultType"] as? String) == "input_required", rounds < 4 {
            rounds += 1
            let requests = r["inputRequests"] as? [String: Any] ?? [:]
            var responses: [String: Any] = [:]
            for (key, raw) in requests {
                let req = raw as? [String: Any] ?? [:]
                let p = req["params"] as? [String: Any] ?? req
                let schema = (p["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
                let field = (schema[key] as? [String: Any]) ?? (schema.values.first as? [String: Any]) ?? [:]
                let fieldName = schema[key] != nil ? key : (schema.keys.first ?? key)
                let values = field["enum"] as? [String] ?? []
                let labels = field["enumNames"] as? [String] ?? values
                let choices = values.enumerated().map { (value: $0.element, label: labels.indices.contains($0.offset) ? labels[$0.offset] : $0.element) }
                let message = [field["title"] as? String, p["message"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                guard let onInput, let choice = await onInput(message, choices) else {
                    responses[key] = ["action": "decline"]
                    continue
                }
                responses[key] = ["action": "accept", "content": [fieldName: choice]]
            }
            params["requestState"] = r["requestState"]
            params["inputResponses"] = responses
            r = try await rpc("tools/call", params, timeout: 180)
        }
        var blocks: [[String: Any]] = []
        for c in r["content"] as? [[String: Any]] ?? [] {
            switch c["type"] as? String {
            case "text": blocks.append(["type": "text", "text": c["text"] as? String ?? ""])
            case "image":
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": c["mimeType"] as? String ?? "image/png",
                                                            "data": c["data"] as? String ?? ""]])
            case "resource":
                let res = c["resource"] as? [String: Any] ?? [:]
                blocks.append(["type": "text", "text": (res["text"] as? String) ?? "[resource \(res["uri"] as? String ?? "")]"])
            default:
                if let d = try? JSONSerialization.data(withJSONObject: c), let s = String(data: d, encoding: .utf8) { blocks.append(["type": "text", "text": s]) }
            }
        }
        if blocks.isEmpty, let sc = r["structuredContent"], let d = try? JSONSerialization.data(withJSONObject: sc) {
            blocks.append(["type": "text", "text": String(decoding: d, as: UTF8.self)])
        }
        if blocks.isEmpty { blocks = [["type": "text", "text": "(no content)"]] }
        let isError = r["isError"] as? Bool ?? false
        // Some servers (Google's) answer an unauthenticated call with an error result instead of HTTP 401.
        if isError, config.isRemote {
            let t = blocks.compactMap { $0["text"] as? String }.joined(separator: " ").lowercased()
            if t.contains("missing required authentication credential") || t.contains("invalid authentication credentials")
                || t.contains("request had invalid authentication") || t.contains("unauthenticated") {
                if let token = await MCPAuth.validToken(for: config.name, at: config.url ?? ""), token.refresh != nil, !retriedAuth {
                    // A stale token that still looked valid: refresh once and retry.
                    if (try? await MCPAuth.refresh(config.name, token)) != nil {
                        retriedAuth = true; defer { retriedAuth = false }
                        return try await call(tool, arguments: arguments, onInput: onInput)
                    }
                }
                needsAuth = true
                let fix = GoogleAccount.handles(config.url ?? "") ? "connect_account with server \"google\" (or Connectors › Google)" : "the Sign in button or the connect_account tool"
                return ([["type": "text", "text": "needs sign-in — \(config.name) is not connected to the user's account. Connect it with \(fix), then retry."]], true)
            }
            if t.contains("insufficient authentication scopes") || t.contains("access_token_scope_insufficient") {
                return (blocks + [["type": "text", "text": "The signed-in account didn't grant the access this needs. Ask the user to sign in again and allow every requested permission."]], true)
            }
        }
        needsAuth = false
        return (blocks, isError)
    }

    /// The readable part of an error reply: its message, not a web page.
    static func reason(_ data: Data) -> String {
        if let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let e = o["error"] as? [String: Any]
            if let m = e?["message"] as? String ?? o["error_description"] as? String ?? o["message"] as? String ?? o["error"] as? String { return String(m.prefix(200)) }
        }
        let s = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s.hasPrefix("<") ? "no details given" : s
    }

    // MARK: Streamable HTTP

    private func initializeHTTP() async throws {
        _ = try await rpcHTTP("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                             "clientInfo": ["name": Brand.appName, "version": "0.2"]])
        notify("notifications/initialized")
    }

    private func rpcHTTP(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = lock.withLock { () -> Int in let v = nextID; nextID += 1; return v }
        let (msgs, _) = try await postHTTP(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        guard let m = msgs.first(where: { (($0["id"] as? Int) ?? ($0["id"] as? NSNumber)?.intValue) == id }) else {
            throw MCPError("no response to \(method)")
        }
        if let err = m["error"] as? [String: Any] { throw MCPError(err["message"] as? String ?? "MCP error") }
        return m["result"] as? [String: Any] ?? [:]
    }

    private func postHTTP(_ body: [String: Any], retried: Bool = false) async throws -> ([[String: Any]], HTTPURLResponse?) {
        guard let s = config.url, let url = URL(string: s) else { throw MCPError("bad url") }
        let hasAuthHeader = config.headers.keys.contains { $0.lowercased() == "authorization" }
        let token = hasAuthHeader ? nil : await MCPAuth.validToken(for: config.name, at: s)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sid = sessionID { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in config.live(config.headers) { req.setValue(v, forHTTPHeaderField: k) }
        if let token { req.setValue("Bearer \(token.access)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await http.data(for: req)
        let h = resp as? HTTPURLResponse
        if let sid = h?.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = sid }
        if let code = h?.statusCode, code == 401 || code == 403 {
            // Expired access token: refresh once and retry.
            if code == 401, !retried, let token, token.refresh != nil, (try? await MCPAuth.refresh(config.name, token)) != nil {
                return try await postHTTP(body, retried: true)
            }
            // A plain "forbidden" is about this one request; only a challenge asks for a (wider) sign-in.
            if code == 401 || h?.value(forHTTPHeaderField: "WWW-Authenticate") != nil || (token == nil && !hasAuthHeader) {
                needsAuth = true
                if hasAuthHeader || token?.isKey == true { throw MCPError("unauthorized (\(code)) — the key for \(config.name) was rejected. The user can replace it in Connectors") }
                throw MCPError("needs sign-in (\(code)) — connect it with " + (GoogleAccount.handles(s) ? "connect_account with server \"google\" (or Connectors › Google)" : "the Sign in button or the connect_account tool"))
            }
            throw MCPError("the service refused this (HTTP 403): \(Self.reason(data))")
        }
        if let code = h?.statusCode, code >= 400 { throw MCPError("HTTP \(code): \(Self.reason(data))") }
        if (h?.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream") {
            let text = String(decoding: data, as: UTF8.self)
            let msgs = text.components(separatedBy: "\n").filter { $0.hasPrefix("data:") }
                .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8))) as? [String: Any] }
            return (msgs, h)
        }
        if data.isEmpty { return ([], h) }
        if let one = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return ([one], h) }
        if let many = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] { return (many, h) }
        return ([], h)
    }
}

/// Starts configured MCP servers and exposes their tools to the agents as `mcp__<server>__<tool>`.
@MainActor
final class MCPHub: ObservableObject {
    static let shared = MCPHub()
    @Published private(set) var clients: [String: MCPClient] = [:]
    @Published private(set) var revision = 0

    /// (Re)connects servers to match the current configuration.
    func sync() {
        let wanted = Extensions.shared.servers.filter { !$0.disabled }
        for (name, c) in clients {
            // New labels and rules reach a running connection; anything else needs a new one.
            if let w = wanted.first(where: { $0.name == name }), w.connectsLike(c.config) { c.config = w; continue }
            c.stop(); clients.removeValue(forKey: name)
        }
        for cfg in wanted where clients[cfg.name] == nil {
            let c = MCPClient(config: cfg)
            clients[cfg.name] = c
            Task { await c.start(); self.revision += 1; if clients[cfg.name] === c { Needs.answered(cfg) } }
        }
        revision += 1
    }

    func stopAll() { clients.values.forEach { $0.stop() } }

    /// Reconnects one server (after signing in).
    func reconnect(_ name: String) {
        clients[name]?.stop()
        clients[name] = nil
        sync()
    }

    nonisolated static func sanitize(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" })
    }

    static func fullName(_ server: String, _ tool: String) -> String { String("mcp__\(sanitize(server))__\(sanitize(tool))".prefix(64)) }

    private var ready: [(key: String, value: MCPClient)] { clients.filter { $0.value.status == "ready" }.sorted { $0.key < $1.key } }

    /// Definitions of every connected tool the person hasn't turned off, for the model. Names are capped to the API's 64 characters.
    func toolDefinitions() -> [[String: Any]] {
        ready.flatMap { server, c in
            c.tools.filter { c.config.rules[$0.name] != "off" }.map { t in
                var schema = t.schema
                if schema["type"] == nil { schema["type"] = "object" }
                let from = c.config.account.map { "\(server), \($0)" } ?? server
                return ["name": Self.fullName(server, t.name), "description": String("[\(from)] \(t.description)".prefix(1000)), "input_schema": schema]
            }
        }
    }

    /// Up to this many tools go along with every request; with more connected, agents look up the ones they need.
    static let allAtOnce = 40
    nonisolated static let lookup = "find_connector_tools"

    /// What an agent gets: every tool when there are few, else the lookup and the ones it already looked up.
    func offered(_ found: Set<String>) -> [[String: Any]] {
        let all = toolDefinitions()
        guard all.count > Self.allAtOnce else { return all }
        return [Tools.tool(Self.lookup,
                           "Look up tools of the connected services by what you want to do. The best matches become callable from your next step, with their full definitions. Search again for anything else you need.",
                           ["query": ["type": "string", "description": "the action and the thing it's about, in a few words"],
                            "server": ["type": "string", "description": "only this connector"]], required: ["query"])]
            + all.filter { found.contains($0["name"] as? String ?? "") }
    }

    /// The tools that fit a request best: words in the name count most, then the connector, then the description.
    func find(_ query: String, server: String? = nil, limit: Int = 12) -> [[String: Any]] {
        func words(_ s: String) -> [String] {
            s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
                .split { !$0.isLetter && !$0.isNumber }.map { w in w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : String(w) }
        }
        let wanted = Set(words(query)).subtracting(["the", "a", "an", "to", "of", "in", "on", "for", "and", "my", "me", "with", "from"])
        let all = toolDefinitions().filter { d in server.map { (d["name"] as? String ?? "").hasPrefix("mcp__\(Self.sanitize($0))__") } ?? true }
        let scored = all.map { d -> (Int, [String: Any]) in
            let parts = (d["name"] as? String ?? "").components(separatedBy: "__")
            let name = Set(words(parts.dropFirst(2).joined(separator: " "))), from = Set(words(parts.count > 1 ? parts[1] : ""))
            let text = Set(words(d["description"] as? String ?? ""))
            return (wanted.reduce(0) { $0 + (name.contains($1) ? 5 : 0) + (from.contains($1) ? 4 : 0) + (text.contains($1) ? 1 : 0) }, d)
        }
        let hits = scored.enumerated().filter { $0.element.0 > 0 }.sorted { ($0.element.0, -$0.offset) > ($1.element.0, -$1.offset) }.map(\.element.1)
        return Array((hits.isEmpty && server != nil ? all : hits).prefix(limit))
    }

    func resolve(_ fullName: String) -> (MCPClient, MCPClient.Tool)? {
        for (server, c) in clients {
            for t in c.tools where Self.fullName(server, t.name) == fullName { return (c, t) }
        }
        return nil
    }

    var summary: String {
        ready.map { server, c in "\(server) (\(c.config.account.map { "account \($0), " } ?? "")\(c.tools.count) tools)" }.joined(separator: ", ")
    }
}

extension Tools {
    @MainActor static func runFindConnectorTools(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let query = input["query"] as? String ?? ""
        let hits = MCPHub.shared.find(query, server: input["server"] as? String)
        guard !hits.isEmpty else {
            return Outcome(content: "Nothing connected fits \"\(query)\". Connected: \(MCPHub.shared.summary.ifEmpty("nothing")).", summary: "No matching tools")
        }
        ctx.connectorTools.formUnion(hits.compactMap { $0["name"] as? String })
        return Outcome(content: "Callable from your next step:\n" + hits.map { "- \($0["name"] as? String ?? ""): \(($0["description"] as? String ?? "").prefix(160))" }.joined(separator: "\n"),
                       summary: "Found \(hits.count) tools")
    }
}
