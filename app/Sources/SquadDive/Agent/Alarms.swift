import AppKit
import SwiftUI
import UserNotifications

/// A reminder (notification) or an alarm (rings until stopped). Can repeat, and can run an agent prompt when it fires.
struct Alarm: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var title: String
    var note: String = ""
    var kind: String = "reminder"        // reminder | alarm
    var due: Date
    var repeatRule: String? = nil         // hourly, daily, weekdays, weekly, every:<minutes>
    var window: [Int]? = nil              // [startHour, endHour] for every:<n> (e.g. water 9–21)
    var prompt: String? = nil             // run this with `agent` when it fires
    var agent: String? = nil              // who does it, by id
    var snoozed: Date? = nil              // a repeating one that rings again then, beside its own times
    var enabled = true
    var lastFired: Date? = nil
    var created = Date()

    /// When it goes off next.
    var at: Date { snoozed ?? due }
}

extension Alarm: Kept {
    static var blank: Self { .init(title: "", due: Date()) }
    static var needs: [String] { ["id", "title", "due"] }
}

/// Fires reminders and alarms while SquadDive runs (it lives in the menu bar). Stored in ~/.squaddive/alarms.json.
@MainActor
final class Alarms: ObservableObject {
    static let shared = Alarms()
    @Published private(set) var alarms: [Alarm] = []
    @Published private(set) var ringing: Alarm?
    private var timer: Timer?
    private var sound: NSSound?
    private var ringPanel: NSPanel?
    private var file: URL { Brand.dataDir.appendingPathComponent("alarms.json") }

    func start() {
        load()
        // They used to be kept with the agent's name, which a new name would leave behind.
        for i in alarms.indices { if let a = alarms[i].agent, let who = who(a) { alarms[i].agent = who.id } }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in Task { @MainActor in Alarms.shared.tick() } }
    }

    func load() {
        alarms = SafeStore.list(file)
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        SafeStore.write(try? enc.encode(alarms), to: file)
    }

    var upcoming: [Alarm] { alarms.filter(\.enabled).sorted { $0.at < $1.at } }

    /// The agent a reminder is for, by id, or by name in an old one.
    private func who(_ a: String) -> AgentProfile? { Crew.shared.agents.first { $0.id == a } ?? Crew.shared.agent(named: a) }

    @discardableResult
    func add(_ a: Alarm) -> Alarm { alarms.append(a); save(); return a }
    func remove(_ id: String) { alarms.removeAll { $0.id == id }; save() }
    /// An agent left the crew: what it was to do at a time is the lead's now.
    func handOver(from id: String) {
        guard alarms.contains(where: { $0.agent != nil }) else { return }
        for i in alarms.indices where alarms[i].agent.flatMap(who)?.id == id { alarms[i].agent = nil }
        save()
    }

    func update(_ id: String, _ change: (inout Alarm) -> Void) {
        guard let i = alarms.firstIndex(where: { $0.id == id }) else { return }
        change(&alarms[i]); save()
    }

    func snooze(_ id: String, minutes: Int = 10) {
        let later = Date().addingTimeInterval(Double(minutes) * 60)
        update(id) { a in
            a.enabled = true
            // A repeating one keeps its own times: only the ones before then are skipped.
            if let next = Self.next(after: a.due, rule: a.repeatRule, window: a.window, now: later) {
                a.snoozed = later
                if a.due <= later { a.due = next }
            } else { a.due = later }
        }
        if ringing?.id == id { stopRinging() }
    }

    func tick(now: Date = Date()) {
        for a in alarms where a.enabled && a.at <= now {
            if now.timeIntervalSince(a.at) < 3600 { fire(a) }
            // Missed by more than an hour (the Mac slept): too late to act on, but they should know. One that comes every few
            // minutes or hours just goes on.
            else if a.repeatRule != "hourly", a.repeatRule?.hasPrefix("every:") != true { missed(a) }
            update(a.id) { x in
                x.lastFired = now
                x.snoozed = nil
                guard x.due <= now else { return }
                if let next = Self.next(after: x.due, rule: x.repeatRule, window: x.window, now: now) { x.due = next } else { x.enabled = false }
            }
        }
        // Finished one-off reminders are kept a day for the record, then cleaned up.
        let before = alarms.count
        alarms.removeAll { !$0.enabled && $0.repeatRule == nil && ($0.lastFired ?? $0.created) < now.addingTimeInterval(-86_400) }
        if alarms.count != before { save() }
    }

    private func missed(_ a: Alarm) {
        let day = Calendar.current.isDateInToday(a.at) ? Date.FormatStyle.DateStyle.omitted : .abbreviated
        Tools.notify(title: "Missed: \(a.title)", body: "It was due \(a.at.formatted(date: day, time: .shortened)).\(a.note.isEmpty ? "" : " \(a.note)")", speak: false, from: a.agent.flatMap(who))
    }

    private func fire(_ a: Alarm) {
        Tools.notify(title: a.kind == "alarm" ? "⏰ \(a.title)" : a.title, body: a.note, speak: a.kind == "alarm", from: a.agent.flatMap(who))
        if a.kind == "alarm" { ring(a) }
        if let p = a.prompt, !p.isEmpty {
            let crew = Crew.shared
            if let agent = a.agent.flatMap(who) ?? crew.agents.first(where: \.isChief) {
                Task { _ = await crew.subtaskSession(for: agent).runAndWait("Scheduled reminder \"\(a.title)\" fired. \(p)", origin: "Reminder · \(a.title)") }
            }
        }
    }

    // MARK: Ringing

    private func ring(_ a: Alarm) {
        ringing = a
        sound?.stop()
        sound = NSSound(named: "Glass") ?? NSSound(named: "Ping")
        sound?.loops = true
        sound?.play()
        guard NSApp != nil, Brand.isTheApp else { return }
        ringPanel?.close()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 150), styleMask: [.titled, .nonactivatingPanel, .hudWindow, .utilityWindow], backing: .buffered, defer: false)
        panel.title = Brand.appName
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.contentView = NSHostingView(rootView: RingView(alarm: a))
        panel.center()
        panel.orderFrontRegardless()
        ringPanel = panel
    }

    func stopRinging() {
        sound?.stop(); sound = nil
        ringing = nil
        ringPanel?.close(); ringPanel = nil
    }

    // MARK: Scheduling maths

    nonisolated static func next(after due: Date, rule: String?, window: [Int]?, now: Date) -> Date? {
        guard let rule, !rule.isEmpty else { return nil }
        let cal = Calendar.current
        var next = due
        func step(_ d: Date) -> Date? {
            switch rule {
            case "hourly": return cal.date(byAdding: .hour, value: 1, to: d)
            case "daily": return cal.date(byAdding: .day, value: 1, to: d)
            case "weekly": return cal.date(byAdding: .day, value: 7, to: d)
            case "weekdays":
                var x = cal.date(byAdding: .day, value: 1, to: d)!
                while cal.isDateInWeekend(x) { x = cal.date(byAdding: .day, value: 1, to: x)! }
                return x
            default:
                guard rule.hasPrefix("every:"), let m = Int(rule.dropFirst(6)), m > 0 else { return nil }
                return d.addingTimeInterval(Double(m) * 60)
            }
        }
        var guardCount = 0
        repeat {
            guard let s = step(next) else { return nil }
            next = s; guardCount += 1
        } while next <= now && guardCount < 10_000
        if let w = window, w.count == 2, rule.hasPrefix("every:") || rule == "hourly" {
            let h = cal.component(.hour, from: next)
            if h < w[0] || h >= w[1] {
                let m = Int(rule.dropFirst(6)) ?? 60
                next = nextWindowStart(after: next, window: w, step: m)
            }
        }
        return next
    }

    /// The first slot inside [start, end) hours at or after `date`.
    nonisolated static func nextWindowStart(after date: Date, window: [Int], step: Int) -> Date {
        let cal = Calendar.current
        let h = cal.component(.hour, from: date)
        if h >= window[0] && h < window[1] { return date.addingTimeInterval(Double(step) * 60) }
        var day = cal.startOfDay(for: date)
        if h >= window[1] { day = cal.date(byAdding: .day, value: 1, to: day)! }
        return cal.date(bySettingHour: window[0], minute: 0, second: 0, of: day)!
    }

    /// Parses "2026-12-07T09:00", "09:30", "7pm", "tomorrow 9am", "in 20m", "in 2h", "in 3d".
    nonisolated static func parseWhen(_ s: String, now: Date = Date()) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("in ") {
            return after(t.dropFirst(3).replacingOccurrences(of: " and ", with: " "), from: now)
        }
        for f in [ISO8601DateFormatter.Options.withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds]] {
            let iso = ISO8601DateFormatter(); iso.formatOptions = f
            if let d = iso.date(from: s) { return d }
        }
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let df = DateFormatter(); df.dateFormat = fmt; df.locale = Locale(identifier: "en_US_POSIX")
            if let d = df.date(from: s) { return d }
        }
        var dayOffset = 0
        var clock = t
        if clock.hasPrefix("tomorrow") { dayOffset = 1; clock = String(clock.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
        if clock.hasPrefix("today") { clock = String(clock.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        clock = clock.replacingOccurrences(of: "at ", with: "")
        let pm = clock.hasSuffix("pm"), am = clock.hasSuffix("am")
        let digits = clock.replacingOccurrences(of: "pm", with: "").replacingOccurrences(of: "am", with: "").trimmingCharacters(in: .whitespaces)
        let pieces = digits.split(separator: ":"), parts = pieces.compactMap { Int($0) }
        guard parts.count == pieces.count, let hh = parts.first, hh <= 23 else { return nil }
        var hour = hh
        if pm && hour < 12 { hour += 12 }
        if am && hour == 12 { hour = 0 }
        let cal = Calendar.current
        guard var d = cal.date(bySettingHour: hour, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: now) else { return nil }
        d = cal.date(byAdding: .day, value: dayOffset, to: d)!
        if dayOffset == 0 && d <= now { d = cal.date(byAdding: .day, value: 1, to: d)! }
        return d
    }

    /// "20m", "2 weeks", "1h 30m": the moment that long after `now`. Nil for a unit it doesn't know.
    private nonisolated static func after(_ s: String, from now: Date) -> Date? {
        var rest = s.filter { !$0.isWhitespace && $0 != "," }[...], d = now
        guard !rest.isEmpty else { return nil }
        while !rest.isEmpty {
            let digits = rest.prefix { $0.isNumber || $0 == "." }
            rest = rest.dropFirst(digits.count)
            let unit = rest.prefix { $0.isLetter }
            rest = rest.dropFirst(unit.count)
            guard let n = Double(digits), n > 0 else { return nil }
            switch unit {
            case "s", "sec", "secs", "second", "seconds": d += n
            case "", "m", "min", "mins", "minute", "minutes": d += n * 60
            case "h", "hr", "hrs", "hour", "hours": d += n * 3600
            case "d", "day", "days": d += n * 86_400
            case "w", "wk", "wks", "week", "weeks": d += n * 7 * 86_400
            case "mo", "month", "months", "y", "yr", "yrs", "year", "years":
                guard let whole = Int(exactly: n), let x = Calendar.current.date(byAdding: unit.hasPrefix("y") ? .year : .month, value: whole, to: d) else { return nil }
                d = x
            default: return nil
            }
        }
        return d
    }

    func describe() -> String {
        let list = upcoming
        guard !list.isEmpty else { return "No reminders or alarms." }
        return list.map { a in
            "[\(a.id)] \(a.kind == "alarm" ? "⏰ " : "")\(a.title) — \(a.at.formatted(date: .abbreviated, time: .shortened))\(a.repeatRule.map { " · repeats \($0)" } ?? "")\(a.window.map { " · between \($0.first ?? 0):00–\($0.last ?? 0):00" } ?? "")\(a.prompt.map { " · runs: \($0.prefix(80))" } ?? "")"
        }.joined(separator: "\n")
    }
}

private struct RingView: View {
    let alarm: Alarm
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "alarm.fill").font(.system(size: 26)).foregroundStyle(Palette.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alarm.title).font(.system(size: 15, weight: .medium))
                    if !alarm.note.isEmpty { Text(alarm.note).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(2) }
                }
                Spacer()
            }
            HStack {
                Button("Snooze 10 min") { Alarms.shared.snooze(alarm.id) }
                Spacer()
                Button("Stop") { Alarms.shared.stopRinging() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - The `reminders` tool

extension Tools {
    static var remindersDefinition: [String: Any] {
        tool("reminders",
             "Set reminders (a notification) and alarms (ring until stopped) for the user, optionally repeating — e.g. water every 60 min between 9 and 21, stand-up daily at 9:55, an alarm at 6:30. A reminder can also run an agent `prompt` when it fires (\"at 8am, brief me on today\"). For tasks in Apple Reminders use AppleScript instead. Actions: add, list, remove, snooze, update.",
             ["action": ["type": "string", "enum": ["add", "list", "remove", "snooze", "update"]],
              "id": ["type": "string"], "title": ["type": "string"], "note": ["type": "string"],
              "at": ["type": "string", "description": "ISO 8601, \"09:30\", \"7pm\", \"tomorrow 9am\" or \"in 20m\""],
              "kind": ["type": "string", "enum": ["reminder", "alarm"]],
              "repeat": ["type": "string", "description": "hourly, daily, weekdays, weekly, or every:<minutes>"],
              "window": ["type": "array", "items": ["type": "integer"], "description": "[startHour, endHour] for repeating reminders"],
              "prompt": ["type": "string", "description": "agent prompt to run when it fires"],
              "agent": ["type": "string"], "minutes": ["type": "integer", "description": "snooze length"]],
             required: ["action"])
    }

    @MainActor
    static func runRemindersAction(_ input: [String: Any], agent: AgentProfile?) -> Outcome {
        let al = Alarms.shared
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "Reminders · \(s.prefix(50))") }
        switch input["action"] as? String ?? "list" {
        case "list":
            return Outcome(content: al.describe(), summary: "Reminders · \(al.upcoming.count)")
        case "add":
            guard let title = input["title"] as? String, !title.isEmpty else { return fail("Give a title.") }
            let rule = input["repeat"] as? String
            let window = (input["window"] as? [Any])?.compactMap { ($0 as? Int) ?? Int("\($0)") }
            var due: Date
            if let at = input["at"] as? String {
                guard let d = Alarms.parseWhen(at) else { return fail("Couldn't read the time \"\(at)\".") }
                due = d
            } else if let r = rule, r.hasPrefix("every:"), let m = Int(r.dropFirst(6)) {
                due = Date().addingTimeInterval(Double(m) * 60)
            } else { return fail("Give `at`.") }
            if let w = window, w.count == 2 {
                let h = Calendar.current.component(.hour, from: due)
                if h < w[0] || h >= w[1] { due = Alarms.nextWindowStart(after: due, window: w, step: 60) }
            }
            var who = agent.map { $0.parentID ?? $0.id }
            if let name = input["agent"] as? String, !name.isEmpty {
                guard let a = Crew.shared.agent(named: name) else { return fail("Nobody is called “\(name)”. The crew: \(Crew.shared.agents.map(\.name).joined(separator: ", ")).") }
                who = a.id
            }
            let a = al.add(Alarm(title: title, note: input["note"] as? String ?? "", kind: input["kind"] as? String ?? "reminder", due: due,
                                 repeatRule: rule, window: window, prompt: input["prompt"] as? String, agent: who))
            return Outcome(content: "Set \(a.kind) \"\(a.title)\" for \(a.due.formatted(date: .abbreviated, time: .shortened))\(rule.map { ", repeating \($0)" } ?? "") [\(a.id)].",
                           summary: "\(a.kind == "alarm" ? "Alarm" : "Reminder") · \(a.title) · \(a.due.formatted(date: .omitted, time: .shortened))")
        case "remove":
            guard let id = input["id"] as? String, al.alarms.contains(where: { $0.id == id || $0.title == id }) else { return fail("No such reminder.") }
            al.alarms.filter { $0.id == id || $0.title == id }.forEach { al.remove($0.id) }
            return Outcome(content: "Removed.", summary: "Reminder removed")
        case "snooze":
            guard let id = input["id"] as? String else { return fail("Give id.") }
            al.snooze(id, minutes: input["minutes"] as? Int ?? 10)
            return Outcome(content: "Snoozed.", summary: "Reminder snoozed")
        case "update":
            guard let id = input["id"] as? String, al.alarms.contains(where: { $0.id == id }) else { return fail("No such reminder.") }
            al.update(id) { a in
                if let v = input["title"] as? String { a.title = v }
                if let v = input["note"] as? String { a.note = v }
                if let v = input["kind"] as? String { a.kind = v }
                if let v = input["repeat"] as? String { a.repeatRule = v.isEmpty ? nil : v }
                if let v = input["prompt"] as? String { a.prompt = v.isEmpty ? nil : v }
                if let v = input["at"] as? String, let d = Alarms.parseWhen(v) { a.due = d; a.snoozed = nil; a.enabled = true }
                if let w = (input["window"] as? [Any])?.compactMap({ $0 as? Int }), w.count == 2 { a.window = w }
            }
            return Outcome(content: "Updated.", summary: "Reminder updated")
        default:
            return fail("Unknown action.")
        }
    }
}
