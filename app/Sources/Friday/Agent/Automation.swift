import AppKit
import Foundation

/// Recurring work: "every 30 minutes …" or "daily at 09:00 …", run by a chosen agent in its own HUD pill.
struct Loop: Identifiable, Codable, Equatable {
    var id: String = "loop-" + UUID().uuidString.prefix(6).lowercased()
    var agentID: String
    var prompt: String
    var everyMinutes: Int? = nil
    var dailyAt: String? = nil          // "HH:mm" local time
    var enabled = true
    var nextRun: Date
    var lastRun: Date? = nil
    var lastResult: String? = nil

    var scheduleLabel: String {
        if let m = everyMinutes { return m % 60 == 0 ? "every \(m / 60)h" : "every \(m)m" }
        if let d = dailyAt { return "daily at \(d)" }
        return "once"
    }

    static func next(after date: Date, everyMinutes: Int?, dailyAt: String?) -> Date {
        if let m = everyMinutes { return date.addingTimeInterval(TimeInterval(max(1, m) * 60)) }
        if let d = dailyAt {
            let parts = d.split(separator: ":").compactMap { Int($0) }
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
            comps.hour = parts.first ?? 9; comps.minute = parts.count > 1 ? parts[1] : 0
            let today = Calendar.current.date(from: comps) ?? date
            return today > date ? today : Calendar.current.date(byAdding: .day, value: 1, to: today) ?? date.addingTimeInterval(86_400)
        }
        return date.addingTimeInterval(3600)
    }
}

@MainActor
final class Automation: ObservableObject {
    static let shared = Automation()
    @Published private(set) var loops: [Loop] = []
    private var timer: Timer?
    private var running: Set<String> = []
    private var file: URL { Brand.dataDir.appendingPathComponent("loops.json") }

    func start() {
        if let data = try? Data(contentsOf: file), let l = try? JSONDecoder().decode([Loop].self, from: data) { loops = l }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in Task { @MainActor in Automation.shared.tick() } }
    }

    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]; enc.dateEncodingStrategy = .iso8601
        try? enc.encode(loops).write(to: file)
    }

    @discardableResult
    func add(agentID: String, prompt: String, everyMinutes: Int?, dailyAt: String?) -> Loop {
        let l = Loop(agentID: agentID, prompt: prompt, everyMinutes: everyMinutes, dailyAt: dailyAt,
                     nextRun: Loop.next(after: Date(), everyMinutes: everyMinutes, dailyAt: dailyAt))
        loops.append(l); save()
        return l
    }

    func remove(_ id: String) { loops.removeAll { $0.id == id }; save() }
    func setEnabled(_ id: String, _ on: Bool) { if let i = loops.firstIndex(where: { $0.id == id }) { loops[i].enabled = on; save() } }
    func runNow(_ id: String) { if let l = loops.first(where: { $0.id == id }) { fire(l) } }

    private func tick() {
        let now = Date()
        for l in loops where l.enabled && l.nextRun <= now && !running.contains(l.id) { fire(l) }
    }

    private func fire(_ l: Loop) {
        guard let agent = Crew.shared.agents.first(where: { $0.id == l.agentID }) ?? Crew.shared.agents.first else { return }
        running.insert(l.id)
        if let i = loops.firstIndex(where: { $0.id == l.id }) {
            loops[i].nextRun = Loop.next(after: Date(), everyMinutes: l.everyMinutes, dailyAt: l.dailyAt)
            loops[i].lastRun = Date(); save()
        }
        let session = Crew.shared.subtaskSession(for: agent)
        Task {
            let result = await session.runAndWait(l.prompt, origin: "Loop · \(l.scheduleLabel)")
            self.running.remove(l.id)
            if let i = self.loops.firstIndex(where: { $0.id == l.id }) { self.loops[i].lastResult = result; self.save() }
            let log = Brand.dataDir.appendingPathComponent("logs/\(l.id).log")
            try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(result.replacingOccurrences(of: "\n", with: " "))\n"
            if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? line.write(to: log, atomically: true, encoding: .utf8) }
        }
    }

    // MARK: Workflows (saved as skills, so they also show up in /commands and load_skill)

    func saveWorkflow(name: String, description: String, instructions: String, script: String?, language: String?) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce("") { $0 + String($1) }
            .split(separator: "-").joined(separator: "-")
        guard !slug.isEmpty else { return "Error: invalid name" }
        let dir = Extensions.shared.skillsDir.appendingPathComponent(slug, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var md = "---\nname: \(slug)\ndescription: \(description.replacingOccurrences(of: "\n", with: " "))\n---\n\n# \(name)\n\n\(instructions)\n"
        if let script, !script.isEmpty {
            let ext = ["python": "py", "python3": "py", "bash": "sh", "zsh": "sh", "shell": "sh", "node": "js", "javascript": "js",
                       "swift": "swift", "applescript": "applescript"][language?.lowercased() ?? "bash"] ?? "sh"
            let f = dir.appendingPathComponent("run.\(ext)")
            try? script.write(to: f, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
            md += "\n## Script\nRun `\(f.path)` (\(language ?? "bash")). Pass arguments as needed.\n"
        }
        try? md.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        Extensions.shared.reload()
        return "Saved workflow '\(slug)' at \(dir.path). Run it with /\(slug)."
    }
}

extension Tools {
    static func automationDefinitions() -> [[String: Any]] {
        [
            tool("schedule_loop",
                 "Schedule recurring work. Give either every_minutes or daily_at (\"HH:mm\", local time). The prompt is run by the chosen agent each time, in its own session.",
                 ["prompt": ["type": "string"], "agent": ["type": "string", "description": "defaults to you"],
                  "every_minutes": ["type": "integer"], "daily_at": ["type": "string"]], required: ["prompt"]),
            tool("list_loops", "List scheduled loops with their ids and next run times.", [:]),
            tool("cancel_loop", "Delete a scheduled loop by id.", ["id": ["type": "string"]], required: ["id"]),
            tool("save_workflow",
                 "Save a procedure that worked as a reusable workflow (skill). Include clear step-by-step instructions and, if useful, a script that does the work.",
                 ["name": ["type": "string"], "description": ["type": "string", "description": "when to use it, one sentence"],
                  "instructions": ["type": "string"], "script": ["type": "string"],
                  "script_language": ["type": "string", "enum": ["bash", "python", "node", "swift", "applescript"]]],
                 required: ["name", "description", "instructions"]),
        ]
    }

    @MainActor
    static func runAutomation(_ name: String, _ input: [String: Any], ctx: ToolContext) -> Outcome? {
        switch name {
        case "schedule_loop":
            let every = input["every_minutes"] as? Int
            let daily = input["daily_at"] as? String
            guard every != nil || daily != nil else { return Outcome(content: "Error: give every_minutes or daily_at", isError: true, summary: "Loop not scheduled") }
            let agentID = (input["agent"] as? String).flatMap { Crew.shared.agent(named: $0)?.id } ?? ctx.agent.id
            let l = Automation.shared.add(agentID: agentID, prompt: input["prompt"] as? String ?? "", everyMinutes: every, dailyAt: daily)
            return Outcome(content: "Scheduled \(l.id): \(l.scheduleLabel), next run \(l.nextRun.formatted(date: .abbreviated, time: .shortened)).",
                           summary: "Loop \(l.scheduleLabel) · \(l.prompt.prefix(40))")
        case "list_loops":
            let list = Automation.shared.loops.map { "\($0.id) [\($0.enabled ? "on" : "off")] \($0.scheduleLabel) → \($0.agentID): \($0.prompt.prefix(80)) (next \($0.nextRun.formatted(date: .omitted, time: .shortened)))" }
            return Outcome(content: list.isEmpty ? "No loops." : list.joined(separator: "\n"), summary: "Listed \(list.count) loops")
        case "cancel_loop":
            Automation.shared.remove(input["id"] as? String ?? "")
            return Outcome(content: "Deleted.", summary: "Loop deleted")
        case "save_workflow":
            let r = Automation.shared.saveWorkflow(name: input["name"] as? String ?? "", description: input["description"] as? String ?? "",
                                                   instructions: input["instructions"] as? String ?? "", script: input["script"] as? String,
                                                   language: input["script_language"] as? String)
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Saved workflow · \(input["name"] as? String ?? "")")
        default:
            return nil
        }
    }
}
