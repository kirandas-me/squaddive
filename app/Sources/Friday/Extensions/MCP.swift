import Foundation

/// One MCP server connection (stdio subprocess or Streamable HTTP). JSON-RPC 2.0.
final class MCPClient: @unchecked Sendable {
    struct Tool { let name: String; let description: String; let schema: [String: Any]; let readOnly: Bool; let destructive: Bool }

    let config: Extensions.ServerConfig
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
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", line]
        var env = ProcessInfo.processInfo.environment
        for (k, v) in config.env { env[k] = v }
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        let logs = Brand.dataDir.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let logURL = logs.appendingPathComponent("mcp-\(config.name).log")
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
                                readOnly: ann["readOnlyHint"] as? Bool ?? false, destructive: ann["destructiveHint"] as? Bool ?? false))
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
                if let token = await MCPAuth.validToken(for: config.name), token.refresh != nil, !retriedAuth {
                    // A stale token that still looked valid: refresh once and retry.
                    if (try? await MCPAuth.refresh(config.name, token)) != nil {
                        retriedAuth = true; defer { retriedAuth = false }
                        return try await call(tool, arguments: arguments, onInput: onInput)
                    }
                }
                needsAuth = true
                let fix = GoogleAccount.handles(config.url ?? "") ? "connect_account with server \"google\" (or Settings › Google account)" : "the Sign in button or the connect_account tool"
                return ([["type": "text", "text": "needs sign-in — \(config.name) is not connected to the user's account. Connect it with \(fix), then retry."]], true)
            }
            if t.contains("insufficient authentication scopes") || t.contains("access_token_scope_insufficient") {
                return (blocks + [["type": "text", "text": "The signed-in account didn't grant the access this needs. Ask the user to sign in again and allow every requested permission."]], true)
            }
        }
        needsAuth = false
        return (blocks, isError)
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
        let token = hasAuthHeader ? nil : await MCPAuth.validToken(for: config.name)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sid = sessionID { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in config.headers { req.setValue(v, forHTTPHeaderField: k) }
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
            needsAuth = true
            throw MCPError(hasAuthHeader ? "unauthorized (\(code)) — the auth header in Extensions was rejected"
                                         : "needs sign-in (\(code)) — connect it with " + (GoogleAccount.handles(s) ? "connect_account with server \"google\" (or Settings › Google account)" : "the Sign in button or the connect_account tool"))
        }
        if let code = h?.statusCode, code >= 400 { throw MCPError("HTTP \(code): \(String(decoding: data.prefix(200), as: UTF8.self))") }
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
        for (name, c) in clients where !wanted.contains(where: { $0.name == name && $0 == c.config }) {
            c.stop(); clients.removeValue(forKey: name)
        }
        for cfg in wanted where clients[cfg.name] == nil {
            let c = MCPClient(config: cfg)
            clients[cfg.name] = c
            Task { await c.start(); self.revision += 1 }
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

    /// Servers that need the user to sign in.
    var needingSignIn: [String] { clients.filter { $0.value.needsAuth }.map(\.key).sorted() }

    private static func sanitize(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" })
    }

    /// Tool definitions for the model. Names are capped to the API's 64-character limit.
    func toolDefinitions() -> [[String: Any]] {
        var defs: [[String: Any]] = []
        for (server, c) in clients.sorted(by: { $0.key < $1.key }) where c.status == "ready" {
            for t in c.tools {
                let name = String("mcp__\(Self.sanitize(server))__\(Self.sanitize(t.name))".prefix(64))
                var schema = t.schema
                if schema["type"] == nil { schema["type"] = "object" }
                defs.append(["name": name, "description": String("[\(server)] \(t.description)".prefix(1000)), "input_schema": schema])
            }
        }
        return defs
    }

    func resolve(_ fullName: String) -> (MCPClient, MCPClient.Tool)? {
        for (server, c) in clients {
            for t in c.tools where String("mcp__\(Self.sanitize(server))__\(Self.sanitize(t.name))".prefix(64)) == fullName { return (c, t) }
        }
        return nil
    }

    var summary: String {
        let ready = clients.filter { $0.value.status == "ready" }
        guard !ready.isEmpty else { return "" }
        return ready.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value.tools.count) tools)" }.joined(separator: ", ")
    }
}
