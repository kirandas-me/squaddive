import AppKit
import Testing
@testable import SquadDive

@Suite("ChatGPT plan through Codex", .serialized)
struct CodexPlanTests {
    init() { _ = TestEnv.dataDir }

    private static func json(_ s: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:] }
    private static func lines(_ s: String) -> [[String: Any]] { s.split(separator: "\n").map { json(String($0)) } }
    private static func user(_ t: String) -> [String: Any] { ["role": "user", "content": [["type": "text", "text": t]]] }
    private static func reply(_ r: [String: Any]) -> [String: Any] { ["role": "assistant", "content": r["content"] ?? []] }
    private static func blocks(_ r: [String: Any]) -> [[String: Any]] { r["content"] as? [[String: Any]] ?? [] }
    private static func text(_ r: [String: Any]) -> String { blocks(r).compactMap { $0["text"] as? String }.joined() }
    private static func result(_ id: String, _ t: String) -> [String: Any] { ["type": "tool_result", "tool_use_id": id, "content": t] }

    // MARK: Reading Codex's messages (recorded from codex-cli 0.164.0, ids and contents scrubbed)

    @Test func recordedParallelToolCalls() {
        var r = CodexPlanClient.Reply(model: "gpt-6-luna", tools: ["read_code", "look"])
        var events: [String] = [], readyAt: [Int] = []
        for (i, m) in Self.lines(Self.asking).enumerated() {
            for e in r.take(m) {
                if case .toolStarted(let id, let name) = e { events.append("\(id) \(name)") }
                if case .blockDone(let b, let invalid) = e { events.append("\(b["input"] ?? "") \(invalid)") }
            }
            if r.wantsTools { readyAt.append(i) }
        }
        #expect(events == ["call-6 read_code", "[\"part\": a] false", "call-8 look", "[:] false"])
        // The second call came after the response was reported finished: the reply must wait for it.
        #expect(readyAt == [Self.lines(Self.asking).count - 1])
        let m = r.message
        #expect(m["stop_reason"] as? String == "tool_use" && m["_model"] as? String == "gpt-6-luna")
        #expect(Self.blocks(m).map { $0["id"] as? String } == ["call-6", "call-8"])
        #expect(m["usage"] as? [String: Int] == ["input_tokens": 120, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0, "output_tokens": 45])
    }

    @Test func recordedAnswer() {
        var r = CodexPlanClient.Reply(model: "gpt-6-luna", tools: ["read_code", "look"])
        var streamed = ""
        for m in Self.lines(Self.answering) { for e in r.take(m) { if case .textDelta(let t) = e { streamed += t } } }
        guard case .done = r.end else { Issue.record("should have ended"); return }
        let m = r.message, content = Self.blocks(m)
        #expect(streamed == "19×21 is larger than 17×23.  \nCode: KIWI-42; wall: red." && Self.text(m) == streamed)
        #expect(m["stop_reason"] as? String == "end_turn")
        #expect((m["usage"] as? [String: Int])?["input_tokens"] == 194)
        // Reasoning is kept for a later thread, marked so that the same model on an API key is never sent it.
        #expect(content.map { $0["type"] as? String } == ["openai_reasoning", "text"])
        let history = [Self.user("q"), Self.reply(m)]
        #expect(!OpenAIClient.input(from: history, model: "gpt-6-luna").contains { $0["type"] as? String == "reasoning" })
        #expect(CodexPlanClient.split(history + [Self.user("more")], model: "gpt-6-luna").items.map { $0["type"] as? String } == ["message", "reasoning", "message"])
    }

    @Test func codexUsingItsOwnToolsEndsTheTurn() {
        for m in [#"{"method":"item/started","params":{"item":{"type":"commandExecution","id":"x","command":"ls"}}}"#,
                  #"{"method":"item/started","params":{"item":{"type":"webSearch","id":"x","query":"q"}}}"#,
                  #"{"method":"rawResponseItem/completed","params":{"item":{"type":"custom_tool_call","name":"exec","call_id":"c","input":"text(1)"}}}"#,
                  #"{"method":"item/commandExecution/requestApproval","id":4,"params":{}}"#] {
            var r = CodexPlanClient.Reply(model: "m", tools: ["exec"])
            _ = r.take(Self.json(m))
            guard case .ownTool = r.end else { Issue.record("not caught: \(m)"); continue }
        }
    }

    /// Codex answers these by itself and the model goes on, so nothing is handed to SquadDive.
    @Test func callsCodexRejectsAreNotWaitedFor() {
        var r = CodexPlanClient.Reply(model: "m", tools: ["look"])
        for m in [#"{"method":"rawResponseItem/completed","params":{"item":{"type":"function_call","name":"nope","arguments":"{}","call_id":"a"}}}"#,
                  #"{"method":"rawResponseItem/completed","params":{"item":{"type":"function_call","name":"look","arguments":"{bad","call_id":"b"}}}"#,
                  #"{"method":"rawResponse/completed","params":{"usage":{"inputTokens":5,"outputTokens":1}}}"#] { _ = r.take(Self.json(m)) }
        #expect(!r.wantsTools && !r.responseDone && r.end == nil)
    }

    @Test func failuresSayWhatToDo() {
        func error(_ s: String, _ limits: String = "{}") -> Error {
            CodexPlanClient.error(from: Self.json(s), limits: Self.json(limits), model: "GPT-X", offered: ["GPT-X", "GPT-6-Luna"])
        }
        let limits = #"{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":1798930115},"secondary":{"usedPercent":40,"resetsAt":1799930115}}}"#
        let limit = error(#"{"message":"You've hit your usage limit.","codexErrorInfo":"usageLimitExceeded"}"#, limits)
        #expect(limit as? CodexPlanClient.PlanError == .usageLimit(resets: Date(timeIntervalSince1970: 1798930115)))
        #expect(limit.localizedDescription.contains("resets on "))
        #expect(error(#"{"message":"x","codexErrorInfo":"usageLimitExceeded"}"#).localizedDescription == "Your ChatGPT plan's Codex limit is used up.")
        #expect(error(#"{"message":"x","codexErrorInfo":"unauthorized"}"#) as? CodexPlanClient.PlanError == .signedOut)
        #expect(error(#"{"message":"{\"detail\":\"The 'gpt-x' model is not supported when using Codex with a ChatGPT account.\"}","codexErrorInfo":"other"}"#) as? CodexPlanClient.PlanError
            == .modelNotOffered("GPT-X", offered: ["GPT-6-Luna"]))
        // Passing trouble stays retryable, so the agent's own model fallback applies.
        #expect((error(#"{"message":"busy","codexErrorInfo":"serverOverloaded"}"#) as? AnthropicClient.APIError)?.retryable == true)
        #expect((error(#"{"message":"cut","codexErrorInfo":{"responseStreamDisconnected":{"httpStatusCode":502}}}"#) as? AnthropicClient.APIError)?.status == 502)
    }

    // MARK: Translating requests

    @Test func requestTranslation() {
        let r = CodexPlanClient.Request(["model": "m", "system": [["type": "text", "text": "a"], ["type": "text", "text": "b"]],
                                         "tools": [["name": "look", "description": "d", "input_schema": ["type": "object"]], ["type": "bash_20250124", "name": "bash"],
                                                   ["type": "web_search_20260209", "name": "web_search"]],
                                         "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": ["type": "object"]]]])
        #expect(r.system == "a\n\nb" && r.effort == "high" && r.schema?["type"] as? String == "object")
        #expect(r.toolNames == ["look", "bash"])   // no web search: Codex would run it
        #expect(r.tools.allSatisfy { $0["type"] as? String == "function" && $0["inputSchema"] is [String: Any] })
        let (items, input) = CodexPlanClient.split([Self.user("old"), ["role": "assistant", "content": "answer"],
            ["role": "user", "content": [["type": "text", "text": "new"], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "QUJD"]]]]], model: "m")
        #expect(items.map { $0["type"] as? String } == ["message", "message"])
        #expect(input.map { $0["type"] as? String } == ["text", "image"] && input.last?["url"] as? String == "data:image/png;base64,QUJD")
        // Results of calls another model made: history, with nothing left over as input.
        let foreign = CodexPlanClient.split([Self.user("go"), ["role": "assistant", "content": [["type": "tool_use", "id": "toolu_1", "name": "look", "input": [String: Any]()]]],
                                             ["role": "user", "content": [Self.result("toolu_1", "seen")]]], model: "m")
        #expect(foreign.items.map { $0["type"] as? String } == ["message", "function_call", "function_call_output"] && foreign.input.isEmpty)
    }

    @Test func toolResults() {
        let picture: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "QUJD"]]
        let a = CodexPlanClient.answer(["type": "tool_result", "tool_use_id": "c", "content": [["type": "text", "text": "ok"], picture]])
        #expect(a["success"] as? Bool == true)
        #expect(a["contentItems"] as? [[String: String]] == [["type": "inputText", "text": "ok"], ["type": "inputImage", "imageUrl": "data:image/jpeg;base64,QUJD"]])
        let failed = CodexPlanClient.answer(["type": "tool_result", "tool_use_id": "c", "is_error": true, "content": "no such file"])
        #expect(failed["success"] as? Bool == false && (failed["contentItems"] as? [[String: String]])?.first?["text"] == "Error: no such file")
    }

    @Test func continuingAThread() {
        let first = [Self.user("hi")], said: [String: Any] = ["role": "assistant", "content": [["type": "tool_use", "id": "c1", "name": "look", "input": ["n": 1], "_p": "openai"]]]
        let seen = (first + [said]).map { CodexPlanClient.digest($0) }
        func next(_ messages: [[String: Any]], open: Set<String>) -> CodexPlanClient.Next? {
            CodexPlanClient.next(after: seen, open: open, messages: messages, digests: messages.map { CodexPlanClient.digest($0) })
        }
        let answered = first + [said, ["role": "user", "content": [Self.result("c1", "done"), ["type": "text", "text": "and hurry"]]]]
        guard case .answer(let results, let extra)? = next(answered, open: ["c1"]) else { Issue.record("should answer"); return }
        #expect(Array(results.keys) == ["c1"] && extra.first?["text"] as? String == "and hurry")
        #expect(next(answered, open: ["c1", "c2"]) == nil)            // a call without its result
        #expect(next(answered, open: []) == nil)                      // the turn is over: nothing waits for a result
        #expect(next(first + [said], open: ["c1"]) == nil)            // nothing new
        #expect(next([Self.user("hello")] + answered.dropFirst(), open: ["c1"]) == nil)   // another conversation
        guard case .ask(let history, let last)? = next(first + [said, Self.user("a"), ["role": "assistant", "content": "local"], Self.user("b")], open: []) else { Issue.record("should ask"); return }
        #expect(history.count == 2 && last?["role"] as? String == "user")
        // Cache marks and private notes don't make a message a different one.
        #expect(CodexPlanClient.digest(["a": 1, "cache_control": ["x": 1], "_p": "y"]) == CodexPlanClient.digest(["a": 1]))
        #expect(CodexPlanClient.digest(["a": "1"]) != CodexPlanClient.digest(["a": 1]))
    }

    @Test func modelsAndEffort() throws {
        let luna = try #require(CodexPlanClient.model(["id": "gpt-6-luna", "model": "gpt-6-luna", "displayName": "GPT-6-Luna", "isDefault": true, "hidden": false, "inputModalities": ["text", "image"],
                                                       "defaultReasoningEffort": "medium", "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"], ["reasoningEffort": "ultra"]]]))
        #expect(try CodexPlanClient.pick("", from: [luna]) == luna && CodexPlanClient.pick("default", from: [luna]) == luna)
        #expect(throws: CodexPlanClient.PlanError.modelNotOffered("gpt-9", offered: ["GPT-6-Luna"])) { try CodexPlanClient.pick("gpt-9", from: [luna]) }
        #expect(CodexPlanClient.effort("high", offered: luna.efforts) == "high")
        #expect(CodexPlanClient.effort("medium", offered: luna.efforts) == "low")
        #expect(CodexPlanClient.effort("none", offered: luna.efforts) == "low")
        #expect(CodexPlanClient.effort("max", offered: luna.efforts) == "high")   // never ultra, which brings sub-agents
    }

    // MARK: Lockdown

    @Test func lockdown() throws {
        let args = CodexPlanClient.arguments(mcpServers: ["plain", "odd \"name\""], catalog: "/tmp/a b/models.json")
        #expect(args.first == "app-server" && args.contains("features.shell_tool=false") && args.contains("web_search=\"disabled\"") && args.contains("notify=[]"))
        #expect(args.last == #"mcp_servers={"plain"={enabled=false},"odd \"name\""={enabled=false}}"#)
        #expect(args.contains(#"model_catalog_json="/tmp/a b/models.json""#))
        let env = CodexPlanClient.environment(for: "/opt/x/codex", from: ["HOME": "/h", "OPENAI_API_KEY": "k", "ANTHROPIC_API_KEY": "k", "SQUADDIVE_DATA_DIR": "d", "LC_ALL": "C"])
        #expect(Set(env.keys) == ["HOME", "LC_ALL", "PATH"] && env["PATH"]?.hasPrefix("/opt/x:") == true)
        let plain = try #require(CodexPlanClient.plainCatalog(Data(#"{"models":[{"slug":"m","tool_mode":"code_mode_only","multi_agent_version":"v2","apply_patch_tool_type":"freeform","shell_type":"unified_exec","context_window":9}]}"#.utf8)))
        let m = try #require((Self.json(String(decoding: plain, as: UTF8.self))["models"] as? [[String: Any]])?.first)
        #expect(m["tool_mode"] == nil && m["multi_agent_version"] == nil && m["apply_patch_tool_type"] == nil && m["shell_type"] as? String == "disabled" && m["context_window"] as? Int == 9)
        #expect(CodexPlanClient.plainCatalog(Data("{}".utf8)) == nil)
    }

    @Test func splitsLines() {
        var l = CodexPlanClient.Lines()
        #expect(l.feed(Data("{\"a\":".utf8)).isEmpty)
        #expect(l.feed(Data("1}\n{}\n{".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}", "{}"])
        #expect(l.feed(Data("}\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{}"])
    }

    // MARK: The whole client, against a stand-in for the CLI that follows the recorded protocol

    private func body(_ messages: [[String: Any]], model: String = "") -> [String: Any] {
        ["model": model, "system": "s", "messages": messages, "output_config": ["effort": "low"],
         "tools": [["name": "look", "description": "d", "input_schema": ["type": "object"]]]]
    }

    private func standIn(_ account: String = #"{"type":"chatgpt","planType":"plus","email":null}"#, idleAfter: Double = 600, hesitation: useconds_t = 0) throws -> (client: CodexPlanClient, sent: () -> [[String: Any]]) {
        let dir = TestEnv.dataDir.appendingPathComponent("codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bin = dir.appendingPathComponent("codex"), log = dir.appendingPathComponent("codex.log")
        try Self.standInScript.replacingOccurrences(of: "ACCOUNT", with: account).write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        return (CodexPlanClient(executable: bin.path, idleAfter: idleAfter, hesitation: hesitation), { Self.lines((try? String(contentsOf: log, encoding: .utf8)) ?? "") })
    }

    @Test func toolTurnAcrossTwoCallsInOneThread() async throws {
        let (client, sent) = try standIn()
        var chat = [Self.user("tools")]
        let r1 = try await client.send(body(chat))
        #expect(r1["stop_reason"] as? String == "tool_use" && Self.blocks(r1).map { $0["id"] as? String } == ["c1", "c2"])
        chat += [Self.reply(r1), ["role": "user", "content": [Self.result("c2", "two"), Self.result("c1", "one"), ["type": "text", "text": "extra"]]]]
        let r2 = try await client.send(body(chat))
        #expect(Self.text(r2) == "got one two")
        chat += [Self.reply(r2), Self.user("hi")]
        #expect(Self.text(try await client.send(body(chat))) == "pong")
        #expect(await client.threadsStarted == 1)
        let methods = sent().compactMap { $0["method"] as? String }
        #expect(methods.filter { $0 == "turn/start" }.count == 2 && methods.filter { $0 == "turn/steer" }.count == 1 && !methods.contains("thread/inject_items"))
        await client.shutdown()
        // The process is gone: the conversation carries on in a new thread that is given its history.
        chat += [["role": "assistant", "content": "pong"], Self.user("hi")]
        #expect(Self.text(try await client.send(body(chat))) == "pong")
        let seeded = sent().first { $0["method"] as? String == "thread/inject_items" }?["params"] as? [String: Any]
        #expect((seeded?["items"] as? [[String: Any]])?.filter { $0["type"] as? String == "function_call_output" }.count == 2)
        await client.shutdown()
    }

    /// Messages that came just as the client began to wait woke nobody, and the turn stood still for 15 minutes.
    @Test(.timeLimit(.minutes(1))) func noMessageIsMissed() async throws {
        let (client, _) = try standIn(hesitation: 2000)
        for _ in 0..<20 { #expect(Self.text(try await client.send(body([Self.user("hi")]))) == "pong") }
        await client.shutdown()
    }

    @Test func agentsShareOneProcess() async throws {
        let (client, sent) = try standIn()
        async let a = client.send(body([Self.user("hi")])), b = client.send(body([Self.user("tools")])), c = client.send(body([Self.user("hi"), ["role": "assistant", "content": "x"], Self.user("hi")]))
        let all = try await [a, b, c]
        #expect(all.map { $0["stop_reason"] as? String } == ["end_turn", "tool_use", "end_turn"])
        #expect(sent().filter { $0["method"] as? String == "initialize" }.count == 1)
        #expect(await client.threadsStarted == 3)
        await client.shutdown()
    }

    @Test func cancelInterruptsTheTurn() async throws {
        let (client, _) = try standIn()
        let heard = AsyncStream.makeStream(of: Void.self)
        let request = body([Self.user("slow")])
        let task = Task { try await client.stream(request) { _ in heard.continuation.yield() } }
        for await _ in heard.stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        for _ in 0..<200 { if await client.turnsInterrupted == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await client.turnsInterrupted == 1)
        await client.shutdown()
    }

    /// Tools can change between two steps, when a connector comes online for example.
    @Test func changedToolsStartANewThreadAndEndTheOldTurn() async throws {
        let (client, sent) = try standIn()
        let r = try await client.send(body([Self.user("tools")]))
        var next = body([Self.user("tools"), Self.reply(r), ["role": "user", "content": [Self.result("c1", "one"), Self.result("c2", "two"), ["type": "text", "text": "hi"]]]])
        next["tools"] = [["name": "other", "description": "d", "input_schema": ["type": "object"]]]
        _ = try await client.send(next)
        for _ in 0..<200 { if await client.turnsInterrupted == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await client.turnsInterrupted == 1)
        #expect(await client.threadsStarted == 2)
        #expect(sent().contains { $0["method"] as? String == "thread/inject_items" })
        await client.shutdown()
    }

    @Test func stopsWhenIdleAndWhenTheAppQuits() async throws {
        func stopped(_ c: CodexPlanClient) async throws -> Bool {
            for _ in 0..<200 { if await !c.isRunning { return true }; try await Task.sleep(nanoseconds: 10_000_000) }
            return false
        }
        let idle = try standIn(idleAfter: 0.2).client
        _ = try await idle.send(body([Self.user("tools")]))
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(await idle.isRunning)   // a tool is still running
        await idle.shutdown()
        _ = try await idle.send(body([Self.user("hi")]))
        #expect(try await stopped(idle))
        let quitting = try standIn().client
        _ = try await quitting.send(body([Self.user("hi")]))
        #expect(await quitting.isRunning)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(try await stopped(quitting))
    }

    @Test func troubleIsReported() async throws {
        let (client, _) = try standIn()
        await #expect(throws: CodexPlanClient.PlanError.usageLimit(resets: Date(timeIntervalSince1970: 1798930115))) { try await client.send(body([Self.user("limit")])) }
        await #expect(throws: CodexPlanClient.PlanError.usedOwnTool("commandExecution")) { try await client.send(body([Self.user("shell")])) }
        await #expect(throws: CodexPlanClient.PlanError.modelNotOffered("gpt-9", offered: ["Test"])) { try await client.send(body([Self.user("hi")], model: "gpt-9")) }
        // It dies on every try: started again once, then reported as passing trouble.
        await #expect(throws: AnthropicClient.APIError.self) { try await client.send(body([Self.user("die")])) }
        #expect(Self.text(try await client.send(body([Self.user("hi")]))) == "pong")
        #expect(await client.status() == .ready(plan: "plus"))
        await client.shutdown()
    }

    @Test func signInStates() async throws {
        #expect(await (try standIn("null")).client.status() == .signedOut)
        guard case .unavailable(let why) = await (try standIn(#"{"type":"apiKey"}"#)).client.status() else { Issue.record("an API key is not a plan"); return }
        #expect(why.contains("API key"))
    }

    private static let standInScript = #"""
    #!/usr/bin/perl
    use strict; use JSON::PP; $| = 1;
    if ("@ARGV" =~ /mcp list/) { print "[]"; exit }
    if ("@ARGV" =~ /debug models/) { print '{"models":[{"slug":"gpt-test"}]}'; exit }
    open(my $log, '>>', "$0.log"); $log->autoflush(1);
    my ($n, %turn, %got) = (0);
    sub out { print encode_json($_[0]), "\n" }
    sub note { my ($t, $m, %p) = @_; out({ method => $m, params => { threadId => $t, turnId => $turn{$t}, %p } }) }
    sub say_ { my ($t, $s) = @_; note($t, 'item/agentMessage/delta', itemId => 'm', delta => $s); note($t, 'item/completed', item => { type => 'agentMessage', id => 'm', text => $s });
               note($t, 'rawResponse/completed', usage => { inputTokens => 10, cachedInputTokens => 4, outputTokens => 2 }) }
    sub done { my ($t, $status, $e) = @_; note($t, 'turn/completed', turn => { id => $turn{$t}, status => $status, error => $e }) }
    sub ask { my ($t, $c) = @_; out({ id => "$t/$c", method => 'item/tool/call', params => { threadId => $t, turnId => $turn{$t}, callId => $c, tool => 'look', arguments => {} } }) }
    while (my $line = <STDIN>) {
      print $log $line; my $m = decode_json($line); my ($id, $me, $p) = ($m->{id}, $m->{method} // '', $m->{params});
      if (!$me) {
        my ($t, $c) = split m{/}, $id; $got{$t}{$c} = $m->{result}{contentItems}[0]{text};
        if (keys %{ $got{$t} } == 2) { say_($t, "got $got{$t}{c1} $got{$t}{c2}"); done($t, 'completed') }
        next;
      }
      next unless defined $id;
      my $r = {};
      $r = { account => decode_json('{"a":ACCOUNT}')->{a} } if $me eq 'account/read';
      $r = { data => [{ model => 'gpt-test', displayName => 'Test', isDefault => JSON::PP::true, hidden => JSON::PP::false, supportedReasoningEfforts => [{ reasoningEffort => 'low' }] }] } if $me eq 'model/list';
      $r = { data => [] } if $me =~ m{^(experimentalFeature|mcpServerStatus)/list$};
      $r = { rateLimits => { primary => { usedPercent => 100, resetsAt => 1798930115 } } } if $me eq 'account/rateLimits/read';
      $r = { thread => { id => 't' . ++$n }, sandbox => { type => 'readOnly' }, approvalPolicy => 'never' } if $me eq 'thread/start';
      my $t = $p->{threadId};
      if ($me eq 'turn/start') { $turn{$t} = 'turn' . ++$n; $r = { turn => { id => $turn{$t} } } }
      out({ id => $id, result => $r });
      done($t, 'interrupted') if $me eq 'turn/interrupt';
      next unless $me eq 'turn/start';
      my $say = $p->{input}[0]{text};
      if ($say eq 'hi') { say_($t, 'pong'); done($t, 'completed') }
      if ($say eq 'slow') { note($t, 'item/agentMessage/delta', itemId => 'm', delta => 'one') }
      if ($say eq 'shell') { note($t, 'item/started', item => { type => 'commandExecution', id => 'x' }) }
      if ($say eq 'die') { exit 1 }
      if ($say eq 'limit') { done($t, 'failed', { message => 'limit', codexErrorInfo => 'usageLimitExceeded' }) }
      if ($say eq 'tools') {
        $got{$t} = {};
        note($t, 'rawResponseItem/completed', item => { type => 'function_call', name => 'look', arguments => '{}', call_id => $_ }) for 'c1', 'c2';
        ask($t, 'c1'); note($t, 'rawResponse/completed', usage => { inputTokens => 10, outputTokens => 2 }); ask($t, 'c2');
      }
    }
    """#

    private static let asking = #"""
    {"method":"turn/started","params":{"threadId":"id-1","turn":{"id":"id-2","status":"inProgress","error":null}}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"message","id":"msg-3","role":"user","content":[{"type":"input_text","text":"Work out which is larger, 17*23 or 19*21, say it in one short sentence, then call read_code with part \"a\" and look, both at once. Then tell me the code and the wall colour in one line."}]}}}
    {"method":"item/started","params":{"item":{"type":"userMessage","id":"id-4","content":[{"type":"text","text":"Work out which is larger, 17*23 or 19*21, say it in one short sentence, then call read_code with part \"a\" and look, both at once. Then tell me the code and the wall colour in one line.","text_elements":[]}]},"threadId":"id-1","turnId":"id-2"}}
    {"method":"item/completed","params":{"item":{"type":"userMessage","id":"id-4","content":[{"type":"text","text":"Work out which is larger, 17*23 or 19*21, say it in one short sentence, then call read_code with part \"a\" and look, both at once. Then tell me the code and the wall colour in one line.","text_elements":[]}]},"threadId":"id-1","turnId":"id-2"}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"function_call","status":"completed","id":"fc-5","name":"read_code","arguments":"{\"part\": \"a\"}","call_id":"call-6"}}}
    {"method":"item/started","params":{"item":{"type":"dynamicToolCall","id":"call-6","tool":"read_code","arguments":{"part":"a"},"status":"inProgress"},"threadId":"id-1","turnId":"id-2"}}
    {"method":"item/tool/call","id":0,"params":{"threadId":"id-1","turnId":"id-2","callId":"call-6","namespace":null,"tool":"read_code","arguments":{"part":"a"}}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"function_call","status":"completed","id":"fc-7","name":"look","arguments":"{}","call_id":"call-8"}}}
    {"method":"rawResponse/completed","params":{"threadId":"id-1","turnId":"id-2","responseId":"resp-9","usage":{"totalTokens":165,"inputTokens":120,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":45,"reasoningOutputTokens":0}}}
    {"method":"item/started","params":{"item":{"type":"dynamicToolCall","id":"call-8","tool":"look","arguments":{},"status":"inProgress"},"threadId":"id-1","turnId":"id-2"}}
    {"method":"item/tool/call","id":1,"params":{"threadId":"id-1","turnId":"id-2","callId":"call-8","namespace":null,"tool":"look","arguments":{}}}
    """#

    private static let answering = #"""
    {"method":"item/completed","params":{"item":{"type":"dynamicToolCall","id":"call-6","tool":"read_code","arguments":{"part":"a"},"status":"completed","contentItems":[{"type":"inputText","text":"KIWI-42"}],"success":true,"durationMs":503},"threadId":"id-1","turnId":"id-2"}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"function_call_output","id":"fco-10","call_id":"call-6","output":"KIWI-42"}}}
    {"method":"item/completed","params":{"item":{"type":"dynamicToolCall","id":"call-8","tool":"look","arguments":{},"status":"completed","contentItems":[{"type":"inputImage","imageUrl":"data:image/png;base64,<cut>"}],"success":true,"durationMs":994},"threadId":"id-1","turnId":"id-2"}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"function_call_output","id":"fco-11","call_id":"call-8","output":[{"type":"input_image","image_url":"data:image/png;base64,<cut>","detail":"high"}]}}}
    {"method":"thread/tokenUsage/updated","params":{"threadId":"id-1","turnId":"id-2","tokenUsage":{"total":{"totalTokens":165,"inputTokens":120,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":45,"reasoningOutputTokens":0},"last":{"totalTokens":165,"inputTokens":120,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":45,"reasoningOutputTokens":0},"modelContextWindow":258400}}}
    {"method":"item/started","params":{"item":{"type":"reasoning","id":"rs-12","summary":[],"content":[]},"threadId":"id-1","turnId":"id-2"}}
    {"method":"item/completed","params":{"item":{"type":"reasoning","id":"rs-12","summary":[],"content":[]},"threadId":"id-1","turnId":"id-2"}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"reasoning","id":"rs-12","summary":[],"encrypted_content":"gAAAA-scrubbed"}}}
    {"method":"item/started","params":{"item":{"type":"agentMessage","id":"msg-13","text":"","phase":"final_answer"},"threadId":"id-1","turnId":"id-2"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"19"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"×"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"21"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" is"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" larger"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" than"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" "}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"17"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"×"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"23"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"."}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"  \n"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"Code"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":":"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" KI"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"WI"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"-"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"42"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":";"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" wall"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":":"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":" red"}}
    {"method":"item/agentMessage/delta","params":{"threadId":"id-1","turnId":"id-2","itemId":"msg-13","delta":"."}}
    {"method":"item/completed","params":{"item":{"type":"agentMessage","id":"msg-13","text":"19×21 is larger than 17×23.  \nCode: KIWI-42; wall: red.","phase":"final_answer"},"threadId":"id-1","turnId":"id-2"}}
    {"method":"rawResponseItem/completed","params":{"threadId":"id-1","turnId":"id-2","item":{"type":"message","status":"completed","id":"msg-13","role":"assistant","content":[{"type":"output_text","text":"19×21 is larger than 17×23.  \nCode: KIWI-42; wall: red."}],"phase":"final_answer"}}}
    {"method":"rawResponse/completed","params":{"threadId":"id-1","turnId":"id-2","responseId":"resp-14","usage":{"totalTokens":277,"inputTokens":194,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":83,"reasoningOutputTokens":54}}}
    {"method":"thread/tokenUsage/updated","params":{"threadId":"id-1","turnId":"id-2","tokenUsage":{"total":{"totalTokens":442,"inputTokens":314,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":128,"reasoningOutputTokens":54},"last":{"totalTokens":277,"inputTokens":194,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":83,"reasoningOutputTokens":54},"modelContextWindow":258400}}}
    {"method":"turn/completed","params":{"threadId":"id-1","turn":{"id":"id-2","status":"completed","error":null}}}
    """#
}
