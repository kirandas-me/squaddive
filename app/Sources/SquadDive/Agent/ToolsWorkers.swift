import Foundation

/// External coding agents as workers: the official `claude` (Claude Code) and `codex` CLIs, run headless under the
/// user's own login. This is how SquadDive uses an existing Claude or ChatGPT subscription without ever touching OAuth
/// tokens: the CLI authenticates itself, and its own terms and usage limits apply.
enum Workers {
    struct Engine { let name: String; let path: String }

    static func find(_ name: String) -> Engine? {
        let home = NSHomeDirectory()
        let candidates = ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)",
                          "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)", "\(home)/.claude/local/\(name)"]
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return Engine(name: name, path: p) }
        // Fall back to the login shell's PATH.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v \(name)"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard p.runToEnd() else { return nil }
        let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? Engine(name: name, path: path) : nil
    }

    /// Installed engines, looked up once per launch.
    static let available: [String] = ["claude", "codex"].filter { find($0) != nil }

    /// Runs one task to completion. `onProgress` receives short status lines while it works.
    static func run(engine: Engine, task: String, cwd: String, edit: Bool, model: String?,
                    onProgress: @escaping @Sendable (String) -> Void) async -> (String, Bool) {
        var args: [String]
        let lastMessage = NSTemporaryDirectory() + "squaddive-codex-\(UUID().uuidString).txt"
        if engine.name == "claude" {
            args = ["-p", task, "--output-format", "stream-json", "--verbose",
                    "--permission-mode", edit ? "acceptEdits" : "plan"]
            if let model { args += ["--model", model] }
        } else {
            args = ["exec", "--json", "--skip-git-repo-check", "-C", cwd, "-o", lastMessage,
                    "--sandbox", edit ? "workspace-write" : "read-only", task]
            if let model { args.insert(contentsOf: ["-m", model], at: 1) }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: engine.path)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        // Never hand SquadDive's API key to the CLI: it should use the user's own sign-in (their subscription).
        for k in ["ANTHROPIC_API_KEY", "SQUADDIVE_ANTHROPIC_KEY", "ANTHROPIC_AUTH_TOKEN"] { env.removeValue(forKey: k) }
        env["PATH"] = "\((engine.path as NSString).deletingLastPathComponent):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.standardInput = FileHandle.nullDevice

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(String, Bool), Never>) in
                DispatchQueue.global().async {
                    // Drain stderr as it comes: a CLI that writes more than the pipe buffer would otherwise block forever.
                    let errLock = NSLock()
                    var errData = Data()
                    err.fileHandleForReading.readabilityHandler = { h in
                        let d = h.availableData
                        errLock.withLock { if errData.count < 200_000 { errData.append(d) } }
                    }
                    let ended = p.ended()
                    do { try p.run() } catch { cont.resume(returning: ("Couldn't start \(engine.name): \(error.localizedDescription)", false)); return }
                    var final = "", buffer = Data(), transcript: [String] = []
                    let handle = out.fileHandleForReading
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        buffer.append(chunk)
                        while let nl = buffer.firstIndex(of: 0x0A) {
                            let line = buffer[buffer.startIndex..<nl]; buffer.removeSubrange(buffer.startIndex...nl)
                            guard let ev = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
                            if let (status, result) = Self.parse(ev, engine: engine.name) {
                                if let status, status != transcript.last {
                                    let line = status.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                                    if !line.isEmpty { onProgress(line); transcript.append(status) }
                                }
                                if let result { final = result }
                            }
                        }
                    }
                    ended.wait()
                    err.fileHandleForReading.readabilityHandler = nil
                    if engine.name == "codex", let s = try? String(contentsOfFile: lastMessage, encoding: .utf8), !s.isEmpty {
                        final = s; try? FileManager.default.removeItem(atPath: lastMessage)
                    }
                    let ok = p.terminationStatus == 0
                    if final.isEmpty {
                        let e = errLock.withLock { String(decoding: errData, as: UTF8.self) }
                        final = ok ? transcript.suffix(10).joined(separator: "\n") : "\(engine.name) exited \(p.terminationStatus): \(e.suffix(2000))"
                    }
                    cont.resume(returning: (final, ok))
                }
            }
        } onCancel: { if p.isRunning { p.terminate() } }
    }

    /// Pulls a status line and/or the final result out of one stream-json (claude) or --json (codex) event.
    static func parse(_ ev: [String: Any], engine: String) -> (String?, String?)? {
        if engine == "claude" {
            switch ev["type"] as? String {
            case "assistant":
                let blocks = (ev["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for b in blocks {
                    if b["type"] as? String == "tool_use" {
                        let input = b["input"] as? [String: Any] ?? [:]
                        let detail = (input["command"] ?? input["file_path"] ?? input["pattern"] ?? input["url"] ?? "") as? String ?? ""
                        return ("\(b["name"] as? String ?? "tool") \(detail.prefix(60))", nil)
                    }
                    if b["type"] as? String == "text", let t = b["text"] as? String, !t.isEmpty {
                        return (String(t.replacingOccurrences(of: "\n", with: " ").prefix(80)), nil)
                    }
                }
                return nil
            case "result":
                return (nil, ev["result"] as? String ?? "")
            default: return nil
            }
        }
        // codex --json: item events carry commands, file changes and messages.
        let item = (ev["item"] as? [String: Any]) ?? ev
        switch item["type"] as? String ?? item["item_type"] as? String {
        case "command_execution": return ("$ \((item["command"] as? String ?? "").prefix(70))", nil)
        case "file_change": return ("edit files", nil)
        case "agent_message": return (String((item["text"] as? String ?? "").prefix(80)), nil)
        case "reasoning": return ("thinking…", nil)
        default: return nil
        }
    }
}

extension Tools {
    static func workerDefinitions() -> [[String: Any]] {
        let engines = Workers.available
        guard !engines.isEmpty else { return [] }
        return [tool("coding_agent",
                     "Hand a coding or repo task to an external coding agent CLI running under the user's own subscription (\(engines.joined(separator: ", "))): " +
                     "claude = Claude Code, codex = OpenAI Codex. Best for substantial code changes, refactors, debugging a codebase or writing a project, " +
                     "while you keep orchestrating. Runs headless in `cwd` and returns its final report. mode=edit lets it modify files in that folder; read_only only investigates.",
                     ["engine": ["type": "string", "enum": engines], "task": ["type": "string", "description": "complete, self-contained brief"],
                      "cwd": ["type": "string", "description": "project folder (default: your current directory)"],
                      "mode": ["type": "string", "enum": ["edit", "read_only"]], "model": ["type": "string", "description": "optional model override"]],
                     required: ["engine", "task"])]
    }

    @MainActor
    static func runWorker(_ input: [String: Any], ctx: ToolContext, progress: @escaping @MainActor (String) -> Void) async -> Outcome {
        let name = input["engine"] as? String ?? "claude"
        guard let engine = Workers.find(name) else { return Outcome(content: "\(name) CLI not found.", isError: true, summary: "\(name) not installed") }
        let cwd = ((input["cwd"] as? String).map { ($0 as NSString).expandingTildeInPath }) ?? ctx.cwd
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
            return Outcome(content: "Not a folder: \(cwd)", isError: true, summary: "Bad folder")
        }
        let label = name == "claude" ? "Claude Code" : "Codex"
        let t0 = Date()
        let (result, ok) = await Workers.run(engine: engine, task: input["task"] as? String ?? "", cwd: cwd,
                                             edit: (input["mode"] as? String ?? "edit") == "edit", model: input["model"] as? String) { line in
            Task { @MainActor in progress("\(label) · \(line)") }
        }
        let secs = Int(Date().timeIntervalSince(t0))
        return Outcome(content: ok ? "\(label) finished in \(secs)s:\n\(result)" : result, isError: !ok,
                       summary: "\(label) · \(ok ? "done" : "failed") in \(secs)s")
    }
}
