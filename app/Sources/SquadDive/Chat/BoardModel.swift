import SwiftUI

// What the board makes of a widget: its place, its people, and what it needs.

extension DashWidget {
    /// How much of the grid it takes. A size the user or an agent set in columns and rows wins; otherwise it follows from the kind.
    var span: BoardPacker.Span {
        var s: BoardPacker.Span
        // One number fills a row at most: taller only adds emptiness around it.
        let number = ["weather", "metric", "counter", "progress", "countdown"].contains(kind)
        switch size {
        case "s": s = .init()
        case "l" where number: s = .init(cols: kind == "metric" ? 2 : 1)
        case "l": s = ["events", "checklist", "reminders", "people", "kv"].contains(kind) ? .init(cols: 1, rows: 2) : .init(cols: 2, rows: 2)
        case "wide": s = .init(cols: 4)
        case "full": s = .init(cols: 4, rows: 2)
        default: s = number ? .init() : .init(cols: 2)
        }
        if let cols { s.cols = max(1, min(4, cols)) }
        if let rows { s.rows = max(1, min(4, rows)) }
        guard sized != true else { return s }
        if number { s.rows = 1 }
        // Three lines or one button need no second row.
        if s.rows > 1, blank || kind == "list" && (dataObject["items"] as? [Any] ?? []).count <= 3 { s.rows = 1 }
        return s
    }

    /// Its title. The weather is named after its place.
    var heading: String {
        guard kind == "weather", title.localizedCaseInsensitiveContains("weather") else { return title }
        let place = (dataObject["place"] as? String) ?? (dataObject["location"] as? String) ?? ""
        return place.split(separator: ",").first.map(String.init) ?? title
    }

    /// Whether there is anything to show yet.
    var blank: Bool {
        let d = dataObject
        switch kind {
        case "weather": return d["current"] == nil
        case "activity", "reminders", "people", "notes", "checklist", "counter": return false
        default: return d.isEmpty
        }
    }

    /// Something in it waits for the user's decision.
    var needsYou: Bool { dataObject["needsYou"] as? Bool ?? false }
    /// What came of that decision.
    var outcome: String? { (dataObject["outcome"] as? String).flatMap { $0.isEmpty ? nil : $0 } }

    /// Who keeps it up to date: whoever made it, and whoever it asks for news.
    @MainActor var keepers: [AgentProfile] {
        let crew = Crew.shared
        var out: [AgentProfile] = []
        for a in [owner.flatMap { id in crew.agents.first { $0.id == id } }, source?.agent.flatMap { crew.agent(named: $0) }] {
            if let a, !out.contains(a) { out.append(a) }
        }
        if out.isEmpty, source?.type == "agent", !crew.agents.isEmpty { out = [crew.chief] }
        return out
    }
}

/// The weather as the widget says it.
struct BoardWeather {
    struct Hour: Equatable { var hour: Int, rain: Int, temperature: Double, label: String }
    /// From here on rain is likely enough to mention.
    static let wet = 40

    var temperature: String
    var line: String
    var hours: [Hour]
    var rains: Bool { hours.contains { $0.rain >= Self.wet } }

    /// `data` is what `Dashboard.weather` returned. Times in it are the place's own.
    init?(_ data: [String: Any], twelveHour: Bool = BoardWeather.twelveHour) {
        guard let cur = data["current"] as? [String: Any], let t = (cur["temperature_2m"] as? NSNumber)?.doubleValue else { return nil }
        temperature = "\(Int(t.rounded()))°"
        let hourly = data["hourly"] as? [String: Any] ?? [:]
        let times = hourly["time"] as? [String] ?? [], rain = hourly["precipitation_probability"] as? [Any] ?? [], temps = hourly["temperature_2m"] as? [Any] ?? []
        // "2026-12-27T14:45" is in the hour "2026-12-27T14:00".
        let now = (cur["time"] as? String).map { String($0.prefix(13)) } ?? ""
        let start = times.firstIndex { $0.prefix(13) >= now } ?? 0
        hours = times.indices.dropFirst(start).prefix(8).compactMap { i in
            guard let h = Int(times[i].dropFirst(11).prefix(2)) else { return nil }
            return Hour(hour: h, rain: (rain[safe: i] as? NSNumber)?.intValue ?? 0, temperature: (temps[safe: i] as? NSNumber)?.doubleValue ?? t,
                        label: Self.name(h, twelveHour: twelveHour))
        }
        let sky = Dashboard.weatherSymbol((cur["weather_code"] as? NSNumber)?.intValue ?? 0).1
        let first = hours.firstIndex { $0.rain >= Self.wet }
        if let first, first > 0 { line = "Rain from \(hours[first].label)" }
        else if first == 0, let dry = hours.firstIndex(where: { $0.rain < Self.wet }) { line = "Rain until \(hours[dry].label)" }
        else if first == 0 { line = "Rain for the next hours" }
        else {
            let feels = (cur["apparent_temperature"] as? NSNumber).map { Int($0.doubleValue.rounded()) }
            line = feels.map { abs($0 - Int(t.rounded())) > 1 ? "\(sky), feels like \($0)°" : sky } ?? sky
        }
    }

    static func name(_ hour: Int, twelveHour: Bool) -> String { twelveHour ? "\(hour % 12 == 0 ? 12 : hour % 12)" : "\(hour)" }
    static var twelveHour: Bool { DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true }
}

/// What the board has in hand: things asked for that aren't there yet, and buttons that were pressed.
@MainActor
final class BoardDesk: ObservableObject {
    static let shared = BoardDesk()

    /// Something the user asked to see. It holds a place on the board until its widget takes it.
    struct Ask: Identifiable, Equatable {
        var id = "ask-" + UUID().uuidString
        var agentID: String
        var text: String
        var started = Date()
        var widgetID: String?
        /// What the agent said when it was done without making a widget.
        var answer: String?
    }

    @Published private(set) var asks: [Ask] = []
    /// Widget id → the button whose work is still going on.
    @Published private(set) var acting: [String: String] = [:]

    /// The place a widget has, so the one that was asked for appears where its maker stood.
    func place(_ widgetID: String) -> String { asks.first { $0.widgetID == widgetID }?.id ?? widgetID }
    var open: [Ask] { asks.filter { $0.widgetID == nil } }

    func ask(_ text: String) {
        let crew = Crew.shared
        guard !crew.agents.isEmpty else { return }
        let s = crew.session(for: crew.chief), a = Ask(agentID: crew.chief.id, text: text), before = Set(Dashboard.shared.widgets.map(\.id))
        asks.insert(a, at: 0)
        let brief = "\(text)\n\n(I asked this on my Dashboard page: put the answer there with the `dashboard` tool, and give it a source so it stays fresh.)"
        if s.isBusy { s.steer(brief, display: text) } else { s.run(brief, origin: "Dashboard", keepThread: true, display: text) }
        // At once, before the page is drawn again: for a moment it would show the new widget and the place kept for it.
        let watch = Dashboard.shared.$widgets.sink { [weak self] in self?.take(new: $0, since: before, for: a.id) }
        Task {
            defer { watch.cancel() }
            repeat { try? await Task.sleep(for: .milliseconds(150)) } while s.isBusy
            finish(a.id, answer: s.finalText.isEmpty ? "Stopped." : s.finalText)
        }
    }

    /// Gives a new widget the place of the request it answers.
    func take(new widgets: [DashWidget], since before: Set<String>, for ask: String) {
        guard let i = asks.firstIndex(where: { $0.id == ask }), asks[i].widgetID == nil else { return }
        let claimed = Set(asks.compactMap(\.widgetID))
        // Whoever makes it: the lead often hands the work on.
        if let w = widgets.first(where: { !before.contains($0.id) && !claimed.contains($0.id) && $0.owner != nil && $0.created >= asks[i].started.addingTimeInterval(-1) }) {
            asks[i].widgetID = w.id
        }
    }

    func finish(_ ask: String, answer: String) {
        guard let i = asks.firstIndex(where: { $0.id == ask }), asks[i].widgetID == nil else { return }
        asks[i].answer = answer
    }

    func dismiss(_ ask: String) { asks.removeAll { $0.id == ask } }

    // For pictures of the page only.
    func sample(_ a: Ask) { asks.insert(a, at: 0) }
    func sampleTaken(by widget: String) { if !asks.isEmpty { asks[0].widgetID = widget } }
    func clear() { asks = [] }

    /// A widget's button: its agent does the work in its own chat, and the widget says what came of it.
    func act(_ a: DashAction, on w: DashWidget) {
        let crew = Crew.shared
        guard acting[w.id] == nil, !crew.agents.isEmpty else { return }
        let agent = a.agent.flatMap { crew.agent(named: $0) } ?? w.keepers.first ?? crew.chief
        let s = crew.session(for: agent)
        acting[w.id] = a.label
        Task {
            while s.isBusy { try? await Task.sleep(for: .milliseconds(200)) }
            s.run("\(a.prompt)\n(From the “\(w.title)” dashboard widget [\(w.id)]; update it with `dashboard` if the result changes what it shows.)",
                  origin: "Dashboard", keepThread: true, display: "\(a.label): \(w.title)")
            while s.isBusy { try? await Task.sleep(for: .milliseconds(200)) }
            acting[w.id] = nil
            settle(w, reply: s.finalText, failed: s.phase == .failed)
        }
    }

    /// Closes a decision the agent acted on, unless it already changed the widget itself.
    func settle(_ w: DashWidget, reply: String, failed: Bool) {
        guard !failed, w.needsYou, let now = Dashboard.shared.widget(w.id), now.data == w.data else { return }
        Dashboard.shared.patchData(w.id, ["needsYou": false, "outcome": Self.firstSentence(reply) ?? "Done"])
    }

    static func firstSentence(_ reply: String) -> String? {
        WorkSplit.sentences(Speaker.speakable(reply)).first.map { String($0.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
    }
}

extension ChatWindowController {
    /// Opens the chat of whoever looks after a widget, with the widget going along with the next message.
    func ask(about w: DashWidget) {
        guard let agent = w.keepers.first ?? (Crew.shared.agents.isEmpty ? nil : Crew.shared.chief) else { return }
        look(at: agent.id)
        about = w
        wantsFocus.toggle()
    }
}

/// What can go on an empty board right now, with what is connected.
@MainActor
enum BoardIdeas {
    struct Idea: Identifiable { var id: String, title: String }

    static var available: [Idea] {
        let servers = Set(Extensions.shared.servers.map(\.name))
        func has(_ name: String) -> Bool { servers.contains { $0 == name || $0.hasPrefix(name + "-") } }
        return ideas(calendar: has("google-calendar"), mail: has("gmail"), on: Set(Dashboard.shared.widgets.map(\.kind)), titles: Set(Dashboard.shared.widgets.map(\.title)))
    }

    static func ideas(calendar: Bool, mail: Bool, on kinds: Set<String>, titles: Set<String>) -> [Idea] {
        var out: [Idea] = []
        func offer(_ id: String, _ title: String) {
            guard let r = Dashboard.recipes.first(where: { $0.id == id }) else { return }
            if r.prompt.isEmpty ? !kinds.contains(r.kind) : !titles.contains(r.title) && !titles.contains(title) { out.append(Idea(id: id, title: title)) }
        }
        offer("weather", "Weather where I am")
        if calendar { offer("meetings", "My day") }
        if mail { offer("inbox", "Mail that needs a reply") }
        offer("todo", "To-do")
        offer("reminders", "Reminders and alarms")
        offer("notes", "Notes")
        return Array(out.prefix(4))
    }
}
