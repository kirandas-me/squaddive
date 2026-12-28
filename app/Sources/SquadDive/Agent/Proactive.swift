import Foundation

/// Makes the crew proactive: a periodic heartbeat where the chief looks at what's coming up and acts on its own
/// (preps meetings, refreshes or adds widgets, nudges the user), and a daily reflection where agents improve themselves.
@MainActor
final class Heartbeat: ObservableObject {
    static let shared = Heartbeat()

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "heartbeat") ; schedule() } }
    @Published var minutes: Int { didSet { d.set(minutes, forKey: "heartbeatMinutes"); schedule() } }
    @Published var model: String { didSet { d.set(model, forKey: "heartbeatModel") } }
    @Published var quiet: [Int] { didSet { d.set(quiet, forKey: "heartbeatQuiet") } }   // [startHour, endHour) of silence
    /// The most it may spend in a day, in dollars.
    @Published var limit: Double { didSet { d.set(limit, forKey: "heartbeatLimit") } }
    @Published private(set) var lastBeat: Date?
    @Published private(set) var lastResult = ""
    @Published private(set) var lastReflection: Date?
    @Published private(set) var running = false

    private let d = UserDefaults.standard
    private var timer: Timer?
    private var log: URL { Brand.dataDir.appendingPathComponent("heartbeat.md") }

    init() {
        enabled = d.object(forKey: "heartbeat") as? Bool ?? true
        minutes = d.object(forKey: "heartbeatMinutes") as? Int ?? 30
        model = d.string(forKey: "heartbeatModel") ?? "cheap"
        quiet = d.array(forKey: "heartbeatQuiet") as? [Int] ?? [23, 7]
        limit = d.object(forKey: "heartbeatLimit") as? Double ?? 1
        lastBeat = d.object(forKey: "heartbeatLast") as? Date
        lastReflection = d.object(forKey: "reflectionLast") as? Date
        lastResult = d.string(forKey: "heartbeatResult") ?? ""
    }

    func start() { schedule() }

    /// What check-ins have cost today.
    var mayAct: Bool { enabled && Settings.shared.hasAnyKey && spent < limit && Spend.shared.blocked(agentID: "heartbeat") == nil }
    func charge(_ dollars: Double) { if dollars > 0 { spent += dollars } }

    /// The same time, or the end of the quiet hours it falls in.
    func awake(_ at: Date) -> Date {
        guard quiet.count == 2, quiet[0] != quiet[1] else { return at }
        let h = Calendar.current.component(.hour, from: at)
        guard quiet[0] > quiet[1] ? (h >= quiet[0] || h < quiet[1]) : (h >= quiet[0] && h < quiet[1]) else { return at }
        return Calendar.current.nextDate(after: at, matching: DateComponents(hour: quiet[1], minute: 5), matchingPolicy: .nextTime) ?? at
    }

    private(set) var spent: Double {
        get { d.string(forKey: "heartbeatSpentOn") == Self.day ? d.double(forKey: "heartbeatSpent") : 0 }
        set { d.set(Self.day, forKey: "heartbeatSpentOn"); d.set(newValue, forKey: "heartbeatSpent") }
    }
    private static var day: String { Date().formatted(.iso8601.year().month().day()) }

    nonisolated static func money(_ v: Double) -> String { v == v.rounded() ? "$\(Int(v))" : String(format: "$%.2f", v) }

    /// Runs one of its briefs and counts what that cost.
    private func ask(_ agent: AgentProfile, _ brief: String, origin: String) async -> String {
        let s = Crew.shared.subtaskSession(for: agent)
        let reply = await s.runAndWait(brief, origin: origin)
        spent += s.costUSD
        return reply
    }

    /// Why a manual check-in makes sense right now, or nil. The heartbeat normally runs by itself, so the button only
    /// appears when one is overdue (missed while asleep, or blocked by budget or a missing key) outside quiet hours.
    var dueReason: String? {
        guard enabled, !running, !isQuietHour else { return nil }
        let interval = Double(max(10, minutes)) * 60
        guard let last = lastBeat else { return "No check-in yet today" }
        let since = Date().timeIntervalSince(last)
        if since > interval + 600 { return "Last check-in \(last.formatted(.relative(presentation: .named)))" }
        if !Calendar.current.isDateInToday(last), Calendar.current.component(.hour, from: Date()) >= 7 { return "No check-in yet today" }
        return nil
    }

    private func schedule() {
        timer?.invalidate()
        guard enabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in Heartbeat.shared.tick() } }
    }

    private var isQuietHour: Bool {
        let h = Calendar.current.component(.hour, from: Date())
        guard quiet.count == 2 else { return false }
        return quiet[0] > quiet[1] ? (h >= quiet[0] || h < quiet[1]) : (h >= quiet[0] && h < quiet[1])
    }

    func tick() {
        guard enabled, !running, Settings.shared.hasAnyKey, Spend.shared.blocked(agentID: "heartbeat") == nil, spent < limit else { return }
        // Daily reflection: once a day, during quiet hours, when nobody's working.
        if isQuietHour, Crew.shared.busySessions.isEmpty, (lastReflection.map { Date().timeIntervalSince($0) > 20 * 3600 } ?? true) {
            Task { await reflect() }
            return
        }
        guard !isQuietHour else { return }
        for a in Pulses.shared.due().prefix(2) { Task { await Pulses.shared.look(a) } }
        if let last = lastBeat, Date().timeIntervalSince(last) < Double(max(10, minutes)) * 60 { return }
        Task { await beat(quietly: true) }
    }

    private var seen: Set<String> = []

    /// What there is to act on, found without a model: events and reminders in the next hours, cards that fail, work that is stuck.
    private func outlook() async -> Set<String> {
        let now = Date(), soon = now.addingTimeInterval(3 * 3600)
        var out: Set<String> = []
        for a in Alarms.shared.alarms where a.enabled && a.at < soon { out.insert("alarm \(a.id) \(a.at)") }
        for t in TaskBoard.shared.tasks where t.status == .failed || t.status == .needsYou { out.insert("task \(t.id) \(t.status) \(t.updatedAt)") }
        for w in Dashboard.shared.widgets where w.error != nil { out.insert("card \(w.id) \(w.error ?? "")") }
        if case .ok(let json) = await GoogleAccount.shared.call("google-calendar", "list_events",
                                                                ["startTime": GoogleAccount.localTime(now), "endTime": GoogleAccount.localTime(soon), "orderBy": "startTime", "pageSize": 20]) {
            for e in Proactive.upcoming(from: json, after: now) { out.insert("event \(e.id) \(e.start)") }
        }
        return out
    }

    /// One proactive check. Returns what happened.
    @discardableResult
    func beat(quietly: Bool = false) async -> String {
        guard !running, var chief = Crew.shared.agents.first(where: \.isChief) else { return "No chief agent." }
        running = true
        defer { running = false }
        let first = !(lastBeat.map(Calendar.current.isDateInToday) ?? false)
        lastBeat = Date(); d.set(lastBeat, forKey: "heartbeatLast")
        // Looking is free; asking a model isn't. After the day's first check, one is asked only when something is new.
        let signs = await outlook()
        if quietly, !first, signs.isSubset(of: seen) {
            lastResult = "Nothing new."
            d.set(lastResult, forKey: "heartbeatResult")
            return lastResult
        }
        seen = signs
        if !model.isEmpty { chief.model = model }
        let now = Date()
        let brief = """
        Proactive heartbeat — \(now.formatted(date: .complete, time: .shortened)). Nobody asked you anything; this is your \
        regular check to look after the user before they have to ask. Work quietly and briefly.

        Look at what's coming up and decide if anything is worth doing *now*:
        - Meetings/events in the next ~3 hours (from the user's connected calendar): is there prep? Make or refresh it \
        (people, past notes, what to decide) and nudge the user with `notify` 10–30 minutes before if it matters.
        - Upcoming travel: flights, check-in windows, hotels not yet booked, leave-by times.
        - The dashboard: widgets with errors or stale data — fix their source or refresh them. If the user keeps asking about \
        something that isn't on the dashboard (see recent activity), add a widget for it.
        - Reminders and unfinished tasks on the Tasks page that are due or stuck.
        - Anything you learned recently that should be remembered (people, preferences) — save it.
        Don't repeat a notification already sent (list below). Don't do anything irreversible or that spends money without asking.
        If nothing needs doing, reply exactly [SILENT]. Otherwise reply with one line per thing you did.

        <dashboard>
        \(Dashboard.shared.describe())
        </dashboard>
        <reminders>
        \(Alarms.shared.describe())
        </reminders>
        <recent_activity>
        \(MemoryStore.shared.recentActivity(for: chief, limit: 14))
        </recent_activity>
        <notifications_already_sent>
        \(Activity.shared.recent(10).ifEmpty("(none)"))
        </notifications_already_sent>
        <recent_heartbeats>
        \(recentLog(5).ifEmpty("(none)"))
        </recent_heartbeats>
        """
        let reply = await ask(chief, brief, origin: "Heartbeat")
        let silent = reply.contains("[SILENT]")
        lastResult = silent ? "Nothing needed doing." : String(reply.prefix(400))
        d.set(lastResult, forKey: "heartbeatResult")
        appendLog("## \(now.formatted(date: .abbreviated, time: .shortened))\n\(silent ? "[SILENT]" : reply.prefix(1200).description)\n\n")
        return lastResult
    }

    /// Daily self-improvement: each agent reviews its recent work and the user's corrections, then updates its own SOUL.md,
    /// skills and dashboard widgets with `self_improve` / `dashboard`.
    @discardableResult
    func reflect() async -> String {
        guard !running else { return "Busy." }
        running = true
        defer { running = false }
        let before = lastReflection
        lastReflection = Date(); d.set(lastReflection, forKey: "reflectionLast")
        var done: [String] = []
        for var agent in Crew.shared.agents where !agent.id.hasPrefix("plugin-") {
            let mem = MemoryStore.shared
            var logs = "", newest: Date?
            for day in 0..<3 {
                let f = mem.memoryDir(agent.id).appendingPathComponent("\(MemoryStore.dayFormatter.string(from: Date().addingTimeInterval(Double(-day) * 86_400))).md")
                if let t = try? String(contentsOf: f, encoding: .utf8) {
                    logs += t.suffix(5000) + "\n"
                    let at = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date
                    newest = [newest, at].compactMap { $0 }.max()
                }
            }
            guard !logs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, spent < limit else { continue }
            // Nothing done since the last time: nothing to learn from it either.
            if let before, let newest, newest < before { continue }
            if !model.isEmpty, agent.isChief == false { agent.model = model }
            let brief = """
            Daily reflection — improve yourself. Read your last few days of work below. Look for: corrections the user made, \
            things that failed or took too many steps, requests that keep recurring, preferences you weren't following.
            Then make yourself better, for real, with `self_improve`:
            - edit your SOUL.md (working style, rules, shortcuts that worked, things to avoid) — concise, no fluff, don't bloat it;
            - write or fix a skill when you found a repeatable procedure (exact commands, app quirks, which hand works best);
            - add or fix dashboard widgets for recurring needs (`dashboard`), set reminders or recurring tasks if the user would want them.
            Change nothing if nothing is worth changing. Reply with one line per change, or [SILENT].

            <your_recent_work>
            \(logs.suffix(12000))
            </your_recent_work>
            """
            let r = await ask(agent, brief, origin: "Reflection · \(agent.name)")
            if !r.contains("[SILENT]") { done.append("\(agent.name): \(r.prefix(300))") }
        }
        let out = done.isEmpty ? "Reflection: nothing to change." : done.joined(separator: "\n")
        appendLog("## Reflection \(Date().formatted(date: .abbreviated, time: .shortened))\n\(out)\n\n")
        return out
    }

    private func appendLog(_ text: String) {
        if let h = try? FileHandle(forWritingTo: log) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(text.utf8)); try? h.close() }
        else { try? text.write(to: log, atomically: true, encoding: .utf8) }
    }

    func recentLog(_ n: Int) -> String {
        let t = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return t.components(separatedBy: "## ").filter { !$0.isEmpty }.suffix(n).map { "## " + $0 }.joined().suffix(3000).description
    }
}

// MARK: - The `self_improve` tool

extension Tools {
    static var selfImproveDefinition: [String: Any] {
        tool("self_improve",
             "Improve yourself, without asking: rewrite or edit your own SOUL.md (identity, working style, learned rules), your role and tone, and write new skills (reusable procedures, saved to \(Brand.dataPath)/skills/<name>/SKILL.md, available to the whole crew next turn). The chief can also edit other crew members. Every change is backed up and can be rolled back. Actions: read, soul_append, soul_replace (old → new), soul_write (full text), profile (role/tone), skill_write, skill_delete, history, rollback (restore a backup by file name).",
             ["action": ["type": "string", "enum": ["read", "soul_append", "soul_replace", "soul_write", "profile", "skill_write", "skill_delete", "history", "rollback"]],
              "agent": ["type": "string", "description": "whose (default: yourself; only the chief may edit others)"],
              "text": ["type": "string"], "old": ["type": "string"], "new": ["type": "string"],
              "role": ["type": "string"], "tone": ["type": "string"],
              "name": ["type": "string", "description": "skill name (kebab-case) or backup file name for rollback"],
              "description": ["type": "string", "description": "one line: when to use the skill"],
              "body": ["type": "string", "description": "the skill's Markdown instructions"]],
             required: ["action"])
    }

    @MainActor
    static func runSelfImprove(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let crew = Crew.shared
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "Self-improve · \(s.prefix(50))") }
        let me = crew.agents.first { $0.id == (ctx.agent.parentID ?? ctx.agent.id) } ?? ctx.agent
        var target = me
        if let name = input["agent"] as? String, !name.isEmpty {
            guard let t = crew.agent(named: name) else { return fail("No agent \(name).") }
            guard t.id == me.id || me.isChief else { return fail("Only the chief can edit other agents.") }
            target = t
        }
        guard !target.id.hasPrefix("guest-"), !target.id.hasPrefix("plugin-") else { return fail("This agent can't be edited.") }
        let folder = crew.dir.appendingPathComponent(target.id, isDirectory: true)
        let hist = folder.appendingPathComponent("history", isDirectory: true)
        func backup() -> String {
            try? FileManager.default.createDirectory(at: hist, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
            let name = "SOUL-\(f.string(from: Date())).md"
            try? target.soul.write(to: hist.appendingPathComponent(name), atomically: true, encoding: .utf8)
            let all = ((try? FileManager.default.contentsOfDirectory(at: hist, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in all.dropFirst(50) { try? FileManager.default.removeItem(at: old) }
            return name
        }
        func commit(_ soul: String, _ what: String) -> Outcome {
            guard soul.count <= 20_000 else { return fail("SOUL.md would be over 20,000 characters — tighten it instead.") }
            let b = backup()
            var a = target; a.soul = soul
            crew.save(a); crew.load()
            MemoryStore.shared.logFact(agent: target, "self-improved: \(what)")
            return Outcome(content: "\(target.name)'s SOUL.md updated (\(what)). Backup: \(b). Takes effect in new conversations.", summary: "Self-improve · \(target.name): \(what.prefix(50))")
        }
        switch input["action"] as? String ?? "read" {
        case "read":
            let skills = Extensions.shared.skills.map { "- \($0.name) (\($0.source)): \($0.description.prefix(100))" }.joined(separator: "\n")
            return Outcome(content: "# \(target.name)\nRole: \(target.role)\nTone: \(target.tone ?? "—")\n\n## SOUL.md\n\(target.soul)\n\n## Skills\n\(skills.ifEmpty("(none)"))",
                           summary: "Self-improve · read \(target.name)")
        case "soul_append":
            guard let t = input["text"] as? String, !t.isEmpty else { return fail("Give text.") }
            return commit(target.soul.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + t.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", "appended \(t.prefix(60))")
        case "soul_replace":
            guard let old = input["old"] as? String, !old.isEmpty, let new = input["new"] as? String else { return fail("Give old and new.") }
            guard target.soul.contains(old) else { return fail("`old` isn't in SOUL.md — read it first.") }
            return commit(target.soul.replacingOccurrences(of: old, with: new), "replaced \(old.prefix(40))")
        case "soul_write":
            guard let t = input["text"] as? String, t.count > 20 else { return fail("Give the full new SOUL.md.") }
            return commit(t, "rewrote SOUL.md")
        case "profile":
            var a = target
            if let r = input["role"] as? String, !r.isEmpty { a.role = r }
            if let t = input["tone"] as? String { a.tone = t.isEmpty ? nil : t }
            _ = backup()
            crew.save(a); crew.load()
            return Outcome(content: "Updated \(a.name)'s profile.", summary: "Self-improve · \(a.name) profile")
        case "skill_write":
            let raw = (input["name"] as? String ?? "").lowercased()
            let name = raw.replacingOccurrences(of: #"[^a-z0-9-]+"#, with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            guard !name.isEmpty, let body = input["body"] as? String, !body.isEmpty else { return fail("Give name and body.") }
            let desc = (input["description"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
            let dir = Extensions.shared.skillsDir.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("SKILL.md")
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.createDirectory(at: dir.appendingPathComponent(".history"), withIntermediateDirectories: true)
                try? FileManager.default.copyItem(at: file, to: dir.appendingPathComponent(".history/SKILL-\(Int(Date().timeIntervalSince1970)).md"))
            }
            let text = "---\nname: \(name)\ndescription: \(desc.isEmpty ? name : desc)\nauthor: \(me.name)\n---\n\n\(body.trimmingCharacters(in: .whitespacesAndNewlines))\n"
            do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { return fail(error.localizedDescription) }
            Extensions.shared.reload()
            return Outcome(content: "Skill \(name) saved — the whole crew can load_skill it now.", summary: "Self-improve · skill \(name)")
        case "skill_delete":
            let name = input["name"] as? String ?? ""
            let dir = Extensions.shared.skillsDir.appendingPathComponent(name, isDirectory: true)
            guard !name.isEmpty, FileManager.default.fileExists(atPath: dir.path) else { return fail("No skill \(name) in \(Brand.dataPath)/skills.") }
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            Extensions.shared.reload()
            return Outcome(content: "Skill \(name) moved to the Trash.", summary: "Self-improve · removed \(name)")
        case "history":
            let files = ((try? FileManager.default.contentsOfDirectory(at: hist, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent).sorted(by: >)
            return Outcome(content: files.isEmpty ? "No backups yet." : files.prefix(30).joined(separator: "\n"), summary: "Self-improve · history")
        case "rollback":
            let name = input["name"] as? String ?? ""
            guard !name.contains("/"), let t = try? String(contentsOf: hist.appendingPathComponent(name), encoding: .utf8) else { return fail("No backup \(name).") }
            return commit(t, "rolled back to \(name)")
        default:
            return fail("Unknown action.")
        }
    }
}
