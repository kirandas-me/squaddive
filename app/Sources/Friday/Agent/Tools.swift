import AppKit

/// Tool schemas sent to the model, and their native implementations.
enum Tools {
    static let computerToolsetMembers: Set<String> = [
        "screenshot", "zoom", "left_click", "right_click", "middle_click", "double_click", "triple_click",
        "left_click_drag", "mouse_move", "left_mouse_down", "left_mouse_up", "cursor_position", "scroll",
        "type", "key", "hold_key", "wait",
    ]

    static func definitions(screenshots: Bool) -> [[String: Any]] {
        var defs: [[String: Any]] = [
            tool("run_shell",
                 "Run a zsh command (login shell, cwd = home). Fastest hand for files, search (mdfind = Spotlight), apps (open -a), Shortcuts (shortcuts run), system info, git, data processing with python3. Output capped at ~20k chars.",
                 ["command": ["type": "string"], "timeout_seconds": ["type": "integer", "description": "default 60, max 600"]],
                 required: ["command"]),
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
                 "Choose a menu-bar item by its title path, e.g. [\"File\",\"Export as PDF…\"] or [\"View\",\"Show Sidebar\"]. Exact and instant; on a miss the error lists the available items.",
                 ["app": ["type": "string", "description": "omit for the user's frontmost app"],
                  "path": ["type": "array", "items": ["type": "string"]]],
                 required: ["path"]),
            tool("open",
                 "Open or activate something: an app name (\"Notes\"), a URL (opens in the default browser), or a file/folder path. Optionally `with_app` to open it in a specific app. Brings it to the front.",
                 ["target": ["type": "string"], "with_app": ["type": "string"]],
                 required: ["target"]),
            tool("clipboard",
                 "Read or write the clipboard as text.",
                 ["action": ["type": "string", "enum": ["read", "write"]], "text": ["type": "string"]],
                 required: ["action"]),
        ]
        if screenshots {
            defs.append(["type": "computer_toolset_20260801", "configs": ["hold_key": ["enabled": false]]])
        } else {
            // Keep keyboard control even without vision: expose key/type through the toolset with vision members off.
            var configs: [String: Any] = [:]
            for m in computerToolsetMembers where m != "key" && m != "type" && m != "wait" { configs[m] = ["enabled": false] }
            defs.append(["type": "computer_toolset_20260801", "configs": configs])
        }
        return defs
    }

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], required: [String] = []) -> [String: Any] {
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
        case "left_click", "double_click", "triple_click", "right_click", "middle_click":
            if let c = input["coordinate"] as? [Double], c.count == 2 { i["_label"] = Policy.labelAt(Screen.toScreenPoint(c)) }
            else { i["_label"] = Policy.labelAt(Input.cursor) }
        default: break
        }
        return i
    }

    @MainActor
    static func run(_ name: String, _ input: [String: Any]) async -> Outcome {
        switch name {
        case "run_shell":
            let cmd = input["command"] as? String ?? ""
            let t = min(Double(input["timeout_seconds"] as? Int ?? 60), 600)
            let r = await Shell.run(cmd, timeout: t)
            let body = (r.timedOut ? "[timed out after \(Int(t))s]\n" : "") + "exit \(r.exitCode)\n" + r.output
            return Outcome(content: body, isError: r.exitCode != 0, summary: "$ \(cmd.prefix(70))  ·  \(r.ms) ms")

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
                // Launching is asynchronous: wait until the app is running and frontmost so the next step can use it.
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

        default:
            if computerToolsetMembers.contains(name) { return await runComputer(name, input) }
            return Outcome(content: "Unknown tool \(name)", isError: true, summary: "Unknown tool \(name)")
        }
    }

    @MainActor private static var launchedAppURL: URL?

    @MainActor
    private static func openTarget(_ target: String, withApp: String?) -> Outcome {
        let ws = NSWorkspace.shared
        let expanded = (target as NSString).expandingTildeInPath
        let appURL: URL? = withApp.flatMap { name in
            ws.urlForApplication(withBundleIdentifier: name) ?? findApp(named: name)
        }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true

        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") {
            if let appURL { ws.open([url], withApplicationAt: appURL, configuration: cfg) } else { ws.open(url) }
            return Outcome(content: "Opened \(target)", summary: "Open \(target.prefix(60))")
        }
        if FileManager.default.fileExists(atPath: expanded) {
            let f = URL(fileURLWithPath: expanded)
            if let appURL { ws.open([f], withApplicationAt: appURL, configuration: cfg) } else { ws.open(f) }
            return Outcome(content: "Opened \(expanded)", summary: "Open \((expanded as NSString).lastPathComponent)")
        }
        if let running = AX.app(named: target), running.bundleURL?.lastPathComponent.lowercased().contains(target.lowercased().replacingOccurrences(of: ".app", with: "")) ?? false || running.localizedName?.lowercased() == target.lowercased() {
            running.activate()
            return Outcome(content: "Activated \(running.localizedName ?? target)", summary: "Switch to \(running.localizedName ?? target)")
        }
        if let url = ws.urlForApplication(withBundleIdentifier: target) ?? findApp(named: target) {
            ws.openApplication(at: url, configuration: cfg)
            launchedAppURL = url
            return Outcome(content: "Launched \(url.deletingPathExtension().lastPathComponent)", summary: "Launch \(url.deletingPathExtension().lastPathComponent)")
        }
        return Outcome(content: "Error: couldn't find an app, file or URL named '\(target)'.", isError: true, summary: "Open \(target) failed")
    }

    private static func findApp(named name: String) -> URL? {
        let n = name.hasSuffix(".app") ? name : name + ".app"
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"] {
            let u = URL(fileURLWithPath: dir).appendingPathComponent(n)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        // Fall back to Spotlight for apps elsewhere or with differing display names.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["kMDItemContentType == 'com.apple.application-bundle' && kMDItemDisplayName == '\(name.replacingOccurrences(of: "'", with: ""))*'cd"]
        let pipe = Pipe(); task.standardOutput = pipe
        try? task.run(); task.waitUntilExit()
        let first = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first
        return first.map { URL(fileURLWithPath: String($0)) }
    }

    // MARK: Computer toolset (vision fallback + raw keyboard)

    @MainActor
    private static func runComputer(_ name: String, _ input: [String: Any]) async -> Outcome {
        func pt(_ key: String = "coordinate") -> CGPoint? {
            guard let c = input[key] as? [Double], c.count == 2 else {
                if let ci = input[key] as? [Int], ci.count == 2 { return Screen.toScreenPoint([Double(ci[0]), Double(ci[1])]) }
                return nil
            }
            return Screen.toScreenPoint(c)
        }
        let flags = Input.modifierFlags(input["text"] as? String)
        switch name {
        case "screenshot", "zoom":
            do {
                var region: CGRect? = nil
                if name == "zoom", let r = input["region"] as? [Double], r.count == 4 {
                    let a = Screen.toScreenPoint([r[0], r[1]]), b = Screen.toScreenPoint([r[2], r[3]])
                    region = CGRect(x: a.x - Screen.lastOrigin.x, y: a.y - Screen.lastOrigin.y, width: b.x - a.x, height: b.y - a.y)
                }
                let shot = try await Screen.capture(region: region)
                if name == "screenshot" { Screen.lastScale = shot.scale; Screen.lastOrigin = shot.origin }
                return Outcome(content: [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpegBase64]]],
                               summary: "\(name == "zoom" ? "Zoom" : "Look") · \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) · \(shot.ms) ms")
            } catch {
                return Outcome(content: "Error: screenshot failed — \(error.localizedDescription). Screen Recording permission may be missing.", isError: true, summary: "Screenshot failed")
            }
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let p = pt() ?? Input.cursor
            let button: CGMouseButton = name == "right_click" ? .right : name == "middle_click" ? .center : .left
            let count = name == "double_click" ? 2 : name == "triple_click" ? 3 : 1
            Input.click(at: p, button: button, count: count, flags: flags)
            return Outcome(content: "OK", summary: "\(name.replacingOccurrences(of: "_", with: " ")) \((input["_label"] as? String).map { "“\($0.prefix(30))”" } ?? "")")
        case "left_click_drag":
            guard let a = pt("start_coordinate"), let b = pt() else { return Outcome(content: "Error: need start_coordinate and coordinate", isError: true, summary: "Drag failed") }
            Input.drag(from: a, to: b, flags: flags)
            return Outcome(content: "OK", summary: "Drag")
        case "mouse_move":
            if let p = pt() { Input.move(to: p) }
            return Outcome(content: "OK", summary: "Move pointer")
        case "left_mouse_down", "left_mouse_up":
            Input.mouseButton(down: name == "left_mouse_down", at: Input.cursor)
            return Outcome(content: "OK", summary: name.replacingOccurrences(of: "_", with: " "))
        case "cursor_position":
            let c = Input.cursor
            let x = Int((c.x - Screen.lastOrigin.x) * Screen.lastScale), y = Int((c.y - Screen.lastOrigin.y) * Screen.lastScale)
            return Outcome(content: "X=\(x), Y=\(y)", summary: "Cursor position")
        case "scroll":
            Input.scroll(at: pt(), direction: input["scroll_direction"] as? String ?? "down", amount: input["scroll_amount"] as? Int ?? 3)
            return Outcome(content: "OK", summary: "Scroll \(input["scroll_direction"] as? String ?? "")")
        case "type":
            let text = input["text"] as? String ?? ""
            Input.type(text)
            return Outcome(content: "OK", summary: "Type “\(text.prefix(40))\(text.count > 40 ? "…" : "")”")
        case "key":
            let combo = input["text"] as? String ?? ""
            let ok = Input.press(combo: combo, repeatCount: input["repeat"] as? Int ?? 1)
            return Outcome(content: ok ? "OK" : "Error: unknown key '\(combo)'", isError: !ok, summary: "Key \(combo)")
        case "wait":
            let s = min(input["duration"] as? Double ?? Double(input["duration"] as? Int ?? 1), 30)
            try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
            return Outcome(content: "OK", summary: "Wait \(s)s")
        default:
            return Outcome(content: "Error: \(name) is not supported", isError: true, summary: name)
        }
    }
}
