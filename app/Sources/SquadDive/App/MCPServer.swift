import Foundation

/// `SquadDive --mcp`: a stdio MCP server so any agent (Claude Code, Codex, Claude Desktop, other tools) can program the
/// dashboard, set reminders and notify the user. It forwards to the running SquadDive app's local API
/// (http://127.0.0.1:<port>/api, token from ~/.squaddive/dashboard.json).
///
///     claude mcp add squaddive -- /Applications/SquadDive.app/Contents/MacOS/SquadDive --mcp
enum MCPServer {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let msg = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            guard id != nil else { continue }   // notifications need no reply
            switch method {
            case "initialize":
                reply(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                           "capabilities": ["tools": [:] as [String: Any]],
                           "serverInfo": ["name": "squaddive", "version": "1.0"],
                           "instructions": "Program the user's SquadDive dashboard (widgets that refresh themselves), set reminders/alarms and send notifications on their Mac. Requires the SquadDive app to be running."])
            case "ping": reply(id, [:])
            case "tools/list": reply(id, ["tools": tools])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let (text, isError) = call(name, args)
                reply(id, ["content": [["type": "text", "text": text]], "isError": isError])
            default:
                write(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found: \(method)"]])
            }
        }
        exit(0)
    }

    private static func reply(_ id: Any?, _ result: [String: Any]) { write(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]) }

    private static func write(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        FileHandle.standardOutput.write(d + Data("\n".utf8))
    }

    private static let widgetProps: [String: Any] = [
        "title": ["type": "string"], "kind": ["type": "string", "description": "notes, markdown, list, events, checklist, metric, chart, kv, counter, progress, countdown, image, html, weather, activity, reminders, people (GET kinds for data shapes)"],
        "size": ["type": "string", "enum": ["s", "m", "l", "wide", "full"]], "icon": ["type": "string"], "accent": ["type": "string"],
        "data": ["type": "object"], "recipe": ["type": "string"], "prompt": ["type": "string"],
        "source": ["type": "object", "description": "{type: agent|script|url|mcp|push, prompt, script, url, path, tool, args, every (seconds)}"],
        "actions": ["type": "array", "items": ["type": "object"]],
    ]

    static var tools: [[String: Any]] {
        func t(_ name: String, _ desc: String, _ props: [String: Any], _ req: [String] = []) -> [String: Any] {
            ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": req]]
        }
        return [
            t("dashboard_list", "List the widgets on the user's SquadDive dashboard with ids, kinds and data.", [:]),
            t("dashboard_kinds", "Widget kinds with their data shapes, and ready-made recipes.", [:]),
            t("dashboard_add", "Add a widget to the dashboard. Give a source to keep it fresh automatically.", widgetProps),
            t("dashboard_update", "Change a widget (any field; data merges).", widgetProps.merging(["id": ["type": "string"]]) { $1 }, ["id"]),
            t("dashboard_set_data", "Replace a widget's data (push updates).", ["id": ["type": "string"], "data": ["type": "object"]], ["id", "data"]),
            t("dashboard_refresh", "Refresh a widget from its source now.", ["id": ["type": "string"]], ["id"]),
            t("dashboard_remove", "Remove a widget.", ["id": ["type": "string"]], ["id"]),
            t("reminder_add", "Set a reminder or alarm on the user's Mac.", [
                "title": ["type": "string"], "at": ["type": "string", "description": "ISO 8601, \"09:30\", \"tomorrow 9am\", \"in 20m\""],
                "kind": ["type": "string", "enum": ["reminder", "alarm"]], "repeat": ["type": "string"], "note": ["type": "string"],
                "window": ["type": "array", "items": ["type": "integer"]], "prompt": ["type": "string"]], ["title"]),
            t("reminders_list", "List upcoming reminders and alarms.", [:]),
            t("notify", "Show a notification on the user's Mac.", ["title": ["type": "string"], "body": ["type": "string"], "speak": ["type": "boolean"]], ["title", "body"]),
        ]
    }

    private static func call(_ name: String, _ a: [String: Any]) -> (String, Bool) {
        let id = (a["id"] as? String ?? "").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        switch name {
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
        default: return ("Unknown tool \(name)", true)
        }
    }

    private static func http(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> (String, Bool) {
        let dir = Brand.dataDir
        let dash = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("dashboard.json")))) as? [String: Any]
        let gw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("gateway.json")))) as? [String: Any]
        guard let token = dash?["token"] as? String else { return ("SquadDive hasn't been set up yet — open the SquadDive app first.", true) }
        let port = gw?["port"] as? Int ?? 8765
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/\(path)") else { return ("Bad path.", true) }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let sem = DispatchSemaphore(value: 0)
        var out = ("", true)
        URLSession.shared.dataTask(with: req) { d, resp, err in
            if let err { out = ("Couldn't reach the SquadDive app (is it running?): \(err.localizedDescription)", true) }
            else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                out = (String(decoding: d ?? Data(), as: UTF8.self), code >= 400)
            }
            sem.signal()
        }.resume()
        sem.wait()
        return out
    }
}
