import AppKit

/// `SquadDive --run "<command>"` (or `--goal "<objective>"`): runs one task without UI and prints a timed trace of every
/// agent involved (delegated sub-tasks included). Approvals are declined unless SQUADDIVE_HEADLESS_APPROVE=1.
@MainActor
enum Headless {
    /// `SquadDive --resume-interrupted`: resumes whatever the run ledger says was interrupted, then waits for it.
    static func resumeInterrupted() async {
        func out(_ s: String) { print(s); fflush(stdout) }
        Extensions.shared.reload(); Crew.shared.load(); UndoJournal.shared.start(); MemoryStore.shared.start()
        let entries = RunLedger.shared.takeInterrupted()
        out("interrupted runs: \(entries.count)")
        Gateway.shared.load()
        for e in entries { out("↻ [\(Crew.shared.agents.first { $0.id == e.agentID }?.name ?? e.agentID)] \(e.goalObjective ?? e.command)  (conversation \(e.conversationID))") }
        let sessions = RunLedger.shared.resume(entries)
        let t0 = Date()
        while sessions.contains(where: { $0.isBusy }), Date().timeIntervalSince(t0) < 900 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            for s in sessions where s.phase == .awaitingApproval { s.resolveApproval(ProcessInfo.processInfo.environment["SQUADDIVE_HEADLESS_APPROVE"] == "1") }
        }
        for s in sessions {
            for st in s.steps { out("   \(st.state == .ok ? "✓" : "✗") \(st.title)") }
            out("■ \(s.phase == .done ? "DONE" : "FAILED") — \(s.finalText)")
        }
        out("ledger after: \(RunLedger.shared.entries.count) entries")
    }

    /// `SquadDive --update-probe`: the whole update from a server on this Mac (SQUADDIVE_UPDATE_FROM), as the Update button
    /// does it. The new copy starts with the same arguments and ends here with "up to date". Text after the flag is given to
    /// the lead agent first, to see the update wait for it.
    static func updateProbe() async -> Never {
        guard UpdateInstaller.testServer() != nil else { print("Set SQUADDIVE_UPDATE_FROM to a server on this Mac."); exit(2) }
        let u = Updater.shared, args = CommandLine.arguments
        print("\(Brand.appName) \(Brand.version)")
        if let i = args.firstIndex(of: "--update-probe"), i + 1 < args.count {
            Crew.shared.load()
            let s = Crew.shared.subtaskSession(for: Crew.shared.chief)
            Task { _ = await s.runAndWait(args[i + 1]); print("agent done") }
        }
        u.check()
        var last = Updater.Phase.idle
        while true {
            if u.phase != last {
                last = u.phase
                switch last {
                case .downloading(let p) where p > 0: break
                default: print(last)
                }
                fflush(stdout)
                switch last {
                case .available(let r): u.install(r)
                case .failed: exit(1)
                case .upToDate, .noRelease: exit(0)
                default: break
                }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// `SquadDive --serve`: the squad and the local API without windows, Dock icon, shortcuts or microphone, until it's
    /// stopped. With its own SQUADDIVE_DATA_DIR and a port in that folder's gateway.json it runs beside the app.
    static func serve() async -> Never {
        // A check on a Mac somebody is using: what would open in their browser is only named.
        if ProcessInfo.processInfo.environment["SQUADDIVE_NO_BROWSER"] != nil { MCPAuth.openURL = { print("[would open] \($0.host ?? "")"); fflush(stdout) } }
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        Extensions.shared.reload()
        Crew.shared.load()
        MCPHub.shared.sync()
        UndoJournal.shared.start()
        MemoryStore.shared.start()
        Dashboard.shared.load()
        Takeover.shared.install()
        Gateway.shared.load()
        Gateway.shared.startServer()
        for _ in 0..<50 where Gateway.shared.serverStatus == "Starting…" { try? await Task.sleep(for: .milliseconds(100)) }
        print("\(Brand.appName) \(Brand.version): \(Gateway.shared.serverStatus)"); fflush(stdout)
        if !Gateway.shared.serverStatus.hasPrefix("Listening") { exit(1) }
        // Nobody else has this data now, so what the squad does by itself runs here.
        TaskBoard.shared.start()
        SleepWatch.shared.start()
        SleepWatch.shared.onWake.append { Heartbeat.shared.tick() }
        AlwaysOn.shared.start()
        Alarms.shared.start()
        Heartbeat.shared.start()
        while true {
            try? await Task.sleep(nanoseconds: 100_000_000)
            // There is no window to ask in.
            for s in Crew.shared.sessions where s.phase == .awaitingApproval { s.resolveApproval(ProcessInfo.processInfo.environment["SQUADDIVE_HEADLESS_APPROVE"] == "1") }
        }
    }

    static func run(_ command: String, goal: Bool) async {
        func out(_ s: String) { print(s); fflush(stdout) }
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        Extensions.shared.reload()
        Crew.shared.load()
        MCPHub.shared.sync()
        UndoJournal.shared.start()
        MemoryStore.shared.start()
        TaskBoard.shared.start()
        if !Extensions.shared.servers.isEmpty { try? await Task.sleep(nanoseconds: 2_500_000_000) } // let MCP servers connect

        let crew = Crew.shared
        let (agent, text) = crew.route(command)
        let session = crew.session(for: agent)
        let t0 = Date()
        let autoApprove = ProcessInfo.processInfo.environment["SQUADDIVE_HEADLESS_APPROVE"] == "1"
        out("▶︎ [\(agent.name)] \(text)   [model=\(agent.model ?? Settings.shared.model) trust=\(Settings.shared.trust.rawValue)\(goal ? " GOAL" : "")]")
        out("   skills=\(Extensions.shared.skills.count) mcp=\(MCPHub.shared.summary.isEmpty ? "none" : MCPHub.shared.summary) crew=\(crew.agents.map(\.name).joined(separator: ","))")

        var printed: [UUID: Int] = [:]
        session.run(text, asGoal: goal)
        func flush() {
            for s in crew.sessions {
                var n = printed[s.id] ?? 0
                while n < s.steps.count, s.steps[n].state != .running {
                    let st = s.steps[n]
                    let mark = st.state == .ok ? "✓" : st.state == .failed ? "✗" : "⛔︎"
                    out(String(format: "%6.2fs  %@ %@ %@%@", Date().timeIntervalSince(t0), s.agent.name.padding(toLength: 6, withPad: " ", startingAt: 0),
                               mark, st.title, st.ms.map { "  (\($0) ms)" } ?? ""))
                    n += 1
                }
                printed[s.id] = n
            }
        }
        // SQUADDIVE_TEST_STEER="<seconds>|<text>" sends a steer mid-run.
        var steer = ProcessInfo.processInfo.environment["SQUADDIVE_TEST_STEER"].map { $0.split(separator: "|", maxSplits: 1).map(String.init) }
        while session.isBusy || session.phase == .idle || crew.busySessions.count > 0 || !Waiters.shared.active.isEmpty {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let st = steer, st.count == 2, let at = Double(st[0]), Date().timeIntervalSince(t0) > at, session.isBusy {
                out(String(format: "%6.2fs  ↪ steer: %@", Date().timeIntervalSince(t0), st[1])); session.steer(st[1]); steer = nil
            }
            for s in crew.sessions where s.phase == .awaitingApproval {
                if let a = s.approval {
                    out(String(format: "%6.2fs  ⚠︎ [%@] approval: %@ — %@ → %@", Date().timeIntervalSince(t0), s.agent.name, a.title,
                               String(a.detail.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(160)), autoApprove ? "approved" : "declined"))
                    s.resolveApproval(autoApprove)
                }
            }
            flush()
            if Date().timeIntervalSince(t0) > (goal ? 3600 : 900) { session.cancel(); break }
        }
        flush()
        out(String(format: "%6.2fs  ■ %@ — %@", Date().timeIntervalSince(t0), session.phase == .done ? "DONE" : "FAILED", session.finalText))
        if session.transcript.count > 2 {
            out("transcript:")
            for t in session.transcript { out("  \(t.role == .user ? "you" : "ai "): \(t.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(300))") }
        }
        if let g = session.goal, let f = g.file { out("goal log: \(f.path)") }
        for t in TaskBoard.shared.tasks {
            out("   task \(t.id) [\(t.status.rawValue)] \(t.title) — \(t.agentName ?? "me") · \(t.scheduleLabel ?? "no time")\(t.lastResult.map { " → \($0)" } ?? "")")
        }
        if session.canUndo, let g = UndoJournal.shared.group(session.undoGroupID) {
            out("   undo group \(g.id): " + g.ops.map { "\($0.kind.rawValue) \(($0.path as NSString).lastPathComponent)" }.joined(separator: ", "))
            if ProcessInfo.processInfo.environment["SQUADDIVE_TEST_UNDO"] == "1" { out("   ↩︎ " + UndoJournal.shared.undo(g.id)) }
        }
        if let linger = Double(ProcessInfo.processInfo.environment["SQUADDIVE_HEADLESS_LINGER"] ?? "") {
            try? await Task.sleep(nanoseconds: UInt64(linger * 1e9))
        }
        out(String(format: "cost ≈ $%.4f", crew.sessions.reduce(0) { $0 + $1.costUSD }))
        MCPHub.shared.stopAll()
    }
}
