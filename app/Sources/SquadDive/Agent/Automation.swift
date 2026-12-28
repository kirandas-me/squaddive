import AppKit
import Foundation

/// Legacy v0.2 loop format — read once and migrated into recurring tasks.
struct LegacyLoop: Codable {
    var agentID: String
    var prompt: String
    var everyMinutes: Int?
    var dailyAt: String?
    var enabled: Bool?
}

/// Workflows: procedures that worked, saved as skills so they show up in `/` commands and `load_skill`.
@MainActor
enum Automation {
    static func saveWorkflow(name: String, description: String, instructions: String, script: String?, language: String?) -> String {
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
            tool("create_task",
                 "Add a task to the Tasks page. Assign it to an agent and give it a time to have it run automatically: `run_at` for once (\"2026-12-08 09:00\", \"17:30\", \"in 45m\"), or a recurrence (every_minutes | daily_at \"HH:mm\" | weekdays [1=Sun…7=Sat] + daily_at). Without an agent it is a to-do for the user. Use it to break big work into tracked pieces for the crew, for reminders, and for anything recurring.",
                 ["title": ["type": "string"], "notes": ["type": "string", "description": "the full brief the agent will work from"],
                  "agent": ["type": "string"], "priority": ["type": "string", "enum": ["low", "normal", "high"]],
                  "run_at": ["type": "string"], "every_minutes": ["type": "integer"], "daily_at": ["type": "string"],
                  "weekdays": ["type": "array", "items": ["type": "integer"]],
                  "until": ["type": "string", "description": "with a recurrence: what ends it. It repeats until this is so, then stops by itself"],
                  "run_now": ["type": "boolean", "description": "start it immediately (needs an agent)"],
                  "follow_up": ["type": "boolean", "description": "your own follow-up: at `run_at` you come back to this chat with this brief, instead of a separate run"],
                  "check_script": ["type": "string", "description": "optional shell pre-check for recurring monitors: its output is passed to the agent; exit non-zero or print {\"wakeAgent\": false} last to skip the run at zero cost"]],
                 required: ["title"]),
            tool("list_tasks", "List tasks with ids, status, assignee and schedule.",
                 ["status": ["type": "string", "enum": ["inbox", "todo", "scheduled", "running", "needsYou", "done", "failed", "open"]]]),
            tool("update_task", "Change a task: title, notes, assignee, priority, status, or schedule (same fields as create_task; clear_schedule removes it).",
                 ["id": ["type": "string"], "title": ["type": "string"], "notes": ["type": "string"], "agent": ["type": "string"],
                  "priority": ["type": "string", "enum": ["low", "normal", "high"]],
                  "status": ["type": "string", "enum": ["inbox", "todo", "done"]], "run_at": ["type": "string"],
                  "every_minutes": ["type": "integer"], "daily_at": ["type": "string"], "weekdays": ["type": "array", "items": ["type": "integer"]],
                  "until": ["type": "string"], "clear_schedule": ["type": "boolean"], "check_script": ["type": "string"]], required: ["id"]),
            tool("run_task", "Start a task now with its assigned agent (or the given one).",
                 ["id": ["type": "string"], "agent": ["type": "string"]], required: ["id"]),
            tool("delete_task", "Delete a task from the board.", ["id": ["type": "string"]], required: ["id"]),
            tool("show_task_board", "Open the Tasks page for the user.", [:]),
            tool("save_workflow",
                 "Save a procedure that worked as a reusable workflow (skill). Include clear step-by-step instructions and, if useful, a script that does the work.",
                 ["name": ["type": "string"], "description": ["type": "string", "description": "when to use it, one sentence"],
                  "instructions": ["type": "string"], "script": ["type": "string"],
                  "script_language": ["type": "string", "enum": ["bash", "python", "node", "swift", "applescript"]]],
                 required: ["name", "description", "instructions"]),
        ]
    }

    /// The agent a task names, by id. A name nobody has is an error, not a task for nobody.
    @MainActor
    private static func assignee(_ input: [String: Any]) -> (id: String?, unknown: Outcome?) {
        guard let name = (input["agent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return (nil, nil) }
        if let a = Crew.shared.agent(named: name) { return (a.id, nil) }
        return (nil, Outcome(content: "Error: nobody is called “\(name)”. The crew: \(Crew.shared.agents.map(\.name).joined(separator: ", ")).", isError: true, summary: "No agent “\(name.prefix(30))”"))
    }

    @MainActor
    static func runAutomation(_ name: String, _ input: [String: Any], ctx: ToolContext) -> Outcome? {
        let board = TaskBoard.shared
        let to = ["create_task", "schedule_loop", "update_task", "run_task"].contains(name) ? assignee(input) : (id: nil, unknown: nil)
        if let unknown = to.unknown { return unknown }
        switch name {
        case "create_task", "schedule_loop":
            var t = TaskItem(title: (input["title"] as? String) ?? (input["prompt"] as? String) ?? "Untitled")
            t.notes = input["notes"] as? String ?? (input["prompt"] as? String ?? "")
            t.agentID = to.id
            if name == "schedule_loop", t.agentID == nil { t.agentID = ctx.agent.id }
            t.priority = TaskItem.Priority(rawValue: input["priority"] as? String ?? "normal") ?? .normal
            if let err = TaskBoard.applySchedule(&t, input) { return Outcome(content: "Error: \(err)", isError: true, summary: "Task not created") }
            if let u = input["until"] as? String, !u.isEmpty { t.until = u }
            t.createdBy = ctx.agent.name
            if input["follow_up"] as? Bool == true {
                guard t.runAt != nil else { return Outcome(content: "Error: a follow-up needs run_at.", isError: true, summary: "Follow-up not set") }
                t.followUp = true
                t.agentID = ctx.agent.parentID ?? ctx.agent.id
                t.seat = ctx.session.flatMap { $0.isSubtask ? nil : Seat($0) }
            }
            if let c = input["check_script"] as? String, !c.isEmpty { t.checkScript = c }
            board.add(t)
            if input["run_now"] as? Bool == true, t.agentID != nil { board.run(t.id) }
            let saved = board.task(t.id) ?? t
            return Outcome(content: "Created \(saved.id): \(saved.title) — \(saved.statusLine)", summary: "Task · \(saved.title.prefix(50))")
        case "list_tasks", "list_loops":
            let filter = input["status"] as? String
            let list = board.tasks.filter { t in
                guard let f = filter else { return t.status != .done }
                if f == "open" { return t.status != .done && t.status != .failed }
                return t.status.rawValue == f
            }
            let lines = list.map { "\($0.id) [\($0.status.rawValue)] \($0.title) — \($0.agentName ?? "unassigned") · \($0.statusLine)" }
            return Outcome(content: lines.isEmpty ? "No tasks." : lines.joined(separator: "\n"), summary: "Listed \(lines.count) tasks")
        case "update_task":
            guard var t = board.task(input["id"] as? String ?? "") else { return Outcome(content: "No such task.", isError: true, summary: "Task not found") }
            if let v = input["title"] as? String { t.title = v }
            if let v = input["notes"] as? String { t.notes = v }
            if let v = input["until"] as? String { t.until = v.isEmpty ? nil : v }
            if let v = input["check_script"] as? String { t.checkScript = v.isEmpty ? nil : v }
            if input["agent"] is String { t.agentID = to.id }
            if let v = input["priority"] as? String, let p = TaskItem.Priority(rawValue: v) { t.priority = p }
            if input["clear_schedule"] as? Bool == true { t.runAt = nil; t.recurrence = nil; t.nextRun = nil }
            if let err = TaskBoard.applySchedule(&t, input) { return Outcome(content: "Error: \(err)", isError: true, summary: "Task not updated") }
            if let v = input["status"] as? String, let s = TaskItem.Status(rawValue: v) { t.status = s }
            board.update(t)
            return Outcome(content: "Updated \(t.id).", summary: "Updated task · \(t.title.prefix(40))")
        case "run_task":
            let id = input["id"] as? String ?? ""
            if let a = to.id, var t = board.task(id) { t.agentID = a; board.update(t) }
            let r = board.run(id)
            return Outcome(content: r ?? "Started.", isError: r != nil, summary: "Run task")
        case "delete_task", "cancel_loop":
            board.remove(input["id"] as? String ?? "")
            return Outcome(content: "Deleted.", summary: "Task deleted")
        case "show_task_board":
            TaskBoard.shared.onOpenBoard?()
            return Outcome(content: "Opened the Tasks page.", summary: "Opened Tasks")
        case "save_workflow":
            let r = Automation.saveWorkflow(name: input["name"] as? String ?? "", description: input["description"] as? String ?? "",
                                            instructions: input["instructions"] as? String ?? "", script: input["script"] as? String,
                                            language: input["script_language"] as? String)
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Saved workflow · \(input["name"] as? String ?? "")")
        default:
            return nil
        }
    }
}
