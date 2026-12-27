import AppKit
import Foundation
import UserNotifications

/// One tile on the dashboard. Agents (or the user, or anything with the API token) create and program these.
struct DashWidget: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var kind: String                 // see Dashboard.kinds
    var size: String = "m"           // s, m, l, wide, full
    var cols: Int? = nil             // free resize: width in grid columns (1–4), overrides size
    var rows: Int? = nil             // free resize: height in grid rows (1–4), overrides size
    var icon: String? = nil          // SF Symbol
    var accent: String? = nil        // hex colour
    var owner: String? = nil         // agent id that made it
    var data: String = "{}"          // JSON object, shape depends on kind
    var source: DashSource? = nil    // where fresh data comes from
    var actions: [DashAction]? = nil // buttons that run an agent prompt
    var created = Date()
    var updated = Date()
    var lastRefresh: Date? = nil
    var error: String? = nil
    /// When a refresh is blocked on something the user must do (sign in, allow access): the one-click fix.
    var fix: Offer? = nil

    /// When the widget's own items say something must be set up first (badge "Setup", "Sign in"…), that message.
    var setupNeeded: String? {
        guard let items = dataObject["items"] as? [[String: Any]] else { return nil }
        let keys = ["setup", "set up", "sign in", "sign-in", "connect", "blocked", "not connected", "needs access"]
        for i in items {
            let badge = ((i["badge"] as? String) ?? "").lowercased()
            guard keys.contains(where: { badge.contains($0) }) else { continue }
            let t = (i["title"] as? String) ?? ""
            let sub = (i["subtitle"] as? String) ?? (i["detail"] as? String) ?? ""
            return sub.isEmpty ? t : "\(t) — \(sub)"
        }
        return nil
    }

    var dataObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
    }
}

/// How a widget refreshes itself.
struct DashSource: Codable, Equatable {
    var type: String                 // agent, script, url, mcp, push
    var prompt: String? = nil        // agent: what to look up / compute
    var agent: String? = nil         // agent: who does it (default: owner or chief)
    var model: String? = nil         // agent: optional cheaper model
    var script: String? = nil        // script: zsh, prints JSON (or text)
    var url: String? = nil           // url: GET, JSON
    var path: String? = nil          // url/mcp: dot path into the JSON, e.g. "data.items"
    var tool: String? = nil          // mcp: full tool name mcp__server__tool
    var args: String? = nil          // mcp: JSON arguments
    var every: Int? = nil            // seconds between refreshes; an agent source without it only refreshes when asked
}

struct DashAction: Codable, Equatable, Hashable {
    var label: String
    var prompt: String
    var agent: String? = nil
}

extension DashWidget: Kept {
    static var blank: Self { .init(id: "", title: "", kind: "") }
    static var needs: [String] { ["id", "title", "kind"] }
}

/// The user's dashboard: empty by default; agents add widgets with the `dashboard` tool, the HTTP API
/// (`/api/widgets`), the `SquadDive --mcp` server, or webhooks. Stored in ~/.squaddive/dashboard.json.
@MainActor
final class Dashboard: ObservableObject {
    static let shared = Dashboard()

    @Published private(set) var widgets: [DashWidget] = []
    @Published private(set) var refreshing: Set<String> = []
    @Published private(set) var apiToken = ""

    private var timer: Timer?
    private var file: URL { Brand.dataDir.appendingPathComponent("dashboard.json") }
    private struct Stored: Codable { var widgets: [DashWidget]; var token: String }

    static let kinds: [String: String] = [
        "notes": #"{"text": "free text the user can edit"}"#,
        "markdown": #"{"text": "Markdown"}"#,
        "list": #"{"items": [{"title", "subtitle"?, "detail"?, "time"? (ISO 8601), "icon"? (SF Symbol), "badge"?, "url"?, "image"? (URL)}]}"#,
        "events": #"{"items": [{"title", "start" (ISO 8601), "end"?, "location"?, "note"?, "badge"?, "url"?}]} — calendar, meetings, flights, hotels, trips"#,
        "checklist": #"{"items": [{"text", "done": bool}]} — todos; the user ticks items"#,
        "metric": #"{"value", "label"?, "unit"?, "delta"? (e.g. "-12%"), "note"?, "trend"? [numbers, oldest first], "style"? "line"|"bar", "labels"? [one per trend number], "marks"? ["ok"|"slow"|"bad"|"none", one per run, shown instead of a trend]}"#,
        "chart": #"{"series": [numbers], "labels"? [strings], "style": "line"|"bar", "unit"?}"#,
        "kv": #"{"rows": [{"key", "value"}]}"#,
        "counter": #"{"value": n, "goal"?: n, "unit"?: "glasses", "label"?, "reset": "daily"|"never"} — the user taps + / −"#,
        "progress": #"{"value": 0…1, "label"?}"#,
        "countdown": #"{"target": ISO 8601, "label"?}"#,
        "image": #"{"url" or "path", "caption"?}"#,
        "html": #"{"html": "a self-contained page (inline CSS/JS/SVG) — anything custom"}"#,
        "weather": #"{"location": "City"} — built in, fetches itself"#,
        "activity": "{} — built in: the crew's recent activity",
        "reminders": "{} — built in: upcoming reminders and alarms",
        "people": "{} — built in: people the user told you about",
    ]

    struct Recipe { let id, title, kind, icon, size: String; let prompt: String; let every: Int; var data: String = "{}"; var extra: String = "" }

    /// Ready-made programmable widgets. The prompt is a starting point; agents and the user can rewrite it.
    static let recipes: [Recipe] = [
        Recipe(id: "meetings", title: "Upcoming meetings", kind: "events", icon: "calendar", size: "l",
               prompt: "List my meetings for the next 36 hours from my connected calendar. For each: title, start, end, location/link. In `note`, write a short prep: who the attendees are (check people and the knowledge graph), what we last discussed, what to bring or decide. Save fuller prep docs under \(Brand.dataPath)/prep/ and link them in `url`.",
               every: 1800),
        Recipe(id: "meeting-notes", title: "Meeting notes", kind: "list", icon: "note.text", size: "m",
               prompt: "Show my 6 most recent meeting notes (Apple Notes, Notion or files — whatever I use; check memory) with a one-line summary in `subtitle`, the date in `time` and a link in `url`.",
               every: 7200),
        Recipe(id: "flights", title: "Upcoming flights", kind: "events", icon: "airplane", size: "m",
               prompt: "Find my upcoming flights in the next 60 days (my connected calendar and email). For each: `title` like \"BLR → SFO · AI 175\", `start` departure time, `end` arrival, `location` terminal/gate if known, `note` booking reference and seat, `badge` live status on the day of travel. Empty items if none.",
               every: 10800),
        Recipe(id: "fare-tracker", title: "Fare tracker", kind: "metric", icon: "chart.line.downtrend.xyaxis", size: "m",
               prompt: "Track the cheapest fare for ROUTE on DATES (economy, 1 adult). Search Google Flights or similar in the browser. Put the lowest price in `value` with `unit` (currency), the airline + times in `note`, and append it to `trend` (keep the last 30 points from the current data). If it dropped more than 10% since the last check, also `notify` me.",
               every: 21600, extra: "Replace ROUTE and DATES."),
        Recipe(id: "hotels", title: "Trip hotels", kind: "list", icon: "bed.double", size: "l",
               prompt: "For each upcoming trip (flights, calendar, emails): check whether a hotel is booked. If booked, an item with hotel name, dates in `subtitle`, address + confirmation in `detail`, badge \"booked\". If not booked, 3 options near where I'll be (price/night, rating, link in `url`), badge \"not booked\". Empty items if no trips.",
               every: 21600),
        Recipe(id: "water", title: "Water", kind: "counter", icon: "drop.fill", size: "s",
               prompt: "", every: 0, data: #"{"value": 0, "goal": 8, "unit": "glasses", "label": "today", "reset": "daily"}"#,
               extra: "Also adds an hourly water reminder (9:00–21:00)."),
        Recipe(id: "food", title: "Food ideas", kind: "list", icon: "fork.knife", size: "m",
               prompt: "Suggest 4 food orders for my next meal, tailored to my taste and diet (check memory and the knowledge graph for preferences and past orders), from places open now that deliver to me. Each: dish in `title`, restaurant + price + ETA in `subtitle`, why I'd like it in `detail`, order link in `url`.",
               every: 10800),
        Recipe(id: "social", title: "Social notifications", kind: "list", icon: "bell.badge", size: "m",
               prompt: "Summarise my unread social notifications (X, LinkedIn, Instagram, etc. — connected MCPs first, else the browser where I'm signed in; read only). One item per notification: `badge` the network, `title` who + what, `time`, `url`.",
               every: 3600),
        Recipe(id: "feed", title: "My feed", kind: "list", icon: "newspaper", size: "l",
               prompt: "Pick the 8 most interesting new items for me from my interests and feeds (check memory for topics and sources: RSS, Hacker News, Reddit, X lists, newsletters). Each: `title`, source in `badge`, one-line why in `subtitle`, `url`, `image` if there is one.",
               every: 7200),
        Recipe(id: "inbox", title: "Inbox — needs a reply", kind: "list", icon: "envelope.badge", size: "m",
               prompt: "List up to 6 unread or flagged emails that need my reply (my connected email). Each: sender in `title`, subject in `subtitle`, one-line gist and suggested reply in `detail`, `time`.",
               every: 3600),
        Recipe(id: "todo", title: "To-do", kind: "checklist", icon: "checklist", size: "m", prompt: "", every: 0, data: #"{"items": []}"#),
        Recipe(id: "reminders", title: "Reminders & alarms", kind: "reminders", icon: "alarm", size: "m", prompt: "", every: 0),
        Recipe(id: "weather", title: "Weather", kind: "weather", icon: "cloud.sun", size: "m", prompt: "", every: 1800),
        Recipe(id: "notes", title: "Notes", kind: "notes", icon: "square.and.pencil", size: "m", prompt: "", every: 0, data: #"{"text": ""}"#),
        Recipe(id: "activity", title: "Recent activity", kind: "activity", icon: "waveform.path.ecg", size: "m", prompt: "", every: 0),
        Recipe(id: "people", title: "People", kind: "people", icon: "person.2", size: "m", prompt: "", every: 0),
    ]

    // MARK: Lifecycle

    func start() {
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in Dashboard.shared.tick() } }
        // What came due while the Mac slept is fetched when it's back, whatever went wrong before.
        SleepWatch.shared.onWake.append { Dashboard.shared.retryAt = [:]; Dashboard.shared.tick() }
        tick()
    }

    func load() {
        if let s: Stored = SafeStore.load(file, salvage: { r in r.list("widgets").map { Stored(widgets: $0, token: r.value("token") ?? "") } }) {
            widgets = s.widgets; apiToken = s.token
        }
        if apiToken.isEmpty { apiToken = Gateway.newToken(); save() }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        SafeStore.write(try? enc.encode(Stored(widgets: widgets, token: apiToken)), to: file)
        chmod(file.path, 0o600)
    }

    func rotateToken() { apiToken = Gateway.newToken(); save() }

    // MARK: Editing

    func widget(_ id: String) -> DashWidget? { widgets.first { $0.id == id || $0.title.lowercased() == id.lowercased() } }

    @discardableResult
    func add(_ w: DashWidget, at position: Int? = nil) -> DashWidget {
        var w = w
        if w.id.isEmpty || widgets.contains(where: { $0.id == w.id }) { w.id = Self.newID(w.title) }
        if let p = position, p >= 0, p <= widgets.count { widgets.insert(w, at: p) } else { widgets.append(w) }
        save()
        if w.source != nil || w.kind == "weather" { Task { await refresh(w.id) } }
        return w
    }

    @discardableResult
    func addRecipe(_ r: Recipe, prompt: String? = nil, every: Int? = nil, owner: String? = nil, at position: Int? = nil) -> DashWidget {
        var w = DashWidget(id: "", title: r.title, kind: r.kind, size: r.size, icon: r.icon, owner: owner, data: r.data)
        let p = (prompt ?? r.prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty { w.source = DashSource(type: "agent", prompt: p, every: every) }
        if r.id == "water", !Alarms.shared.alarms.contains(where: { $0.title == "Drink water" }) {
            Alarms.shared.add(Alarm(title: "Drink water", note: "Tap + on the Water widget", due: Alarms.nextWindowStart(after: Date(), window: [9, 21], step: 60),
                                    repeatRule: "every:60", window: [9, 21]))
        }
        return add(w, at: position)
    }

    func update(_ id: String, _ change: (inout DashWidget) -> Void) {
        guard let i = widgets.firstIndex(where: { $0.id == id }) else { return }
        change(&widgets[i]); widgets[i].updated = Date(); save()
    }

    func remove(_ id: String) { widgets.removeAll { $0.id == id }; save() }

    func move(_ id: String, to index: Int) {
        guard let i = widgets.firstIndex(where: { $0.id == id }) else { return }
        let w = widgets.remove(at: i)
        widgets.insert(w, at: max(0, min(index, widgets.count)))
        save()
    }

    func setData(_ id: String, _ obj: Any) {
        update(id) { w in
            w.data = Self.json(Self.normalize(obj, kind: w.kind))
            w.error = nil; w.fix = nil; w.lastRefresh = Date()
        }
    }

    /// Merges keys into the widget's data (used by inline edits: notes, checklist ticks, counters).
    func patchData(_ id: String, _ patch: [String: Any]) {
        update(id) { w in
            var d = w.dataObject
            for (k, v) in patch { d[k] = v }
            w.data = Self.json(d)
        }
    }

    static func newID(_ title: String) -> String {
        let slug = title.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String((slug.isEmpty ? "widget" : slug).prefix(24)) + "-" + String(UUID().uuidString.prefix(4)).lowercased()
    }

    static func json(_ o: Any) -> String {
        guard JSONSerialization.isValidJSONObject(o), let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    /// Accepts whatever a source produced and shapes it for the widget kind.
    static func normalize(_ o: Any, kind: String) -> [String: Any] {
        if let d = o as? [String: Any] { return d }
        if let a = o as? [Any] {
            switch kind {
            case "chart": return ["series": a]
            case "kv": return ["rows": a]
            default: return ["items": a]
            }
        }
        if let s = o as? String {
            switch kind {
            case "metric": return ["value": s]
            case "html": return ["html": s]
            default: return ["text": s]
            }
        }
        if let n = o as? NSNumber { return kind == "progress" ? ["value": n] : ["value": n] }
        return [:]
    }

    // MARK: Refreshing

    private func interval(_ w: DashWidget) -> TimeInterval? {
        if w.kind == "weather" { return TimeInterval(w.source?.every ?? 1800) }
        guard let s = w.source, s.type != "push" else { return nil }
        // An agent refresh is a model call, so it only repeats when someone asked for that.
        let every = s.every ?? (s.type == "agent" ? 0 : 900)
        return every > 0 ? TimeInterval(max(60, every)) : nil
    }

    func repeats(_ w: DashWidget) -> Bool { interval(w) != nil }

    /// After a failed refresh: how many in a row, and when to try again. The tile keeps the time of its last good data.
    private var failures: [String: Int] = [:]
    var retryAt: [String: Date] = [:]

    /// How long to wait after the nth failure in a row: soon at first, then longer, and never longer than the usual interval.
    /// An agent refresh costs a model call, so it gets one early try, and none when only the user can fix it.
    nonisolated static func retryDelay(_ n: Int, every: TimeInterval, agent: Bool, needsUser: Bool = false) -> TimeInterval {
        if needsUser { return every }
        return min(every, agent ? (n < 2 ? 300 : every) : 60 * pow(2, Double(min(n, 10) - 1)))
    }

    func tick() {
        let today = MemoryStore.dayFormatter.string(from: Date())
        for w in widgets {
            // Daily counters (water) reset at midnight.
            if w.kind == "counter", (w.dataObject["reset"] as? String ?? "daily") == "daily", (w.dataObject["day"] as? String) != today {
                patchData(w.id, ["value": 0, "day": today])
            }
            guard let every = interval(w), !refreshing.contains(w.id) else { continue }
            if let again = retryAt[w.id] { if Date() < again { continue } }
            else if let last = w.lastRefresh, Date().timeIntervalSince(last) < every { continue }
            // Agent refreshes cost money: only while there's an API key and the budget allows.
            if w.source?.type == "agent", !Settings.shared.hasAnyKey || Spend.shared.blocked(agentID: w.owner ?? "") != nil { continue }
            Task { await refresh(w.id) }
        }
    }

    /// Fetches fresh data for a widget from its source. Returns a one-line result.
    @discardableResult
    func refresh(_ id: String) async -> String {
        guard !Spend.shared.samplesOnly else { return "Samples only." }
        guard let w = widget(id) else { return "No widget \(id)." }
        guard !refreshing.contains(w.id) else { return "Already refreshing." }
        refreshing.insert(w.id)
        defer { refreshing.remove(w.id) }
        do {
            let out: Any
            if w.kind == "weather" {
                out = try await Self.weather(w.dataObject)
            } else if let s = w.source {
                switch s.type {
                case "agent": out = try await runAgent(w, s)
                case "script": out = try await runScript(s)
                case "url": out = try await fetchURL(s)
                case "mcp": out = try await callMCP(w, s)
                default: return "This widget is updated by push (API, webhook or an agent's set_data)."
                }
            } else {
                return "This widget has no source; set its data directly."
            }
            // It may have been edited or taken off the board meanwhile.
            guard let now = widget(w.id), now.kind == w.kind else { return "\(w.title) changed meanwhile." }
            let before = w.dataObject, current = now.dataObject
            if w.kind == "weather", before["location"] as? String != current["location"] as? String {
                Task { await refresh(w.id) }
                return "\(w.title) changed meanwhile."
            }
            let fresh = Self.normalize(out, kind: w.kind)
            guard Self.shows(fresh, kind: w.kind) else { throw SourceError(errorDescription: "The refresh came back with nothing to show.") }
            setData(w.id, Self.keepingEdits(fresh, kind: w.kind, before: before, now: current))
            failures[w.id] = nil; retryAt[w.id] = nil
            return "Refreshed \(w.title)."
        } catch {
            // The data that was there stays, with what went wrong next to it.
            let n = (failures[w.id] ?? 0) + 1
            failures[w.id] = n
            if let every = interval(w) {
                retryAt[w.id] = Date().addingTimeInterval(Self.retryDelay(n, every: every, agent: w.source?.type == "agent", needsUser: (error as? SourceError)?.needsUser == true))
            }
            update(w.id) { $0.error = error.localizedDescription }
            return "Refresh failed: \(error.localizedDescription)"
        }
    }

    private struct SourceError: LocalizedError { let errorDescription: String?; var needsUser = false }

    /// Whether data has what its kind can't be drawn without. An empty list is an answer (no meetings today); no list is not.
    nonisolated static func shows(_ d: [String: Any], kind: String) -> Bool {
        func filled(_ k: String) -> Bool { (d[k] as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? (d[k] is NSNumber) }
        switch kind {
        case "list", "events", "checklist": return d["items"] is [Any]
        case "kv": return d["rows"] is [Any]
        case "chart": return (d["series"] as? [Any])?.isEmpty == false
        case "metric", "counter", "progress": return filled("value") || (d["marks"] as? [Any])?.isEmpty == false || (d["trend"] as? [Any])?.isEmpty == false
        case "markdown", "notes": return filled("text")
        case "html": return filled("html")
        case "countdown": return filled("target")
        case "image": return filled("url") || filled("path")
        case "weather": return d["current"] is [String: Any]
        default: return !d.isEmpty
        }
    }

    /// Fresh data with what the user did on the tile while it was being fetched: ticks, new lines, counts, text, an answer.
    nonisolated static func keepingEdits(_ fresh: [String: Any], kind: String, before: [String: Any], now: [String: Any]) -> [String: Any] {
        var out = fresh
        func changed(_ k: String) -> Bool { (before[k] as? NSObject) != (now[k] as? NSObject) }
        for k in ["needsYou", "outcome"] + (kind == "counter" ? ["value", "day"] : kind == "notes" ? ["text"] : []) where changed(k) { out[k] = now[k] }
        guard kind == "checklist", changed("items"), var items = out["items"] as? [[String: Any]] else { return out }
        func text(_ i: [String: Any]) -> String { i["text"] as? String ?? i["title"] as? String ?? "" }
        func ticks(_ d: [String: Any]) -> [String: Bool] {
            Dictionary((d["items"] as? [[String: Any]] ?? []).map { (text($0), $0["done"] as? Bool ?? false) }, uniquingKeysWith: { a, _ in a })
        }
        let was = ticks(before), current = ticks(now)
        for i in items.indices { if let done = current[text(items[i])], done != was[text(items[i])] { items[i]["done"] = done } }
        let there = Set(items.map(text))
        items += (now["items"] as? [[String: Any]] ?? []).filter { was[text($0)] == nil && !there.contains(text($0)) }
        out["items"] = items
        return out
    }

    /// An agent left the crew: its tiles are the lead's to keep up now.
    func handOver(from id: String, to lead: String) {
        let crew = Crew.shared
        func its(_ name: String?) -> Bool { name.flatMap { crew.agent(named: $0) }?.id == id }
        for i in widgets.indices {
            if widgets[i].owner == id { widgets[i].owner = lead }
            if its(widgets[i].source?.agent) { widgets[i].source?.agent = nil; widgets[i].owner = lead }
            widgets[i].actions = widgets[i].actions?.map { var a = $0; if its(a.agent) { a.agent = nil }; return a }
        }
        save()
    }

    private func runAgent(_ w: DashWidget, _ s: DashSource) async throws -> Any {
        let crew = Crew.shared
        guard var agent = s.agent.flatMap({ crew.agent(named: $0) }) ?? w.owner.flatMap({ id in crew.agents.first { $0.id == id } })
                ?? crew.agents.first(where: \.isChief) ?? crew.agents.first else { throw SourceError(errorDescription: "No agent.") }
        if let m = s.model, !m.isEmpty { agent.model = m }
        let brief = """
        Dashboard widget refresh — no chat with the user; work quietly and fast.
        Widget "\(w.title)" (id \(w.id), kind \(w.kind)).
        Task: \(s.prompt ?? "")
        Current data (for continuity, e.g. trends): \(w.data.prefix(4000))
        Reply with ONLY one JSON object for the widget's data, no prose, in this shape:
        \(Self.kinds[w.kind] ?? "{}")
        If you can't get real data because something must be connected, signed in or allowed first, don't invent data: reply \
        {"_blocked": "<what's missing, one sentence>"} and call offer_options with the fix (sign_in / install / settings / prompt). \
        Never return placeholder items that only describe missing setup — that is what _blocked is for.
        """
        let session = crew.subtaskSession(for: agent)
        let reply = await session.runAndWait(brief, origin: "Dashboard · \(w.title)")
        let fix = session.offers.first
        if let fix { update(w.id) { $0.fix = fix } }
        let obj = Self.extractJSON(reply)
        if let blocked = (obj as? [String: Any])?["_blocked"] as? String { throw SourceError(errorDescription: blocked, needsUser: true) }
        guard let obj else {
            throw SourceError(errorDescription: fix.map { "\($0.title) — needed before this widget can load." } ?? "Agent didn't return JSON: \(reply.prefix(160))")
        }
        return obj
    }

    private func runScript(_ s: DashSource) async throws -> Any {
        let r = await Shell.run(s.script ?? "", timeout: 90, sandbox: Settings.shared.sandbox)
        let out = Vault.shared.redact(r.output).trimmingCharacters(in: .whitespacesAndNewlines)
        if r.exitCode != 0 { throw SourceError(errorDescription: "Script exited \(r.exitCode): \(out.suffix(200))") }
        return Self.extractJSON(out).map { Self.dig($0, s.path) } ?? out
    }

    private func fetchURL(_ s: DashSource) async throws -> Any {
        guard let u = URL(string: s.url ?? ""), ["http", "https"].contains(u.scheme ?? "") else { throw SourceError(errorDescription: "Bad URL.") }
        var req = URLRequest(url: u, timeoutInterval: 30)
        req.setValue("SquadDive-Dashboard", forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw SourceError(errorDescription: "HTTP \(h.statusCode)") }
        if let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) { return Self.dig(o, s.path) }
        return String(decoding: d.prefix(100_000), as: UTF8.self)
    }

    private func callMCP(_ w: DashWidget, _ s: DashSource) async throws -> Any {
        guard let name = s.tool, let (client, t) = MCPHub.shared.resolve(name) else {
            let server = (s.tool ?? "").hasPrefix("mcp__") ? String((s.tool ?? "").dropFirst(5).components(separatedBy: "__").first ?? "") : ""
            if let c = MCPHub.shared.clients.first(where: { $0.key == server })?.value {
                throw SourceError(errorDescription: c.needsAuth ? "\(server) needs sign-in" : "\(server) is \(c.status)\(c.lastError.map { ": \($0)" } ?? "")")
            }
            throw SourceError(errorDescription: server.isEmpty ? "No MCP tool set for this widget." : "The \(server) connector isn't installed.")
        }
        let args = (s.args.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]) ?? [:]
        // Nobody is there to ask while a card refreshes, so it only does what its agent may do without asking.
        let app = Settings.shared.trust
        let trust = app == .dryRun ? app : w.owner.flatMap { id in Crew.shared.agents.first { $0.id == id }?.trust }.flatMap(TrustMode.init(rawValue:)) ?? app
        switch Policy.check(tool: name, input: Tools.annotate(name, args.filter { !AgentSession.ownKeys.contains($0.key) }), trust: trust) {
        case .allow: break
        case .deny(let why): throw SourceError(errorDescription: why)
        case .ask: throw SourceError(errorDescription: "“\(t.label)” needs your OK each time, so a card can't run it by itself. Set it to Always allow in Connectors to use it here.")
        case .dryRun: throw SourceError(errorDescription: "Not refreshed: this is a dry run.")
        }
        let r = try await client.call(t.name, arguments: args)
        let text = r.blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        if r.isError { throw SourceError(errorDescription: String(text.prefix(200))) }
        return Self.extractJSON(text).map { Self.dig($0, s.path) } ?? text
    }

    /// Finds the first JSON object or array in a reply (handles ```json fences and prose around it).
    static func extractJSON(_ text: String) -> Any? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) { return o }
        for (open, close) in [("{", "}"), ("[", "]")] {
            guard let a = t.firstIndex(of: Character(open)), let b = t.lastIndex(of: Character(close)), a < b else { continue }
            if let o = try? JSONSerialization.jsonObject(with: Data(t[a...b].utf8)) { return o }
        }
        return nil
    }

    static func dig(_ o: Any, _ path: String?) -> Any {
        guard let path, !path.isEmpty else { return o }
        var cur: Any = o
        for p in path.split(separator: ".") {
            if let d = cur as? [String: Any], let v = d[String(p)] { cur = v }
            else if let a = cur as? [Any], let i = Int(p), a.indices.contains(i) { cur = a[i] }
            else { return o }
        }
        return cur
    }

    // MARK: Built-in: weather (Open-Meteo, no key)

    static func weather(_ data: [String: Any]) async throws -> [String: Any] {
        var out = data
        var lat = data["lat"] as? Double, lon = data["lon"] as? Double
        let place = data["location"] as? String ?? ""
        if lat == nil || lon == nil || (data["resolved"] as? String) != place {
            guard !place.isEmpty, let q = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let u = URL(string: "https://geocoding-api.open-meteo.com/v1/search?count=1&name=\(q)") else {
                throw SourceError(errorDescription: "Set a location (e.g. \"London\").")
            }
            let (d, _) = try await URLSession.shared.data(from: u)
            guard let r = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["results"] as? [[String: Any]], let f = r.first,
                  let la = f["latitude"] as? Double, let lo = f["longitude"] as? Double else { throw SourceError(errorDescription: "Couldn't find \(place).") }
            lat = la; lon = lo
            out["lat"] = la; out["lon"] = lo; out["resolved"] = place
            out["place"] = [f["name"] as? String, f["country_code"] as? String].compactMap { $0 }.joined(separator: ", ")
        }
        let url = "https://api.open-meteo.com/v1/forecast?latitude=\(lat!)&longitude=\(lon!)&current=temperature_2m,apparent_temperature,weather_code,wind_speed_10m,relative_humidity_2m&hourly=precipitation_probability,temperature_2m&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto&forecast_days=5"
        let (d, _) = try await URLSession.shared.data(from: URL(string: url)!)
        guard let w = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw SourceError(errorDescription: "Weather service didn't answer.") }
        out["current"] = w["current"]; out["daily"] = w["daily"]
        // Two days are enough for the hours ahead.
        if let h = w["hourly"] as? [String: [Any]] { out["hourly"] = h.mapValues { Array($0.prefix(48)) } }
        return out
    }

    nonisolated static func weatherSymbol(_ code: Int) -> (String, String) {
        switch code {
        case 0: return ("sun.max.fill", "Clear")
        case 1, 2: return ("cloud.sun.fill", "Partly cloudy")
        case 3: return ("cloud.fill", "Overcast")
        case 45, 48: return ("cloud.fog.fill", "Fog")
        case 51...57: return ("cloud.drizzle.fill", "Drizzle")
        case 61...67, 80...82: return ("cloud.rain.fill", "Rain")
        case 71...77, 85, 86: return ("cloud.snow.fill", "Snow")
        case 95...99: return ("cloud.bolt.rain.fill", "Thunderstorm")
        default: return ("cloud.fill", "—")
        }
    }

    // MARK: Description for agents

    func describe() -> String {
        guard !widgets.isEmpty else { return "The dashboard is empty." }
        return widgets.enumerated().map { i, w in
            var s = "\(i). [\(w.id)] \(w.title) · \(w.kind) · \(w.size)"
            if let src = w.source { s += " · source: \(src.type)\(src.every.map { " every \($0)s" } ?? "")" }
            if let r = w.lastRefresh { s += " · refreshed \(r.formatted(.relative(presentation: .named)))" }
            if let e = w.error { s += " · ERROR: \(e.prefix(120))" }
            if let o = w.owner { s += " · by \(o)" }
            return s
        }.joined(separator: "\n")
    }

    // MARK: HTTP API  (/api/…, bearer token from ~/.squaddive/dashboard.json)

    func api(_ parts: [String], _ req: HTTPServer.Request) async -> HTTPServer.Response {
        let given = req.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? req.headers["x-squaddive-token"] ?? req.query["token"]
        guard let given, !apiToken.isEmpty, Gateway.constantTimeEqual(given, apiToken) else { return .json(["error": "unauthorized"], status: 401) }
        let body = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
        switch (req.method, parts.first, parts.count) {
        case ("GET", "widgets", 1):
            return .json(["widgets": widgets.map(Self.apiObject)])
        case ("POST", "widgets", 1):
            let r = Tools.runDashboardAction("add", body, by: nil)
            return .json(["ok": !r.isError, "result": r.content as? String ?? ""], status: r.isError ? 400 : 201)
        case ("GET", "widgets", 2):
            guard let w = widget(parts[1]) else { return .json(["error": "not found"], status: 404) }
            return .json(Self.apiObject(w))
        case ("PUT", "widgets", 2), ("PATCH", "widgets", 2):
            var b = body; b["id"] = parts[1]
            let r = Tools.runDashboardAction("update", b, by: nil)
            return .json(["ok": !r.isError, "result": r.content as? String ?? ""], status: r.isError ? 400 : 200)
        case ("DELETE", "widgets", 2):
            guard let w = widget(parts[1]) else { return .json(["error": "not found"], status: 404) }
            remove(w.id); return .json(["ok": true])
        case ("POST", "widgets", 3) where parts[2] == "data", ("PUT", "widgets", 3) where parts[2] == "data":
            guard let w = widget(parts[1]) else { return .json(["error": "not found"], status: 404) }
            let payload: Any = body["data"] ?? ((try? JSONSerialization.jsonObject(with: req.body, options: [.fragmentsAllowed])) ?? String(decoding: req.body, as: UTF8.self))
            setData(w.id, payload); return .json(["ok": true])
        case ("POST", "widgets", 3) where parts[2] == "refresh":
            guard let w = widget(parts[1]) else { return .json(["error": "not found"], status: 404) }
            let r = await refresh(w.id); return .json(["ok": true, "result": r])
        case ("GET", "reminders", 1):
            return .json(["reminders": Alarms.shared.alarms.map { ["id": $0.id, "title": $0.title, "due": ISO8601DateFormatter().string(from: $0.due), "repeat": $0.repeatRule ?? "", "kind": $0.kind] }])
        case ("POST", "reminders", 1):
            let r = Tools.runRemindersAction(["action": "add"].merging(body) { $1 }, agent: nil)
            return .json(["ok": !r.isError, "result": r.content as? String ?? ""], status: r.isError ? 400 : 201)
        case ("POST", "ask", 1):
            return await Inbound.ask(body)
        case ("POST", "notify", 1):
            Tools.notify(title: body["title"] as? String ?? Brand.appName, body: body["body"] as? String ?? "", speak: body["speak"] as? Bool ?? false)
            return .json(["ok": true])
        case ("GET", "kinds", 1):
            return .json(["kinds": Self.kinds, "recipes": Self.recipes.map { ["id": $0.id, "title": $0.title, "kind": $0.kind] }])
        default:
            if let r = await Outside.shared.api(parts, method: req.method, body: body, headers: req.headers, query: req.query) { return r }
            return .json(["error": "unknown endpoint", "endpoints": Outside.endpoints + ["GET/POST /api/widgets", "GET/PATCH/DELETE /api/widgets/<id>", "POST /api/widgets/<id>/data", "POST /api/widgets/<id>/refresh", "GET/POST /api/reminders", "POST /api/notify", "POST /api/ask", "GET /api/kinds"]], status: 404)
        }
    }

    static func apiObject(_ w: DashWidget) -> [String: Any] {
        var o: [String: Any] = ["id": w.id, "title": w.title, "kind": w.kind, "size": w.size, "data": w.dataObject,
                                "updated": ISO8601DateFormatter().string(from: w.updated)]
        if let s = w.source, let d = try? JSONEncoder().encode(s), let j = try? JSONSerialization.jsonObject(with: d) { o["source"] = j }
        if let e = w.error { o["error"] = e }
        return o
    }
}

// MARK: - The `dashboard` and `notify` tools

extension Tools {
    @MainActor static var dashboardDefinitions: [[String: Any]] {
        let kinds = Dashboard.kinds.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)" }.joined(separator: "\n")
        let recipes = Dashboard.recipes.map(\.id).joined(separator: ", ")
        return [
            tool("dashboard",
                 """
                 Program the user's dashboard (the Dashboard page — empty until you add things). Give a widget a `source` and it can refetch its \
                 data (agent = you or a crew member runs `prompt` and returns JSON; script = a zsh command printing JSON; url = GET JSON with \
                 optional `path`; mcp = call an MCP tool; push = data arrives via set_data/the HTTP API). script, url and mcp refresh on their own, \
                 for free: prefer them. Every agent refresh costs a model call, so it only repeats if you set `every`; do that when the user asked \
                 to be kept up to date, otherwise they refresh it with one click. \
                 Use it proactively: when the user asks you to track something (fares, prices, a package, a stock, a habit) or keeps asking about \
                 the same thing, put it on the dashboard. For anything custom, kind=html with a self-contained page. \
                 Actions: list, add, update (any field; data merges unless replace_data), set_data, remove, refresh, move, recipes, kinds. \
                 Recipes (ready-made, pass `recipe`): \(recipes).
                 Kinds and their data:
                 \(kinds)
                 """,
                 ["action": ["type": "string", "enum": ["list", "add", "update", "set_data", "remove", "refresh", "move", "recipes", "kinds"]],
                  "id": ["type": "string", "description": "widget id (from list) for update/set_data/remove/refresh/move"],
                  "recipe": ["type": "string", "description": "add from a recipe id; `prompt` overrides its prompt"],
                  "title": ["type": "string"], "kind": ["type": "string"],
                  "size": ["type": "string", "enum": ["s", "m", "l", "wide", "full"]],
                  "cols": ["type": "integer", "description": "exact width in grid columns 1–4 (overrides size)"],
                  "rows": ["type": "integer", "description": "exact height in grid rows 1–4 (overrides size)"],
                  "icon": ["type": "string", "description": "SF Symbol name"], "accent": ["type": "string", "description": "hex colour"],
                  "data": ["type": "object", "description": "widget data (shape per kind)"],
                  "replace_data": ["type": "boolean"],
                  "source": ["type": "object", "properties": [
                      "type": ["type": "string", "enum": ["agent", "script", "url", "mcp", "push"]],
                      "prompt": ["type": "string"], "agent": ["type": "string"], "model": ["type": "string"],
                      "script": ["type": "string"], "url": ["type": "string"], "path": ["type": "string"],
                      "tool": ["type": "string"], "args": ["type": "object"],
                      "every": ["type": "integer", "description": "seconds between refreshes (min 60). On an agent source, set it only if the user wants it kept up to date"]]],
                  "prompt": ["type": "string"],
                  "actions": ["type": "array", "description": "buttons on the widget that run an agent prompt. Only add ones tied to what the widget shows and useful now (e.g. Rebook on a delayed flight, Book on a fare that dropped); no generic Refresh/Check buttons. Clear them (empty array) when they stop being relevant. When the user has to decide something, set data.needsYou to true and say what in data.text; the first button is then the one you suggest.",
                              "items": ["type": "object", "properties": ["label": ["type": "string"], "prompt": ["type": "string"], "agent": ["type": "string"]], "required": ["label", "prompt"]]],
                  "position": ["type": "integer", "description": "place on the page, 0 is first (where new widgets go)"]],
                 required: ["action"]),
            tool("notify",
                 "Tell the user something now, outside the chat: a macOS notification (and optionally spoken aloud). For time-sensitive nudges — a meeting in 10 minutes, a fare drop, a reply that came in. Don't spam: one notification per real event.",
                 ["title": ["type": "string"], "body": ["type": "string"], "speak": ["type": "boolean"]], required: ["title", "body"]),
        ]
    }

    @MainActor
    static func runDashboard(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        let action = input["action"] as? String ?? "list"
        if action == "refresh" {
            guard let id = input["id"] as? String else { return Outcome(content: "Give id.", isError: true, summary: "Dashboard") }
            let r = await Dashboard.shared.refresh(id)
            return Outcome(content: r, isError: r.contains("failed"), summary: "Dashboard · \(r)")
        }
        return runDashboardAction(action, input, by: ctx.agent)
    }

    @MainActor
    static func runDashboardAction(_ action: String, _ input: [String: Any], by agent: AgentProfile?) -> Outcome {
        let d = Dashboard.shared
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "Dashboard · \(s.prefix(60))") }
        func source(_ o: Any?) -> DashSource? {
            guard let o = o as? [String: Any], let type = o["type"] as? String else { return nil }
            var s = DashSource(type: type)
            s.prompt = o["prompt"] as? String; s.agent = o["agent"] as? String; s.model = o["model"] as? String
            s.script = o["script"] as? String; s.url = o["url"] as? String; s.path = o["path"] as? String; s.tool = o["tool"] as? String
            if let a = o["args"] { s.args = a is String ? a as? String : Dashboard.json(a) }
            s.every = o["every"] as? Int
            return s
        }
        func actions(_ o: Any?) -> [DashAction]? {
            (o as? [[String: Any]])?.compactMap { a in
                guard let l = a["label"] as? String, let p = a["prompt"] as? String else { return nil }
                return DashAction(label: l, prompt: p, agent: a["agent"] as? String)
            }
        }
        switch action {
        case "list":
            return Outcome(content: d.describe(), summary: "Dashboard · \(d.widgets.count) widgets")
        case "kinds":
            return Outcome(content: Dashboard.kinds.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"), summary: "Dashboard kinds")
        case "recipes":
            return Outcome(content: Dashboard.recipes.map { "\($0.id) — \($0.title) (\($0.kind))\($0.prompt.isEmpty ? "" : ": \($0.prompt.prefix(160))…")\($0.extra.isEmpty ? "" : " [\($0.extra)]")" }.joined(separator: "\n"), summary: "Dashboard recipes")
        case "add":
            let repeatEvery = (input["source"] as? [String: Any])?["every"] as? Int
            if let rid = input["recipe"] as? String {
                guard let r = Dashboard.recipes.first(where: { $0.id == rid }) else { return fail("No recipe \(rid).") }
                var w = d.addRecipe(r, prompt: input["prompt"] as? String, every: repeatEvery, owner: agent?.id, at: input["position"] as? Int ?? 0)
                if let t = input["title"] as? String { d.update(w.id) { $0.title = t }; w.title = t }
                if let data = input["data"] as? [String: Any] { d.patchData(w.id, data) }
                return Outcome(content: "Added \(w.title) [\(w.id)].", summary: "Dashboard · added \(w.title)")
            }
            guard let title = input["title"] as? String, !title.isEmpty else { return fail("Give a title (or a recipe).") }
            let kind = input["kind"] as? String ?? "markdown"
            guard Dashboard.kinds[kind] != nil else { return fail("Unknown kind \(kind). Kinds: \(Dashboard.kinds.keys.sorted().joined(separator: ", "))") }
            var w = DashWidget(id: input["id"] as? String ?? "", title: title, kind: kind)
            w.size = input["size"] as? String ?? (kind == "html" ? "l" : "m")
            w.cols = (input["cols"] as? Int).map { max(1, min(4, $0)) }
            w.rows = (input["rows"] as? Int).map { max(1, min(4, $0)) }
            w.icon = input["icon"] as? String; w.accent = input["accent"] as? String; w.owner = agent?.id
            if let data = input["data"] { w.data = Dashboard.json(Dashboard.normalize(data, kind: kind)) }
            w.source = source(input["source"])
            if w.source == nil, let p = input["prompt"] as? String, !p.isEmpty { w.source = DashSource(type: "agent", prompt: p, every: repeatEvery) }
            w.actions = actions(input["actions"])
            // What was just asked for goes where the user looks first.
            let added = d.add(w, at: input["position"] as? Int ?? 0)
            return Outcome(content: "Added \(added.title) [\(added.id)]\(added.source != nil ? (d.repeats(added) ? "; it refreshes on its own from its \(added.source!.type) source" : "; it refreshes when the user asks") : "").",
                           summary: "Dashboard · added \(added.title)")
        case "update", "set_data":
            guard let id = input["id"] as? String, let w = d.widget(id) else { return fail("No widget \(input["id"] as? String ?? "") — call list.") }
            if action == "set_data" {
                guard let data = input["data"] else { return fail("Give data.") }
                d.setData(w.id, data)
                return Outcome(content: "Updated \(w.title)'s data.", summary: "Dashboard · \(w.title)")
            }
            d.update(w.id) { x in
                if let v = input["title"] as? String { x.title = v }
                if let v = input["kind"] as? String, Dashboard.kinds[v] != nil { x.kind = v }
                if let v = input["size"] as? String { x.size = v; x.cols = nil; x.rows = nil }
                if let v = input["cols"] as? Int { x.cols = max(1, min(4, v)) }
                if let v = input["rows"] as? Int { x.rows = max(1, min(4, v)) }
                if let v = input["icon"] as? String { x.icon = v }
                if let v = input["accent"] as? String { x.accent = v }
                if let s = source(input["source"]) { x.source = s }
                else if let p = input["prompt"] as? String, !p.isEmpty { var s = x.source ?? DashSource(type: "agent"); s.prompt = p; x.source = s }
                if let a = actions(input["actions"]) { x.actions = a }
            }
            if let data = input["data"] {
                if input["replace_data"] as? Bool == true { d.setData(w.id, data) }
                else if let obj = data as? [String: Any] { d.patchData(w.id, obj) } else { d.setData(w.id, data) }
            }
            if let p = input["position"] as? Int { d.move(w.id, to: p) }
            return Outcome(content: "Updated \(w.title).", summary: "Dashboard · updated \(w.title)")
        case "remove":
            guard let id = input["id"] as? String, let w = d.widget(id) else { return fail("No such widget.") }
            d.remove(w.id)
            return Outcome(content: "Removed \(w.title).", summary: "Dashboard · removed \(w.title)")
        case "move":
            guard let id = input["id"] as? String, let w = d.widget(id), let p = input["position"] as? Int else { return fail("Give id and position.") }
            d.move(w.id, to: p)
            return Outcome(content: "Moved \(w.title) to \(p).", summary: "Dashboard · moved")
        default:
            return fail("Unknown action \(action).")
        }
    }

    @MainActor
    static func notify(title: String, body: String, speak: Bool, from agent: AgentProfile? = nil) {
        Activity.shared.post(title: title, body: body)
        if speak { Speaker.shared.tell("\(title). \(body)", as: agent ?? Crew.shared.chief) }
        guard Brand.isTheApp else { print("[notify] \(title): \(body)"); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        if let agent { c.userInfo = ["agent": agent.parentID ?? agent.id] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

extension Activity.Item: Kept {
    static var blank: Self { .init(title: "", body: "") }
    static var needs: [String] { ["title"] }
}

/// A short in-app log of notifications agents sent (shown on the dashboard, and read by the heartbeat so it doesn't repeat itself).
@MainActor
final class Activity: ObservableObject {
    static let shared = Activity()
    struct Item: Codable, Identifiable { var id = UUID(); var date = Date(); var title: String; var body: String }
    @Published private(set) var items: [Item] = []
    private var file: URL { Brand.dataDir.appendingPathComponent("notifications.json") }

    init() {
        items = SafeStore.list(file)
    }

    func post(title: String, body: String) {
        items.append(Item(title: title, body: body))
        if items.count > 100 { items.removeFirst(items.count - 100) }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        SafeStore.write(try? enc.encode(items), to: file)
    }

    func recent(_ n: Int) -> String {
        items.suffix(n).map { "- \($0.date.formatted(date: .abbreviated, time: .shortened)): \($0.title) — \($0.body.prefix(140))" }.joined(separator: "\n")
    }
}
