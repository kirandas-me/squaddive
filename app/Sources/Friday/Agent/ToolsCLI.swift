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
        let marker = "__FRIDAY_CWD_\(UUID().uuidString.prefix(8))__"
        let wrapped = UndoJournal.shared.shellPrelude(ctx.undoGroup)
            + "cd \(quote(ctx.cwd)) 2>/dev/null || cd ~\n\(cmd)\n__rc=$?\nprintf '\\n\(marker)%s' \"$PWD\"\nexit $__rc"
        // Files the command writes through shell redirection or tee aren't seen by the rm/mv/cp wrappers:
        // back up existing targets now and record new ones afterwards, so the run stays undoable.
        // Commands that rewrite many files in place (sed -i, find -delete, git reset --hard, formatters…) get an
        // instant snapshot of the working folder first, so the whole run can be rewound.
        if UndoJournal.isBulkRewrite(cmd), ctx.undoGroup != nil {
            _ = UndoJournal.shared.checkpoint(ctx.undoGroup, folder: ctx.cwd)
        }
        let targets = redirectTargets(cmd, cwd: ctx.cwd)
        var fresh: [String] = []
        for t in targets {
            if FileManager.default.fileExists(atPath: t) {
                if let b = backup(URL(fileURLWithPath: t)) { UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .modified, path: t, backup: b)) }
            } else { fresh.append(t) }
        }
        let (env, denied) = Vault.shared.shellEnv(for: cmd, agent: ctx.agent)
        if !denied.isEmpty {
            return Outcome(content: "Not run: vault items unavailable — \(denied.joined(separator: "; ")). Use vault action=list.", isError: true, summary: "Vault item unavailable")
        }
        let level = Sandbox.level(for: ctx.agent)
        let r = await Shell.run(wrapped, timeout: 600, env: env, sandbox: level)
        UndoJournal.shared.drain(ctx.undoGroup)
        for t in fresh where FileManager.default.fileExists(atPath: t) {
            UndoJournal.shared.record(ctx.undoGroup, UndoOp(kind: .created, path: t))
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
            body += "\n[Friday sandbox (\(level.rawValue)) blocked part of this command. Credential stores, login items and ~/.ssh are protected\(level == .strict ? "; writes are limited to the working folder and there is no internet" : ""). Use the vault for secrets.]"
        }
        if r.timedOut { body = "[timed out after 600s — use start_job for long-running commands]\n" + body }
        if r.exitCode != 0 { body += "\n[exit \(r.exitCode)]" }
        let dir = (ctx.cwd as NSString).abbreviatingWithTildeInPath
        return Outcome(content: body, isError: r.exitCode != 0, summary: "\(dir) $ \(cmd.replacingOccurrences(of: "\n", with: " ; ").prefix(70)) · \(r.ms) ms")
    }

    /// Absolute paths a command writes via `>`, `>>` or `tee`, resolving a leading `cd <dir> &&`.
    static func redirectTargets(_ cmd: String, cwd: String) -> [String] {
        var base = cwd
        if let m = cmd.range(of: #"^\s*cd\s+("[^"]+"|'[^']+'|\S+)\s*(&&|;)"#, options: .regularExpression) {
            var dir = String(cmd[m]).replacingOccurrences(of: #"^\s*cd\s+"#, with: "", options: .regularExpression)
            dir = dir.replacingOccurrences(of: #"\s*(&&|;)$"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            dir = (dir as NSString).expandingTildeInPath
            base = dir.hasPrefix("/") ? dir : (cwd as NSString).appendingPathComponent(dir)
        }
        var out: [String] = []
        let patterns = [#"(?<![0-9&<>])>{1,2}\s*("[^"]+"|'[^']+'|[^\s;&|<>]+)"#, #"\btee\s+(?:-a\s+)?("[^"]+"|'[^']+'|[^\s;&|<>]+)"#]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: cmd, range: NSRange(cmd.startIndex..., in: cmd)) {
                guard let r = Range(m.range(at: 1), in: cmd) else { continue }
                var t = String(cmd[r]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if t.hasPrefix("&") || t == "/dev/null" || t.hasPrefix("/dev/") || t.contains("$") { continue }
                t = (t as NSString).expandingTildeInPath
                if !t.hasPrefix("/") { t = (base as NSString).appendingPathComponent(t) }
                out.append((t as NSString).standardizingPath)
            }
        }
        return Array(Set(out))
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
        let (exe, args) = Sandbox.command(UndoJournal.shared.shellPrelude(ctx.undoGroup) + cmd, level: Sandbox.level(for: ctx.agent), cwd: cwd)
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
        if j.process.isRunning { j.process.terminate() }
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

    /// Copies a file into ~/.friday/backups/<timestamp>/ before it is changed, so every edit can be undone.
    @discardableResult
    static func backup(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-") + "-" + UUID().uuidString.prefix(4)
        let dest = Brand.dataDir.appendingPathComponent("backups/\(stamp)").appendingPathComponent(url.path)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        return dest.path
    }
}
