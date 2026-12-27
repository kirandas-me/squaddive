import AppKit
import Charts
import SwiftUI
import WebKit

/// The user's dashboard: empty until agents (or the user) add widgets. Each refetches its data from its source.
struct DashboardPage: View {
    @ObservedObject var dash = Dashboard.shared
    @ObservedObject var beat = Heartbeat.shared
    @State private var ask = ""
    @State private var editing: DashWidget?
    @State private var creating = false
    @State private var recipeDraft: Dashboard.Recipe?
    @State private var showConnect = false
    @State private var note = ""
    @FocusState private var askFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                askBar.padding(.top, 22)
                CrewStage().padding(.top, 16)
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "Widgets", detail: dash.widgets.isEmpty ? "Agents add them as they learn what you need." : "Drag to reorder.") { addMenu }
                    if dash.widgets.isEmpty { suggestions } else { DashGrid(widgets: dash.widgets, onEdit: { editing = $0 }) }
                }
                .padding(.top, 36)
                RoutinesStrip().padding(.top, 36)
            }
            .padding(.horizontal, 40).padding(.bottom, 48)
            .frame(maxWidth: AppleStyle.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $editing) { w in WidgetEditor(original: w) { editing = nil } }
        .sheet(isPresented: $creating) { WidgetEditor(original: nil) { creating = false } }
        .sheet(item: Binding(get: { recipeDraft.map { RecipeBox(recipe: $0) } }, set: { recipeDraft = $0?.recipe })) { box in
            RecipeSheet(recipe: box.recipe) { recipeDraft = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in DashboardGreeting(subtitle: subtitle) }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if beat.running {
                    Chip(text: "Checking in", dot: DS.accent, pulse: true)
                } else if let why = beat.dueReason {
                    Button { Task { flash(await beat.beat()) } } label: { Label("Check in now", systemImage: "arrow.clockwise") }
                        .buttonStyle(.pill(.secondary, small: true))
                        .help("\(why) — run the proactive check: the chief looks at what's coming up and acts")
                }
                if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1).frame(maxWidth: 280, alignment: .trailing) }
            }
            .padding(.bottom, 6)
        }
        .padding(.top, 48)
        .popover(isPresented: $showConnect, arrowEdge: .bottom) { ConnectPopover() }
    }

    /// A status line that clears itself.
    private func flash(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if note == text { note = "" } }
    }

    private var subtitle: String {
        let crew = Crew.shared
        let busy = crew.sessions.filter(\.isBusy).count
        var s = crew.agents.count == 1 ? "\(crew.chief.name) is \(busy == 0 ? "ready" : "working")."
            : busy == 0 ? "Your crew of \(crew.agents.count) is ready." : busy == 1 ? "\(crew.sessions.first(where: \.isBusy)?.agent.name ?? "One agent") is working." : "\(busy) agents are working right now."
        if beat.enabled, let b = beat.lastBeat { s += " Last check-in \(b.formatted(.relative(presentation: .named)))." }
        return s
    }

    private var addMenu: some View {
        Menu {
            Section("Built in") {
                ForEach(Dashboard.recipes.filter { $0.prompt.isEmpty }, id: \.id) { r in
                    Button { add(r) } label: { Label(r.title, systemImage: r.icon) }
                }
            }
            Section("Agent-powered") {
                ForEach(Dashboard.recipes.filter { !$0.prompt.isEmpty }, id: \.id) { r in
                    Button { recipeDraft = r } label: { Label(r.title, systemImage: r.icon) }
                }
            }
            Divider()
            Button { creating = true } label: { Label("Custom widget…", systemImage: "slider.horizontal.3") }
            Button { showConnect = true } label: { Label("Connect another agent (API / MCP)…", systemImage: "point.3.connected.trianglepath.dotted") }
            Button { connectAccounts() } label: { Label("Connect accounts (email, Slack, Notion…)…", systemImage: "link.badge.plus") }
        } label: {
            Label("Add widget", systemImage: "plus")
                .labelStyle(PillLabelStyle())
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule(style: .continuous).fill(DS.tile))
                .overlay(Capsule(style: .continuous).strokeBorder(DS.lineStrong, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize()
    }

    private func add(_ r: Dashboard.Recipe) {
        if r.kind == "weather" { recipeDraft = r; return }
        Dashboard.shared.addRecipe(r)
    }

    private var askBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.accent)
            TextField("Ask \(Crew.chiefName) to add anything to this page", text: $ask)
                .textFieldStyle(.plain).font(.system(size: 14))
                .focused($askFocused)
                .onSubmit(send)
            if ask.isEmpty {
                Keycap(text: "↩").opacity(askFocused ? 1 : 0)
            } else {
                Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).frame(width: 26, height: 26).background(Circle().fill(DS.accent)) }
                    .buttonStyle(.plain).help("Send (↩)").transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .frame(minHeight: 46)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.tile)
            .shadow(color: .black.opacity(askFocused ? 0.07 : 0.03), radius: askFocused ? 12 : 4, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(askFocused ? DS.accent.opacity(0.7) : DS.line, lineWidth: askFocused ? 1.2 : 1))
        .animation(Motion.snap, value: askFocused)
        .animation(Motion.snap, value: ask.isEmpty)
    }

    private func connectAccounts() {
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { return }
        flash("\(chief.name) is finding connectors — see Chats")
        Crew.shared.session(for: chief).run("""
        Set up my accounts so the dashboard and briefings use real data. Email, calendar, tasks and contacts come from my Google \
        account — connect it with connect_account (`google`) and verify Gmail and Calendar with a real call. For chat and other services \
        I use (check memory), search the extensions catalog for the official or \
        best-maintained connectors and put them in front of me with offer_options (install / sign_in buttons). Once I've signed in, \
        verify each one works with a real call.
        """, origin: "Dashboard")
    }

    private func send() {
        let text = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let chief = Crew.shared.agents.first(where: \.isChief) else { return }
        ask = ""
        flash("\(chief.name) is on it…")
        Crew.shared.session(for: chief).run("For my Dashboard page (use the `dashboard` tool; give it a source so it stays fresh): \(text)", origin: "Dashboard")
    }

    private var suggestions: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(Dashboard.recipes, id: \.id) { r in
                SuggestionCell(recipe: r) { r.prompt.isEmpty ? add(r) : (recipeDraft = r) }
            }
        }
    }
}

private struct SuggestionCell: View {
    let recipe: Dashboard.Recipe
    let pick: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                IconTile(symbol: recipe.icon, size: 26)
                Text(recipe.title).text(.bodyMedium).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2).opacity(hover ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 46)
            .board(padding: 0, radius: 14, hover: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private struct RecipeBox: Identifiable { let recipe: Dashboard.Recipe; var id: String { recipe.id } }

// MARK: Grid (4 columns). Drag a card to reorder; drag its corner to resize. Every change autosaves.

private struct DashGrid: View {
    let widgets: [DashWidget]
    let onEdit: (DashWidget) -> Void
    @State private var dragging: String?

    static let gap: CGFloat = 12
    static let rowUnit: CGFloat = 173
    static func span(_ size: String) -> Int { ["s": 1, "m": 2, "l": 2, "wide": 4, "full": 4][size] ?? 2 }
    static func tall(_ size: String) -> Bool { size == "l" || size == "full" }
    static func cols(_ w: DashWidget) -> Int { max(1, min(4, w.cols ?? span(w.size))) }
    static func rows(_ w: DashWidget) -> Int { max(1, min(4, w.rows ?? (tall(w.size) ? 2 : 1))) }
    static func height(rows: Int) -> CGFloat { CGFloat(rows) * rowUnit + CGFloat(rows - 1) * gap }

    var body: some View {
        GeometryReader { geo in
            let unit = (geo.size.width - Self.gap * 3) / 4
            VStack(spacing: Self.gap) {
                ForEach(pack(), id: \.first?.id) { row in
                    let height = Self.height(rows: row.map(Self.rows).max() ?? 1)
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(row) { w in
                            let span = CGFloat(Self.cols(w))
                            WidgetCard(widget: w, onEdit: { onEdit(w) }, unit: unit)
                                .frame(width: unit * span + Self.gap * (span - 1), height: Self.height(rows: Self.rows(w)), alignment: .top)
                                .opacity(dragging == w.id ? 0.45 : 1)
                                .onDrag {
                                    dragging = w.id
                                    return NSItemProvider(object: w.id as NSString)
                                }
                                .onDrop(of: [.text], delegate: WidgetDrop(target: w.id, dragging: $dragging))
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(height: height, alignment: .top)
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: widgets.map(\.id))
            .background(GeometryReader { g in Color.clear.preference(key: GridHeight.self, value: g.size.height) })
        }
        .frame(height: gridHeight)
        .onPreferenceChange(GridHeight.self) { gridHeight = max(10, $0) }
    }
    @State private var gridHeight: CGFloat = 400

    private func pack() -> [[DashWidget]] {
        var rows: [[DashWidget]] = []
        var cur: [DashWidget] = [], used = 0
        for w in widgets {
            let s = Self.cols(w)
            if used + s > 4, !cur.isEmpty { rows.append(cur); cur = []; used = 0 }
            cur.append(w); used += s
        }
        if !cur.isEmpty { rows.append(cur) }
        return rows
    }
}

private struct GridHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Live reorder while dragging a card over another; the order is saved as it changes.
private struct WidgetDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target, let to = Dashboard.shared.widgets.firstIndex(where: { $0.id == target }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { Dashboard.shared.move(d, to: to) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
    func dropExited(info: DropInfo) {}
}

/// Bottom-right corner grip: drag to resize in grid steps (1–4 columns × 1–4 rows).
private struct ResizeGrip: View {
    let widget: DashWidget
    let unit: CGFloat
    @State private var start: (cols: Int, rows: Int)?
    @State private var hover = false

    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(hover ? DS.ink : DS.ink3)
            .frame(width: 22, height: 22)
            .background(Circle().fill(hover ? DS.tile : .clear))
            .contentShape(Rectangle())
            .onHover { h in hover = h; if h { NSCursor.crosshair.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { g in
                    let s = start ?? (DashGrid.cols(widget), DashGrid.rows(widget))
                    if start == nil { start = s }
                    let c = max(1, min(4, s.cols + Int((g.translation.width / (unit + DashGrid.gap)).rounded())))
                    let r = max(1, min(4, s.rows + Int((g.translation.height / (DashGrid.rowUnit + DashGrid.gap)).rounded())))
                    if c != DashGrid.cols(widget) || r != DashGrid.rows(widget) {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { Dashboard.shared.update(widget.id) { $0.cols = c; $0.rows = r } }
                    }
                }
                .onEnded { _ in start = nil })
            .help("Drag to resize")
    }
}

// MARK: Card

private struct WidgetCard: View {
    let widget: DashWidget
    let onEdit: () -> Void
    var unit: CGFloat = 200
    @ObservedObject var dash = Dashboard.shared
    @State private var hover = false

    /// Widgets keep one ink: the system accent, unless an agent chose a colour for its data.
    var accent: Color { widget.accent.flatMap { Color(hex: $0) } ?? DS.accent }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: widget.icon ?? "square.dashed").font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3)
                Text(widget.title).text(.label).lineLimit(1)
                Spacer(minLength: 4)
                if dash.refreshing.contains(widget.id) { StatusDot(color: DS.accent, pulse: true, size: 6).help("Refreshing") }
                else if let e = widget.error { StatusDot(color: DS.amber, size: 6).help(e) }
                if let src = widget.source, src.type != "push", !dash.refreshing.contains(widget.id) {
                    Button { Task { await dash.refresh(widget.id) } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.icon(20)).opacity(hover ? 1 : 0).help("Refresh now")
                }
                menu.opacity(hover ? 1 : 0)
            }
            .frame(height: 20)
            WidgetBody(widget: widget, accent: accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let e = widget.error ?? widget.setupNeeded, !dash.refreshing.contains(widget.id) { WidgetFix(widget: widget, error: e) }
            if let acts = widget.actions, !acts.isEmpty {
                HStack(spacing: 6) {
                    ForEach(acts, id: \.self) { a in
                        Button(a.label) { run(a) }.buttonStyle(.pill(.secondary, small: true))
                    }
                    Spacer()
                }
            }
            footer
        }
        .padding(16)
        .background(shape.fill(DS.board))
        .overlay(alignment: .bottomTrailing) { ResizeGrip(widget: widget, unit: unit).padding(5).opacity(hover ? 1 : 0) }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .contextMenu { menuItems }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if let r = widget.lastRefresh { Text("updated \(r.formatted(.relative(presentation: .named)))") }
            else if widget.source == nil { Text(widget.kind) }
            if let o = widget.owner, let a = Crew.shared.agents.first(where: { $0.id == o }) { Text("· \(a.name)") }
            if let s = widget.source, s.type != "push" { Text("· \(s.type)") }
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(DS.ink3).lineLimit(1)
    }

    private var menu: some View {
        Menu { menuItems } label: { Image(systemName: "ellipsis").font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Widget options")
    }

    @ViewBuilder private var menuItems: some View {
        if widget.source != nil || widget.kind == "weather" {
            Button { Task { await dash.refresh(widget.id) } } label: { Label("Refresh now", systemImage: "arrow.clockwise") }
        }
        Button { onEdit() } label: { Label("Edit…", systemImage: "slider.horizontal.3") }
        Menu("Size") {
            ForEach([("s", "Small"), ("m", "Medium"), ("l", "Large"), ("wide", "Wide"), ("full", "Full")], id: \.0) { k, label in
                Button { dash.update(widget.id) { $0.size = k; $0.cols = nil; $0.rows = nil } } label: { Text(label + (widget.size == k ? " ✓" : "")) }
            }
        }
        Button { move(-1) } label: { Label("Move earlier", systemImage: "arrow.left") }
        Button { move(1) } label: { Label("Move later", systemImage: "arrow.right") }
        Divider()
        Button(role: .destructive) { dash.remove(widget.id) } label: { Label("Remove", systemImage: "trash") }
    }

    private func move(_ d: Int) {
        guard let i = dash.widgets.firstIndex(where: { $0.id == widget.id }) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dash.move(widget.id, to: i + d) }
    }

    private func run(_ a: DashAction) {
        let crew = Crew.shared
        guard let agent = a.agent.flatMap({ crew.agent(named: $0) }) ?? widget.owner.flatMap({ id in crew.agents.first { $0.id == id } }) ?? crew.agents.first(where: \.isChief) else { return }
        crew.session(for: agent).run("\(a.prompt)\n(From the \"\(widget.title)\" dashboard widget [\(widget.id)]; update it with `dashboard` if the result changes what it shows.)", origin: "Dashboard")
    }
}

// MARK: Renderers

private func str(_ d: [String: Any], _ k: String) -> String? {
    guard let v = d[k], !(v is NSNull) else { return nil }
    if let s = v as? String { return s.isEmpty ? nil : s }
    if let n = v as? NSNumber { return n.stringValue }
    return "\(v)"
}
private func num(_ d: [String: Any], _ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue ?? (d[k] as? String).flatMap(Double.init) }
private func when(_ s: String?) -> Date? { s.flatMap { Alarms.parseWhen($0) } }
private func open(_ s: String?) {
    guard let s, !s.isEmpty else { return }
    if s.hasPrefix("/") || s.hasPrefix("~") { NSWorkspace.shared.open(URL(fileURLWithPath: (s as NSString).expandingTildeInPath)) }
    else if let u = URL(string: s) { NSWorkspace.shared.open(u) }
}

private struct WidgetBody: View {
    let widget: DashWidget
    let accent: Color
    var body: some View {
        let d = widget.dataObject
        switch widget.kind {
        case "notes": NotesBody(widget: widget)
        case "markdown": ScrollView { MarkdownView(text: str(d, "text") ?? "", fontSize: 12.5) }
        case "list": ListBody(items: d["items"] as? [[String: Any]] ?? [], accent: accent)
        case "events": EventsBody(items: d["items"] as? [[String: Any]] ?? [], accent: accent)
        case "checklist": ChecklistBody(widget: widget, accent: accent)
        case "metric": MetricBody(d: d, accent: accent)
        case "chart": ChartBody(d: d, accent: accent)
        case "kv": KVBody(rows: d["rows"] as? [[String: Any]] ?? [])
        case "counter": CounterBody(widget: widget, accent: accent)
        case "progress": ProgressBody(value: num(d, "value") ?? 0, label: str(d, "label"), accent: accent)
        case "countdown": CountdownBody(target: when(str(d, "target")), label: str(d, "label"), accent: accent)
        case "image": ImageBody(d: d)
        case "html": HTMLWidget(html: str(d, "html") ?? "").clipShape(RoundedRectangle(cornerRadius: 8))
        case "weather": WeatherBody(d: d, accent: accent, widget: widget)
        case "activity": ActivityBody()
        case "reminders": RemindersBody(accent: accent)
        case "people": PeopleBody()
        default: Text(widget.data).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2)
        }
    }
}

private struct EmptyHint: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(DS.ink3).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

private struct NotesBody: View {
    let widget: DashWidget
    @State private var text = ""
    @State private var loaded = false
    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12.5)).scrollContentBackground(.hidden)
            .onAppear { if !loaded { text = str(widget.dataObject, "text") ?? ""; loaded = true } }
            .onChange(of: text) { _, t in Dashboard.shared.patchData(widget.id, ["text": t]) }
            .onChange(of: widget.data) { _, _ in let t = str(widget.dataObject, "text") ?? ""; if t != text { text = t } }
    }
}

private struct ListBody: View {
    let items: [[String: Any]]
    let accent: Color
    var body: some View {
        if items.isEmpty { EmptyHint(text: "Nothing right now") } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(0..<items.count, id: \.self) { i in
                        let it = items[i]
                        Button { open(str(it, "url")) } label: {
                            HStack(alignment: .top, spacing: 9) {
                                if let img = str(it, "image"), let u = URL(string: img) {
                                    AsyncImage(url: u) { $0.resizable().scaledToFill() } placeholder: { Color.primary.opacity(0.05) }
                                        .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
                                } else if let ic = str(it, "icon") {
                                    Image(systemName: ic).font(.system(size: 12)).foregroundStyle(accent).frame(width: 18)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(str(it, "title") ?? "—").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                        if let b = str(it, "badge") { DashBadge(text: b, accent: accent) }
                                        Spacer(minLength: 0)
                                        if let t = when(str(it, "time")) { Text(t.formatted(.relative(presentation: .named))).font(.system(size: 10)).foregroundStyle(DS.ink3) }
                                    }
                                    if let s = str(it, "subtitle") { Text(s).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(1) }
                                    if let s = str(it, "detail") { Text(s).font(.system(size: 11)).foregroundStyle(DS.ink3).lineLimit(2) }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct DashBadge: View {
    let text: String
    let accent: Color
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(accent)
            .padding(.horizontal, 6).frame(height: 17)
            .background(Capsule(style: .continuous).fill(accent.opacity(0.11)))
    }
}

private struct EventsBody: View {
    let items: [[String: Any]]
    let accent: Color
    var body: some View {
        if items.isEmpty { EmptyHint(text: "Nothing coming up") } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(0..<items.count, id: \.self) { i in
                        let it = items[i]
                        let start = when(str(it, "start"))
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(start.map { Calendar.current.isDateInToday($0) ? $0.formatted(date: .omitted, time: .shortened) : $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "—")
                                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                                if let s = start { Text(s.formatted(.relative(presentation: .numeric))).font(.system(size: 9.5)).foregroundStyle(DS.ink3) }
                            }
                            .frame(width: 62, alignment: .trailing)
                            Capsule().fill(i == 0 ? accent : DS.lineStrong).frame(width: 2)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(str(it, "title") ?? "—").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                    if let b = str(it, "badge") { DashBadge(text: b, accent: accent) }
                                }
                                if let l = str(it, "location") { Label(l, systemImage: "mappin.and.ellipse").font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1) }
                                if let n = str(it, "note") { Text(n).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(3) }
                            }
                            Spacer(minLength: 0)
                            if let u = str(it, "url") { Button { open(u) } label: { Image(systemName: "arrow.up.right.square") }.buttonStyle(.borderless).help("Open link") }
                        }
                    }
                }
            }
        }
    }
}

private struct ChecklistBody: View {
    let widget: DashWidget
    let accent: Color
    @State private var newItem = ""
    var body: some View {
        let items = widget.dataObject["items"] as? [[String: Any]] ?? []
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<items.count, id: \.self) { i in
                        let done = items[i]["done"] as? Bool ?? false
                        HStack(spacing: 8) {
                            Button { toggle(i, items) } label: {
                                Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? accent : .secondary)
                            }.buttonStyle(.plain).help(done ? "Mark as not done" : "Mark as done")
                            Text(str(items[i], "text") ?? "").font(.system(size: 12.5)).strikethrough(done).foregroundStyle(done ? .tertiary : .primary)
                            Spacer()
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 10)).foregroundStyle(DS.ink3)
                TextField("Add", text: $newItem).textFieldStyle(.plain).font(.system(size: 12)).onSubmit {
                    let t = newItem.trimmingCharacters(in: .whitespaces); guard !t.isEmpty else { return }
                    Dashboard.shared.patchData(widget.id, ["items": items + [["text": t, "done": false]]]); newItem = ""
                }
            }
        }
    }
    private func toggle(_ i: Int, _ items: [[String: Any]]) {
        var items = items
        items[i]["done"] = !(items[i]["done"] as? Bool ?? false)
        Dashboard.shared.patchData(widget.id, ["items": items])
    }
}

private struct MetricBody: View {
    let d: [String: Any]
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let l = str(d, "label") { Text(l).text(.caption) }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(str(d, "value") ?? "—").text(.number(30)).minimumScaleFactor(0.5).lineLimit(1)
                if let u = str(d, "unit") { Text(u).text(.caption) }
                Spacer(minLength: 4)
                if let delta = str(d, "delta") {
                    Chip(text: delta, tint: delta.hasPrefix("-") ? DS.green : delta.hasPrefix("+") ? DS.amber : nil,
                         symbol: delta.hasPrefix("-") ? "arrow.down.right" : delta.hasPrefix("+") ? "arrow.up.right" : nil)
                }
            }
            let trend = (d["trend"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
            if trend.count > 1 { GlowLine(values: trend, tint: accent, area: true).frame(maxHeight: 60) }
            if let n = str(d, "note") { Text(n).text(.caption, DS.ink3).lineLimit(2) }
            Spacer(minLength: 0)
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    let accent: Color
    var body: some View {
        Chart(values.indices, id: \.self) { i in
            LineMark(x: .value("i", i), y: .value("v", values[i])).interpolationMethod(.catmullRom).foregroundStyle(accent).lineStyle(StrokeStyle(lineWidth: 2))
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartYScale(domain: (values.min() ?? 0)...(max((values.max() ?? 1), (values.min() ?? 0) + 0.0001)))
    }
}

private struct ChartBody: View {
    let d: [String: Any]
    let accent: Color
    var body: some View {
        let series = (d["series"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
        let labels = (d["labels"] as? [Any] ?? []).map { "\($0)" }
        let bar = str(d, "style") == "bar"
        if series.isEmpty { EmptyHint(text: "No data yet") } else {
            Chart(series.indices, id: \.self) { i in
                let x = i < labels.count ? labels[i] : "\(i + 1)"
                let y = PlottableValue.value(str(d, "unit") ?? "value", series[i])
                if bar {
                    BarMark(x: .value("x", x), y: y, width: .ratio(0.55))
                        .foregroundStyle(i == series.count - 1 ? AnyShapeStyle(accent) : AnyShapeStyle(accent.opacity(0.28)))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                } else {
                    AreaMark(x: .value("x", x), y: y).interpolationMethod(.catmullRom)
                        .foregroundStyle(LinearGradient(colors: [accent.opacity(0.22), accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("x", x), y: y).interpolationMethod(.catmullRom)
                        .foregroundStyle(accent).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .shadow(color: accent.opacity(0.45), radius: 5, y: 2)
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(DS.line)
                AxisValueLabel().font(.system(size: 9.5, design: .monospaced)).foregroundStyle(DS.ink3) } }
            .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.system(size: 9.5, design: .monospaced)).foregroundStyle(DS.ink3) } }
        }
    }
}

private struct KVBody: View {
    let rows: [[String: Any]]
    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(0..<rows.count, id: \.self) { i in
                    HStack {
                        Text(str(rows[i], "key") ?? "").font(.system(size: 12)).foregroundStyle(DS.ink2)
                        Spacer()
                        Text(str(rows[i], "value") ?? "").font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                    }
                    if i < rows.count - 1 { Divider().opacity(0.3) }
                }
            }
        }
    }
}

private struct CounterBody: View {
    let widget: DashWidget
    let accent: Color
    var body: some View {
        let d = widget.dataObject
        let v = num(d, "value") ?? 0, goal = num(d, "goal")
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(DS.well, lineWidth: 7)
                Circle().trim(from: 0, to: goal.map { min(1, v / max($0, 1)) } ?? 0)
                    .stroke(accent.gradient, style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: v)
                VStack(spacing: 0) {
                    Text("\(Int(v))").font(.system(size: 22, weight: .medium))
                    if let g = goal { Text("of \(Int(g))").font(.system(size: 9.5)).foregroundStyle(DS.ink2) }
                }
            }
            .frame(width: 78, height: 78)
            VStack(alignment: .leading, spacing: 8) {
                Text([str(d, "unit"), str(d, "label")].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(DS.ink2)
                HStack(spacing: 8) {
                    Button { Dashboard.shared.patchData(widget.id, ["value": max(0, v - 1)]) } label: { Image(systemName: "minus") }.help("Decrease")
                    Button { Dashboard.shared.patchData(widget.id, ["value": v + 1]) } label: { Image(systemName: "plus") }.keyboardShortcut(.defaultAction).help("Increase")
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }
}

private struct ProgressBody: View {
    let value: Double
    let label: String?
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Int(min(1, max(0, value)) * 100))%").font(.system(size: 28, weight: .medium))
            SegmentMeter(fraction: min(1, max(0, value)), segments: 24, tint: accent, height: 8)
            if let l = label { Text(l).font(.system(size: 11.5)).foregroundStyle(DS.ink2) }
            Spacer(minLength: 0)
        }
    }
}

private struct CountdownBody: View {
    let target: Date?
    let label: String?
    let accent: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                if let t = target {
                    let s = max(0, Int(t.timeIntervalSince(ctx.date)))
                    Text(s >= 86_400 ? "\(s / 86_400)d \(s % 86_400 / 3600)h" : String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60))
                        .font(.system(size: 28, weight: .medium)).monospacedDigit()
                    Text(t.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(DS.ink2)
                } else { Text("No target").foregroundStyle(DS.ink3) }
                if let l = label { Text(l).font(.system(size: 12)).foregroundStyle(accent) }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ImageBody: View {
    let d: [String: Any]
    var body: some View {
        VStack(spacing: 4) {
            if let p = str(d, "path"), let img = NSImage(contentsOfFile: (p as NSString).expandingTildeInPath) {
                Image(nsImage: img).resizable().scaledToFit()
            } else if let s = str(d, "url"), let u = URL(string: s) {
                AsyncImage(url: u) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
            }
            if let c = str(d, "caption") { Text(c).font(.system(size: 11)).foregroundStyle(DS.ink2) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HTMLWidget: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.setValue(false, forKey: "drawsBackground")
        v.loadHTMLString(wrap(html), baseURL: nil)
        context.coordinator.last = html
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        if context.coordinator.last != html { context.coordinator.last = html; v.loadHTMLString(wrap(html), baseURL: nil) }
    }
    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var last = "" }
    private func wrap(_ h: String) -> String {
        h.lowercased().contains("<html") ? h : "<html><head><meta charset='utf-8'><style>body{margin:0;font:13px -apple-system;color:#eee;background:transparent}</style></head><body>\(h)</body></html>"
    }
}

private struct WeatherBody: View {
    let d: [String: Any]
    let accent: Color
    let widget: DashWidget
    var body: some View {
        let cur = d["current"] as? [String: Any] ?? [:]
        let daily = d["daily"] as? [String: Any] ?? [:]
        if cur.isEmpty {
            EmptyHint(text: str(d, "location") == nil ? "Set a location (Edit…)" : "Loading…")
        } else {
            let (sym, desc) = Dashboard.weatherSymbol((cur["weather_code"] as? NSNumber)?.intValue ?? 0)
            // Sized to fit a one-row card.
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Image(systemName: sym).symbolRenderingMode(.multicolor).font(.system(size: 28))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Int((num(cur, "temperature_2m") ?? 0).rounded()))°").font(.system(size: 22, weight: .medium))
                        Text("\(desc) · feels \(Int((num(cur, "apparent_temperature") ?? 0).rounded()))°").font(.system(size: 11)).foregroundStyle(DS.ink2)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(str(d, "place") ?? str(d, "location") ?? "").font(.system(size: 11.5, weight: .medium))
                        Text("wind \(Int(num(cur, "wind_speed_10m") ?? 0)) km/h · \(Int(num(cur, "relative_humidity_2m") ?? 0))%").font(.system(size: 10)).foregroundStyle(DS.ink3)
                    }
                }
                let days = (daily["time"] as? [String] ?? []).prefix(5)
                let maxs = daily["temperature_2m_max"] as? [Any] ?? [], mins = daily["temperature_2m_min"] as? [Any] ?? []
                let codes = daily["weather_code"] as? [Any] ?? []
                HStack(spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                        VStack(spacing: 1) {
                            Text(i == 0 ? "Today" : (Alarms.parseWhen(day)?.formatted(.dateTime.weekday(.abbreviated)) ?? day)).font(.system(size: 10)).foregroundStyle(DS.ink2)
                            Image(systemName: Dashboard.weatherSymbol((codes[safe: i] as? NSNumber)?.intValue ?? 0).0).symbolRenderingMode(.hierarchical).foregroundStyle(DS.ink2).font(.system(size: 12)).frame(height: 15)
                            Text("\(Int(((maxs[safe: i] as? NSNumber)?.doubleValue ?? 0).rounded()))° \(Int(((mins[safe: i] as? NSNumber)?.doubleValue ?? 0).rounded()))°")
                                .font(.system(size: 10)).foregroundStyle(DS.ink2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

private struct ActivityBody: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let chief = Crew.shared.agents.first(where: \.isChief)
            let lines = chief.map { MemoryStore.shared.recentActivity(for: $0, limit: 12) }?.split(separator: "\n").reversed().map(String.init) ?? []
            if lines.isEmpty { EmptyHint(text: "No activity yet") } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<lines.count, id: \.self) { i in
                            Text(lines[i]).font(.system(size: 11.5)).foregroundStyle(i == 0 ? .primary : .secondary).lineLimit(2)
                        }
                    }
                }
            }
        }
    }
}

private struct RemindersBody: View {
    @ObservedObject var alarms = Alarms.shared
    let accent: Color
    var body: some View {
        if alarms.upcoming.isEmpty { EmptyHint(text: "No reminders — ask an agent to set one") } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(alarms.upcoming) { a in
                        HStack(spacing: 8) {
                            Image(systemName: a.kind == "alarm" ? "alarm" : "bell").font(.system(size: 11)).foregroundStyle(accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text("\(a.due.formatted(date: Calendar.current.isDateInToday(a.due) ? .omitted : .abbreviated, time: .shortened))\(a.repeatRule.map { " · \($0.replacingOccurrences(of: "every:", with: "every ") + ($0.hasPrefix("every:") ? "m" : ""))" } ?? "")")
                                    .font(.system(size: 10.5)).foregroundStyle(DS.ink2)
                            }
                            Spacer()
                            Button { alarms.remove(a.id) } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.borderless).help("Delete this alarm").foregroundStyle(DS.ink3)
                        }
                    }
                }
            }
        }
    }
}

private struct PeopleBody: View {
    @ObservedObject var people = People.shared
    var body: some View {
        if people.people.isEmpty { EmptyHint(text: "Add people in Memory › People") } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(people.people) { p in
                        HStack(spacing: 9) {
                            PersonAvatar(person: p, size: 28)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(p.name).font(.system(size: 12.5, weight: .medium))
                                if !p.relation.isEmpty { Text(p.relation).font(.system(size: 10.5)).foregroundStyle(DS.ink2) }
                            }
                            Spacer()
                            if let b = p.birthday { Text("🎂 \(b)").font(.system(size: 10)).foregroundStyle(DS.ink3) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: Editor

private struct WidgetEditor: View {
    let original: DashWidget?
    let done: () -> Void
    @State private var title = ""
    @State private var kind = "markdown"
    @State private var size = "m"
    @State private var icon = ""
    @State private var sourceType = "agent"
    @State private var prompt = ""
    @State private var script = ""
    @State private var url = ""
    @State private var path = ""
    @State private var tool = ""
    @State private var args = "{}"
    @State private var every = 60
    @State private var auto = false
    @State private var location = ""
    @State private var dataJSON = "{}"
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New widget" : "Edit \(original!.title)").font(.system(size: 15, weight: .medium))
            Form {
                TextField("Title", text: $title)
                Picker("Kind", selection: $kind) { ForEach(Dashboard.kinds.keys.sorted(), id: \.self) { Text($0) } }
                Picker("Size", selection: $size) { Text("Small").tag("s"); Text("Medium").tag("m"); Text("Large").tag("l"); Text("Wide").tag("wide"); Text("Full").tag("full") }
                TextField("Icon (SF Symbol)", text: $icon)
                if kind == "weather" {
                    TextField("Location", text: $location, prompt: Text("e.g. London"))
                } else if !["activity", "reminders", "people", "notes", "checklist", "counter"].contains(kind) {
                    Picker("Data comes from", selection: $sourceType) {
                        Text("An agent").tag("agent"); Text("A script").tag("script"); Text("A URL (JSON)").tag("url"); Text("An MCP tool").tag("mcp"); Text("Push (API / webhook)").tag("push")
                    }
                    switch sourceType {
                    case "agent": TextField("What should the agent fetch or compute?", text: $prompt, axis: .vertical).lineLimit(3...8)
                    case "script": TextField("zsh — prints JSON", text: $script, axis: .vertical).lineLimit(3...8).font(.system(size: 12, design: .monospaced))
                    case "url": TextField("URL", text: $url); TextField("JSON path (optional)", text: $path, prompt: Text("e.g. data.items"))
                    case "mcp":
                        Picker("Tool", selection: $tool) {
                            Text("Choose…").tag("")
                            ForEach(MCPHub.shared.toolDefinitions().compactMap { $0["name"] as? String }, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Arguments (JSON)", text: $args).font(.system(size: 12, design: .monospaced))
                        TextField("JSON path (optional)", text: $path)
                    default: Text("Send data to POST /api/widgets/<id>/data (see Connect).").font(.system(size: 11)).foregroundStyle(DS.ink2)
                    }
                    if sourceType == "agent" { Toggle("Refresh on its own (each refresh is a model call)", isOn: $auto) }
                    if sourceType != "push", sourceType != "agent" || auto { Stepper("Refresh every \(every) min", value: $every, in: 1...1440, step: every < 15 ? 1 : 15) }
                }
                if original != nil, kind != "weather" {
                    TextField("Data (JSON)", text: $dataJSON, axis: .vertical).lineLimit(3...10).font(.system(size: 11, design: .monospaced))
                    Text(Dashboard.kinds[kind] ?? "").font(.system(size: 10.5)).foregroundStyle(DS.ink2)
                }
            }
            .formStyle(.grouped)
            if !error.isEmpty { Text(error).font(.system(size: 11)).foregroundStyle(DS.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(original == nil ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction).disabled(title.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: load)
    }

    private func load() {
        guard let w = original else { return }
        title = w.title; kind = w.kind; size = w.size; icon = w.icon ?? ""
        let d = w.dataObject
        location = d["location"] as? String ?? ""
        dataJSON = w.data
        if let s = w.source {
            sourceType = s.type; prompt = s.prompt ?? ""; script = s.script ?? ""; url = s.url ?? ""; path = s.path ?? ""
            tool = s.tool ?? ""; args = s.args ?? "{}"; every = max(1, (s.every ?? 3600) / 60); auto = (s.every ?? 0) > 0
        } else { sourceType = "push" }
    }

    private func save() {
        let d = Dashboard.shared
        var src: DashSource?
        if kind == "weather" { src = DashSource(type: "push", every: every * 60) }
        else if !["activity", "reminders", "people", "notes", "checklist", "counter"].contains(kind) {
            var s = DashSource(type: sourceType, every: sourceType == "agent" && !auto ? nil : every * 60)
            switch sourceType {
            case "agent": s.prompt = prompt
            case "script": s.script = script
            case "url": s.url = url; s.path = path.isEmpty ? nil : path
            case "mcp": s.tool = tool; s.args = args; s.path = path.isEmpty ? nil : path
            default: break
            }
            src = sourceType == "push" ? nil : s
        }
        if let w = original {
            var data: Any? = nil
            if dataJSON != w.data {
                guard let o = try? JSONSerialization.jsonObject(with: Data(dataJSON.utf8)) else { error = "Data isn't valid JSON."; return }
                data = o
            }
            d.update(w.id) { x in
                x.title = title; x.kind = kind; x.size = size; x.icon = icon.isEmpty ? nil : icon
                x.source = kind == "weather" ? x.source : src
            }
            if let data { d.setData(w.id, data) }
            if kind == "weather", location != (w.dataObject["location"] as? String ?? "") { d.patchData(w.id, ["location": location]); Task { await d.refresh(w.id) } }
        } else {
            var w = DashWidget(id: "", title: title, kind: kind, size: size, icon: icon.isEmpty ? nil : icon)
            w.source = kind == "weather" ? nil : src
            if kind == "weather" { w.data = Dashboard.json(["location": location]) }
            if kind == "checklist" { w.data = #"{"items": []}"# }
            if kind == "counter" { w.data = #"{"value": 0, "reset": "daily"}"# }
            d.add(w)
        }
        done()
    }
}

private struct RecipeSheet: View {
    let recipe: Dashboard.Recipe
    let done: () -> Void
    @State private var prompt = ""
    @State private var location = ""
    @State private var auto = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(recipe.title, systemImage: recipe.icon).font(.system(size: 15, weight: .medium))
            if recipe.kind == "weather" {
                TextField("City", text: $location, prompt: Text("e.g. London")).textFieldStyle(.tile)
            } else {
                Text("An agent runs this and fills the widget. Edit it to fit you:").font(.system(size: 12)).foregroundStyle(DS.ink2)
                TextEditor(text: $prompt).font(.system(size: 12.5)).frame(height: 150).scrollContentBackground(.hidden)
                    .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(DS.board))
                Toggle("Refresh on its own every \(recipe.every / 60) minutes (each refresh is a model call)", isOn: $auto).font(.system(size: 12))
                if !recipe.extra.isEmpty { Text(recipe.extra).font(.system(size: 11)).foregroundStyle(DS.amber) }
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Add") {
                    if recipe.kind == "weather" {
                        var r = recipe; r.data = Dashboard.json(["location": location])
                        Dashboard.shared.addRecipe(r)
                    } else { Dashboard.shared.addRecipe(recipe, prompt: prompt, every: auto ? recipe.every : nil) }
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recipe.kind == "weather" ? location.isEmpty : prompt.isEmpty)
            }
        }
        .padding(20).frame(width: 500)
        .onAppear { prompt = recipe.prompt }
    }
}

private struct ConnectPopover: View {
    @ObservedObject var dash = Dashboard.shared
    @ObservedObject var gw = Gateway.shared
    @State private var reveal = false
    var body: some View {
        let base = "http://127.0.0.1:\(gw.port)/api"
        let exe = Bundle.main.executablePath ?? "/Applications/SquadDive.app/Contents/MacOS/SquadDive"
        VStack(alignment: .leading, spacing: 12) {
            Text("Let other agents program this dashboard").font(.system(size: 13, weight: .medium))
            row("MCP (Claude Code, Codex, Claude Desktop…)", "claude mcp add squaddive -- \"\(exe)\" --mcp")
            row("HTTP API", "curl -H 'Authorization: Bearer \(reveal ? dash.apiToken : "<token>")' \(base)/widgets")
            row("Push data to a widget (webhooks, scripts, Zapier…)", "curl -X POST -H 'Authorization: Bearer \(reveal ? dash.apiToken : "<token>")' -d '{\"data\":{\"value\":42}}' \(base)/widgets/<id>/data")
            HStack {
                Button(reveal ? "Hide token" : "Show token") { reveal.toggle() }
                Button("Copy token") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(dash.apiToken, forType: .string) }
                Button("Rotate") { dash.rotateToken() }
                Spacer()
            }
            .controlSize(.small)
            Text("Listens on this Mac only. A tunnel (Settings › Channels) makes it reachable from outside — the token is still required.")
                .font(.system(size: 10.5)).foregroundStyle(DS.ink2)
        }
        .padding(16).frame(width: 520)
    }
    private func row(_ title: String, _ cmd: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(DS.ink2)
            HStack(alignment: .top) {
                Text(cmd).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(3)
                Spacer()
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(cmd.replacingOccurrences(of: "<token>", with: dash.apiToken), forType: .string) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy")
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(DS.board))
        }
    }
}

/// Shown on a widget whose source fails: the one-click fix (sign in, allow access) or "Fix with SquadDive".
struct WidgetFix: View {
    let widget: DashWidget
    let error: String
    @State private var busy = false
    @State private var note = ""

    private var server: String? {
        guard let t = widget.source?.tool, t.hasPrefix("mcp__") else { return nil }
        return t.dropFirst(5).components(separatedBy: "__").first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if widget.error != nil { Text(error).font(.system(size: 10.5)).foregroundStyle(DS.amber).lineLimit(2) }
            HStack(spacing: 6) {
                if let fix = widget.fix, let a = fix.actions.first {
                    pill(a.label, primary: true) {
                        let r = await Offers.perform(a, offer: fix, session: nil)
                        _ = await Dashboard.shared.refresh(widget.id)
                        return r
                    }
                } else if let server, error.contains("sign-in") || error.lowercased().contains("unauthorized") {
                    pill("Sign in to \(server)", primary: true) {
                        let r = await Offers.perform(Offer.Action(label: "", kind: "sign_in", value: server), offer: Offer(title: "", actions: []), session: nil)
                        _ = await Dashboard.shared.refresh(widget.id)
                        return r
                    }
                } else if let server, error.contains("isn't installed") {
                    pill("Install \(server)", primary: true) {
                        await Offers.perform(Offer.Action(label: "", kind: "install", value: server), offer: Offer(title: "", actions: []), session: nil)
                    }
                } else if let o = Offers.fromError(tool: widget.source?.tool ?? "", text: error), let a = o.actions.first {
                    pill(a.label, primary: true) { await Offers.perform(a, offer: o, session: nil) }
                }
                pill(widget.error == nil ? "Set up with \(Crew.chiefName)" : "Fix with \(Crew.chiefName)", primary: widget.fix == nil && widget.error == nil) {
                    await Offers.perform(Offer.Action(label: "", kind: "prompt",
                        value: "The dashboard widget “\(widget.title)” (id \(widget.id)) can't show real data yet: \(error). Fix it end to end — install/sign in to what it needs (use offer_options if I have to click something) or repair its source — then refresh it and confirm it shows data."),
                        offer: Offer(title: "", actions: []), session: nil)
                }
            }
            if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(DS.ink2).lineLimit(2) }
        }
    }

    private func pill(_ label: String, primary: Bool = false, _ act: @escaping () async -> String) -> some View {
        Button {
            guard !busy else { return }
            busy = true
            Task { note = await act(); busy = false }
        } label: {
            Text(label).font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(primary ? DS.accent.opacity(0.8) : Color.primary.opacity(0.1)))
                .foregroundStyle(primary ? Color.white : Color.primary)
        }
        .buttonStyle(.plain).disabled(busy)
    }
}
