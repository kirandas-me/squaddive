import AppKit

/// Per-session state the tools need: the persistent shell directory, background jobs, and who is calling.
@MainActor
final class ToolContext {
    var cwd: String = NSHomeDirectory()
    var undoGroup: String?
    var agent: AgentProfile
    var isSubtask: Bool
    /// The session these tools run for (to deliver background events back to it).
    weak var session: AgentSession?
    /// Tools of connected services this session has looked up (see `MCPHub.offered`).
    var connectorTools: Set<String> = []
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
        if name.hasPrefix("mcp__") || name == MCPHub.lookup { return "mcp" }
        if computerToolsetMembers.contains(name) || ["press_keys", "act", "point_at"].contains(name) { return "computer" }
        switch name {
        case "bash", "start_job", "job_output", "stop_job": return "shell"
        case "spawn_subagents", "delegate", "subagents", "team_up", "crew", "squad": return "agents"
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
                 "Run AppleScript or JXA (fast; stopped after 2 minutes). Best for scriptable apps: Mail, Calendar, Reminders, Notes, Finder, Safari, Chrome, Music, Messages, System Events (UI scripting, keystrokes, window positions). Use it rather than osascript in bash, and address windows and tabs by id or name rather than \"front\": the user may switch at any moment. Scripts run in the same sandbox as bash; to open an app, file or link, use `open`. Returns the script's result as text.",
                 ["script": ["type": "string"], "language": ["type": "string", "enum": ["applescript", "javascript"]]],
                 required: ["script"]),
            tool("ax_snapshot",
                 "Read an app's live UI through the Accessibility tree as an indented outline with element ids like [12]. Default: the user's frontmost app, and the window you're already working in or else its focused one. Works for native apps, and for web pages in Chrome/Safari/Electron. Use `query` to keep only branches containing that text (fast for big UIs). Ids are valid until the next snapshot.",
                 ["app": ["type": "string", "description": "app name or bundle id; omit for the user's frontmost app"],
                  "window": ["type": "string", "description": "part of the window's title, when the app has several; omit to stay in the one you're in"],
                  "scope": ["type": "string", "enum": ["window", "app", "menubar"]],
                  "query": ["type": "string"],
                  "max_nodes": ["type": "integer", "description": "default 350"]]),
            tool("ax_act",
                 "Act on an element from the latest ax_snapshot: press (buttons, links, checkboxes, menu items), set_value (replace a field's text), insert_text (type at the cursor), keys (a combo like cmd+s or return for that element's app; most combos bring the app forward for a moment), focus, select (rows/tabs), show_menu, confirm, raise, increment, decrement. The other actions work on apps in the background without moving the mouse or taking the user's screen; field changes can be rewound.",
                 ["id": ["type": "integer"],
                  "action": ["type": "string", "enum": ["press", "set_value", "insert_text", "keys", "focus", "select", "show_menu", "confirm", "raise", "increment", "decrement"]],
                  "value": ["type": "string", "description": "text for set_value / insert_text; the combo for keys"]],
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
            tool("clipboard",
                 "Your own clipboard, apart from the user's: copying and pasting in apps (cmd+c, cmd+x, cmd+v, their menu commands) uses it too. Until you copy something, you paste what the user copied. `read` and `write` are for yours, as text; `read_user` is what the user copied; `give_user` puts `text`, or else all you hold, on the user's clipboard, for when they want it there.",
                 ["action": ["type": "string", "enum": ["read", "write", "read_user", "give_user"]], "text": ["type": "string"]], required: ["action"]),
            tool("show_in_canvas",
                 "Open a file (PDF, image, video, audio, Markdown, code, Office/iWork document) or a URL in the canvas beside the chat so the user can see it. Use it to present results: the CSV you made, a report, a chart, a page.",
                 ["target": ["type": "string", "description": "file path or URL"], "title": ["type": "string"]], required: ["target"]),
            tool("create_artifact",
                 "Create and show a rich artifact in the canvas: a self-contained HTML page (dashboards, charts with inline JS/SVG, reports, mini apps), a Markdown document, or an SVG. People open it in light and dark mode: set both text and background colors, for both schemes. Saved under \(Brand.dataPath)/artifacts.",
                 ["title": ["type": "string"], "kind": ["type": "string", "enum": ["html", "markdown", "svg"]], "content": ["type": "string"]],
                 required: ["title", "kind", "content"]),
            tool("files",
                 "List files agents have created or changed, most recent first, with who made each and the chat it came from. Filter by text in the path or chat title, by agent name, or by days back. Use it to find something made earlier, then open it with show_in_canvas.",
                 ["query": ["type": "string"], "agent": ["type": "string"], "days": ["type": "integer"], "limit": ["type": "integer", "description": "default 30"]]),
            tool("show_ui",
                 "Bring SquadDive's own window to the front on a view, so the user sees it without touching the mouse: `canvas` (what you showed or created — the canvas opens beside the chat), `chat`, `dashboard`, `tasks`, `memory` (knowledge graph), `people`, `agents`, `activity` (every run, with undo), `files` (everything agents created or changed), `settings`, `extensions`, `channels`, `vault`, `usage`, or `hide` to put the window away. Use it when the user says \"show me\", \"open my tasks\", \"pull up the dashboard\". To bring another app to the front use `open` with the app's name instead.",
                 ["view": ["type": "string"], "agent": ["type": "string", "description": "for `chat`: whose conversation to show"]],
                 required: ["view"]),
            tool("undo_last_action",
                 "Undo the most recent agent run: restores edited files from backups, moves files back, sends created files to the Trash, restores snapshotted folders, puts changed app fields back and runs any reversing actions that were recorded. Use when the user says \"undo that\".",
                 [:]),
            tool("recall",
                 "Search memory: the crew's dated activity logs, saved notes and the shared knowledge graph (people, projects, files, preferences). Use for 'what did we…', 'who is…', 'last time…'.",
                 ["query": ["type": "string"], "days": ["type": "integer", "description": "how far back in daily logs, default 60"]], required: ["query"]),
            tool("kg_upsert",
                 "Add or update knowledge in the shared graph: entities (people, projects, files, apps, places, topics, preferences, facts) and relations between them. The graph is temporal: mark relations `exclusive` when a new value replaces the old (moved city, new job) or `ended` when they stop being true — history is kept. Use `aliases` on entities for nicknames.",
                 ["entities": ["type": "array", "items": ["type": "object", "properties": ["name": ["type": "string"], "type": ["type": "string"],
                                                                                         "summary": ["type": "string"], "attrs": ["type": "object"],
                                                                                         "aliases": ["type": "array", "items": ["type": "string"]], "confidence": ["type": "number"]], "required": ["name"]]],
                  "relations": ["type": "array", "items": ["type": "object", "properties": ["from": ["type": "string"], "relation": ["type": "string"],
                                                                                          "to": ["type": "string"],
                                                                                          "exclusive": ["type": "boolean", "description": "only one value at a time (lives in, works at): the old one is kept as history"],
                                                                                          "ended": ["type": "boolean", "description": "this relation stopped being true"],
                                                                                          "since": ["type": "string", "description": "ISO date it became true"],
                                                                                          "confidence": ["type": "number"]], "required": ["from", "relation", "to"]]]]),
            tool("remember",
                 "Save a durable note to your own MEMORY.md (user preferences, facts about their setup, app quirks that worked). Keep notes short and reusable. Never store secrets.",
                 ["note": ["type": "string"]], required: ["note"]),
            MemoryTool.definition,
            vaultDefinition,
        ] + messagingDefinitions
        // The user's personal layer: dashboard, reminders, people, self-improvement. Not for outside contacts (guests).
        if !ctx.agent.id.hasPrefix("guest-") {
            defs += dashboardDefinitions
            defs += [remindersDefinition, peopleDefinition, selfImproveDefinition, heartbeatDefinition]
        }
        defs += offerDefinitions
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
                                 "Hand a self-contained task to a crew member, who works on it in the background in their own session (visible to the user) while you keep going; they report back with a <subagent_result>. wait=true blocks until they finish instead. Give a complete brief: they don't see this conversation.",
                                 ["agent": ["type": "string", "enum": crew], "task": ["type": "string"], "wait": ["type": "boolean"]], required: ["agent", "task"]))
                if ctx.session?.groupID == nil { defs.append(SquadHands.toolDefinition) }
            }
        }
        if !ctx.isSubtask {
            defs.append(tool("spawn_subagents",
                             "Spin up temporary sub-agents that work in the background, in parallel, on independent pieces of a task (research several sources, process many files, compare options, try alternatives). Returns their ids at once; you keep working, and each reports back with a <subagent_result> (Status/Result/Evidence). wait=true blocks until all finish instead. Each needs a short role and a complete, self-contained brief — they don't see this conversation. Max 8. They have your hands and tools but can't spawn more agents.",
                             ["tasks": ["type": "array", "items": ["type": "object", "properties": [
                                "role": ["type": "string", "description": "e.g. 'pricing researcher'"],
                                "brief": ["type": "string"],
                                "model": ["type": "string", "description": "optional model override (default: yours). Available: " + Settings.models.map(\.id).joined(separator: ", ")]], "required": ["role", "brief"]]],
                              "wait": ["type": "boolean"]],
                             required: ["tasks"]))
        }
        defs += backgroundDefinitions(for: ctx)
        defs += GroupChats.definitions(for: ctx)
        if let c = CrewLink.definition(for: ctx) { defs.append(c) }
        defs += catalogDefinitions() + avatarDefinitions()
        defs.append(tool("search_chats",
                         "Search past conversations (yours and the crew's, every channel) by keywords. Returns matching chats with ids, dates and snippets. Use for 'what did we decide about…', 'that thing I asked last week', or to pick up earlier work; then read_chat for the full text.",
                         ["query": ["type": "string"], "agent": ["type": "string", "description": "only this agent's chats"],
                          "days": ["type": "integer", "description": "only chats updated in the last N days"]], required: ["query"]))
        defs.append(tool("read_chat", "Read a past conversation's transcript by id (from search_chats).",
                         ["id": ["type": "string"], "max_chars": ["type": "integer", "description": "default 20000; the newest part is kept"]], required: ["id"]))
        defs.append(tool("usage", "Report model API spend (Anthropic and OpenAI): today, this month, projected, per agent and per model, and the budgets set. Read-only (budgets are set by the user in Settings › Usage).", [:]))
        defs.append(ScreenRecorder.toolDefinition)
        if PersonalIndexer.isOn { defs.append(PersonalIndexer.toolDefinition) }
        defs.append(Proactive.toolDefinition)
        defs.append(Demonstration.toolDefinition)
        defs.append(Routines.shared.toolDefinition)
        defs.append(BackgroundHands.seeWindowDefinition)
        defs.append(BackgroundHands.rewindDefinition)
        defs.append(Personality.toolDefinition)
        if LocalModel.available { defs.append(LocalModel.toolDefinition) }
        defs += MCPHub.shared.offered(ctx.connectorTools)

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
                return n == "load_skill" || n == "team" || n == "crew" || n == "remember" || n == "memory" || n == "vault" || n == "recall" || n == "kg_upsert" || n == "self_improve" || n == "heartbeat" || n == "notify" || n == "show_ui" || n == "files" || n == "offer_options" || n == "connect_account" || allowed.contains(n.lowercased()) || allowed.contains(family(of: n))
            }
        }
        let wantsComputer = ctx.agent.tools.map { Set($0).contains("computer") } ?? true
        if wantsComputer {
            var act = Act.definition
            act["eager_input_streaming"] = true
            defs.append(act)
            defs.append(Pointing.definition)
        }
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
        /// Whether what it did changed anything visible, when that's known (see `StillGuard`).
        var changed: Bool?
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
            if name.hasPrefix("mcp__"), let (c, t) = MCPHub.shared.resolve(name) {
                i["_readOnly"] = t.readOnly; i["_destructive"] = t.destructive; i["_rule"] = c.config.rules[t.name]
                i["_does"] = "\(Connector.of(c.config)?.name ?? c.config.name) › \(t.label)"
            }
        }
        return i
    }

    @MainActor
    static func run(_ name: String, _ input: [String: Any], ctx: ToolContext) async -> Outcome {
        if let why = PrivateApps.refusal(tool: name, input: input) { return Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
        switch name {
        case "bash":
            var out = Outcome(content: "", summary: "")
            await Front.keep(Front.named(in: input["command"] as? String ?? "", shell: true)) { out = await AgentClipboard.script(input["command"] as? String ?? "") { await runBash(input, ctx: ctx) } }
            return out
        case "str_replace_based_edit_tool":
            if let refused = GroupChats.shared.editGuard(input, ctx: ctx) { return refused }
            return editFile(input, ctx: ctx)
        case "start_job": return startJob(input, ctx: ctx)
        case "job_output": return jobOutput(input)
        case "stop_job": return stopJob(input)

        case "run_applescript":
            let lang: ScriptRunner.Language = (input["language"] as? String) == "javascript" ? .javaScript : .appleScript
            let script = input["script"] as? String ?? ""
            var r = ScriptRunner.Result(ok: false, output: "", ms: 0)
            await Front.keep(Front.named(in: script, shell: false)) { r = await AgentClipboard.script(script) { await ScriptRunner.runApart(script, language: lang, level: Sandbox.level(for: ctx.agent), cwd: ctx.cwd) } }
            let first = (input["script"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return Outcome(content: r.output.isEmpty ? "OK" : r.output, isError: !r.ok, summary: "\(lang == .javaScript ? "JXA" : "AppleScript") · \(first.prefix(60)) · \(r.ms) ms")

        case "ax_snapshot":
            var o = AX.SnapshotOptions()
            o.scope = input["scope"] as? String ?? "window"
            o.query = input["query"] as? String
            o.window = (input["window"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            o.maxNodes = min(input["max_nodes"] as? Int ?? 350, 1500)
            let out = await AX.snapshot(appQuery: input["app"] as? String, options: o)
            return Outcome(content: out, isError: out.hasPrefix("Error"), summary: out.hasPrefix("Error") ? String(out.prefix(120)) : "Read \(out.components(separatedBy: " — ").first.map { String($0.prefix(50)) } ?? "the window")")

        case "ax_act":
            let id = input["id"] as? Int ?? -1
            let action = input["action"] as? String ?? "press"
            let label = input["_label"] as? String ?? ""
            // Remember what a field held before SquadDive changes it, so Rewind can put it back.
            var before: (AXUIElement, String)?
            if action == "set_value" || action == "insert_text", let el = AX.element(id: id), let v = OffLimits.value(of: el) { before = (el, v) }
            let value = input["value"] as? String
            let out = await whole { await AX.act(id: id, action: action, value: value) }
            let ok = !(out.hasPrefix("Error") || out.hasPrefix("Denied"))
            if ok, let (el, old) = before {
                let app = AX.pid(of: el).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "an app"
                UndoJournal.shared.recordField(ctx.undoGroup, element: el, old: old, app: app, label: label.isEmpty ? "a field" : label)
            }
            if ok { HandsStats.shared.record(background: !out.contains("clicked element center") && !out.contains("forward for a moment")) }
            return Outcome(content: out, isError: !ok, summary: "\(action) “\(label.prefix(40))”")

        case "menu":
            let path = input["path"] as? [String] ?? []
            let app = input["app"] as? String
            let out = await whole { await AX.pickMenu(appQuery: app, path: path) }
            return Outcome(content: out, isError: out.hasPrefix("Error"), summary: "Menu › " + path.joined(separator: " › "))

        case "open":
            let behind = Front.isTheirs
            var out = Outcome(content: "", summary: "Open")
            // Some apps come forward when they open something, whatever they were asked.
            await Front.keep(for: 6, { !Front.isMe($0) }) { out = openTarget(input["target"] as? String ?? "", withApp: input["with_app"] as? String, behind: behind, level: Sandbox.level(for: ctx.agent)) }
            if !out.isError, let launched = launchedAppURL {
                // Launching is asynchronous: wait until the app is running and has a window so the next step can use it.
                let deadline = Date().addingTimeInterval(6)
                var ready: NSRunningApplication?
                while Date() < deadline, !Task.isCancelled {
                    ready = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == launched.standardizedFileURL }
                    if let r = ready, r.isFinishedLaunching, AX.focusedWindowTitle(pid: r.processIdentifier) != nil || !AXIsProcessTrusted() { break }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                if let r = ready { if !behind { r.activate() }; out.content = "\(out.content) (running\(behind ? "" : ", frontmost"))" }
                else { out.content = "\(out.content) (still launching)" }
            }
            launchedAppURL = nil
            if behind, !out.isError { out.content = "\(out.content). The user is working in another app, so it opened behind that: work in it by naming it (`act`, `ax_snapshot`, `see_window`)." }
            return out

        case "clipboard":
            let text = input["text"] as? String
            switch input["action"] as? String {
            case "write":
                AgentClipboard.hold(.init(text: text ?? ""))
                return Outcome(content: "OK", summary: "Copied to its clipboard")
            case "give_user":
                guard let clip = text.map(AgentClipboard.Clip.init(text:)) ?? AgentClipboard.mine else {
                    return Outcome(content: "Error: you hold nothing. Copy something first, or give text.", isError: true, summary: "Your clipboard")
                }
                await AgentClipboard.give(clip)
                return Outcome(content: "OK, it's on the user's clipboard", summary: "Copied to your clipboard")
            case let action:
                let own = action == "read_user" ? nil : AgentClipboard.mine
                let clip: AgentClipboard.Clip? = if let own { own } else { await AgentClipboard.users() }
                guard let clip, !clip.items.isEmpty, !clip.isHidden else { return Outcome(content: "(clipboard empty or concealed)", summary: "Read clipboard") }
                let said = clip.text.map(WorldState.safe) ?? "(no text; it holds \(clip.kinds))"
                return Outcome(content: own == nil && action != "read_user" ? "You hold nothing. The user's clipboard: \(said)" : said,
                               summary: own == nil ? "Read your clipboard" : "Read its clipboard")
            }

        case "show_in_canvas":
            let r = CanvasModel.shared.open(input["target"] as? String ?? "", title: input["title"] as? String, reveal: BackgroundMode.mayInterrupt(ctx.session))
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Canvas · \((input["target"] as? String ?? "").split(separator: "/").last ?? "")")

        case "create_artifact":
            let r = CanvasModel.shared.createArtifact(title: input["title"] as? String ?? "Artifact", kind: input["kind"] as? String ?? "html",
                                                      content: input["content"] as? String ?? "", reveal: BackgroundMode.mayInterrupt(ctx.session))
            return Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Artifact · \(input["title"] as? String ?? "")")

        case "show_ui":
            return showUI(input, ctx: ctx)

        case "files":
            if ctx.agent.id.hasPrefix("guest-") { return Outcome(content: "Not available here.", isError: true, summary: "Refused") }
            return FileHistory.shared.runTool(input)

        case "offer_options": return runOffer(input, ctx: ctx)
        case "connect_account": return await runConnect(input, ctx: ctx)
        case "on_device_model":
            return await LocalModel.runTool(input)

        case "learn_by_watching":
            return await Demonstration.shared.runTool(input)
        case "routine":
            return await Routines.shared.runTool(input, trust: ctx.session?.trust ?? .autonomous, sandbox: Sandbox.level(for: ctx.agent))
        case "see_window":
            return await BackgroundHands.seeWindow(input)
        case "rewind":
            return await BackgroundHands.rewind(input, ctx: ctx)

        case "proactive":
            return await Proactive.shared.runTool(input, agent: ctx.agent.parentID ?? ctx.agent.id)

        case "search_personal":
            if ctx.agent.id.hasPrefix("guest-") { return Outcome(content: "Not available here.", isError: true, summary: "Refused") }
            return await PersonalIndexer.shared.runTool(input)

        case "personality":
            if ctx.agent.id.hasPrefix("guest-") { return Outcome(content: "Not available here.", isError: true, summary: "Refused") }
            return Personality.shared.runTool(input)

        case "screen_capture":
            return await ScreenRecorder.shared.runTool(input, reveal: BackgroundMode.mayInterrupt(ctx.session))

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
            let r = Crew.shared.addMemory(ctx.agent.parentID ?? ctx.agent.id, note)
            if r.hasPrefix("Saved") { MemoryStore.shared.logFact(agent: ctx.agent, note) }
            return Outcome(content: r, isError: r.hasPrefix("Memory is full"), summary: "Remembered: \(note.prefix(50))")

        case "vault": return await runVault(input, ctx: ctx)
        case "send_message": return await runMessaging(input, ctx: ctx)
        case "dashboard", "notify", "reminders", "people", "self_improve", "heartbeat":
            if ctx.agent.id.hasPrefix("guest-") { return Outcome(content: "Not available here.", isError: true, summary: "Refused") }
            switch name {
            case "dashboard": return await runDashboard(input, ctx: ctx)
            case "reminders": return runRemindersAction(input, agent: ctx.agent)
            case "people": return await runPeople(input, ctx: ctx)
            case "self_improve": return runSelfImprove(input, ctx: ctx)
            case "heartbeat": return runHeartbeat(input, ctx: ctx)
            default:
                notify(title: input["title"] as? String ?? Brand.appName, body: input["body"] as? String ?? "", speak: input["speak"] as? Bool ?? false, from: ctx.agent)
                return Outcome(content: "Notified the user.", summary: "Notified · \(input["title"] as? String ?? "")")
            }

        case "memory":
            let (r, err, summary) = MemoryTool.run(input, agent: ctx.agent)
            return Outcome(content: r, isError: err, summary: summary)

        case "load_skill":
            let n = input["name"] as? String ?? ""
            if let s = Extensions.shared.loadSkill(n) { return Outcome(content: s, summary: "Loaded skill · \(n)") }
            return Outcome(content: "No skill named '\(n)'. Available: \(Extensions.shared.skills.map(\.name).joined(separator: ", "))", isError: true, summary: "Skill not found")

        default:
            if name == "extensions" { return await runCatalog(input, ctx: ctx) }
            if name == "search_chats" {
                let store = ConversationStore.shared
                let aid = (input["agent"] as? String).flatMap { Crew.shared.agent(named: $0)?.id }
                let since = (input["days"] as? Int).map { Date().addingTimeInterval(-Double($0) * 86400) }
                let hits = store.searchWithSnippets(input["query"] as? String ?? "", agentID: aid, since: since)
                let text = hits.map { m, s in
                    "• \(m.id) · \(m.title) · \(Crew.shared.agents.first { $0.id == m.agentID }?.name ?? m.agentID) · \(m.updated.formatted(date: .abbreviated, time: .shortened))\(m.origin.isEmpty ? "" : " · \(m.origin)")\n" + s.map { "    \($0)" }.joined(separator: "\n")
                }.joined(separator: "\n")
                return Outcome(content: text.isEmpty ? "No matching chats." : text, summary: "Searched chats · \(hits.count) found")
            }
            if name == "read_chat" {
                let store = ConversationStore.shared
                guard let m = store.find(input["id"] as? String ?? ""), let f = store.load(m.id, agentID: m.agentID) else {
                    return Outcome(content: "No chat with that id.", isError: true, summary: "Chat not found")
                }
                let full = f.transcript.map { "[\($0.role == .user ? "user" : "agent")] \($0.text)" }.joined(separator: "\n\n")
                let limit = input["max_chars"] as? Int ?? 20_000
                return Outcome(content: "\(m.title) (\(m.created.formatted(date: .abbreviated, time: .shortened)))\n\n" + String(full.suffix(limit)),
                               summary: "Read chat · \(m.title.prefix(50))")
            }
            if name == "usage" {
                let s = Spend.shared
                var lines = [String(format: "Today $%.2f%@ · month $%.2f%@ · projected $%.2f", s.today, s.dailyBudget > 0 ? String(format: " (daily budget $%.2f)", s.dailyBudget) : "",
                                    s.thisMonth, s.monthlyBudget > 0 ? String(format: " (budget $%.2f)", s.monthlyBudget) : "", s.projectedMonth)]
                for a in Crew.shared.agents { let c = s.month(agent: a.id).cost; if c > 0 || a.budgetUSD != nil { lines.append(String(format: "- %@: $%.2f", a.name, c) + (a.budgetUSD.map { String(format: " of $%.2f", $0) } ?? "")) } }
                for (m, c) in s.monthByModel.sorted(by: { $0.value > $1.value }) { lines.append(String(format: "- %@: $%.2f", m, c)) }
                return Outcome(content: lines.joined(separator: "\n"), summary: String(format: "Spend · $%.2f this month", s.thisMonth))
            }
            if name == "set_avatar" { return runSetAvatar(input, ctx: ctx) }
            if let r = await runBackground(name, input, ctx: ctx) { return r }
            if let r = await GroupChats.shared.run(name, input, ctx: ctx) { return r }
            if let r = runAutomation(name, input, ctx: ctx) { return r }
            if let r = await runBrowser(name, input) { return r }
            if name == MCPHub.lookup { return runFindConnectorTools(input, ctx: ctx) }
            if name.hasPrefix("mcp__") {
                guard let (client, t) = MCPHub.shared.resolve(name) else {
                    return Outcome(content: "MCP tool \(name) is not available (server not connected).", isError: true, summary: "MCP unavailable")
                }
                let args = input.filter { !$0.key.hasPrefix("_") }
                let alreadyApproved = input["_approved"] as? Bool == true
                // The service itself may pause the call for a confirmation (e.g. sending mail to someone new).
                // If the user just approved this exact call in SquadDive, that approval answers it; otherwise they're asked.
                let onInput: MCPClient.InputHandler = { [weak session = ctx.session] message, choices in
                    let allow = choices.first { $0.value == "ALLOW_ONCE" }?.value
                        ?? choices.first { !$0.value.uppercased().contains("DENY") && !$0.value.uppercased().contains("ALWAYS") }?.value
                    let deny = choices.first { $0.value.uppercased().contains("DENY") }?.value
                    guard let allow else { return nil }
                    if alreadyApproved { return allow }
                    guard let session else { return deny }
                    let ok = await session.askApproval(Approval(title: "\(client.config.name) asks you to confirm",
                                                                detail: "\(client.config.name) › \(t.name)", preview: message))
                    session.audit("approval", title: (ok ? "Approved: " : "Declined: ") + "\(client.config.name) confirmation", tool: name, input: message, ok: ok)
                    return ok ? allow : deny
                }
                do {
                    let r = try await client.call(t.name, arguments: args, onInput: onInput)
                    return Outcome(content: r.blocks, isError: r.isError, summary: "\(client.config.name) › \(t.name)")
                } catch {
                    return Outcome(content: "MCP error: \(error.localizedDescription)", isError: true, summary: "\(client.config.name) › \(t.name) failed")
                }
            }
            if computerToolsetMembers.contains(name) || name == "press_keys" { return await runComputer(name, input) }
            if name == "act" { return await Act.run(input, ctx: ctx) }
            if name == "point_at" { return await Pointing.run(input, ctx: ctx) }
            if name == "squad" { return await SquadHands.shared.run(input, ctx: ctx) }
            if name == "crew" { return await CrewLink.shared.run(input, ctx: ctx) }
            return Outcome(content: "Unknown tool \(name)", isError: true, summary: "Unknown tool \(name)")
        }
    }
}

extension Tools {
    /// `show_ui`: switch SquadDive's window to a view and bring it forward.
    @MainActor static func showUI(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let view = (input["view"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        let c = ChatWindowController.shared
        if view == "hide" || view == "close" {
            c.close()
            return Outcome(content: "Put SquadDive's window away.", summary: "Hid the window")
        }
        guard let place = Destination.named(view) else {
            return Outcome(content: "Unknown view “\(view)”. Use canvas, chat, dashboard, tasks, memory, people, agents, activity, files, settings, extensions, channels, vault, usage, access or hide.", isError: true, summary: "Unknown view")
        }
        let name = view == "canvas" ? "the canvas" : place.label
        guard BackgroundMode.mayInterrupt(ctx.session) else {
            let why = BackgroundMode.shared.isOn ? "Background mode is on" : "This is a background run"
            return Outcome(content: "\(why), so I didn't bring SquadDive forward. Tell the user it's ready under \(name).", summary: "Stayed in the background")
        }
        guard !Typing.shared.isNow else {
            return Outcome(content: "The user is typing in SquadDive, so I left their page as it is. Tell them it's ready under \(name).", summary: "Didn't interrupt")
        }
        if place.route == .chat, let who = input["agent"] as? String, let a = Crew.shared.agent(named: who) { c.agentID = a.id }
        if view == "canvas" { c.canvasVisible = true }
        c.go(place)
        return Outcome(content: "SquadDive is in front showing \(name).", summary: "Showing \(name)")
    }
}
