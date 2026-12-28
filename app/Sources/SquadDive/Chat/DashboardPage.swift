import SwiftUI

/// The board: what the agents keep an eye on for the user. Empty until they, or the user, put something on it.
struct DashboardPage: View {
    @ObservedObject private var dash = Dashboard.shared
    @ObservedObject private var desk = BoardDesk.shared
    @ObservedObject private var crew = Crew.shared
    @ObservedObject private var beat = Heartbeat.shared
    @ObservedObject private var routines = Routines.shared
    @ObservedObject private var voice = VoiceEngine.shared
    /// What was here as the page opened rises in; what comes later grows.
    @State private var first: Set<String>
    @State private var showIdeas: Bool
    @State private var dragging: String?
    @State private var editing: DashWidget?
    @State private var creating = false
    @State private var recipe: RecipeBox?
    @State private var showConnect = false
    @State private var ask = ""
    @State private var note = ""
    @State private var overTitle = false
    @FocusState private var writing: Bool

    @MainActor init() {
        let widgets = Dashboard.shared.widgets
        _first = State(initialValue: Set(widgets.map { BoardDesk.shared.place($0.id) } + (widgets.isEmpty ? BoardIdeas.available.map(\.id) : [])))
        _showIdeas = State(initialValue: widgets.isEmpty)
    }

    @MainActor private enum Item: @preconcurrency Identifiable {
        case making(BoardDesk.Ask), widget(DashWidget, place: String), idea(BoardIdeas.Idea)
        var id: String {
            switch self {
            case .making(let a): return a.id
            case .widget(_, let place): return place
            case .idea(let i): return i.id
            }
        }
        var span: BoardPacker.Span {
            switch self {
            case .making(let a): return .init(cols: a.answer == nil ? 1 : 2)
            case .widget(let w, _): return w.span
            case .idea: return .init()
            }
        }
        /// What is shown in the place: a change of it is a reveal.
        var face: String { if case .widget(let w, _) = self { return w.id + (Self.making(w) ? "-making" : "") }; return id }
        static func making(_ w: DashWidget) -> Bool { w.blank && w.lastRefresh == nil && w.source?.type == "agent" && Dashboard.shared.refreshing.contains(w.id) }
    }

    private var items: [Item] {
        desk.open.map(Item.making) + dash.widgets.map { Item.widget($0, place: desk.place($0.id)) }
            + (showIdeas || dash.widgets.isEmpty ? BoardIdeas.available.map(Item.idea) : [])
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 34).id("top")
                        VStack(alignment: .leading, spacing: 16) {
                            title
                            grid.background(GeometryReader { g in Color.clear.preference(key: BoardWidth.self, value: g.size.width) })
                        }
                        .padding(.horizontal, 28).padding(.bottom, 18)
                        .frame(maxWidth: 1060 + 56).frame(maxWidth: .infinity)
                    }
                }
                .mask(VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 34) })
                .onChange(of: desk.asks.first?.id) { _, id in if id != nil { withAnimation(Motion.slide) { reader.scrollTo("top", anchor: .top) } } }
            }
            composer
        }
        .onPreferenceChange(BoardWidth.self) { width = $0 }
        .background(Color.clear.contentShape(Rectangle()).contextMenu { pageMenu })
        .sheet(item: $editing) { w in WidgetEditor(original: w) { editing = nil } }
        .sheet(isPresented: $creating) { WidgetEditor(original: nil) { creating = false } }
        .sheet(item: $recipe) { box in RecipeSheet(recipe: box.recipe) { recipe = nil } }
        .onAppear { showIdeas = dash.widgets.isEmpty }
        .onChange(of: dash.widgets.isEmpty) { _, empty in if empty { showIdeas = true } }
    }

    // MARK: Title

    private var title: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 30)) { t in
                Text(DashboardGreeting.greeting(t.date)).font(.system(size: 26, weight: .medium)).tracking(-0.6).foregroundStyle(DS.ink)
            }
            Menu { pageMenu } label: { LineIcon(.plus, size: 15).foregroundStyle(DS.ink2).frame(width: 30, height: 30).background(Circle().fill(DS.board)).contentShape(Circle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Add something yourself")
                .opacity(overTitle ? 1 : 0).accessibilityLabel("Add something yourself")
                .popover(isPresented: $showConnect, arrowEdge: .bottom) { ConnectPopover() }
            Spacer(minLength: 0)
        }
        .frame(height: 33).padding(.leading, 4)
        .contentShape(Rectangle()).onHover { h in withAnimation(.easeOut(duration: 0.15)) { overTitle = h } }
    }

    @ViewBuilder private var pageMenu: some View {
        Section("Built in") {
            ForEach(Dashboard.recipes.filter { $0.prompt.isEmpty }, id: \.id) { r in Button(r.title, systemImage: r.icon) { add(r) } }
        }
        Menu("Kept by an agent", systemImage: "sparkles") {
            ForEach(Dashboard.recipes.filter { !$0.prompt.isEmpty }, id: \.id) { r in Button(r.title, systemImage: r.icon) { recipe = RecipeBox(recipe: r) } }
        }
        Button("Your own…", systemImage: "slider.horizontal.3") { creating = true }
        Divider()
        if beat.running { Text("Checking in") } else if let why = beat.dueReason {
            Button("Check in now", systemImage: "arrow.clockwise") { Task { flash(await beat.beat()) } }.help(why)
        }
        Menu("Learned skills", systemImage: "record.circle") {
            ForEach(routines.all) { r in
                Button("\(r.name)", systemImage: "play.fill") { run(r) }.disabled(!r.inputs.isEmpty)
            }
            if !routines.all.isEmpty { Divider() }
            Button("Teach by showing") { Teach.shared.start() }
        }
        Button("Connect accounts…", systemImage: "link.badge.plus", action: connectAccounts)
        Button("Let other apps add widgets…", systemImage: "point.3.connected.trianglepath.dotted") { showConnect = true }
    }

    // MARK: Grid

    @State private var width: CGFloat = 1000

    private var grid: some View {
        let all = items, unit = BoardGrid.unit(width)
        return BoardGrid {
            ForEach(Array(all.enumerated()), id: \.element.id) { i, item in
                ZStack { tile(item, unit: unit).id(item.face).transition(AnyTransition.reveal.animation(Motion.reveal)) }
                    .layoutValue(key: BoardGrid.SpanKey.self, value: item.span)
                    .opacity(isDragged(item) ? 0.5 : 1)
                    .risesIn(Motion.stagger(i), on: first.contains(item.id))
                    .transition(AnyTransition.grow.animation(Motion.grow))
            }
        }
        .animation(Motion.allowed ? Motion.slide : nil, value: all.map { "\($0.id) \($0.span)" })
        .animation(Motion.allowed ? Motion.reveal : nil, value: all.map(\.face))
    }

    private func isDragged(_ item: Item) -> Bool { if case .widget(let w, _) = item { return dragging == w.id }; return false }

    @ViewBuilder private func tile(_ item: Item, unit: CGFloat) -> some View {
        switch item {
        case .making(let a):
            if let agent = crew.agents.first(where: { $0.id == a.agentID }) {
                MakingTile(agent: agent, title: a.text, answer: a.answer) { withAnimation(Motion.slide) { desk.dismiss(a.id) } }
            }
        case .idea(let i): IdeaTile(title: i.title) { take(i) }
        case .widget(let w, _):
            Group {
                if Item.making(w), let agent = w.keepers.last { MakingTile(agent: agent, title: w.title) }
                else { BoardTile(widget: w, unit: unit) { editing = w } }
            }
            .onDrag { dragging = w.id; return NSItemProvider(object: w.id as NSString) }
            .onDrop(of: [.text], delegate: WidgetDrop(target: w.id, dragging: $dragging))
        }
    }

    // MARK: Adding

    private func add(_ r: Dashboard.Recipe) {
        guard r.kind == "weather" else { dash.addRecipe(r, owner: lead?.id); return }
        let me = AboutYou.shared.details
        guard let place = me.place, !place.isEmpty else { recipe = RecipeBox(recipe: r); return }
        var here = r
        var data: [String: Any] = ["location": place]
        if let lat = me.latitude, let lon = me.longitude { data.merge(["lat": lat, "lon": lon, "resolved": place, "place": place]) { $1 } }
        here.data = Dashboard.json(data)
        dash.addRecipe(here, owner: lead?.id)
    }

    private func take(_ i: BoardIdeas.Idea) {
        guard let r = Dashboard.recipes.first(where: { $0.id == i.id }) else { return }
        showIdeas = true
        add(r)
    }

    private var lead: AgentProfile? { crew.agents.isEmpty ? nil : crew.chief }

    private func run(_ r: Routine) {
        flash("\(r.name)…")
        Task {
            let res = await routines.runAndRecord(r.id)
            flash(res.ok ? "\(r.name): done" : "\(r.name) stopped at step \((res.failedAt ?? 0) + 1)")
        }
    }

    private func connectAccounts() {
        guard let lead else { return }
        flash("\(lead.name) is finding what to connect")
        let s = crew.session(for: lead), brief = """
        Set up my accounts so the dashboard and briefings use real data. Email, calendar, tasks and contacts come from my Google \
        account: connect it with connect_account (`google`) and verify Gmail and Calendar with a real call. For chat and other services \
        I use (check memory), search the extensions catalog for the official or \
        best-maintained connectors and put them in front of me with offer_options (install / sign_in buttons). Once I've signed in, \
        verify each one works with a real call.
        """
        if s.isBusy { s.steer(brief, display: "Connect my accounts") } else { s.run(brief, origin: "Dashboard", keepThread: true, display: "Connect my accounts") }
    }

    /// A line that clears itself.
    private func flash(_ text: String) {
        withAnimation(Motion.up) { note = text }
        Task { try? await Task.sleep(for: .seconds(6)); if note == text { withAnimation(Motion.snap) { note = "" } } }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 8) {
            if !note.isEmpty {
                Text(note).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink).lineLimit(2).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(DS.board)).frame(maxWidth: 560).transition(.fromBelow)
            }
            HStack(spacing: 3) {
                TextField(crew.agents.count == 1 ? "What should \(crew.chief.name) keep an eye on?" : "What should your agents keep an eye on?", text: $ask)
                    .textFieldStyle(.plain).font(.system(size: 13.5)).focused($writing).padding(.leading, 10).padding(.trailing, 6).onSubmit(send)
                ComposerIcon(icon: .talk, label: "Talk", on: voice.state != .idle) { voice.toggle() }
                LiveButton()
            }
            .frame(height: 38)
            .composerBox()
            .contentShape(Rectangle()).onTapGesture { writing = true }
        }
        .padding(.top, 6).padding(.horizontal, 28).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        let text = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, lead != nil else { return }
        ask = ""
        desk.ask(text)
    }
}

struct RecipeBox: Identifiable { let recipe: Dashboard.Recipe; var id: String { recipe.id } }

private struct BoardWidth: PreferenceKey {
    static let defaultValue: CGFloat = 1000
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// One of the round buttons on the line a message is written on.
struct ComposerIcon: View {
    var icon: LineIcon.Name
    var label: String
    var on = false
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            LineIcon(icon, size: 17).foregroundStyle(on ? .white : hover ? DS.ink : DS.ink2).frame(width: 36, height: 36)
                .background(Circle().fill(on ? DS.red : hover ? DS.well : .clear)).contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label)
    }
}
