import AppKit

/// Per-session state the tools need: the persistent shell directory, background jobs, and who is calling.
@MainActor
final class ToolContext {
    var cwd: String = NSHomeDirectory()
    var undoGroup: String?
    var agent: AgentProfile
    var isSubtask: Bool
    init(agent: AgentProfile, isSubtask: Bool) { self.agent = agent; self.isSubtask = isSubtask }
}

/// Tool schemas sent to the model, and dispatch to their native implementations.
enum Tools {
    static let computerToolsetMembers: Set<String> = [
        "screenshot", "zoom", "left_click", "right_click", "middle_click", "double_click", "triple_click",
        "left_click_drag", "mouse_move", "left_mouse_down", "left_mouse_up", "cursor_position", "scroll",
        "type", "key", "hold_key", "wait",
    ]

    /// Names an agent's `tools` allowlist can use for whole families.
    static func family(of name: String) -> String {
        if name.hasPrefix("mcp__") { return "mcp" }
        if computerToolsetMembers.contains(name) { return "computer" }
        switch name {
        case "bash", "start_job", "job_output", "stop_job": return "shell"
        case "str_replace_based_edit_tool": return "files"
        case "run_applescript": return "applescript"
        case "ax_snapshot", "ax_act", "menu": return "ui"
        case "browser_tabs", "browser_navigate", "browser_read", "browser_act", "browser_js", "browser_screenshot", "browser_pdf": return "browser"
        default: return name
        }
    }

    /// Anthropic-hosted web search/fetch. The dynamic-filtering versions need Opus/Sonnet/Fable; Haiku gets the basic ones.
    @MainActor
    static func webTools(model: String) -> [[String: Any]] {
        guard Settings.shared.webSearch else { return [] }
        let basic = model.contains("haiku")
        return [["type": basic ? "web_search_20250305" : "web_search_20260209", "name": "web_search", "max_uses": 8],
                ["type": basic ? "web_fetch_20250910" : "web_fetch_20260209", "name": "web_fetch", "max_uses": 8]]
    }

    @MainActor
    static func definitions(for ctx: ToolContext, screenshots: Bool) -> [[String: Any]] {
        var defs: [[String: Any]] = [
            ["type": "bash_20250124", "name": "bash"],
            ["type": "text_editor_20250728", "name": "str_replace_based_edit_tool", "max_characters": 60_000],
            tool("start_job",
                 "Start a long-running shell command in the background (servers, builds, downloads, watchers). Returns a job id; read output with job_output.",
                 ["command": ["type": "string"], "cwd": ["type": "string", "description": "defaults to the bash tool's current directory"]],
                 required: ["command"]),
            tool("job_output", "Get status and the latest output of a background job.",
                 ["id": ["type": "string"], "tail_lines": ["type": "integer", "description": "default 80"]], required: ["id"]),
            tool("stop_job", "Stop a background job.", ["id": ["type": "string"]], required: ["id"]),
            tool("run_applescript",
                 "Run AppleScript or JXA in-process (milliseconds). Best for scriptable apps: Mail, Calendar, Reminders, Notes, Finder, Safari, Chrome, Music, Messages, System Events (UI scripting, keystrokes, window positions). Returns the script's result as text.",
                 ["script": ["type": "string"], "language": ["type": "string", "enum": ["applescript", "javascript"]]],
                 required: ["script"]),
            tool("ax_snapshot",
                 "Read an app's live UI through the Accessibility tree as an indented outline with element ids like [12]. Default: the user's frontmost app, focused window. Works for native apps, and for web pages in Chrome/Safari/Electron. Use `query` to keep only branches containing that text (fast for big UIs). Ids are valid until the next snapshot.",
                 ["app": ["type": "string", "description": "app name or bundle id; omit for the user's frontmost app"],
                  "scope": ["type": "string", "enum": ["window", "app", "menubar"]],
                  "query": ["type": "string"],
                  "max_nodes": ["type": "integer", "description": "default 350"]]),
            tool("ax_act",
                 "Act on an element from the latest ax_snapshot: press (buttons, links, checkboxes, menu items), set_value (replace text in a field), focus, select (rows/tabs), show_menu, confirm, raise, increment, decrement. Works without moving the mouse.",
                 ["id": ["type": "integer"],
                  "action": ["type": "string", "enum": ["press", "set_value", "focus", "select", "show_menu", "confirm", "raise", "increment", "decrement"]],
                  "value": ["type": "string"]],
                 required: ["id", "action"]),
            tool("menu",
                 "Choose a menu-bar item by its title path, e.g. [\"File\",\"Export as PDF…\"]. Exact and instant; on a miss the error lists the available items.",
                 ["app": ["type": "string", "description": "omit for the user's frontmost app"],
                  "path": ["type": "array", "items": ["type": "string"]]],
                 required: ["path"]),
            tool("open",
                 "Open or activate something: an app name (\"Notes\"), a URL (default browser), or a file/folder path. Optionally `with_app`. Waits until a launched app is ready and brings it to the front.",
                 ["target": ["type": "string"], "with_app": ["type": "string"]],
                 required: ["target"]),
            tool("clipboard", "Read or write the clipboard as text.",
                 ["action": ["type": "string", "enum": ["read", "write"]], "text": ["type": "string"]], required: ["action"]),
            tool("show_in_canvas",
                 "Open a file (PDF, image, video, audio, Markdown, code, Office/iWork document) or a URL in the canvas beside the chat so the user can see it. Use it to present results: the CSV you made, a report, a chart, a page.",
                 ["target": ["type": "string", "description": "file path or URL"], "title": ["type": "string"]], required: ["target"]),
            tool("create_artifact",
                 "Create and show a rich artifact in the canvas: a self-contained HTML page (dashboards, charts with inline JS/SVG, reports, mini apps), a Markdown document, or an SVG. Saved under ~/.friday/artifacts.",
                 ["title": ["type": "string"], "kind": ["type": "string", "enum": ["html", "markdown", "svg"]], "content": ["type": "string"]],
                 required: ["title", "kind", "content"]),
            tool("undo_last_action",
                 "Undo the most recent agent run that changed files (restores edited files from backups, moves files back, sends created files to the Trash). Use when the user says \"undo that\".",
                 [:]),
            tool("recall",
                 "Search memory: the crew's dated activity logs, saved notes and the shared knowledge graph (people, projects, files, preferences). Use for 'what did we…', 'who is…', 'last time…'.",
                 ["query": ["type": "string"], "days": ["type": "integer", "description": "how far back in daily logs, default 60"]], required: ["query"]),
            tool("kg_upsert",
                 "Add or update knowledge in the shared graph: entities (people, projects, files, apps, places, topics, preferences, facts) and relations between them.",
                 ["entities": ["type": "array", "items": ["type": "object", "properties": ["name": ["type": "string"], "type": ["type": "string"],
                                                                                         "summary": ["type": "string"], "attrs": ["type": "object"]], "required": ["name"]]],
                  "relations": ["type": "array", "items": ["type": "object", "properties": ["from": ["type": "string"], "relation": ["type": "string"],
                                                                                          "to": ["type": "string"]], "required": ["from", "relation", "to"]]]]),
            tool("remember",
                 "Save a durable note to your own MEMORY.md (user preferences, facts about their setup, app quirks that worked). Keep notes short and reusable. Never store secrets.",
                 ["note": ["type": "string"]], required: ["note"]),
        ]
        defs += automationDefinitions()
        defs += browserDefinitions()
        defs += workerDefinitions()
        let skills = Extensions.shared.skills
        if !skills.isEmpty {
            defs.append(tool("load_skill",
                             "Load a skill's full instructions (and its bundled files' paths) before doing a task it covers. Available skills are listed in the system prompt.",
                             ["name": ["type": "string"]], required: ["name"]))
        }
        if !ctx.isSubtask, ctx.agent.isChief {
            let crew = Crew.shared.agents.filter { !$0.isChief }.map(\.name)
            if !crew.isEmpty {
                defs.append(tool("delegate",
                                 "Hand a self-contained task to a crew member, who works on it in parallel in their own session (visible to the user) and returns the result. Call several in one turn to run them concurrently. Give each a complete brief: they don't see this conversation.",
                                 ["agent": ["type": "string", "enum": crew], "task": ["type": "string"]], required: ["agent", "task"]))
            }
        }
        if !ctx.isSubtask {
            defs.append(tool("spawn_subagents",
                             "Spin up temporary sub-agents that work in parallel on independent pieces of a complex task (research several sources, process many files, compare options, try alternatives), then get all their reports back. Each needs a short role and a complete, self-contained brief — they don't see this conversation. Max 6. Sub-agents have the same hands and tools as you but can't spawn more agents.",
                             ["tasks": ["type": "array", "items": ["type": "object", "properties": [
                                "role": ["type": "string", "description": "e.g. 'pricing researcher'"],
                                "brief": ["type": "string"]], "required": ["role", "brief"]]]],
                             required: ["tasks"]))
        }
        defs += MCPHub.shared.toolDefinitions()

        // Fine-grained streaming of tool inputs: large inputs (file contents, scripts) arrive as they're generated.
        defs = defs.map { d in
            var d = d
            if d["input_schema"] != nil { d["eager_input_streaming"] = true }
            return d
        }
        if let allow = ctx.agent.tools {
            let allowed = Set(allow.map { $0.lowercased() })
            defs = defs.filter { d in
                let n = d["name"] as? String ?? ""
                return n == "load_skill" || n == "remember" || n == "recall" || n == "kg_upsert" || allowed.contains(n.lowercased()) || allowed.contains(family(of: n))
            }
        }
        let wantsComputer = ctx.agent.tools.map { Set($0).contains("computer") } ?? true
        if screenshots && wantsComputer {
            defs.append(["type": "computer_toolset_20260801", "configs": ["hold_key": ["enabled": false]]])
        } else {
            var configs: [String: Any] = [:]
            for m in computerToolsetMembers where m != "key" && m != "type" && m != "wait" { configs[m] = ["enabled": false] }
            defs.append(["type": "computer_toolset_20260801", "configs": configs])
        }
        return defs
    }

    static func tool(_ name: String, _ desc: String, _ props: [String: Any], required: [String] = []) -> [String: Any] {
        ["name": name, "description": desc,
         "input_schema": ["type": "object", "properties": props, "required": required]]
    }

    // MARK: Execution

    struct Outcome {
        var content: Any          // String or [[String: Any]] content blocks
        var isError = false
        var summary: String       // one line for the activity feed
    }

    /// Adds a human label to inputs whose target is only known at run time (used by the policy gate and the UI).
    @MainActor
    static func annotate(_ name: String, _ input: [String: Any]) -> [String: Any] {
        var i = input
        switch name {
        case "ax_act":
            if let id = input["id"] as? Int { i["_label"] = AX.label(id: id) }
        case "browser_act":
            if let id = input["id"] as? Int { i["_label"] = Browser.lastLabels[id] ?? "" }
        case "left_click", "double_click", "triple_click", "right_click", "middle_click":
            if let c = input["coordinate"] as? [Double], c.count == 2 { i["_label"] = Policy.labelAt(Screen.toScreenPoint(c)) }
            else { i["_label"] = Policy.labelAt(Input.cursor) }
        default:
            if name.hasPrefix("mcp__"), let (_, t) = MCPHub.shared.resolve(name) {
                i["_readOnly"] = t.readOnly; i["_destructive"] = t.destructive
            }
        }
        return i
    }

    @MainActor
    static func run(_ name: String, _ input: [String: Any], ctx: ToolContext) async -> Outcome {
        switch name {
        case "bash": return await runBash(input, ctx: ctx)
        case "str_replace_based_edit_tool": return editFile(input, ctx: ctx)
        case "start_job": return startJob(input, ctx: ctx)
        case "job_output": return jobOutput(input)
        case "stop_job": return stopJob(input)

        case "run_applescript":
            let lang: ScriptRunner.Language = (input["language"] as? String) == "javascript" ? .javaScript : .appleScript
            let r = ScriptRunner.run(input["script"] as? String ?? "", language: lang)
            let first = (input["script"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return Outcome(content: r.output.isEmpty ? "OK" : r.output, isError: !r.ok, summary: "\(lang == .javaScript ? "JXA" : "AppleScript") · \(first.prefix(60)) · \(r.ms) ms")

        case "ax_snapshot":
            var o = AX.SnapshotOptions()
            o.scope = input["scope"] as? String ?? "window"
            o.query = input["query"] as? String
            o.maxNodes = min(input["max_nodes"] as? Int ?? 350, 1500)
            let out = AX.snapshot(appQuery: input["app"] as? String, options: o)
            return Outcome(content: out, isError: out.hasPrefix("Error"), summary: "Read UI · " + (out.split(separator: "\n").first.map(String.init) ?? ""))

        case "ax_act":
            let id = input["id"] as? Int ?? -1
            let action = input["action"] as? String ?? "press"
            let label = input["_label"] as? String ?? ""
            let out = AX.act(id: id, action: action, value: input["value"] as? String)
            return Outcome(content: out, isError: out.hasPrefix("Error") || out.hasPrefix("Denied"), summary: "\(action) “\(label.prefix(40))”")

        case "menu":
            let path = input["path"] as? [String] ?? []
            let out = AX.pickMenu(appQuery: input["app"] as? String, path: path)
            return Outcome(content: out, isError: out.hasPrefix("Error"), summary: "Menu › " + path.joined(separator: " › "))

        case "open":
            var out = openTarget(input["target"] as? String ?? "", withApp: input["with_app"] as? String)
            if !out.isError, let launched = launchedAppURL {
                // Launching is asynchronous: wait until the app is running and has a window so the next step can use it.
                let deadline = Date().addingTimeInterval(6)
                var ready: NSRunningApplication?
                while Date() < deadline {
                    ready = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == launched.standardizedFileURL }
                    if let r = ready, r.isFinishedLaunching, AX.focusedWindowTitle(pid: r.processIdentifier) != nil || !AXIsProcessTrusted() { break }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                if let r = ready { r.activate(); out.content = "\(out.content) (running, frontmost)" }
                else { out.content = "\(out.content) (still launching)" }
            }
            launchedAppURL = nil
            return out

        case "clipboard":
            if (input["action"] as? String) == "write" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(input["text"] as? String ?? "", forType: .string)
                return Outcome(content: "OK", summary: "Copied to clipboard")
            }
            return Outcome(content: WorldState.safeClipboard() ?? "(clipboard empty or concealed)", summary: "Read clipboard")

        case "show_in_canvas":
            let r = CanvasModel.shared.open(input["target"] as? String ?? "", title: input["title"] as? String)
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Canvas · \((input["target"] as? String ?? "").split(separator: "/").last ?? "")")

        case "create_artifact":
            let r = CanvasModel.shared.createArtifact(title: input["title"] as? String ?? "Artifact", kind: input["kind"] as? String ?? "html",
                                                      content: input["content"] as? String ?? "")
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Artifact · \(input["title"] as? String ?? "")")

        case "undo_last_action":
            let r = UndoJournal.shared.undoLast(excluding: ctx.undoGroup)
            return Outcome(content: r, isError: r == "Nothing to undo.", summary: "Undo · \(r.prefix(60))")

        case "recall":
            let r = MemoryStore.shared.recall(input["query"] as? String ?? "", viewer: ctx.agent, days: input["days"] as? Int ?? 60)
            return Outcome(content: r, summary: "Recall · \(input["query"] as? String ?? "")")

        case "kg_upsert":
            let ents = input["entities"] as? [[String: Any]] ?? [], rels = input["relations"] as? [[String: Any]] ?? []
            if ents.contains(where: { WorldState.looksSecret("\($0)") }) { return Outcome(content: "Refused: looks like a secret.", isError: true, summary: "Knowledge refused") }
            let r = MemoryStore.shared.upsert(entities: ents, relations: rels, by: ctx.agent)
            return Outcome(content: r, summary: "Knowledge · \(ents.compactMap { $0["name"] as? String }.prefix(3).joined(separator: ", "))")

        case "remember":
            let note = (input["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if WorldState.looksSecret(note) { return Outcome(content: "Refused: that looks like a secret.", isError: true, summary: "Memory refused") }
            Crew.shared.appendMemory(ctx.agent.id, note)
            MemoryStore.shared.logFact(agent: ctx.agent, note)
            return Outcome(content: "Saved.", summary: "Remembered: \(note.prefix(50))")

        case "load_skill":
            let n = input["name"] as? String ?? ""
            if let s = Extensions.shared.loadSkill(n) { return Outcome(content: s, summary: "Loaded skill · \(n)") }
            return Outcome(content: "No skill named '\(n)'. Available: \(Extensions.shared.skills.map(\.name).joined(separator: ", "))", isError: true, summary: "Skill not found")

        case "spawn_subagents":
            let tasks = (input["tasks"] as? [[String: Any]] ?? []).prefix(6)
            guard !tasks.isEmpty else { return Outcome(content: "No tasks given.", isError: true, summary: "No sub-agents") }
            let parent = ctx.agent
            var sessions: [(String, AgentSession, String)] = []
            for (i, t) in tasks.enumerated() {
                let role = t["role"] as? String ?? "helper"
                var p = AgentProfile(id: "\(parent.id)-sub-\(UUID().uuidString.prefix(4).lowercased())", name: "\(parent.name) · \(role.capitalized)",
                                     color: parent.color, icon: "person.fill", role: "Temporary sub-agent (\(role)) working for \(parent.name).",
                                     model: parent.model, effort: parent.effort, trust: parent.trust, tools: parent.tools,
                                     soul: "You are a temporary sub-agent (#\(i + 1)) spun up by \(parent.name) for one focused job: \(role). Do it thoroughly and fast, then report findings compactly with paths and numbers.")
                p.parentID = parent.id
                p.privateMemory = parent.privateMemory
                let s = Crew.shared.subtaskSession(for: p)
                sessions.append((role, s, t["brief"] as? String ?? ""))
            }
            let results = await withTaskGroup(of: (Int, String, Bool).self) { group -> [(Int, String, Bool)] in
                for (i, entry) in sessions.enumerated() {
                    let (_, s, brief) = entry
                    group.addTask { @MainActor in
                        let r = await s.runAndWait(brief, origin: "Sub-agent")
                        return (i, r, s.phase == .done)
                    }
                }
                var out: [(Int, String, Bool)] = []
                for await r in group { out.append(r) }
                return out.sorted { $0.0 < $1.0 }
            }
            let report = results.map { r in "## \(sessions[r.0].0)\(r.2 ? "" : " (did not finish)")\n\(r.1)" }.joined(separator: "\n\n")
            let ok = results.filter(\.2).count
            return Outcome(content: report, isError: ok == 0, summary: "\(ok)/\(results.count) sub-agents finished")

        case "delegate":
            guard let agent = Crew.shared.agent(named: input["agent"] as? String ?? "") else {
                return Outcome(content: "Unknown agent.", isError: true, summary: "Delegate failed")
            }
            let task = input["task"] as? String ?? ""
            let sub = Crew.shared.subtaskSession(for: agent)
            let result = await sub.runAndWait(task)
            return Outcome(content: "\(agent.name) reports: \(result)", isError: sub.phase == .failed, summary: "\(agent.name) finished · \(result.prefix(50))")

        default:
            if let r = runAutomation(name, input, ctx: ctx) { return r }
            if let r = await runBrowser(name, input) { return r }
            if name.hasPrefix("mcp__") {
                guard let (client, t) = MCPHub.shared.resolve(name) else {
                    return Outcome(content: "MCP tool \(name) is not available (server not connected).", isError: true, summary: "MCP unavailable")
                }
                let args = input.filter { !$0.key.hasPrefix("_") }
                do {
                    let r = try await client.call(t.name, arguments: args)
                    return Outcome(content: r.blocks, isError: r.isError, summary: "\(client.config.name) › \(t.name)")
                } catch {
                    return Outcome(content: "MCP error: \(error.localizedDescription)", isError: true, summary: "\(client.config.name) › \(t.name) failed")
                }
            }
            if computerToolsetMembers.contains(name) { return await runComputer(name, input) }
            return Outcome(content: "Unknown tool \(name)", isError: true, summary: "Unknown tool \(name)")
        }
    }
}
