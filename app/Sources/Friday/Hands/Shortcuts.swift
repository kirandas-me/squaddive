import AppKit
import UniformTypeIdentifiers

/// Apple Shortcuts in both directions.
/// Out: agents list and run the user's shortcuts (which reach HomeKit scenes and accessories, Focus modes, other devices
/// and any app that exposes Shortcuts actions), passing text or files in and getting the result back.
/// In: Shortcuts, Siri, automations and other apps reach Friday through `POST /api/ask` (two-way, returns the reply)
/// or a `friday://` link (fire and forget).
enum ShortcutsBridge {
    static let cli = "/usr/bin/shortcuts"
    static var outputDir: URL { Brand.dataDir.appendingPathComponent("shortcut-output", isDirectory: true) }

    struct Shortcut { let name: String; let id: String; let folder: String? }

    static func exec(_ args: [String], timeout: TimeInterval = 300) async -> (code: Int32, out: String, timedOut: Bool) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = args
                let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                var data = Data(); let lock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { h in let c = h.availableData; lock.lock(); if data.count < 1_000_000 { data.append(c) }; lock.unlock() }
                do { try p.run() } catch { cont.resume(returning: (-1, error.localizedDescription, false)); return }
                var timedOut = false
                let deadline = DispatchTime.now() + timeout
                let done = DispatchSemaphore(value: 0)
                p.terminationHandler = { _ in done.signal() }
                if done.wait(timeout: deadline) == .timedOut { timedOut = true; p.terminate(); _ = done.wait(timeout: .now() + 3) }
                pipe.fileHandleForReading.readabilityHandler = nil
                lock.lock(); data.append(pipe.fileHandleForReading.readDataToEndOfFile()); let out = String(decoding: data, as: UTF8.self); lock.unlock()
                cont.resume(returning: (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines), timedOut))
            }
        }
    }

    static func list() async -> [Shortcut] {
        var byID: [String: Shortcut] = [:]
        func parse(_ s: String, folder: String?) -> [Shortcut] {
            s.split(separator: "\n").compactMap { line in
                // "<name> (<UUID>)"
                guard let r = line.range(of: #" \(([0-9A-F-]{36})\)$"#, options: .regularExpression) else { return nil }
                let id = String(line[r]).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
                return Shortcut(name: String(line[..<r.lowerBound]), id: id, folder: folder)
            }
        }
        for s in parse(await exec(["list", "--show-identifiers"], timeout: 30).out, folder: nil) { byID[s.id] = s }
        let folders = await exec(["list", "--folders"], timeout: 30).out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        for f in folders {
            for s in parse(await exec(["list", "--folder-name", f, "--show-identifiers"], timeout: 30).out, folder: f) { byID[s.id] = s }
        }
        return byID.values.sorted { ($0.folder ?? "", $0.name) < ($1.folder ?? "", $1.name) }
    }

    /// Runs a shortcut with optional text and/or file input. Text output comes back as text; anything else is saved as a file.
    static func run(_ name: String, text: String?, files: [String], timeout: TimeInterval) async -> (ok: Bool, text: String, file: String?) {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("friday-sc-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var args = ["run", name]
        if let text, !text.isEmpty {
            let f = tmp.appendingPathComponent("input.txt")
            try? text.write(to: f, atomically: true, encoding: .utf8)
            args += ["--input-path", f.path]
        }
        for p in files { args += ["--input-path", (p as NSString).expandingTildeInPath] }
        let out = tmp.appendingPathComponent("output")
        args += ["--output-path", out.path]
        let r = await exec(args, timeout: timeout)
        if r.timedOut { return (false, "Timed out after \(Int(timeout)) s.", nil) }
        guard r.code == 0 else { return (false, r.out.isEmpty ? "The shortcut failed (exit \(r.code))." : r.out, nil) }
        guard let data = try? Data(contentsOf: out), !data.isEmpty else { return (true, r.out.isEmpty ? "Ran — no output." : r.out, nil) }
        if !data.contains(0), let s = String(data: data, encoding: .utf8) { return (true, s, nil) }
        // Binary result: keep it with a proper extension.
        let mime = await sniff(out.path)
        let ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? "bin"
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"
        let dest = outputDir.appendingPathComponent("\(name.replacingOccurrences(of: "/", with: "-")) \(f.string(from: Date())).\(ext)")
        try? FileManager.default.moveItem(at: out, to: dest)
        return (true, "Output (\(mime), \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))) saved to \(dest.path)", dest.path)
    }

    static func sniff(_ path: String) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/file"); p.arguments = ["-b", "--mime-type", path]
                let pipe = Pipe(); p.standardOutput = pipe
                try? p.run(); p.waitUntilExit()
                cont.resume(returning: String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    // MARK: Agent tool

    static var toolDefinition: [String: Any] {
        Tools.tool("shortcuts",
                   """
                   The user's Apple Shortcuts. A shortcut can reach anything Shortcuts can: HomeKit scenes and accessories, Focus, \
                   other devices, and the actions other apps expose. Actions: list (names, folders), run (by name or id; optional text \
                   input and/or file inputs; text output is returned, other output is saved as a file), open (show it in the Shortcuts \
                   editor), create (open the Shortcuts editor on a new shortcut). The user's shortcuts — and the actions their apps \
                   offer — are only known by listing; don't assume what exists.
                   Friday can also be triggered *from* Shortcuts, Siri or automations: action `connect` returns the endpoint, token and \
                   link to give the user.
                   """,
                   ["action": ["type": "string", "enum": ["list", "run", "open", "create", "connect"]],
                    "name": ["type": "string", "description": "shortcut name or identifier"],
                    "input": ["type": "string", "description": "text passed as the shortcut's input"],
                    "files": ["type": "array", "items": ["type": "string"], "description": "file paths passed as input"],
                    "timeout": ["type": "integer", "description": "seconds, default 300"]],
                   required: ["action"])
    }

    @MainActor
    static func runTool(_ input: [String: Any]) async -> Tools.Outcome {
        let action = input["action"] as? String ?? "list"
        let name = (input["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch action {
        case "list":
            let all = await list()
            if all.isEmpty { return .init(content: "No shortcuts yet. The user can make one in the Shortcuts app (action `create` opens it).", summary: "No shortcuts") }
            var lines: [String] = []
            for (folder, items) in Dictionary(grouping: all, by: { $0.folder ?? "" }).sorted(by: { $0.key < $1.key }) {
                lines.append(folder.isEmpty ? "Shortcuts:" : "\(folder):")
                lines += items.map { "  - \($0.name)  (\($0.id))" }
            }
            return .init(content: lines.joined(separator: "\n"), summary: "\(all.count) shortcuts")
        case "run":
            guard !name.isEmpty else { return .init(content: "Give the shortcut `name`.", isError: true, summary: "No name") }
            let t = (input["timeout"] as? NSNumber)?.doubleValue ?? 300
            let r = await run(name, text: input["input"] as? String, files: input["files"] as? [String] ?? [], timeout: max(5, min(t, 1800)))
            let text = r.text.count > 20_000 ? String(r.text.prefix(20_000)) + "\n… (truncated)" : r.text
            return .init(content: text, isError: !r.ok, summary: r.ok ? "Ran “\(name)”" : "“\(name)” failed")
        case "open":
            guard !name.isEmpty else { return .init(content: "Give the shortcut `name`.", isError: true, summary: "No name") }
            let r = await exec(["view", name], timeout: 20)
            return .init(content: r.code == 0 ? "Opened “\(name)” in Shortcuts." : r.out, isError: r.code != 0, summary: "Open “\(name)”")
        case "create":
            let ok = NSWorkspace.shared.open(URL(string: "shortcuts://create-shortcut")!)
            return .init(content: ok ? "Opened a new shortcut in the Shortcuts app." : "Couldn't open Shortcuts.", isError: !ok, summary: "New shortcut")
        case "connect":
            Gateway.shared.startServerIfNeeded()
            return .init(content: connectInstructions(), summary: "Shortcuts → Friday")
        default:
            return .init(content: "Unknown action \(action).", isError: true, summary: "Unknown")
        }
    }

    @MainActor
    static func connectInstructions() -> String {
        let port = Gateway.shared.port
        return """
        Two-way (gets the reply back): in Shortcuts use “Get Contents of URL”
          URL: http://127.0.0.1:\(port)/api/ask   Method: POST
          Header: Authorization = Bearer <API token from Friday Settings › Channels/Dashboard API>
          Request body (JSON): text = what to ask; optional agent = crew member name; optional wait = false to return at once
          The response JSON has `reply`.
        Fire and forget: “Open URLs” with friday://run?text=<url-encoded request>&token=<same token>
          (without a valid token Friday only pre-fills the command bar and waits for you to press Return).
        """
    }
}

// MARK: - Inbound: /api/ask and friday:// links

extension ShortcutsBridge {
    /// POST /api/ask {text, agent?, wait?} — runs the request and (by default) returns the reply.
    @MainActor
    static func ask(_ body: [String: Any]) async -> HTTPServer.Response {
        let text = (body["text"] as? String ?? body["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .json(["error": "text is required"], status: 400) }
        let agent = (body["agent"] as? String).flatMap { Crew.shared.agent(named: $0) } ?? Crew.shared.chief
        let s = Crew.shared.session(for: agent).isBusy ? Crew.shared.subtaskSession(for: agent) : Crew.shared.session(for: agent)
        if (body["wait"] as? Bool) == false {
            Task { _ = await s.runAndWait(text, origin: "Shortcuts") }
            return .json(["ok": true, "accepted": true], status: 202)
        }
        let reply = await s.runAndWait(text, origin: "Shortcuts")
        return .json(["ok": s.phase != .failed, "reply": reply, "agent": agent.name])
    }

    /// friday://run?text=…&token=…&agent=…  ·  friday://open  ·  friday://ask?text=… (pre-fills the command bar)
    @MainActor
    static func handle(url: URL, bar: CommandBarController?) {
        guard url.scheme?.lowercased() == "friday" else { return }
        let q = HTTPServer.parseQuery(url.query ?? "")
        let text = (q["text"] ?? q["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = q["agent"].flatMap { Crew.shared.agent(named: $0) }
        let verb = (url.host ?? "").lowercased()
        if verb == "run", !text.isEmpty, let t = q["token"], !Dashboard.shared.apiToken.isEmpty, Gateway.constantTimeEqual(t, Dashboard.shared.apiToken) {
            let a = agent ?? Crew.shared.chief
            if Crew.shared.session(for: a).isBusy {
                let s = Crew.shared.subtaskSession(for: a)
                Task { _ = await s.runAndWait(text, origin: "Shortcuts") }
            } else {
                Crew.shared.session(for: a).run(text, origin: "Shortcuts")
            }
            return
        }
        // No (valid) token: never act on a link alone — show it for the user to confirm.
        guard let bar else { return }
        bar.show(target: agent)
        bar.text = text
    }
}
