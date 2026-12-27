import SwiftUI

// The tiles on the board: a widget, one that is being made, and one that could be there.

struct BoardSurface: ViewModifier {
    enum Look { case plain, sky, need }
    var look: Look = .plain
    var hover = false
    @Environment(\.displayScale) private var scale

    static let radius: CGFloat = 24
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    Self.shape.fill(DS.tile)
                    switch look {
                    case .plain: EmptyView()
                    case .need: Self.shape.fill(LinearGradient(colors: [RailFace.needs.opacity(0.16), RailFace.needs.opacity(0.04)], startPoint: UnitPoint(x: 0, y: 0.3), endPoint: UnitPoint(x: 1, y: 0.7))).transition(.opacity)
                    case .sky:
                        Self.shape.fill(LinearGradient(stops: [.init(color: Color(red: 0.153, green: 0.271, blue: 0.498), location: 0), .init(color: Color(red: 0.333, green: 0.380, blue: 0.627), location: 0.58),
                                                               .init(color: Color(red: 0.545, green: 0.392, blue: 0.533), location: 1)], startPoint: UnitPoint(x: 0.4, y: 0), endPoint: UnitPoint(x: 0.6, y: 1)))
                    }
                }
                .shadow(color: .black.opacity(hover ? 0.10 : 0.03), radius: hover ? 14 : 1, y: hover ? 10 : 1)
            }
            .overlay(Self.shape.strokeBorder(DS.lineStrong, lineWidth: max(0.5, 1 / scale)).allowsHitTesting(false))
            .animation(.easeOut(duration: 0.25), value: hover)
    }
}

/// The two buttons a tile can have: the one it suggests, and any other.
struct TileButton: View {
    var label: String
    var primary = false
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 12.5, weight: primary ? .semibold : .medium)).lineLimit(1).foregroundStyle(primary ? .white : DS.ink)
                .padding(.horizontal, primary ? 16 : 15).frame(height: 30)
                .background { if primary { Capsule().fill(DS.accent) } else { Capsule().fill(DS.tile).shadow(color: .black.opacity(0.04), radius: 1, y: 1) } }
                .overlay { if !primary { Capsule().strokeBorder(DS.lineStrong, lineWidth: 0.5) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
    }
}

/// One widget.
struct BoardTile: View {
    let widget: DashWidget
    let unit: CGFloat
    let onEdit: () -> Void
    @ObservedObject private var dash = Dashboard.shared
    @ObservedObject private var desk = BoardDesk.shared
    @State private var hover = false
    @State private var showFix = false

    /// Something is in the way of showing anything, or the user has to set something up.
    private var blocked: String? { working ? nil : widget.need.flatMap { widget.blank || widget.lastRefresh == nil ? $0.line : nil } ?? widget.setupNeeded ?? (widget.blank ? widget.error : nil) }
    /// It is being filled, by its source or by an agent finishing it.
    private var working: Bool { dash.refreshing.contains(widget.id) || dash.programming.contains(widget.id) }
    private var acting: String? { desk.acting[widget.id] }
    private var needs: Bool { blocked != nil || widget.needsYou && acting == nil }
    private var look: BoardSurface.Look { needs ? .need : widget.kind == "weather" && !widget.blank ? .sky : .plain }
    private var tint: Color { DS.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.top, 13).padding(.horizontal, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(BoardSurface.shape)
        .onTapGesture { ChatWindowController.shared.ask(about: widget) }
        .modifier(BoardSurface(look: look, hover: hover))
        .overlay(alignment: .bottomTrailing) { ResizeGrip(widget: widget, unit: unit).padding(4).opacity(hover ? 1 : 0) }
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        .animation(Motion.reveal, value: look == .need)
        .accessibilityElement(children: .contain).accessibilityLabel(widget.heading)
        .accessibilityAction(named: "Ask about it") { ChatWindowController.shared.ask(about: widget) }
    }

    // MARK: Header

    private var header: some View {
        let ink = look == .sky ? Color.white.opacity(0.9) : DS.ink2
        return HStack(spacing: 6) {
            Text(widget.heading).font(.system(size: 12.5, weight: .medium)).foregroundStyle(ink).lineLimit(1)
            if let e = widget.need?.line ?? widget.error, blocked == nil, !working {
                Button { showFix = true } label: { Circle().fill(RailFace.needs).frame(width: 7, height: 7).padding(5).contentShape(Circle()) }
                    .buttonStyle(.plain).help(e).accessibilityLabel("Couldn’t bring this up to date")
                    .popover(isPresented: $showFix, arrowEdge: .bottom) { WidgetFix(widget: widget, error: e).padding(16).frame(width: 320) }
            }
            Spacer(minLength: 0)
            if dash.refreshing.contains(widget.id), widget.source?.type != "agent" { JobRing(tint: look == .sky ? .white : tint, size: 13).transition(.opacity) }
            Menu { menuItems } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().opacity(hover ? 1 : 0).help("Options")
            if !widget.keepers.isEmpty {
                HStack(spacing: -7) {
                    ForEach(widget.keepers) { a in
                        Button { ChatWindowController.shared.show(agent: a); ChatWindowController.shared.go(.chat) } label: {
                            AgentAvatar(agent: a, phase: phase(a), size: 24)
                        }
                        .buttonStyle(.plain).help("Kept up to date by \(a.name)").accessibilityLabel("Kept up to date by \(a.name)")
                    }
                }
            }
        }
        .frame(height: 26)
        .animation(Motion.snap, value: dash.refreshing.contains(widget.id))
    }

    private func phase(_ a: AgentProfile) -> AgentSession.Phase {
        acting != nil || dash.programming.contains(widget.id) || dash.refreshing.contains(widget.id) && widget.source?.type == "agent" ? .acting : needs ? .awaitingApproval : .idle
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let blocked {
            Text(blocked).font(.system(size: 14)).lineSpacing(3).foregroundStyle(DS.ink).lineLimit(3)
            Spacer(minLength: 0)
            WidgetFix(widget: widget, error: blocked, plain: true)
        } else if let acting {
            HStack(spacing: 9) { JobRing(tint: tint, size: 20); Text(acting).font(.system(size: 14, weight: .medium)).foregroundStyle(DS.ink) }
                .frame(maxHeight: .infinity).transition(.riseUp)
        } else if let done = widget.outcome, !widget.needsYou {
            HStack(spacing: 9) { DoneMark(size: 20); Text(done).font(.system(size: 14, weight: .medium)).foregroundStyle(DS.ink).lineLimit(3) }
                .frame(maxHeight: .infinity).transition(.riseUp)
        } else {
            if widget.needsYou, let t = BoardData.text(widget.dataObject, "text") {
                Text(LocalizedStringKey(t)).font(.system(size: 14)).lineSpacing(3).foregroundStyle(DS.ink).lineLimit(4)
                Spacer(minLength: 0)
            } else {
                BoardBody(widget: widget, tint: tint)
            }
            if let acts = widget.actions, !acts.isEmpty {
                HStack(spacing: 7) {
                    ForEach(Array(acts.enumerated()), id: \.offset) { i, a in
                        TileButton(label: a.label, primary: widget.needsYou && i == 0) { withAnimation(Motion.reveal) { desk.act(a, on: widget) } }
                    }
                }
            }
        }
    }

    // MARK: Menu

    @ViewBuilder private var menuItems: some View {
        if widget.kind == "weather" || widget.source.map({ $0.type != "push" }) == true {
            Button("Refresh now", systemImage: "arrow.clockwise") { Task { await dash.refresh(widget.id) } }
            if let t = widget.lastRefresh { Text("Updated \(t.formatted(.relative(presentation: .named)))") }
        }
        Button("Edit…", systemImage: "slider.horizontal.3", action: onEdit)
        Menu("Size", systemImage: "square.resize") {
            ForEach([("Small", 1, 1), ("Wide", 2, 1), ("Tall", 1, 2), ("Large", 2, 2), ("Full width", 4, 1)], id: \.0) { name, c, r in
                Toggle(name, isOn: Binding(get: { widget.span == .init(cols: c, rows: r) }, set: { _ in withAnimation(Motion.slide) { dash.update(widget.id) { $0.cols = c; $0.rows = r; $0.sized = true } } }))
            }
        }
        Button("Move earlier", systemImage: "arrow.left") { move(-1) }
        Button("Move later", systemImage: "arrow.right") { move(1) }
        Divider()
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(Motion.slide) { dash.remove(widget.id) } }
    }

    private func move(_ by: Int) {
        guard let i = dash.widgets.firstIndex(where: { $0.id == widget.id }) else { return }
        withAnimation(Motion.slide) { dash.move(widget.id, to: i + by) }
    }
}

/// A widget on its way: whoever makes it stands in its place.
struct MakingTile: View {
    let agent: AgentProfile
    let title: String
    /// What the agent said, when it finished without a widget.
    var answer: String? = nil
    var dismiss: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            if let answer {
                HStack(alignment: .top, spacing: 12) {
                    AgentAvatar(agent: agent, size: 30)
                    Text(answer).font(.system(size: 13)).lineSpacing(2).foregroundStyle(DS.ink).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    RoundButton(symbol: "xmark", label: "Take this away", size: 24, action: dismiss)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                AgentAvatar(agent: agent, phase: .acting, size: 64, orbMotion: true)
                Text("\(agent.name): \(title)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink2).lineLimit(1)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(BoardSurface.shape)
        .onTapGesture { ChatWindowController.shared.show(agent: agent); ChatWindowController.shared.go(.chat) }
        .modifier(BoardSurface())
        .overlay(BorderBeam(shape: BoardSurface.shape, colors: [agent.tint, .white, agent.tint], intensity: answer == nil ? 1 : 0))
        .accessibilityElement(children: .combine)
        .help("Open \(agent.name)’s chat")
    }
}

/// Something that could be here.
struct IdeaTile: View {
    let title: String
    let add: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: add) {
            VStack(spacing: 10) {
                LineIcon(.plus, size: 17)
                Text(title).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.center)
            }
            .foregroundStyle(hover ? DS.ink : DS.ink2)
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BoardSurface.shape.fill(hover ? DS.board : .clear))
            .overlay(BoardSurface.shape.strokeBorder(DS.lineStrong, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .contentShape(BoardSurface.shape)
        }
        .buttonStyle(.plain).onHover { hover = $0 }.animation(.easeOut(duration: 0.2), value: hover)
        .accessibilityLabel("Add \(title)")
    }
}
