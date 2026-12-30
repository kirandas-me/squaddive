import Foundation

/// Terminal hands: a bash tool whose working directory persists between calls, background jobs,
/// and Claude's built-in text editor tool (with automatic backups before every change).
extension Tools {
    // MARK: bash

    @MainActor
    static func runBash(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        if input["restart"] as? Bool == true {
            ctx.cwd = NSHomeDirectory()
            return Outcome(content: "Shell restarted (cwd = home).", summary: "Shell restarted")
        }
        let cmd = input["command"] as? String ?? ""
        let marker = "__SQUADDIVE_CWD_\(UUID().uuidString.prefix(8))__"
        let wrapped = UndoJournal.shared.shellPrelude(ctx.undoGroup)
            + "cd \(quote(ctx.cwd)) 2>/dev/null || cd ~\n\(cmd)\n__rc=$?\nprintf '\\n\(marker)%s' \"$PWD\"\nexit $__rc"
        let (env, denied) = Vault.shared.shellEnv(for: cmd, agent: ctx.agent)
        if !denied.isEmpty {
            return Outcome(content: "Not run: vault items unavailable — \(denied.joined(separator: "; ")). Use vault action=list.", isError: true, summary: "Vault item unavailable")
        }
        let level = Sandbox.level(for: ctx.agent)
        // The wrappers only see rm, mv, cp and mkdir: copy the files this command names first, so any other edit can be
        // undone too. Commands that rewrite files they don't name (find -delete, git reset --hard, formatters…) get a
        // snapshot of the folder they work in.
        let watch = ctx.undoGroup == nil || Policy.shellIsReadOnly(cmd) ? nil : ShellWatch(cmd, cwd: ctx.cwd)
        if let watch, UndoJournal.isBulkRewrite(cmd), !watch.covers(cmd) {
            _ = UndoJournal.shared.checkpoint(ctx.undoGroup, folder: watch.folders.last ?? ctx.cwd)
        }
        // Stopped meanwhile, the agent may already be on its next run.
        let run = ctx.undoGroup, logged = UndoJournal.shared.group(run)?.ops.count ?? 0
        let r = await Shell.run(wrapped, timeout: 600, env: env, sandbox: level)
        UndoJournal.shared.drain(run)
        if let watch {
            let seen = Array((UndoJournal.shared.group(run)?.ops ?? []).dropFirst(logged))
            for op in watch.changes(seen: seen) { UndoJournal.shared.record(run, op) }
        }
        var out = r.output
        if let range = out.range(of: marker, options: .backwards) {
            let newDir = String(out[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !newDir.isEmpty { ctx.cwd = newDir }
            out = String(out[..<range.lowerBound])
            if out.hasSuffix("\n") { out.removeLast() }
        }
        if !env.isEmpty || !Vault.shared.entries.isEmpty { out = Vault.shared.redact(out) }
        var body = out.isEmpty ? "(no output)" : out
        if level != .off, r.exitCode != 0, out.contains("Operation not permitted") || out.contains("deny(") {
            body += "\n[SquadDive sandbox (\(level.rawValue)) blocked part of this command. Credential stores and ~/.ssh can't be read or written, so ssh and git over SSH have no key here (HTTPS works); login items can't be written\(level == .strict ? "; writes are limited to the working folder, and there is no internet or scripting of other apps" : ""). Don't look for a way around it. Use the vault for secrets.]"
        }
        if level != .off, r.exitCode != 0, out.contains("LSOpen") || out.contains("(-54)") {
            body += "\n[Commands can't open apps, files or links from inside the sandbox. Use the `open` tool.]"
        }
        if r.timedOut { body = "[timed out after 600s — use start_job for long-running commands]\n" + body }
        if r.exitCode != 0 { body += "\n[exit \(r.exitCode)]" }
        let dir = (ctx.cwd as NSString).abbreviatingWithTildeInPath
        return Outcome(content: body, isError: r.exitCode != 0, summary: "\(dir) $ \(cmd.replacingOccurrences(of: "\n", with: " ; ").prefix(70)) · \(r.ms) ms")
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Background jobs

    final class Job { let id: String; let command: String; let process: Process; let log: URL; let started = Date()
        init(id: String, command: String, process: Process, log: URL) { self.id = id; self.command = command; self.process = process; self.log = log } }
    @MainActor static var jobs: [String: Job] = [:]

    @MainActor
    static func startJob(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let cmd = input["command"] as? String ?? ""
        let cwd = (input["cwd"] as? String).map { ($0 as NSString).expandingTildeInPath } ?? ctx.cwd
        let id = "job-" + UUID().uuidString.prefix(6).lowercased()
        let dir = Brand.dataDir.appendingPathComponent("jobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("\(id).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        let (env, denied) = Vault.shared.shellEnv(for: cmd, agent: ctx.agent)
        if !denied.isEmpty { return Outcome(content: "Not started: vault items unavailable — \(denied.joined(separator: "; ")).", isError: true, summary: "Vault item unavailable") }
        guard let (exe, args) = Sandbox.command(UndoJournal.shared.shellPrelude(ctx.undoGroup) + cmd, level: Sandbox.level(for: ctx.agent), cwd: cwd) else {
            return Outcome(content: Sandbox.unavailable, isError: true, summary: "Sandbox unavailable")
        }
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        if !env.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return Outcome(content: "Failed to start: \(error)", isError: true, summary: "Job failed to start") }
        try? (p.standardOutput as? FileHandle)?.close()   // the child has its own copy
        // Forget jobs that finished more than an hour ago.
        jobs = jobs.filter { $0.value.process.isRunning || Date().timeIntervalSince($0.value.started) < 3600 }
        jobs[id] = Job(id: id, command: cmd, process: p, log: log)
        return Outcome(content: "Started \(id) (pid \(p.processIdentifier)). Log: \(log.path)", summary: "Started job · \(cmd.prefix(60))")
    }

    @MainActor
    static func jobOutput(_ input: [String: Any]) -> Outcome {
        guard let j = jobs[input["id"] as? String ?? ""] else { return Outcome(content: "No such job.", isError: true, summary: "Job not found") }
        let n = max(1, min(input["tail_lines"] as? Int ?? 80, 1000))
        let text = (try? String(contentsOf: j.log, encoding: .utf8)) ?? ""
        let tail = Vault.shared.redact(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(n).joined(separator: "\n"))
        let state = j.process.isRunning ? "running for \(Int(Date().timeIntervalSince(j.started)))s" : "exited (\(j.process.terminationStatus))"
        return Outcome(content: "\(j.id): \(state)\n\(tail)", summary: "Job \(j.id) · \(state)")
    }

    @MainActor
    static func stopJob(_ input: [String: Any]) -> Outcome {
        guard let j = jobs[input["id"] as? String ?? ""] else { return Outcome(content: "No such job.", isError: true, summary: "Job not found") }
        if j.process.isRunning { j.process.endAll() }
        return Outcome(content: "Stopped \(j.id).", summary: "Stopped \(j.id)")
    }

    // MARK: Text editor (Claude's str_replace_based_edit_tool)

    @MainActor
    static func editFile(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let command = input["command"] as? String ?? ""
        var path = (input["path"] as? String ?? "")
        path = (path as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = (ctx.cwd as NSString).appendingPathComponent(path) }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let short = (url.path as NSString).abbreviatingWithTildeInPath
        let fm = FileManager.default

        func err(_ m: String) -> Outcome { Outcome(content: "Error: \(m)", isError: true, summary: "Edit \(short) failed") }
        // The gate sees the path as it was given; only here is it known which folder it starts from.
        if Sandbox.holdsKeys(path) { return err(Sandbox.keysError) }
        if command != "view", Sandbox.level(for: ctx.agent) != .off, Sandbox.guards(path) {
            return err("this file is protected: it decides what agents may do, starts something by itself or holds credentials. Leave the change to the user, in Settings if it is one of \(Brand.appName)'s")
        }

        switch command {
        case "view":
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return err("\(short) does not exist") }
            if isDir.boolValue {
                let items = (fm.enumerator(atPath: url.path)?.allObjects as? [String] ?? [])
                    .filter { !$0.split(separator: "/").contains { $0.hasPrefix(".") } && $0.split(separator: "/").count <= 2 }
                    .prefix(400)
                return Outcome(content: items.joined(separator: "\n"), summary: "List \(short)")
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return err("\(short) is not a UTF-8 text file") }
            var lines = text.components(separatedBy: "\n")
            var start = 1
            if let r = input["view_range"] as? [Int], r.count == 2 {
                start = max(1, r[0]); let end = r[1] == -1 ? lines.count : min(lines.count, r[1])
                lines = start <= end ? Array(lines[(start - 1)..<end]) : []
            }
            let numbered = lines.enumerated().map { "\(String(format: "%6d", $0.offset + start))\t\($0.element)" }.joined(separator: "\n")
            return Outcome(content: numbered, summary: "View \(short)")

        case "create":
            let text = input["file_text"] as? String ?? ""
            if let b = backup(url) { UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .modified, path: url.path, backup: b)) }
            else { UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .created, path: url.path)) }
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch { return err(error.localizedDescription) }
            return Outcome(content: "Created \(short) (\(text.split(separator: "\n", omittingEmptySubsequences: false).count) lines).", summary: "Write \(short)")

        case "str_replace":
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return err("cannot read \(short)") }
            let old = input["old_str"] as? String ?? ""
            let new = input["new_str"] as? String ?? ""
            guard !old.isEmpty else { return err("old_str is empty") }
            let count = text.components(separatedBy: old).count - 1
            if count == 0 { return err("old_str not found in \(short)") }
            if count > 1 { return err("old_str occurs \(count) times in \(short); include more context to make it unique") }
            if let b = backup(url) { UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .modified, path: url.path, backup: b)) }
            do { try text.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8) } catch { return err(error.localizedDescription) }
            return Outcome(content: "Edited \(short).", summary: "Edit \(short)")

        case "insert":
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return err("cannot read \(short)") }
            let at = input["insert_line"] as? Int ?? 0
            let ins = (input["insert_text"] as? String) ?? (input["new_str"] as? String) ?? ""
            var lines = text.components(separatedBy: "\n")
            guard at >= 0, at <= lines.count else { return err("insert_line \(at) out of range (0…\(lines.count))") }
            lines.insert(contentsOf: ins.components(separatedBy: "\n"), at: at)
            if let b = backup(url) { UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .modified, path: url.path, backup: b)) }
            do { try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) } catch { return err(error.localizedDescription) }
            return Outcome(content: "Inserted at line \(at) of \(short).", summary: "Edit \(short)")

        default:
            return err("unknown command '\(command)'")
        }
    }

    /// Copies a file into ~/.squaddive/backups/<timestamp>/ before it is changed, so every edit can be undone.
    @discardableResult
    static func backup(_ url: URL) -> String? {
        // Agents can read the copies.
        guard FileManager.default.fileExists(atPath: url.path), !Sandbox.holdsKeys(url.path) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-") + "-" + UUID().uuidString.prefix(4)
        let dest = Brand.dataDir.appendingPathComponent("backups/\(stamp)").appendingPathComponent(url.path)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        return dest.path
    }
}
