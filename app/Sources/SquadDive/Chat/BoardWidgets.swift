import AppKit
import SwiftUI

// What a widget of each kind looks like inside its tile.

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

/// Reads a widget's data, whoever wrote it.
enum BoardData {
    static func text(_ d: [String: Any], _ k: String) -> String? {
        guard let v = d[k], !(v is NSNull) else { return nil }
        if let s = v as? String { return s.isEmpty ? nil : s }
        if let n = v as? NSNumber { return n.stringValue }
        return "\(v)"
    }
    static func number(_ d: [String: Any], _ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue ?? (d[k] as? String).flatMap(Double.init) }
    static func numbers(_ d: [String: Any], _ k: String) -> [Double] { (d[k] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap(Double.init) } }
    static func texts(_ d: [String: Any], _ k: String) -> [String] { (d[k] as? [Any] ?? []).map { "\($0)" } }
    static func date(_ d: [String: Any], _ k: String) -> Date? { text(d, k).flatMap { Alarms.parseWhen($0) } }
    static func items(_ d: [String: Any], _ k: String = "items") -> [[String: Any]] { d[k] as? [[String: Any]] ?? [] }

    static func open(_ s: String?) {
        guard let s, !s.isEmpty else { return }
        if s.hasPrefix("/") || s.hasPrefix("~") { NSWorkspace.shared.open(URL(fileURLWithPath: (s as NSString).expandingTildeInPath)) }
        else if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// "$418", or "212" with "passing" beside it.
    static func value(_ d: [String: Any]) -> (big: String, small: String?) {
        let unit = text(d, "unit")
        var big = text(d, "value") ?? "–"
        if d["value"] is NSNumber, let n = number(d, "value") { big = BoardNumber.text(n) }
        guard let unit else { return (big, nil) }
        if BoardNumber.isSign(unit) { return (big.contains(unit) ? big : unit + big, nil) }
        if unit == "%" { return (big.hasSuffix("%") ? big : big + "%", nil) }
        return (big, unit)
    }

    /// The line under a number: how it moved, then what is worth saying about it, then what it is, as far as `room` letters go.
    static func caption(_ d: [String: Any], title: String, room: Int = 60) -> String? {
        var out: String?
        for k in ["delta", "note", "label"] {
            guard let t = text(d, k), t.lowercased() != title.lowercased(), out?.lowercased().contains(t.lowercased()) != true else { continue }
            guard let so = out else { out = t; continue }
            if so.count + t.count + 2 <= room { out = so + ", " + t }
        }
        return out
    }

    /// "9:30" today, "Mon" within the week, "4 Jan" later.
    static func moment(_ t: Date, now: Date = Date()) -> String {
        let c = Calendar.current
        if c.isDate(t, inSameDayAs: now) { return t.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) }
        let days = c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: t)).day ?? 0
        return abs(days) < 7 ? t.formatted(.dateTime.weekday(.abbreviated)) : t.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: Pieces

private struct Big: View {
    var text: String
    var small: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text).font(.system(size: 29, weight: .medium)).tracking(-1.1).monospacedDigit().foregroundStyle(DS.ink)
            if let small { Text(small).font(.system(size: 15, weight: .medium)).tracking(-0.3).foregroundStyle(DS.ink2) }
        }
        .lineLimit(1).minimumScaleFactor(0.55)
        // The digits roll the way the number went.
        .contentTransition(.numericText(value: Double(text.filter { $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-") }) ?? 0)).animation(Motion.allowed ? Motion.soft : nil, value: text)
    }
}

/// The quiet line on a tile.
struct BoardNote: View {
    var text: String
    var lines = 2
    init(_ text: String, lines: Int = 2) { self.text = text; self.lines = lines }
    var body: some View { Text(text).font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineLimit(lines).lineSpacing(1).truncationMode(.tail) }
}

/// Centred while it fits, scrolled when it doesn't.
private struct Roomy<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .vertical) {
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView { content().frame(maxWidth: .infinity) }.scrollIndicators(.never)
        }
    }
}

/// Rows with a hairline between them.
private struct Rows<Item, Row: View>: View {
    var items: [Item]
    @ViewBuilder var row: (Int, Item) -> Row
    @Environment(\.displayScale) private var scale
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                row(i, item).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                if i < items.count - 1 { Rectangle().fill(DS.line).frame(height: max(0.5, 1 / scale)) }
            }
        }
    }
}

private struct Nothing: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { BoardNote(text).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

// MARK: Bodies

struct BoardBody: View {
    let widget: DashWidget
    let tint: Color

    var body: some View {
        let d = widget.dataObject, wide = widget.span.cols > 1, tall = widget.span.rows > 1
        switch widget.kind {
        case "notes": NotesBody(widget: widget)
        case "markdown": Roomy { MarkdownView(text: BoardData.text(d, "text") ?? "", fontSize: 13).frame(maxWidth: .infinity, alignment: .leading) }
        case "list": ListBody(items: BoardData.items(d), tall: tall)
        case "events": AgendaBody(items: BoardData.items(d), tint: tint)
        case "checklist": ChecklistBody(widget: widget, tint: tint)
        case "metric": NumberBody(value: BoardData.value(d), caption: BoardData.caption(d, title: widget.title, room: wide ? 44 : 30), values: BoardData.numbers(d, "trend"), labels: BoardData.texts(d, "labels"),
                                  marks: BoardData.texts(d, "marks"), bars: BoardData.text(d, "style") == "bar", unit: BoardData.text(d, "unit"), wide: wide, tint: tint)
        case "chart": ChartBody(d: d, title: widget.title, wide: wide, tint: tint)
        case "kv": KVBody(rows: BoardData.items(d, "rows"))
        case "counter": CounterBody(widget: widget, tint: tint)
        case "progress": if Journey(d) != nil { JourneyBody(d: d, tint: tint) } else { ProgressBody(d: d, tint: tint) }
        case "countdown": CountdownBody(target: BoardData.date(d, "target"), label: BoardData.text(d, "label"))
        case "image": ImageBody(d: d)
        case "html":
            // Only a whole page has a paper of its own to round; a snippet may use the last corner.
            HTMLWidget(widget: widget).clipShape(RoundedRectangle(cornerRadius: (BoardData.text(d, "html") ?? "").lowercased().contains("<html") ? 12 : 2, style: .continuous))
        case "weather": WeatherBody(d: d, wide: wide)
        case "activity": ActivityBody()
        case "reminders": RemindersBody()
        case "people": PeopleBody()
        default: Text(widget.data).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2)
        }
    }
}

private struct NumberBody: View {
    var value: (big: String, small: String?)
    var caption: String?
    var values: [Double] = []
    var labels: [String] = []
    var marks: [String] = []
    var bars = false
    /// The bar that stands out among things side by side. Nil: values over time, where it is the latest.
    var lit: Int?
    var unit: String?
    var wide = false
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if wide {
                HStack(alignment: .firstTextBaseline, spacing: 10) { head }
            } else { head }
            Spacer(minLength: 6)
            if !marks.isEmpty { MarkGrid(marks: marks) }
            else if values.count > 1 {
                if bars || lit != nil { LabelledBars(values: values, labels: labels, tint: tint, lit: lit, unit: unit) }
                else if wide { AreaChart(values: labels.count == values.count ? values : BoardNumber.fewer(values, 24), labels: labels, tint: tint) { BoardNumber.text($0, unit: unit) }.frame(minHeight: 60, idealHeight: 88) }
                else { SteppedLine(values: BoardNumber.fewer(values, 8), tint: tint).frame(height: 44) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var head: some View {
        Big(text: value.big, small: value.small)
        if let caption { BoardNote(caption, lines: wide ? 1 : values.isEmpty && marks.isEmpty ? 3 : 2) }
    }
}

private struct LabelledBars: View {
    var values: [Double]
    var labels: [String]
    var tint: Color
    var lit: Int?
    var unit: String?
    var body: some View {
        VStack(spacing: 5) {
            BarStrip(values: values, tint: tint, lit: lit).frame(minHeight: 36, maxHeight: labels.isEmpty ? 44 : .infinity)
            if labels.count == values.count {
                HStack(spacing: 0) {
                    if labels.count <= (lit == nil ? 12 : 6), lit != nil || labels.allSatisfy({ $0.count <= 4 }) {
                        ForEach(Array(labels.enumerated()), id: \.offset) { i, l in Text(l).truncationMode(.tail).frame(maxWidth: .infinity).help("\(l) \(BoardNumber.text(values[i], unit: unit))") }
                    } else { Text(labels.first ?? ""); Spacer(); Text(labels.last ?? "") }
                }
                .font(.system(size: 10.5, weight: .medium, design: lit == nil ? .monospaced : .default)).foregroundStyle(DS.ink3).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(values.enumerated().map { "\(labels[safe: $0] ?? "") \(BoardNumber.text($1, unit: unit))" }.joined(separator: ", "))
    }
}

private struct ChartBody: View {
    let d: [String: Any]
    let title: String
    let wide: Bool
    let tint: Color
    var body: some View {
        let series = BoardData.numbers(d, "series"), labels = BoardData.texts(d, "labels"), unit = BoardData.text(d, "unit")
        if series.count > 1, labels.count == series.count, !BoardNumber.overTime(labels), let most = series.indices.max(by: { series[$0] < series[$1] }) {
            // Things side by side: the largest leads, and each has its name.
            NumberBody(value: BoardData.value(["value": NSNumber(value: series[most]), "unit": unit ?? ""]), caption: BoardData.caption(d, title: title) ?? "\(labels[most]), the most",
                       values: series, labels: labels, lit: most, unit: unit, wide: wide, tint: tint)
        } else if let last = series.last {
            let shown = BoardData.value(["value": NSNumber(value: last), "unit": unit ?? ""])
            NumberBody(value: shown, caption: BoardData.caption(d, title: title) ?? BoardNumber.change(series, labels, unit: unit.flatMap { BoardNumber.isSign($0) || $0 == "%" ? $0 : nil }),
                       values: series, labels: labels, bars: BoardData.text(d, "style") == "bar", unit: unit, wide: wide, tint: tint)
        } else { Nothing("No data yet") }
    }
}

private struct AgendaBody: View {
    let items: [[String: Any]]
    let tint: Color
    var body: some View {
        if items.isEmpty { Nothing("Nothing coming up") } else {
            TimelineView(.periodic(from: .now, by: 60)) { t in
                let on = current(t.date)
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items.indices, id: \.self) { i in
                            row(items[i], on: i == on, now: t.date)
                            if i < items.count - 1 { Spacer(minLength: 7) }
                        }
                    }
                    ScrollView { VStack(alignment: .leading, spacing: 12) { ForEach(items.indices, id: \.self) { row(items[$0], on: $0 == on, now: t.date) } } }.scrollIndicators(.never)
                }
                .padding(.top, 6).padding(.bottom, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    /// What is on now, or else what comes next.
    private func current(_ now: Date) -> Int? {
        items.firstIndex { i in
            guard let start = BoardData.date(i, "start") else { return true }
            return (BoardData.date(i, "end") ?? start.addingTimeInterval(1800)) > now
        }
    }

    @ViewBuilder private func row(_ it: [String: Any], on: Bool, now: Date) -> some View {
        let start = BoardData.date(it, "start")
        let under = [BoardData.text(it, "badge"), BoardData.text(it, "location"), BoardData.text(it, "note")].compactMap { $0 }.joined(separator: ", ")
        let line = HStack(alignment: .firstTextBaseline, spacing: 11) {
            Text(start.map { BoardData.moment($0, now: now) } ?? "").font(.system(size: 12)).monospacedDigit().foregroundStyle(DS.ink2).fixedSize().frame(minWidth: 36, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(BoardData.text(it, "title") ?? "Untitled").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(2)
                if !under.isEmpty { BoardNote(under) }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 11)
        .overlay(alignment: .leading) { Capsule().fill(on ? tint : DS.lineStrong).frame(width: 3).padding(.vertical, 3) }
        .contentShape(Rectangle())
        if let u = BoardData.text(it, "url") { Button { BoardData.open(u) } label: { line }.buttonStyle(.plain).help("Open link") } else { line }
    }
}

private struct ListBody: View {
    let items: [[String: Any]]
    let tall: Bool
    var body: some View {
        if items.isEmpty { Nothing("Nothing right now") } else {
            Roomy {
                Rows(items: items) { _, it in
                    if let u = BoardData.text(it, "url") { Button { BoardData.open(u) } label: { row(it) }.buttonStyle(.plain).help("Open link") } else { row(it) }
                }
            }
        }
    }

    private func row(_ it: [String: Any]) -> some View {
        let sub = BoardData.text(it, "subtitle"), detail = BoardData.text(it, "detail"), badge = BoardData.text(it, "badge")
        // On one line there is room for one thing beside the title.
        let two = tall || items.count <= 2
        let side = badge ?? BoardData.date(it, "time").map { BoardData.moment($0) } ?? (two ? nil : sub ?? detail)
        let under = two ? [sub, detail].compactMap { $0 }.joined(separator: ", ") : ""
        return HStack(alignment: two ? .center : .firstTextBaseline, spacing: 12) {
            if let img = BoardData.text(it, "image"), let u = URL(string: img) {
                AsyncImage(url: u) { $0.resizable().scaledToFill() } placeholder: { DS.well }
                    .frame(width: two ? 32 : 20, height: two ? 32 : 20).clipShape(RoundedRectangle(cornerRadius: two ? 8 : 5, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(BoardData.text(it, "title") ?? "Untitled").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(two && under.isEmpty ? 2 : 1)
                if !under.isEmpty { BoardNote(under) }
            }
            .frame(maxWidth: under.isEmpty ? nil : .infinity, alignment: .leading).layoutPriority(1)
            if under.isEmpty { Spacer(minLength: 0) }
            if let side { BoardNote(side, lines: 1).fixedSize(horizontal: side.count < 18, vertical: false) }
        }
        .contentShape(Rectangle())
    }
}

private struct ChecklistBody: View {
    let widget: DashWidget
    let tint: Color
    @State private var fresh = ""
    var body: some View {
        let items = BoardData.items(widget.dataObject)
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Rows(items: items) { i, it in
                    let done = it["done"] as? Bool ?? false
                    Button { toggle(i, items) } label: {
                        HStack(spacing: 9) {
                            ZStack {
                                if done { DoneMark(size: 16, tint: tint).transition(.scale.combined(with: .opacity)) } else { Circle().strokeBorder(DS.ink3, lineWidth: 1.3).frame(width: 16, height: 16) }
                            }
                            .frame(width: 16, height: 16)
                            Text(BoardData.text(it, "text") ?? "").font(.system(size: 13, weight: .medium)).strikethrough(done).foregroundStyle(done ? DS.ink3 : DS.ink).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(BoardData.text(it, "text") ?? "").accessibilityValue(done ? "Done" : "Not done")
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 9) {
                LineIcon(.plus, size: 13).foregroundStyle(DS.ink3).frame(width: 16)
                TextField("Add", text: $fresh).textFieldStyle(.plain).font(.system(size: 13)).onSubmit {
                    let t = fresh.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    withAnimation(Motion.row) { Dashboard.shared.patchData(widget.id, ["items": items + [["text": t, "done": false]]]) }
                    fresh = ""
                }
            }
        }
    }
    private func toggle(_ i: Int, _ items: [[String: Any]]) {
        var items = items
        items[i]["done"] = !(items[i]["done"] as? Bool ?? false)
        withAnimation(Motion.snap) { Dashboard.shared.patchData(widget.id, ["items": items]) }
    }
}

private struct KVBody: View {
    let rows: [[String: Any]]
    var body: some View {
        if rows.isEmpty { Nothing("Nothing right now") } else {
            Roomy {
                Rows(items: rows) { _, r in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(BoardData.text(r, "key") ?? "").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        BoardNote(BoardData.text(r, "value") ?? "", lines: 1).monospacedDigit().textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private struct CounterBody: View {
    let widget: DashWidget
    let tint: Color
    var body: some View {
        let d = widget.dataObject, v = BoardData.number(d, "value") ?? 0, goal = BoardData.number(d, "goal")
        HStack(spacing: 14) {
            if let goal { BoardRing(fraction: v / max(goal, 1), tint: tint) }
            VStack(alignment: .leading, spacing: 2) {
                Big(text: BoardNumber.text(v), small: goal.map { "of \(BoardNumber.text($0))" })
                let line = [BoardData.text(d, "unit"), BoardData.text(d, "label")].compactMap { $0 }.joined(separator: ", ")
                if !line.isEmpty { BoardNote(line, lines: 1) }
                HStack(spacing: 6) {
                    step("minus", "One less") { max(0, v - 1) }
                    step("plus", "One more") { v + 1 }
                }
                .padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }
    private func step(_ symbol: String, _ label: String, _ to: @escaping () -> Double) -> some View {
        Button { withAnimation(Motion.snap) { Dashboard.shared.patchData(widget.id, ["value": to()]) } } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.ink).frame(width: 26, height: 26).background(Circle().fill(DS.well)).contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private struct ProgressBody: View {
    let d: [String: Any]
    let tint: Color
    var body: some View {
        let n = BoardData.number(d, "value") ?? 0, of = BoardData.number(d, "of").flatMap { $0 > 0 ? $0 : nil }, v = min(1, max(0, n / (of ?? 1)))
        HStack(spacing: 14) {
            BoardRing(fraction: v, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                if let of { Big(text: BoardNumber.text(n), small: "of \(BoardNumber.text(of))") } else { Big(text: "\(Int((v * 100).rounded()))%") }
                if let l = BoardData.text(d, "label") { BoardNote(l, lines: 3) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }
}

private struct CountdownBody: View {
    let target: Date?
    let label: String?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            VStack(alignment: .leading, spacing: 2) {
                if let target {
                    Big(text: Self.left(Int(target.timeIntervalSince(t.date))))
                    BoardNote([label, target.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: ", "), lines: 3)
                } else { Nothing("No date set") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    static func left(_ s: Int) -> String {
        let s = max(0, s)
        return s >= 86_400 ? "\(s / 86_400)d \(s % 86_400 / 3600)h" : s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct ImageBody: View {
    let d: [String: Any]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                Group {
                    if let p = BoardData.text(d, "path"), let img = NSImage(contentsOfFile: (p as NSString).expandingTildeInPath) { Image(nsImage: img).resizable().scaledToFill() }
                    else if let s = BoardData.text(d, "url"), let u = URL(string: s) { AsyncImage(url: u) { $0.resizable().scaledToFill() } placeholder: { DS.well } }
                    else { DS.well }
                }
                .frame(width: g.size.width, height: g.size.height).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if let c = BoardData.text(d, "caption") { BoardNote(c, lines: 1) }
        }
    }
}

private struct WeatherBody: View {
    let d: [String: Any]
    let wide: Bool
    var body: some View {
        if let w = BoardWeather(d) {
            VStack(alignment: .leading, spacing: 0) {
                Text(w.temperature).font(.system(size: 29, weight: .medium)).tracking(-1.1).monospacedDigit().foregroundStyle(.white)
                Text(w.line).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                Spacer(minLength: 6)
                // One of the two in a small tile: the hours when rain is coming, or else the sun.
                TimelineView(.periodic(from: .now, by: 60)) { t in
                    let sun = BoardSky(d, now: t.date).sun
                    HStack(alignment: .bottom, spacing: 28) {
                        if w.hours.count > 2, wide || w.rains || sun == nil { HoursAhead(hours: w.hours, wet: w.rains).frame(height: 42) }
                        if let sun, wide || !w.rains { SunPath(sun: sun).frame(height: 56) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else { Nothing(BoardData.text(d, "location") == nil ? "Set a place in Edit" : "Loading") }
    }
}

private struct NotesBody: View {
    let widget: DashWidget
    @State private var text = ""
    @State private var loaded = false
    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 13.5)).scrollContentBackground(.hidden).padding(.leading, -5)
            .overlay(alignment: .topLeading) { if text.isEmpty { Text("Write something").font(.system(size: 13.5)).foregroundStyle(DS.ink3).allowsHitTesting(false) } }
            .onAppear { if !loaded { text = BoardData.text(widget.dataObject, "text") ?? ""; loaded = true } }
            .onChange(of: text) { _, t in if t != BoardData.text(widget.dataObject, "text") ?? "" { Dashboard.shared.patchData(widget.id, ["text": t]) } }
            .onChange(of: widget.data) { _, _ in let t = BoardData.text(widget.dataObject, "text") ?? ""; if t != text { text = t } }
    }
}

private struct ActivityBody: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let crew = Crew.shared
            let lines = crew.agents.isEmpty ? [] : MemoryStore.shared.recentActivity(for: crew.chief, limit: 12).split(separator: "\n").reversed().map(String.init)
            if lines.isEmpty { Nothing("Nothing yet") } else {
                Roomy { Rows(items: lines) { i, l in Text(l).font(.system(size: 12.5)).foregroundStyle(i == 0 ? DS.ink : DS.ink2).lineLimit(2) } }
            }
        }
    }
}

private struct RemindersBody: View {
    @ObservedObject var alarms = Alarms.shared
    var body: some View {
        if alarms.upcoming.isEmpty { Nothing("No reminders") } else {
            Roomy { Rows(items: alarms.upcoming) { _, a in ReminderRow(alarm: a) } }
        }
    }
}

private struct ReminderRow: View {
    let alarm: Alarm
    @State private var hover = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(alarm.title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
            Spacer(minLength: 0)
            BoardNote(Self.time(alarm), lines: 1).fixedSize().opacity(hover ? 0 : 1)
        }
        .overlay(alignment: .trailing) { if hover { RoundButton(symbol: "xmark", label: "Delete this reminder", size: 20) { Alarms.shared.remove(alarm.id) } } }
        .contentShape(Rectangle()).onHover { hover = $0 }
    }
    static func time(_ a: Alarm) -> String {
        guard let r = a.repeatRule, !r.isEmpty else { return BoardData.moment(a.at) }
        let every = r.hasPrefix("every:") ? "every \(r.dropFirst(6)) min" : r
        return "\(BoardData.moment(a.at)), \(every)"
    }
}

private struct PeopleBody: View {
    @ObservedObject var people = People.shared
    var body: some View {
        if people.people.isEmpty { Nothing("Nobody yet") } else {
            Roomy {
                Rows(items: people.people) { _, p in
                    HStack(spacing: 10) {
                        PersonAvatar(person: p, size: 24)
                        Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
                        Spacer(minLength: 0)
                        BoardNote([p.relation.isEmpty ? nil : p.relation, p.birthday].compactMap { $0 }.joined(separator: ", "), lines: 1)
                    }
                }
            }
        }
    }
}
