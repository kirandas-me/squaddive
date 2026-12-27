import AppKit

/// Agents outside the app (Claude Code, Codex, anything that speaks MCP or HTTP) using the squad and its hands: start a
/// task with an agent and follow it, look at the screen or an app, and act there. They come in through the local API
/// (`/api/agents`, `/api/tasks`, `/api/look`, `/api/act`), which `SquadDive --mcp` puts in front of MCP clients.
///
/// What they do takes the same path as the squad's own work: the user's trust mode, approvals, the guards, Activity,
/// and a cursor with their name. Approvals are the user's to give; nothing here answers one.
@MainActor
final class Outside {
    static let shared = Outside()

    /// Who is calling. Each running copy of an outside agent has its own windows in hand and its own cursor.
    struct Caller: Equatable {
        let key: String
        let name: String
        let origin: String

        static func from(_ headers: [String: String]) -> Caller {
            let name = Outside.displayName(headers["x-squaddive-client"]?.removingPercentEncoding ?? "")
            let copy = (headers["x-squaddive-session"] ?? "").filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(40)
            return Caller(key: "\(name.lowercased())|\(copy)", name: name, origin: copy.isEmpty ? "API" : "MCP")
        }
    }

    /// "claude-code" → "Claude Code". The name shows on the cursor, in Activity and on approvals, so it stays one short line.
    nonisolated static func displayName(_ raw: String) -> String {
        let words = raw.split { $0.isWhitespace || $0.isNewline || "-_/".contains($0) }.map { w in
            w == w.lowercased() ? w.prefix(1).uppercased() + w.dropFirst() : String(w)
        }
        let name = String(words.joined(separator: " ").filter { !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }.prefix(32))
        return name.isEmpty ? "Outside agent" : name
    }

    // MARK: Tasks

    /// A task an outside agent handed to the squad. It keeps its session, so the result stays readable after the
    /// session has left the screen.
    @MainActor final class Job {
        let id = "t-" + UUID().uuidString.prefix(8).lowercased()
        let text: String
        let caller: Caller
        let session: AgentSession
        let started = Date()
        var ended: Date?
        var ok = false
        var stopped = false
        var result = ""
        init(text: String, caller: Caller, session: AgentSession) { self.text = text; self.caller = caller; self.session = session }

        var status: String {
            if ended != nil { return stopped ? "stopped" : ok ? "done" : "failed" }
            return session.phase == .awaitingApproval ? "waiting_for_user" : "working"
        }
    }

    private(set) var jobs: [Job] = []

    /// Starts a task in a session of its own, so an agent can have several going at once.
    func start(_ text: String, agent: AgentProfile, caller: Caller) -> Job {
        let job = Job(text: text, caller: caller, session: Crew.shared.subtaskSession(for: agent))
        jobs.append(job)
        if jobs.count > 100, let i = jobs.firstIndex(where: { $0.ended != nil }) { jobs.remove(at: i) }
        Task {
            job.result = await job.session.runAndWait(text, origin: caller.name)
            job.ok = job.session.phase == .done
            job.ended = Date()
        }
        return job
    }

    func stop(_ job: Job) {
        guard job.ended == nil else { return }
        job.stopped = true
        job.session.cancel()
    }

    static func describe(_ j: Job, full: Bool) -> [String: Any] {
        var o: [String: Any] = ["id": j.id, "agent": j.session.agent.name, "task": full ? j.text : String(j.text.prefix(160)), "status": j.status,
                                "started": ISO8601DateFormatter().string(from: j.started),
                                "seconds": Int((j.ended ?? Date()).timeIntervalSince(j.started))]
        if j.status == "waiting_for_user", let a = j.session.approval { o["waiting_for"] = a.title }
        guard full else { return o }
        let steps = j.session.steps.filter { $0.kind == .tool }
        o["steps"] = steps.suffix(12).map(\.title)
        o["step_count"] = steps.count
        if j.session.costUSD > 0 { o["cost_usd"] = (j.session.costUSD * 10_000).rounded() / 10_000 }
        if j.ended != nil { o["result"] = j.result }
        return o
    }

    // MARK: Hands

    @MainActor private final class Client {
        let session: AgentSession
        var last: Task<Void, Never>?
        var used = Date()
        /// Whether a run is open: it was started and neither side has ended it.
        var open = false
        /// When the user stopped it. It's told so for a while, instead of starting over.
        var stopped: Date?
        init(_ s: AgentSession) { session = s }
    }

    private var clients: [String: Client] = [:]
    private var janitor: Timer?

    private func client(_ c: Caller) -> Client {
        if let e = clients[c.key] { Crew.shared.rejoin(e.session); return e }
        let palette = ["#F5C542", "#FF6B9A", "#5CDBFF", "#8BD450", "#FF8A5C", "#A78BFA"]
        let slot = c.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % palette.count
        let profile = AgentProfile(id: AgentProfile.outsidePrefix + c.name.lowercased().replacingOccurrences(of: " ", with: "-"), name: c.name,
                                   color: palette[slot], icon: "arrow.down.left.circle.fill", role: "An agent outside \(Brand.appName)")
        let e = Client(Crew.shared.subtaskSession(for: profile))
        clients[c.key] = e
        return e
    }

    /// Runs one `act` call for an outside agent. Its calls run in the order they came; different agents run side by side.
    func act(_ input: [String: Any], caller: Caller) async -> (text: String, image: String?, ok: Bool) {
        let c = client(caller)
        c.used = Date()
        if janitor == nil {
            janitor = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Task { @MainActor in Outside.shared.tidy() } }
        }
        let before = c.last
        var out: (String, String?, Bool) = ("", nil, false)
        let mine = Task { @MainActor in
            await before?.value
            @MainActor func stoppedByUser() -> Bool {
                if c.open, !c.session.isBusy { c.stopped = Date(); c.open = false }
                return c.stopped.map { Date().timeIntervalSince($0) < 60 } ?? false
            }
            if stoppedByUser() { out = (Self.stoppedText, nil, false); return }
            Crew.shared.rejoin(c.session)
            c.open = true
            let r = await c.session.actOutside(input, title: "Working through \(caller.origin)", origin: caller.origin)
            c.used = Date()
            out = stoppedByUser() ? (Self.stoppedText, nil, false) : Self.reply(r)
        }
        c.last = mine
        await mine.value
        return out
    }

    private static let stoppedText = "The user stopped you. Don't act again unless they ask you to."

    /// The text and picture of a tool result.
    static func reply(_ r: [String: Any]) -> (String, String?, Bool) {
        let ok = r["is_error"] as? Bool != true
        guard let blocks = r["content"] as? [[String: Any]] else { return (r["content"] as? String ?? "", nil, ok) }
        let image = blocks.lazy.compactMap { ($0["source"] as? [String: Any])?["data"] as? String }.first
        return (blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"), image, ok)
    }

    /// A picture of the screen or of an app's window, with the elements `act` can be pointed at by name.
    func look(app: String?, window: String?, caller: Caller) async -> (text: String, image: String?, ok: Bool) {
        var input: [String: Any] = ["app": app ?? "screen", "steps": [Any]()]
        if let window { input["window"] = window }
        var r = await act(input, caller: caller)
        guard r.ok, let s = clients[caller.key]?.session else { return r }
        let list = Hand.$current.withValue(s.hand) { Self.elements(app: app, picture: r.image) }
        if !list.isEmpty { r.text += "\n\n" + Vault.shared.redact(list) }
        return r
    }

    private static func elements(app: String?, picture: String?) -> String {
        let run = Act.makeRun(appName: app)
        guard let pid = run?.pid ?? Act.frontPID() else { return "" }
        let held = HeldWindows.get(pid)
        let window = run?.background == true ? held?.id : AppWindows.focused(pid: pid)
        let map: (origin: CGPoint, scale: CGFloat)? = run?.background == true ? held?.picture.map { ($0.origin, $0.scale) } : (Screen.lastOrigin, Screen.lastScale)
        let size = picture.flatMap { Data(base64Encoded: $0) }.flatMap { NSBitmapImageRep(data: $0) }.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        let all = ElementFinder.candidates(pid: pid, window: window)
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "the app"
        let lines = elementLines(all.map { ($0.role, $0.label, $0.frame) }, origin: size == nil ? nil : map?.origin, scale: map?.scale ?? 1, size: size ?? .zero)
        guard !lines.isEmpty else { return "" }
        return "Elements\(run?.background == true ? "" : " of \(name), the front app"), each with its centre in the picture:\n" + lines.joined(separator: "\n")
    }

    /// One line per element inside the picture, top to bottom. Without a picture there are no positions to give, only names.
    nonisolated static func elementLines(_ all: [(role: String, label: String, frame: CGRect)], origin: CGPoint?, scale: CGFloat, size: CGSize, limit: Int = 150) -> [String] {
        var seen: Set<String> = []
        let rows = all.sorted { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }.compactMap { e -> String? in
            let role = e.role.replacingOccurrences(of: "AX", with: "").replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
            let label = e.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var line = role + (label.isEmpty ? "" : " “\(label.count > 80 ? label.prefix(79) + "…" : label)”")
            if let origin {
                let x = Int(((e.frame.midX - origin.x) * scale).rounded()), y = Int(((e.frame.midY - origin.y) * scale).rounded())
                guard !e.frame.isEmpty, x >= 0, y >= 0, x < Int(size.width), y < Int(size.height) else { return nil }
                line += " [\(x), \(y)]"
            }
            return seen.insert(line).inserted ? line : nil
        }
        return rows.count > limit ? Array(rows.prefix(limit)) + ["and \(rows.count - limit) more"] : rows
    }

    /// The outside agent has finished, gone away or taken its call back: its run ends and its cursor leaves.
    func finish(_ caller: Caller, cancelled: Bool = false) {
        guard let c = clients[caller.key] else { return }
        c.open = false
        if cancelled || c.session.phase == .acting || c.session.phase == .awaitingApproval { c.session.cancel() } else { c.session.endOutside() }
    }

    /// Ends runs that have gone quiet, and forgets agents that haven't been back for an hour.
    private func tidy() {
        for (key, c) in clients {
            let quiet = Date().timeIntervalSince(c.used)
            if quiet > 45, c.session.phase == .thinking { c.open = false; c.session.endOutside() }
            guard quiet > 3600, !c.session.isBusy else { continue }
            HeldWindows.letGo(hand: c.session.hand.key)
            clients[key] = nil
        }
        if clients.isEmpty { janitor?.invalidate(); janitor = nil }
    }

    // MARK: HTTP

    static let endpoints = ["GET /api/agents", "GET/POST /api/tasks", "GET /api/tasks/<id>", "POST /api/tasks/<id>/stop", "POST /api/look", "POST /api/act"]

    /// The part of the local API for outside agents; nil when the path isn't one of these. The token was checked before.
    func api(_ parts: [String], method: String, body: [String: Any], headers: [String: String], query: [String: String]) async -> HTTPServer.Response? {
        let caller = Caller.from(headers)
        func hands(_ r: (text: String, image: String?, ok: Bool)) -> HTTPServer.Response {
            var o: [String: Any] = ["ok": r.ok, "text": r.text]
            if let i = r.image { o["image"] = i; o["mimeType"] = "image/jpeg" }
            return .json(o)
        }
        switch (method, parts.first, parts.count) {
        case ("GET", "agents", 1):
            return .json(["agents": Crew.shared.agents.map { a in
                ["id": a.id, "name": a.name, "role": a.role, "lead": a.isChief,
                 "working_on": Crew.shared.busySessions.filter { $0.agent.id == a.id }.map { String($0.lastCommand.prefix(120)) }] as [String: Any]
            }])
        case ("GET", "tasks", 1):
            return .json(["tasks": jobs.reversed().map { Self.describe($0, full: false) }])
        case ("POST", "tasks", 1):
            let text = (body["text"] as? String ?? body["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .json(["error": "text is required"], status: 400) }
            var agent = Crew.shared.chief
            if let q = body["agent"] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let a = Crew.shared.agent(named: q) else {
                    return .json(["error": "no agent named \(q)", "agents": Crew.shared.agents.map(\.name)], status: 404)
                }
                agent = a
            }
            return .json(Self.describe(start(text, agent: agent, caller: caller), full: false), status: 201)
        case ("GET", "tasks", 2):
            guard let j = jobs.first(where: { $0.id == parts[1] }) else { return .json(["error": "no task \(parts[1])"], status: 404) }
            // Returns early when the task ends or needs the user, so a caller can wait instead of asking again and again.
            let until = Date().addingTimeInterval(min(max(Double(query["wait"] ?? "") ?? 0, 0), 120))
            while j.status == "working", Date() < until, !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
            return .json(Self.describe(j, full: true))
        case ("POST", "tasks", 3) where parts[2] == "stop", ("DELETE", "tasks", 2):
            guard let j = jobs.first(where: { $0.id == parts[1] }) else { return .json(["error": "no task \(parts[1])"], status: 404) }
            stop(j)
            for _ in 0..<20 where j.ended == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            return .json(Self.describe(j, full: true))
        case ("POST", "look", 1):
            return hands(await look(app: Act.appName(body["app"]), window: body["window"] as? String, caller: caller))
        case ("POST", "act", 1):
            guard let steps = body["steps"] as? [[String: Any]], !steps.isEmpty else { return .json(["error": "steps are required"], status: 400) }
            // Only what the tool takes: names starting with _ are for the app's own use.
            return hands(await act(body.filter { ["app", "window", "steps", "look"].contains($0.key) }, caller: caller))
        case ("POST", "act", 2) where parts[1] == "stop":
            finish(caller, cancelled: body["cancelled"] as? Bool ?? false); return .json(["ok": true])
        default: return nil
        }
    }
}

extension AgentProfile {
    static let outsidePrefix = "outside-"
    /// An agent that isn't part of the squad and drives the Mac through the local API.
    var isOutside: Bool { id.hasPrefix(Self.outsidePrefix) }
}
