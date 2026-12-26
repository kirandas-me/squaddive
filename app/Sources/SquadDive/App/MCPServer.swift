import Foundation

/// `SquadDive --mcp`: a stdio MCP server so any agent (Claude Code, Codex, Claude Desktop, other tools) can hand tasks to
/// the squad, look at the screen and act on it, program the dashboard, set reminders and notify the user. It forwards to
/// the running SquadDive app's local API (http://127.0.0.1:<port>/api, token from ~/.squaddive/dashboard.json).
///
///     claude mcp add squaddive -- /Applications/SquadDive.app/Contents/MacOS/SquadDive --mcp
enum MCPServer {
    /// What a tool call answers with: text, and sometimes a picture.
    struct Answer {
        var text: String
        var image: (data: String, type: String)?
        var isError = false

        var result: [String: Any] {
            var content: [[String: Any]] = text.isEmpty && image != nil ? [] : [["type": "text", "text": text]]
            if let image { content.append(["type": "image", "data": image.data, "mimeType": image.type]) }
            return ["content": content, "isError": isError]
        }
    }

    enum Incoming {
        case answer([String: Any])
        case call(id: Any, name: String, args: [String: Any])
        case cancelled(String)
        case nothing
    }

    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let instructions = """
        SquadDive is an app on the user's Mac with a squad of agents and hands of its own. Hand a task to one of its agents with task_start and \
        follow it with task_status; several can run at once. Or use the hands yourself: look shows the screen or one app's window with the names \
        of what is in it, act clicks and types there. With an app named, both work in its window in the background while the user keeps their \
        own pointer, keyboard and front app. Everything follows the user's own settings: an action they want to approve waits for them, they can \
        stop you at any time, and all of it is listed in SquadDive's Activity. You can also program their dashboard, set reminders and send \
        notifications. The SquadDive app has to be running.
        """

    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let act = MainActor.assumeIsolated { Act.definition["input_schema"] as? [String: Any] ?? [:] }
        // Steps on the Mac stay in order, and so do the quick calls; waiting for a task holds up neither.
        let hands = DispatchQueue(label: "squaddive.mcp.hands"), quick = DispatchQueue(label: "squaddive.mcp.quick"), waiting = DispatchQueue.global()
        let running = DispatchGroup()
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            switch receive(line, act: act) {
            case .answer(let o): write(o)
            case .nothing: break
            case .cancelled(let id): if calls.cancel(id) { _ = http("POST", "act/stop", ["cancelled": true]) }
            case .call(let id, let name, let args):
                let queue = name == "act" || name == "look" ? hands : name.hasPrefix("task_") ? waiting : quick
                queue.async(group: running) {
                    guard queue !== hands || calls.begin("\(id)") else { return }
                    let answer = call(name, args)
                    if queue === hands { calls.end() }
                    write(["jsonrpc": "2.0", "id": id, "result": answer.result])
                }
            }
        }
        // No more requests: finish the ones that came in, unless nobody is left to read the answers.
        while running.wait(timeout: .now() + 1) == .timedOut {
            var out = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
            if poll(&out, 1, 0) > 0, out.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { break }
        }
        if calls.used { _ = http("POST", "act/stop") }
        exit(0)
    }

    /// Reads one line of the protocol. Answers what needs no app; a tool call is for the caller to carry out.
    static func receive(_ line: String, act: [String: Any] = [:]) -> Incoming {
        func error(_ id: Any?, _ code: Int, _ message: String) -> Incoming {
            .answer(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message] as [String: Any]])
        }
        guard let any = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else { return error(nil, -32700, "Parse error") }
        guard let msg = any as? [String: Any], let method = msg["method"] as? String else {
            // A reply to something we never asked, or not a message at all.
            return (any as? [String: Any])?["id"] != nil ? .nothing : error(nil, -32600, "Invalid request")
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        guard let id = msg["id"], !(id is NSNull) else {   // notifications need no reply
            return method == "notifications/cancelled" ? params["requestId"].map { .cancelled("\($0)") } ?? .nothing : .nothing
        }
        func answer(_ result: [String: Any]) -> Incoming { .answer(["jsonrpc": "2.0", "id": id, "result": result]) }
        switch method {
        case "initialize":
            let info = params["clientInfo"] as? [String: Any]
            clientName = (info?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? info?["name"] as? String ?? ""
            let asked = params["protocolVersion"] as? String ?? ""
            return answer(["protocolVersion": versions.contains(asked) ? asked : versions[0],
                           "capabilities": ["tools": [:] as [String: Any]],
                           "serverInfo": ["name": "squaddive", "title": Brand.appName, "version": Brand.version],
                           "instructions": instructions])
        case "ping": return answer([:])
        case "tools/list": return answer(["tools": tools(act: act)])
        case "tools/call":
            guard let name = params["name"] as? String, tools(act: act).contains(where: { $0["name"] as? String == name }) else {
                return error(id, -32602, "Unknown tool: \(params["name"] as? String ?? "")")
            }
            return .call(id: id, name: name, args: params["arguments"] as? [String: Any] ?? [:])
        default: return error(id, -32601, "Method not found: \(method)")
        }
    }

    /// This running copy of the client, so two of them have a window in hand and a cursor each.
    private static let session = UUID().uuidString
    nonisolated(unsafe) private(set) static var clientName = ""
    private static let calls = HandCalls()
    private static let writing = NSLock()

    /// The `look` and `act` calls, one at a time, so that taking one back doesn't stop another.
    final class HandCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var current: String?
        private var dropped: Set<String> = []
        private(set) var used = false
        /// False when the call was taken back before its turn.
        func begin(_ id: String) -> Bool {
            lock.withLock {
                if dropped.remove(id) != nil { return false }
                current = id; used = true
                return true
            }
        }
        func end() { lock.withLock { current = nil } }
        /// Whether the call is the one being carried out; otherwise it's skipped when its turn comes.
        func cancel(_ id: String) -> Bool { lock.withLock { if current == id { return true }; dropped.insert(id); return false } }
    }

    private static func write(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        writing.withLock { FileHandle.standardOutput.write(d + Data("\n".utf8)) }
    }

    private static let widgetProps: [String: Any] = [
        "title": ["type": "string"], "kind": ["type": "string", "description": "notes, markdown, list, events, checklist, metric, chart, kv, counter, progress, countdown, image, html, weather, activity, reminders, people (GET kinds for data shapes)"],
        "size": ["type": "string", "enum": ["s", "m", "l", "wide", "full"]], "icon": ["type": "string"], "accent": ["type": "string"],
        "data": ["type": "object"], "recipe": ["type": "string"], "prompt": ["type": "string"],
        "source": ["type": "object", "description": "{type: agent|script|url|mcp|push, prompt, script, url, path, tool, args, every (seconds)}"],
        "actions": ["type": "array", "items": ["type": "object"]],
    ]

    /// `act` is the input schema of the agents' own `act` tool.
    static func tools(act: [String: Any]) -> [[String: Any]] {
        func t(_ name: String, _ desc: String, _ props: [String: Any], _ req: [String] = [], reads: Bool = false) -> [String: Any] {
            var o: [String: Any] = ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": req] as [String: Any]]
            if reads { o["annotations"] = ["readOnlyHint": true] }
            return o
        }
        let app: [String: Any] = ["type": "string", "description": "The app to look at (name or bundle id). Leave it out for the whole screen."]
        return [
            t("agents_list", "The user's squad: each agent's name, what they are good at, and what they are working on now.", [:], reads: true),
            t("task_start", "Hand a task to an agent of the squad. It starts right away and you get its id at once; the agent works on its own, with its own tools and memory, and several tasks can run at the same time. Give everything the agent needs to know, since it doesn't see your conversation.", [
                "text": ["type": "string", "description": "What to do, and what counts as done."],
                "agent": ["type": "string", "description": "Which agent, by name (see agents_list). Leave it out for the one who leads the squad."]], ["text"]),
            t("task_status", "How a task is going: working, waiting_for_user (an action needs the user's OK, which only they can give), done, failed or stopped, with its latest steps, and its result once it has ended. With wait it answers when the task ends or needs the user, or when the time is up.", [
                "id": ["type": "string"], "wait": ["type": "integer", "description": "Seconds to wait for the task (up to 120, default 0)."]], ["id"], reads: true),
            t("tasks_list", "The tasks handed over this way since the app started, newest first, with their status.", [:], reads: true),
            t("task_stop", "Stop a task.", ["id": ["type": "string"]], ["id"]),
            t("look", "See the user's screen, or one app's window even when other windows cover it: a picture, and the elements in it by name with their position, which act takes as targets. An app that isn't running is opened in the background.", [
                "app": app, "window": ["type": "string", "description": "Which of the app's windows, by its title or part of it."]], reads: true),
            ["name": "act", "description": Self.actDescription, "inputSchema": act],
            t("dashboard_list", "List the widgets on the user's SquadDive dashboard with ids, kinds and data.", [:], reads: true),
            t("dashboard_kinds", "Widget kinds with their data shapes, and ready-made recipes.", [:], reads: true),
            t("dashboard_add", "Add a widget to the dashboard. Give a source to keep it fresh automatically.", widgetProps),
            t("dashboard_update", "Change a widget (any field; data merges).", widgetProps.merging(["id": ["type": "string"]]) { $1 }, ["id"]),
            t("dashboard_set_data", "Replace a widget's data (push updates).", ["id": ["type": "string"], "data": ["type": "object"]], ["id", "data"]),
            t("dashboard_refresh", "Refresh a widget from its source now.", ["id": ["type": "string"]], ["id"]),
            t("dashboard_remove", "Remove a widget.", ["id": ["type": "string"]], ["id"]),
            t("reminder_add", "Set a reminder or alarm on the user's Mac.", [
                "title": ["type": "string"], "at": ["type": "string", "description": "ISO 8601, \"09:30\", \"tomorrow 9am\", \"in 20m\""],
                "kind": ["type": "string", "enum": ["reminder", "alarm"]], "repeat": ["type": "string"], "note": ["type": "string"],
                "window": ["type": "array", "items": ["type": "integer"]], "prompt": ["type": "string"]], ["title"]),
            t("reminders_list", "List upcoming reminders and alarms.", [:], reads: true),
            t("notify", "Show a notification on the user's Mac.", ["title": ["type": "string"], "body": ["type": "string"], "speak": ["type": "boolean"]], ["title", "body"]),
        ]
    }

    private static let actDescription = "Carry out a sequence of mouse and keyboard steps on the user's Mac, in order, as one action. Put every step you already know into one call. Name an app to work inside it in the background: input goes to its window while the user keeps their own pointer, keyboard and front app; app \"screen\" acts on the screen as the user sees it. A target is either [x, y] pixels in the latest picture or a short description of the element, as look lists them. When the steps are done it returns a fresh picture (look: false skips it). You keep working in the window you first used until it closes or you name another with window. Every step checks that the window still shows what you last saw; if it doesn't, nothing more runs and you get a fresh picture to go on from."

    private static func call(_ name: String, _ a: [String: Any]) -> Answer {
        // Ids go into a path: nothing in them may lead to another one.
        let id = (a["id"] as? String ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) ?? ""
        switch name {
        case "agents_list": return http("GET", "agents")
        case "tasks_list": return http("GET", "tasks")
        case "task_start": return http("POST", "tasks", a)
        case "task_status": return http("GET", "tasks/\(id)?wait=\((a["wait"] as? NSNumber)?.intValue ?? 0)")
        case "task_stop": return http("POST", "tasks/\(id)/stop")
        case "look": return http("POST", "look", a)
        case "act": return http("POST", "act", a)
        case "dashboard_list": return http("GET", "widgets")
        case "dashboard_kinds": return http("GET", "kinds")
        case "dashboard_add": return http("POST", "widgets", a)
        case "dashboard_update": return http("PATCH", "widgets/\(id)", a)
        case "dashboard_set_data": return http("POST", "widgets/\(id)/data", ["data": a["data"] ?? [:]])
        case "dashboard_refresh": return http("POST", "widgets/\(id)/refresh")
        case "dashboard_remove": return http("DELETE", "widgets/\(id)")
        case "reminder_add": return http("POST", "reminders", a)
        case "reminders_list": return http("GET", "reminders")
        case "notify": return http("POST", "notify", a)
        default: return Answer(text: "Unknown tool \(name)", isError: true)
        }
    }

    private static func http(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> Answer {
        let dir = Brand.dataDir
        let dash = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("dashboard.json")))) as? [String: Any]
        let gw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("gateway.json")))) as? [String: Any]
        guard let token = dash?["token"] as? String else { return Answer(text: "SquadDive hasn't been set up yet. Open the SquadDive app first.", isError: true) }
        let port = gw?["port"] as? Int ?? 8765
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/\(path)") else { return Answer(text: "Bad path.", isError: true) }
        // Long enough for the user to come back and approve something.
        var req = URLRequest(url: url, timeoutInterval: 3600)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(clientName.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-SquadDive-Client")
        req.setValue(session, forHTTPHeaderField: "X-SquadDive-Session")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let sem = DispatchSemaphore(value: 0)
        var out = Answer(text: "", isError: true)
        URLSession.shared.dataTask(with: req) { d, resp, err in
            if let err { out.text = "Couldn't reach the SquadDive app (is it running?): \(err.localizedDescription)" }
            else { out = answer(d ?? Data(), status: (resp as? HTTPURLResponse)?.statusCode ?? 0) }
            sem.signal()
        }.resume()
        sem.wait()
        return out
    }

    /// The API's reply as an answer. `look` and `act` send their text and picture apart; everything else goes on as it is.
    static func answer(_ body: Data, status: Int) -> Answer {
        if status < 400, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let text = o["text"] as? String, let ok = o["ok"] as? Bool {
            return Answer(text: text, image: (o["image"] as? String).map { ($0, o["mimeType"] as? String ?? "image/jpeg") }, isError: !ok)
        }
        return Answer(text: String(decoding: body, as: UTF8.self), isError: status >= 400)
    }
}
