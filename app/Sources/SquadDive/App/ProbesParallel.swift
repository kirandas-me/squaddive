import AppKit

/// A stand-in for a model server, on this Mac: it answers in the format every "Your server" model uses, with tool calls that
/// only read, after a fixed delay. Probes run real agents against it, so scheduling can be measured and requests can be read
/// without a model, a key or a cost.
final class StandInModel: @unchecked Sendable {
    struct Seen { var at: Date; var agent: String; var turn: Int; var user: String; var all: String }

    private let lock = NSLock()
    private var seen: [Seen] = []
    private var server: HTTPServer?
    /// Tool calls each run makes before it answers, and how long each reply "thinks".
    var toolTurns = 3
    /// How many calls each of those turns asks for at once. `tool` then counts calls, not turns.
    var calls = 1
    var delay = 0.15
    /// Replaces the default tool call for a run, by what the user asked (name, input).
    var tool: @Sendable (String, Int) -> (String, [String: Any]) = { _, _ in ("bash", ["command": "sleep 0.05; ls /System/Library | head -40"]) }

    /// Replaces the default answer, by what the user asked.
    var reply: @Sendable (String) -> String? = { _ in nil }
    /// Requests to answer with this error before it works again.
    var fails: (count: Int, status: Int, message: String) = (0, 500, "")

    var requests: [Seen] { lock.withLock { seen } }
    func forget() { lock.withLock { seen.removeAll() } }

    /// Makes every model call in this process go to the stand-in, for this process only: nothing is written to the user's settings.
    /// False when anything could still reach a paid model.
    @MainActor func install() async -> Bool {
        UserDefaults.standard.setVolatileDomain(["model": "custom/stand-in", "autoExtract": false, "autoFallback": false, "speakReplies": false,
                                                 "localModel.fast": false, "keepWarmMinutes": 0, "trust": "autonomous"], forName: UserDefaults.argumentDomain)
        let ids = ["cheap", "balanced", "smart", Settings.shared.model]
        return await connect() && ids.map(Settings.shared.resolve).allSatisfy { $0 == "custom/stand-in" }
    }

    /// Listens, for agents whose own model is "custom/stand-in".
    @MainActor func connect() async -> Bool {
        guard ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("✗ FAILED run with a scratch data folder"); return false }
        // Its own port: two processes can listen on the same one, and calls then reach either.
        let first = UInt16(20_000 + ProcessInfo.processInfo.processIdentifier % 8_000)
        for port in first..<first + 20 {
            if let s = try? HTTPServer(port: port, handler: { [weak self] in await self?.answer($0) ?? .text("") }) {
                try? await Task.sleep(nanoseconds: 150_000_000)
                // Only its own answer counts.
                let who = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/who")!).0
                if who.map({ String(decoding: $0, as: UTF8.self) }) == name,
                   case .success = await ModelCatalog.shared.connect(.custom, typedBase: "http://127.0.0.1:\(port)/v1") { server = s; break }
                s.stop()
            }
        }
        return server != nil
    }

    func stop() { server?.stop(); server = nil }

    private let name = UUID().uuidString

    private func answer(_ r: HTTPServer.Request) async -> HTTPServer.Response {
        if r.path == "/who" { return .text(name) }
        if r.path.hasSuffix("/models") { return .json(["data": [["id": "stand-in", "context_length": 400_000]]]) }
        let now = Date()
        guard let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any], let messages = body["messages"] as? [[String: Any]] else { return .text("bad", status: 400) }
        func text(_ m: [String: Any]) -> String { m["content"] as? String ?? (m["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n") }
        let system = messages.first.map(text) ?? ""
        let agent = system.range(of: "# Identity\nYou are ").map { String(system[$0.upperBound...].prefix { $0 != "." }) } ?? "?"
        let asked = messages.lastIndex { $0["role"] as? String == "user" } ?? 0
        let turn = messages[asked...].filter { $0["role"] as? String == "tool" }.count
        let user = text(messages[asked])
        let failure: (Int, String)? = lock.withLock {
            seen.append(Seen(at: now, agent: agent, turn: turn, user: user, all: messages.dropFirst().map(text).joined(separator: "\n")))
            guard fails.count > 0 else { return nil }
            fails.count -= 1
            return (fails.status, fails.message)
        }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
        if let failure { return .json(["error": ["message": failure.1]], status: failure.0) }
        var delta: [String: Any] = ["role": "assistant"]
        let calls = turn < toolTurns && body["tools"] != nil
        if calls {
            delta["tool_calls"] = (0..<self.calls).map { i -> [String: Any] in
                let (name, input) = tool(user, turn + i)
                let args = String(decoding: (try? JSONSerialization.data(withJSONObject: input)) ?? Data(), as: UTF8.self)
                return ["index": i, "id": "call_\(UUID().uuidString.prefix(8))", "type": "function", "function": ["name": name, "arguments": args]]
            }
        } else { delta["content"] = reply(user) ?? "Finished: \(agent) has the result." }
        let chunks: [[String: Any]] = [
            ["id": "x", "choices": [["index": 0, "delta": delta]]],
            ["id": "x", "choices": [["index": 0, "delta": [String: Any](), "finish_reason": calls ? "tool_calls" : "stop"]],
             "usage": ["prompt_tokens": r.body.count / 4, "completion_tokens": 20]],
        ]
        let sse = chunks.map { "data: " + String(decoding: (try? JSONSerialization.data(withJSONObject: $0)) ?? Data(), as: UTF8.self) + "\n\n" }.joined() + "data: [DONE]\n\n"
        return .init(type: "text/event-stream", body: Data(sse.utf8))
    }
}

/// How long the main thread keeps other work waiting: a background thread asks it for a turn every couple of milliseconds.
final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [Double] = []
    private var running = true

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let t0 = CFAbsoluteTimeGetCurrent(), done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                lock.withLock { waits.append(ms) }
                usleep(2000)
            }
        }
    }

    /// Longest wait, and all the time spent in waits longer than a frame.
    func end() -> (longest: Double, blocked: Double) {
        lock.withLock { running = false; return (waits.max() ?? 0, waits.filter { $0 > 16 }.reduce(0, +)) }
    }
}

extension Probes {
    /// `--parallel-probe`: four agents started in the same moment against the stand-in model, first in new chats and then in long
    /// ones. Prints when each one's first request leaves, how long the main thread is held, and how long the whole takes.
    /// Free: no model, no key. Run with a scratch SQUADDIVE_DATA_DIR.
    static func parallel() async {
        line("— Agents at the same time (stand-in model on this Mac: scheduling only, not model speed) —")
        let model = StandInModel()
        guard await model.install() else { check(false, "every model call goes to the stand-in"); return }
        defer { model.stop() }
        let crew = Crew.shared
        crew.load()
        for a in Crew.samples { crew.save(a) }
        crew.load()
        let agents = [crew.chief] + Crew.samples.compactMap { crew.agent(named: $0.name) }
        // What the agents read is a Finder window of the probe's own, behind whatever the user is doing.
        let root = URL(fileURLWithPath: "/Users/Shared/SquadDive parallel probe", isDirectory: true), fm = FileManager.default
        guard !fm.fileExists(atPath: root.path) else { check(false, "\(root.path) already exists; move it away first"); return }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for i in 0..<120 { try? "x".write(to: root.appendingPathComponent("Report \(i).txt"), atomically: true, encoding: .utf8) }
        let made = ScriptRunner.run("tell application \"Finder\"\nset w to make new Finder window to (POSIX file \"\(root.path)\" as alias)\nset current view of w to list view\nreturn id of w\nend tell", language: .appleScript)
        guard made.ok, let window = Int(made.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { check(false, "a Finder window for the sample folder (\(made.output))"); return }
        defer { _ = ScriptRunner.run("tell application \"Finder\" to close Finder window id \(window)", language: .appleScript) }
        WorldState.shared.testUserApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        try? await Task.sleep(nanoseconds: 800_000_000)
        line("app in front: \(WorldState.shared.lastUserApp?.bundleIdentifier ?? "none") · accessibility \(AXIsProcessTrusted() ? "on" : "off")")
        var reads: [Double] = []
        for _ in 0..<7 {
            let t = CFAbsoluteTimeGetCurrent()
            _ = WorldState.shared.snapshot()
            reads.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        line(String(format: "reading the screen once: %.0f ms (median of 7), longest %.0f ms", reads.sorted()[3], reads.max() ?? 0))
        // Warms what only the first run of a process pays for.
        model.toolTurns = 0
        _ = await crew.session(for: agents[0]).runAndWait("warm up")

        for (name, long) in [("new chats", false), ("long chats", true)] {
            var firsts: [Double] = [], lasts: [Double] = [], totals: [Double] = [], longest: [Double] = [], blocked: [Double] = []
            for round in 0..<3 {
                for a in agents {
                    let s = crew.session(for: a)
                    if long {
                        let id = "c-long\(round)\(a.id)"
                        ConversationStore.shared.save(id: id, agentID: a.id, title: "Long", created: Date(), origin: "", transcript: longTranscript, messages: longMessages)
                        s.open(id)
                    } else { s.startNewConversation() }
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
                model.toolTurns = 3; model.forget()
                let watch = MainThreadWatch(), t0 = Date()
                await withTaskGroup(of: Void.self) { group in
                    for a in agents {
                        let s = crew.session(for: a)
                        s.run("Look through the system library and report", keepThread: true)
                        group.addTask { @MainActor in while s.isBusy { try? await Task.sleep(nanoseconds: 5_000_000) } }
                    }
                }
                let (l, b) = watch.end()
                totals.append(Date().timeIntervalSince(t0) * 1000); longest.append(l); blocked.append(b)
                let sent = agents.compactMap { a in model.requests.first { $0.agent == a.name && $0.turn == 0 }?.at.timeIntervalSince(t0) }.map { $0 * 1000 }
                if sent.count == agents.count { firsts.append(sent.min()!); lasts.append(sent.max()!) }
            }
            func mid(_ v: [Double]) -> Double { v.isEmpty ? -1 : v.sorted()[v.count / 2] }
            check(firsts.count == 3, "all four agents asked the model in every round (\(name))")
            line(String(format: "%@: first request after %.0f ms, fourth after %.0f ms · main thread held %.0f ms at most, %.0f ms in all · done in %.0f ms (medians of 3)",
                        name, mid(firsts), mid(lasts), mid(longest), mid(blocked), mid(totals)))
        }
    }

    /// About what an afternoon with one agent leaves behind: 60 exchanges with tool results of a few thousand characters.
    private static var longMessages: [[String: Any]] {
        let result = String(repeating: "/System/Library/Frameworks/Example.framework (directory, 14 items)\n", count: 60)
        return (0..<60).flatMap { i -> [[String: Any]] in
            [["role": "user", "content": [["type": "text", "text": "Question \(i) about the project"]]],
             ["role": "assistant", "content": [["type": "tool_use", "id": "t\(i)", "name": "bash", "input": ["command": "ls -la /System/Library"]]]],
             ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(i)", "content": result]]],
             ["role": "assistant", "content": [["type": "text", "text": "Answer \(i)."]]]]
        }
    }
    private static var longTranscript: [ChatItem] {
        let out = String(repeating: "/System/Library/Frameworks/Example.framework (directory, 14 items)\n", count: 60)
        return (0..<60).flatMap { i in
            [ChatItem(role: .user, text: "Question \(i) about the project"),
             ChatItem(role: .assistant, text: "Answer \(i).", steps: [.init(icon: "terminal", title: "Ran a command", ok: true, ms: 40, kind: "tool", tool: "bash", input: "ls", output: out)])]
        }
    }
}
