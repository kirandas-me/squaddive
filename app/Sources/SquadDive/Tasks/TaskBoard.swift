import AppKit
import Combine
import Foundation

/// One unit of work on the board. With an agent and a time it runs itself; without an agent it's a to-do for the user.
struct TaskItem: Identifiable, Codable, Equatable {
    enum Status: String, Codable, CaseIterable { case inbox, todo, scheduled, running, needsYou, done, failed }
    enum Priority: String, Codable, CaseIterable { case low, normal, high }

    struct Recurrence: Codable, Equatable {
        var everyMinutes: Int? = nil
        var dailyAt: String? = nil         // "HH:mm"
        var weekdays: [Int]? = nil         // 1 = Sunday … 7 = Saturday (with dailyAt)

        var label: String {
            if let m = everyMinutes { return m % 1440 == 0 ? "every \(m / 1440)d" : m % 60 == 0 ? "every \(m / 60)h" : "every \(m)m" }
            let time = dailyAt ?? "09:00"
            if let w = weekdays, !w.isEmpty {
                let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
                if Set(w) == Set([2, 3, 4, 5, 6]) { return "weekdays \(time)" }
                return w.sorted().compactMap { (1...7).contains($0) ? names[$0] : nil }.joined(separator: ",") + " \(time)"
            }
            return "daily \(time)"
        }

        /// A time of day as "HH:mm", from "21:30", "9:30pm" or "9 pm". Nil when there is no such time.
        static func clock(_ s: String) -> String? {
            let t = s.lowercased().replacingOccurrences(of: ".", with: ":").filter { !$0.isWhitespace }
            let end = t.range(of: #"[ap]:?m:?$"#, options: .regularExpression), half = end.map { t[$0.lowerBound] }
            let p = t[..<(end?.lowerBound ?? t.endIndex)].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
            guard p.count == 2 || half != nil && p.count == 1, let h = p.first, case let m = p.count == 2 ? p[1] : 0, (0...59).contains(m), (half == nil ? 0...23 : 1...12).contains(h) else { return nil }
            return String(format: "%02d:%02d", half == nil ? h : h % 12 + (half == "p" ? 12 : 0), m)
        }

        func next(after d: Date) -> Date {
            if let m = everyMinutes { return d.addingTimeInterval(TimeInterval(max(1, m) * 60)) }
            let parts = (dailyAt.flatMap(Self.clock) ?? "09:00").split(separator: ":").compactMap { Int($0) }
            let cal = Calendar.current
            for offset in 0..<8 {
                guard let day = cal.date(byAdding: .day, value: offset, to: d) else { continue }
                var c = cal.dateComponents([.year, .month, .day], from: day)
                c.hour = parts.first ?? 9; c.minute = parts.count > 1 ? parts[1] : 0
                guard let candidate = cal.date(from: c), candidate > d else { continue }
                if let w = weekdays, !w.isEmpty, !w.contains(cal.component(.weekday, from: candidate)) { continue }
                return candidate
            }
            return d.addingTimeInterval(86_400)
        }
    }

    struct Run: Codable, Equatable { var at: Date; var ok: Bool; var result: String; var costUSD: Double; var undoGroup: String? = nil }

    var id: String = "t-" + UUID().uuidString.prefix(6).lowercased()
    var title: String
    var notes: String = ""
    var agentID: String? = nil
    var priority: Priority = .normal
    var status: Status = .inbox
    var runAt: Date? = nil
    var recurrence: Recurrence? = nil
    var nextRun: Date? = nil
    var enabled = true
    var createdAt = Date()
    var updatedAt = Date()
    var createdBy: String? = nil
    var lastResult: String? = nil
    var history: [Run] = []
    /// Optional shell pre-check for scheduled runs. Its output is handed to the agent; if it exits non-zero or its
    /// last line is `{"wakeAgent": false}`, the run is skipped without calling the model (cheap monitoring).
    var checkScript: String? = nil
    /// A repeating task goes on until this is so; its agent says when. Nil goes on until it is stopped.
    var until: String? = nil
    /// Set by an agent for itself: when it is due, the agent comes back to the talk it belongs to, and then it is gone from here.
    var followUp: Bool? = nil
    /// The talk a follow-up belongs to; nil in the agent's own chat.
    var seat: Seat? = nil
    /// While it runs: the conversation it runs in, and how often a restart has cut it off.
    var thread: String? = nil
    var resumes: Int? = nil

    var isScheduled: Bool { nextRun != nil }

    @MainActor var agent: AgentProfile? { agentID.flatMap { id in Crew.shared.agents.first { $0.id == id } } }
    @MainActor var agentName: String? { agent?.name }

    var scheduleLabel: String? {
        if let r = recurrence { return r.label }
        if let at = runAt { return Self.short(at) }
        return nil
    }

    var statusLine: String {
        switch status {
        case .scheduled: return "next \(nextRun.map(Self.short) ?? "—")\(recurrence.map { " · \($0.label)" } ?? "")"
        case .running: return "running"
        case .needsYou: return "needs your OK"
        case .done: return "done\(recurrence.map { " · \($0.label)" } ?? "")"
        case .failed: return "failed"
        case .todo: return "to do"
        case .inbox: return "inbox"
        }
    }

    static func short(_ d: Date) -> String {
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return "today \(time)" }
        if cal.isDateInTomorrow(d) { return "tomorrow \(time)" }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

extension TaskItem: Kept {
    static var blank: Self { .init(title: "") }
    static var needs: [String] { ["id", "title"] }
}

/// The board: persistent tasks in ~/.squaddive/tasks.json, a scheduler that runs due tasks with their agent,
/// and live status tracking (running → needs you → done/failed; recurring tasks reschedule themselves).
@MainActor
final class TaskBoard: ObservableObject {
    static let shared = TaskBoard()
    @Published private(set) var tasks: [TaskItem] = []
    /// Live sessions for running tasks (task id → session), so the Tasks page can show their current step.
    @Published private(set) var live: [String: AgentSession] = [:]
    var onOpenBoard: (() -> Void)?
    /// Demo/testing: keep changes in memory only.
    var persist = true

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private let maxConcurrent = 3
    /// The time each running task had when it started, to tell it from one it was given since.
    private var startedAt: [String: Date] = [:]
    private var file: URL { Brand.dataDir.appendingPathComponent("tasks.json") }

    /// Demo/testing: replace the board's contents without touching disk.
    func loadDemo(_ items: [TaskItem]) { persist = false; tasks = items }

    func start() {
        load()
        migrateLegacyLoops()
        // Tasks that were running when SquadDive quit or crashed: recent ones go on (if enabled), and stay "running" until they do.
        var interrupted: [String] = []
        tasks = tasks.compactMap { t in
            guard t.status == .running || t.status == .needsYou else { return t }
            // A follow-up is a run in a talk of its own, which `RunLedger` takes up once it has begun.
            if t.followUp == true { if RunLedger.shared.holds(command: SecondLook.reminder(t)) { return nil }; var t = t; t.status = .scheduled; return t }
            let seen = t.thread.flatMap { c in t.agentID.flatMap { ConversationStore.shared.load(c, agentID: $0)?.meta.updated } } ?? t.updatedAt
            guard let over = Self.cutOff(t, seen: max(seen, t.updatedAt), resume: Settings.shared.resumeInterrupted) else { interrupted.append(t.id); return t }
            return over
        }
        save()
        if !interrupted.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                for id in interrupted { TaskBoard.shared.run(id, resumed: true) }
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in Task { @MainActor in TaskBoard.shared.tick() } }
        tick()
    }

    /// A task that a restart cut off, as it stands when it isn't picked up again: a repeating one waits for its next time, any
    /// other ends here instead of starting over later. Nil when it goes on.
    static func cutOff(_ t: TaskItem, seen: Date, resume: Bool, now: Date = Date()) -> TaskItem? {
        if resume, t.agentID != nil, now.timeIntervalSince(seen) < RunLedger.maxAge, (t.resumes ?? 0) < 2 { return nil }
        var t = t
        t.lastResult = "\(Brand.appName) closed before this was finished."
        t.history.insert(.init(at: seen, ok: false, result: t.lastResult!, costUSD: 0), at: 0)
        t.thread = nil; t.resumes = nil; t.updatedAt = now
        if let r = t.recurrence, t.enabled { t.nextRun = r.next(after: now); t.status = .scheduled }
        else { t.runAt = nil; t.nextRun = nil; t.status = .failed }
        return t
    }

    // MARK: Persistence

    func load() {
        tasks = SafeStore.list(file)
    }

    private func save() {
        guard persist else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        SafeStore.write(try? enc.encode(tasks), to: file)
    }

    private func migrateLegacyLoops() {
        let old = Brand.dataDir.appendingPathComponent("loops.json")
        guard let data = try? Data(contentsOf: old), let loops = try? JSONDecoder().decode([LegacyLoop].self, from: data) else { return }
        for l in loops {
            var t = TaskItem(title: String(l.prompt.prefix(80)), notes: l.prompt, agentID: l.agentID)
            t.recurrence = .init(everyMinutes: l.everyMinutes, dailyAt: l.dailyAt)
            t.enabled = l.enabled ?? true
            t.nextRun = t.recurrence?.next(after: Date())
            t.status = .scheduled
            tasks.append(t)
        }
        try? FileManager.default.moveItem(at: old, to: Brand.dataDir.appendingPathComponent("loops.migrated.json"))
        save()
    }

    // MARK: Editing

    func task(_ id: String) -> TaskItem? { tasks.first { $0.id == id } }

    func add(_ t: TaskItem) {
        var t = t
        normalize(&t)
        tasks.append(t); save()
    }

    func update(_ t: TaskItem) {
        guard let i = tasks.firstIndex(where: { $0.id == t.id }) else { return }
        var t = t
        let old = tasks[i]
        t.updatedAt = Date()
        // While it runs, only the run says how it stands. A new time counts once it is over.
        if live[t.id] != nil, old.status == .running || old.status == .needsYou { t.status = old.status }
        else if t.recurrence != nil {
            // Done with a repeating task means no more of it, until its switch or Reopen.
            if t.status == .done, old.status != .done { t.enabled = false }
            // Back on, it waits for its next time instead of making up for the ones it was off.
            if t.enabled, !old.enabled, let next = t.nextRun, next <= Date() { t.nextRun = nil }
        }
        if t.status != .running && t.status != .needsYou { normalize(&t) }
        tasks[i] = t; save()
    }

    /// An agent left the crew: its tasks are the lead's now.
    func handOver(from id: String, to lead: String) {
        guard tasks.contains(where: { $0.agentID == id }) else { return }
        for i in tasks.indices where tasks[i].agentID == id { tasks[i].agentID = lead }
        save()
    }

    func remove(_ id: String) { stop(id); tasks.removeAll { $0.id == id }; save() }

    /// Ends a running task, also while its pre-check runs and its agent has yet to start.
    func stop(_ id: String) {
        guard let s = live[id] else { return }
        guard let check = checks.removeValue(forKey: id) else { s.cancel(); return }
        check.cancel()
        finished(id, session: s, result: "Stopped.")
    }

    /// A finished task is to do again, by whoever had it; a repeating one goes on repeating.
    func reopen(_ id: String) {
        guard var t = task(id) else { return }
        if t.recurrence == nil { t.runAt = nil; t.nextRun = nil } else { t.enabled = true }
        t.status = t.agentID == nil ? .inbox : .todo
        update(t)
    }

    func move(_ id: String, to status: TaskItem.Status) {
        guard var t = task(id) else { return }
        switch status {
        case .running: if t.agentID == nil { t.agentID = Crew.shared.chief.id }; update(t); run(id); return
        case .scheduled: if t.nextRun == nil { t.runAt = Date().addingTimeInterval(3600) }
        case .inbox: t.agentID = nil; t.runAt = nil; t.nextRun = nil; t.recurrence = nil
        case .todo: t.runAt = nil; t.nextRun = nil; t.recurrence = nil; if t.agentID == nil { t.agentID = Crew.shared.chief.id }
        default: break
        }
        t.status = status
        update(t)
    }

    func assign(_ id: String, to agentID: String?) {
        guard var t = task(id) else { return }
        t.agentID = agentID
        if t.status == .inbox, agentID != nil { t.status = .todo }
        update(t)
    }

    /// Puts a task in the column its fields imply (unless it is running or finished).
    private func normalize(_ t: inout TaskItem) {
        if let r = t.recurrence { t.nextRun = t.nextRun ?? r.next(after: Date()) }
        else if let at = t.runAt, t.status != .done, t.status != .failed { t.nextRun = at }
        else if t.runAt == nil, t.recurrence == nil { t.nextRun = nil }
        if t.status == .done || t.status == .failed { if t.recurrence == nil { return } }
        if t.nextRun != nil, t.enabled { t.status = .scheduled }
        else if t.status == .scheduled { t.status = t.agentID != nil ? .todo : .inbox }
        if t.status == .inbox, t.agentID != nil { t.status = .todo }
        if t.status == .todo, t.agentID == nil { t.status = .inbox }
    }

    /// Parses schedule fields from a tool input or the composer. Returns an error message, or nil.
    static func applySchedule(_ t: inout TaskItem, _ input: [String: Any]) -> String? {
        let every = input["every_minutes"] as? Int
        let said = (input["daily_at"] as? String).flatMap { $0.isEmpty ? nil : $0 }, daily = said.flatMap(TaskItem.Recurrence.clock)
        if let said, daily == nil { return "there is no time '\(said)': daily_at takes \"HH:mm\"" }
        if let every, every < 1 { return "every_minutes is at least 1" }
        let weekdays = input["weekdays"] as? [Int]
        if every != nil || daily != nil || (weekdays?.isEmpty == false) {
            t.recurrence = .init(everyMinutes: every, dailyAt: daily ?? (weekdays != nil ? "09:00" : nil), weekdays: weekdays)
            t.runAt = nil; t.nextRun = nil
        }
        if let s = input["run_at"] as? String, !s.isEmpty {
            guard let d = parseWhen(s) else { return "couldn't understand run_at '\(s)' — use \"YYYY-MM-DD HH:mm\", \"HH:mm\" or \"in 30m\"" }
            t.runAt = d; t.nextRun = nil
            if t.recurrence == nil { t.status = .scheduled }
        }
        return nil
    }

    static func parseWhen(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("in ") {
            return Alarms.parseWhen(s)
        }
        if let d = ISO8601DateFormatter().date(from: raw) { return d }
        for f in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            let df = DateFormatter(); df.dateFormat = f; df.locale = Locale(identifier: "en_US_POSIX")
            if let d = df.date(from: raw.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return TaskItem.Recurrence.clock(s).map { TaskItem.Recurrence(dailyAt: $0).next(after: Date()) }
    }

    // MARK: Running

    private func tick() {
        let now = Date()
        // One that waits for a usage limit to reset does nothing meanwhile, so it doesn't hold up the rest.
        let running = tasks.filter { ($0.status == .running || $0.status == .needsYou) && live[$0.id]?.limitedUntil == nil }.count
        var slots = maxConcurrent - running
        for t in tasks.sorted(by: { ($0.priority == .high ? 0 : 1, $0.nextRun ?? .distantFuture) < ($1.priority == .high ? 0 : 1, $1.nextRun ?? .distantFuture) })
        where slots > 0 && t.enabled && t.status == .scheduled && (t.nextRun ?? .distantFuture) <= now {
            if t.agentID == nil { remind(t.id); continue }
            run(t.id); slots -= 1
        }
    }

    /// A task that's the user's own came due: surface it in the HUD and move it to the Inbox (or reschedule if recurring).
    private func remind(_ id: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var t = tasks[i]
        Crew.shared.session(for: Crew.shared.chief).showNotice("⏰ Reminder: \(t.title)" + (t.notes.isEmpty || t.notes == t.title ? "" : " — \(t.notes.prefix(120))"))
        NSSound(named: "Glass")?.play()
        if let r = t.recurrence { t.nextRun = r.next(after: Date()) } else { t.runAt = nil; t.nextRun = nil; t.status = .inbox }
        t.updatedAt = Date()
        tasks[i] = t
        save()
    }

    /// Demo hook: attach a live session to a task so the board shows it running.
    func demoLive(_ id: String, _ s: AgentSession) { live[id] = s }

    /// Starts a task with its agent in its own session. Returns an error message, or nil.
    @discardableResult
    func run(_ id: String, resumed: Bool = false) -> String? {
        guard var t = task(id) else { return "No such task." }
        guard resumed && live[id] == nil || t.status != .running && t.status != .needsYou else { return "Already running." }
        let agent = t.agent ?? Crew.shared.chief, cutOffAt = t.updatedAt
        t.agentID = agent.id
        startedAt[id] = t.runAt
        t.status = .running
        t.updatedAt = Date()
        if let i = tasks.firstIndex(where: { $0.id == id }) { tasks[i] = t }
        save()

        if t.followUp == true {
            let s = t.seat?.session() ?? Crew.shared.session(for: agent)
            live[id] = s
            Task {
                await s.comeBack(SecondLook.reminder(t), display: t.title)
                self.live[id] = nil
                self.tasks.removeAll { $0.id == id }
                self.save()
            }
            return nil
        }
        let session = Crew.shared.subtaskSession(for: agent)
        live[id] = session
        if resumed, let c = t.thread { session.open(c) }
        // It goes on in the conversation it was in. Without one, it starts again knowing that.
        let goesOn = resumed && !session.transcript.isEmpty
        if let i = tasks.firstIndex(where: { $0.id == id }) {
            tasks[i].thread = session.conversationID
            tasks[i].resumes = resumed ? (t.resumes ?? 0) + 1 : nil
            save()
        }
        session.$phase.sink { [weak self] p in self?.phaseChanged(id, p) }.store(in: &bag)
        var brief = "Task (\(t.id)): \(t.title)" + (t.notes.isEmpty ? "" : "\n\n\(t.notes)")
        let recurring = t.recurrence != nil
        if resumed, !goesOn {
            brief += "\n\nA previous attempt at this task was interrupted when SquadDive restarted. Check what was already done " +
                     "(files, messages, state) before acting — do not repeat work or deliveries that already completed."
        }
        if recurring {
            // Unattended runs: each one is self-contained, sees the previous result, and may stay quiet.
            brief += "\n\nThis is an unattended scheduled run — nobody is watching. Your final reply is the deliverable, not a plan."
            if let prev = t.history.first {
                brief += "\n\n<previous_run at=\"\(TaskItem.short(prev.at))\">\n\(prev.result.prefix(1500))\n</previous_run>"
            }
            if let u = t.until { brief += "\n\nThis repeats until: \(u)\nFind out whether that is so. Once it is, say so in your reply and end it with [DONE]: then it stops repeating." }
            brief += "\nIf nothing changed or there is nothing worth telling the user, reply exactly [SILENT]."
        } else {
            brief += "\n\nDo it completely, then report the outcome in 1–3 sentences."
        }
        let script = t.checkScript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let asked = Date()
        checks[id] = Task {
            if goesOn {
                // The check was made before it was cut off.
            } else if !script.isEmpty, session.trust == .dryRun, !DryRun.shellReadsOnly(script) {
                brief += "\n\n(The pre-check script was not run: this is a dry run.)"
            } else if !script.isEmpty {
                let (out, wake) = await Self.runCheck(script, sandbox: Sandbox.level(for: session.agent))
                guard self.checks[id] != nil else { return }   // stopped, and written down as that
                if Task.isCancelled || Crew.shared.stoppedAt > asked { self.stop(id); return }
                self.checks[id] = nil
                if !wake {
                    self.skipped(id, session: session, note: "Pre-check: nothing to do" + (out.isEmpty ? "" : " — \(out.suffix(200))"))
                    return
                }
                if !out.isEmpty { brief += "\n\n<check_output>\n\(out.suffix(8000))\n</check_output>" }
            }
            // From here on the session is what runs, and what is stopped.
            self.checks[id] = nil
            let entry = RunLedger.Entry(id: "", agentID: agent.id, conversationID: session.conversationID, command: brief, origin: "", startedAt: t.updatedAt, updatedAt: cutOffAt)
            var result = goesOn ? await session.runAndWait(RunLedger.resumeNote(for: entry), origin: "Task · \(t.title.prefix(24))", keepThread: true, resuming: entry)
                : await session.runAndWait(brief, origin: "Task · \(t.title.prefix(24))", keepThread: true)
            // Nobody watches these, so what is off is put right before it is handed in.
            if session.phase == .done, let f = await SecondLook.check(agent: agent, request: brief, reply: result, steps: session.steps), !f.problem.isEmpty {
                let fixed = await session.runAndWait(SecondLook.correction(f.problem) + "\nThen give the whole result again as it should be handed in.",
                                                     origin: "Task · \(t.title.prefix(24))", keepThread: true)
                if session.phase == .done, !fixed.contains("[SILENT]") { result = fixed }
            }
            if recurring, result.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("[SILENT]") || result.contains("[SILENT]") {
                session.dismissHUD()
                result = "(no update)"
            }
            self.finished(id, session: session, result: result)
        }
        return nil
    }

    /// Tasks whose pre-check is running: their agent hasn't begun yet, so there is no run to stop.
    private var checks: [String: Task<Void, Never>] = [:]
    var isChecking: Bool { !checks.isEmpty }
    func stopChecks() { for t in checks.values { t.cancel() } }

    /// Runs a task's pre-check script (zsh, 60 s limit). Returns its output and whether the agent should run.
    nonisolated static func runCheck(_ script: String, sandbox: Sandbox.Level) async -> (String, Bool) {
        if let why = PrivateApps.refusal(script: script) { return ("check not run: \(why)", true) }
        guard let (exe, args) = Sandbox.command(script, level: sandbox, cwd: NSHomeDirectory()) else { return ("check not run: \(Sandbox.unavailable)", true) }
        let p = Process(), leash = Leash()
        return await withTaskCancellationHandler { await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                p.executableURL = exe
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe; p.standardError = pipe
                let ended = p.ended()
                do { try leash.run(p) } catch { cont.resume(returning: ("check failed to start: \(error.localizedDescription)", true)); return }
                let killer = DispatchWorkItem { p.endAll() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                ended.wait(); killer.cancel()
                let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let last = out.split(separator: "\n").last.map(String.init)?.replacingOccurrences(of: " ", with: "") ?? ""
                let wake = p.terminationStatus == 0 && !last.contains("\"wakeAgent\":false")
                cont.resume(returning: (String(out.prefix(20_000)), wake))
            }
        } } onCancel: { leash.end() }
    }

    private func skipped(_ id: String, session: AgentSession, note: String) {
        live[id] = nil
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var t = tasks[i]
        t.thread = nil; t.resumes = nil
        t.history.insert(.init(at: Date(), ok: true, result: note, costUSD: 0), at: 0)
        if t.history.count > 20 { t.history.removeLast(t.history.count - 20) }
        t.updatedAt = Date()
        settle(&t, .done)
        tasks[i] = t
        save()
    }

    private func phaseChanged(_ id: String, _ p: AgentSession.Phase) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        if p == .awaitingApproval, tasks[i].status == .running { tasks[i].status = .needsYou; save() }
        else if (p == .acting || p == .thinking), tasks[i].status == .needsYou { tasks[i].status = .running; save() }
    }

    private func finished(_ id: String, session: AgentSession, result: String) {
        live[id] = nil
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var t = tasks[i]
        let ok = session.phase == .done
        t.history.insert(.init(at: Date(), ok: ok, result: result, costUSD: session.costUSD,
                               undoGroup: session.canUndo ? session.undoGroupID : nil), at: 0)
        if t.history.count > 20 { t.history.removeLast(t.history.count - 20) }
        // The end it was repeated for has come.
        if ok, t.until != nil, t.recurrence != nil, result.contains("[DONE]") {
            t.recurrence = nil; t.runAt = nil; t.nextRun = nil
            t.history[0].result = result.replacingOccurrences(of: "[DONE]", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        t.lastResult = t.history[0].result
        t.thread = nil; t.resumes = nil
        t.updatedAt = Date()
        settle(&t, ok ? .done : .failed)
        tasks[i] = t
        save()
    }

    /// Where a task goes after a run: to its next time, or to one it was given meanwhile, or it is over.
    private func settle(_ t: inout TaskItem, _ end: TaskItem.Status) {
        let had = startedAt.removeValue(forKey: t.id)
        if let r = t.recurrence, t.enabled { t.nextRun = r.next(after: Date()); t.status = .scheduled }
        else if t.recurrence == nil, let at = t.runAt, at != had, at > Date() { t.nextRun = at; t.status = .scheduled }
        else { t.runAt = nil; t.nextRun = nil; t.status = end }
    }

    // MARK: Board helpers

    func column(_ s: TaskItem.Status) -> [TaskItem] {
        let col = tasks.filter { s == .done ? ($0.status == .done || $0.status == .failed) : $0.status == s }
        switch s {
        case .scheduled: return col.sorted { ($0.nextRun ?? .distantFuture) < ($1.nextRun ?? .distantFuture) }
        case .done: return col.sorted { $0.updatedAt > $1.updatedAt }
        default: return col.sorted { ($0.priority == .high ? 0 : $0.priority == .normal ? 1 : 2, $0.createdAt) < ($1.priority == .high ? 0 : $1.priority == .normal ? 1 : 2, $1.createdAt) }
        }
    }

    var openCount: Int { tasks.filter { $0.status != .done && $0.status != .failed }.count }
}
