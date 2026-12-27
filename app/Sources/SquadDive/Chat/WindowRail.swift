import SwiftUI

// The rail in the window: the board, the squad, "+", and at the bottom connectors, what runs in the background, and settings.

/// Where each thing on the rail is.
struct RailSpots: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) { value.merge(nextValue()) { $1 } }
}

struct WindowRail: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject private var crew = Crew.shared
    @ObservedObject private var rooms = GroupChats.shared
    @ObservedObject private var hub = SubagentHub.shared
    @ObservedObject private var tasks = TaskBoard.shared
    @ObservedObject private var gateway = Gateway.shared
    @State private var hover: String?
    @State private var tip: String?
    @State private var over: String?
    /// How far the squad is scrolled, and how much of it is out of sight at either end.
    @State private var cut = Cut()
    private struct Cut: Equatable { var top: CGFloat = 0, bottom: CGFloat = 0 }

    static let width: CGFloat = 88

    var body: some View {
        VStack(spacing: 8) {
            spot("board") {
                Button { controller.go(.dashboard) } label: { RailDrop(icon: .board, on: controller.route == .dashboard) }
                    .buttonStyle(.plain).accessibilityLabel("Board")
            }
            let working = crew.sessions.contains { $0.isBusy } || hub.children.contains { $0.status == "running" }
            if !crew.agents.isEmpty || !rooms.rooms.isEmpty {
                ViewThatFits(in: .vertical) {
                    squad.railCapsule(working: working).onAppear { cut = Cut() }
                    GeometryReader { v in
                        ScrollView {
                            squad.frame(maxWidth: .infinity).background(GeometryReader { c in
                                let r = c.frame(in: .named("squad")), now = Cut(top: max(0, -r.minY), bottom: max(0, r.maxY - v.size.height))
                                Color.clear.onChange(of: now, initial: true) { _, new in cut = new }
                            })
                        }
                        .coordinateSpace(name: "squad")
                        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                    }
                    // Faces fade out where there are more of them.
                    .mask(VStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(1 - min(1, cut.top / 20)), .black], startPoint: .top, endPoint: .bottom).frame(height: 36)
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(1 - min(1, cut.bottom / 20))], startPoint: .top, endPoint: .bottom).frame(height: 36)
                    })
                    .anchorPreference(key: RailSpots.self, value: .bounds) { [Self.squadSpot: $0] }
                    .railCapsule(working: working)
                }
                .layoutPriority(1)
            }
            Button { Welcome.shared.show(.another) } label: { RailDrop(icon: .plus) }
                .buttonStyle(.plain).help("New agent").accessibilityLabel("New agent")
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                tool("connectors", .connectors, "Connectors", on: controller.route == .connectors) { controller.go(.connectors) }
                    .overlay(alignment: .topTrailing) { if !gateway.pending.isEmpty { Circle().fill(DS.accent).frame(width: 7, height: 7).padding(5) } }
                tool("tasks", .tasks, "In the background", on: controller.over == .background) { controller.toggle(.background) }
                tool("settings", .settings, "Settings", on: controller.route == .settings) { controller.go(.settings) }
            }
            .railCapsule()
        }
        .padding(.top, 44).padding(.bottom, 12)
        .frame(width: Self.width).frame(maxHeight: .infinity)
        .overlayPreferenceValue(RailSpots.self) { spots in
            GeometryReader { g in
                let _ = cut
                if let tip, let a = spots[tip], let t = words(tip) {
                    let r = g[a]
                    RailTip(title: t.0, detail: t.1)
                        .frame(height: 0)
                        .offset(x: 78, y: r.midY)
                        .transition(RailTip.arrival)
                        .allowsHitTesting(false)
                        .id(tip)
                }
                Color.clear.onChange(of: inSight(spots, g), initial: true) { _, new in controller.railSpots = new }
            }
        }
        .task(id: hover) {
            guard let h = hover else { withAnimation(RailTip.animation) { tip = nil }; return }
            // The first one takes a moment; moving on to the next one doesn't.
            if tip == nil { try? await Task.sleep(for: .seconds(RailTip.delay)) }
            guard !Task.isCancelled, hover == h else { return }
            withAnimation(RailTip.animation) { tip = h }
        }
    }

    private static let squadSpot = "squad"

    /// Where everything is now, without the faces that are scrolled out of sight.
    private func inSight(_ spots: [String: Anchor<CGRect>], _ g: GeometryProxy) -> [String: CGRect] {
        var out = spots.mapValues { g[$0] }
        if let area = out.removeValue(forKey: Self.squadSpot) {
            let faces = Set(crew.agents.map(\.id) + rooms.rooms.map(\.id))
            out = out.filter { !faces.contains($0.key) || area.minY <= $0.value.midY && $0.value.midY <= area.maxY }
        }
        return out
    }

    private var squad: some View {
        VStack(spacing: 4) {
            ForEach(crew.agents) { a in
                spot(a.id) { AgentCell(agent: a, controller: controller, hover: hover == a.id, over: over == a.id) }
                    .modifier(TakesDrops(id: a.id, over: $over) { controller.dropped($0, on: a.id) })
            }
            ForEach(rooms.rooms) { r in
                spot(r.id) { RoomCell(room: r, controller: controller, hover: hover == r.id, over: over == r.id) }
                    .modifier(TakesDrops(id: r.id, over: $over) { controller.dropped($0, on: r.id) })
            }
        }
    }

    private func tool(_ id: String, _ icon: LineIcon.Name, _ name: String, on: Bool, _ go: @escaping () -> Void) -> some View {
        spot(id) { Button(action: go) { RailTool(icon: icon, on: on, hover: hover == id) }.buttonStyle(.plain).accessibilityLabel(name) }
    }

    private func spot<V: View>(_ id: String, @ViewBuilder _ v: () -> V) -> some View {
        v().onHover { on in if on { hover = id } else if hover == id { hover = nil } }
            .anchorPreference(key: RailSpots.self, value: .bounds) { [id: $0] }
    }

    private func words(_ id: String) -> (String, String)? {
        switch id {
        case "board": return ("Board", "What your agents keep an eye on")
        case "connectors": return ("Connectors", "Apps, accounts and skills")
        case "settings": return ("Settings", "")
        case "tasks": return ("In the background", Background.shared.line)
        default:
            if let a = crew.agents.first(where: { $0.id == id }) { return (a.name, Background.shared.line(for: a)) }
            return rooms.room(id).map { ($0.title, GroupChats.list($0.members.map(\.name))) }
        }
    }
}

/// An agent's place on the rail.
private struct AgentCell: View {
    let agent: AgentProfile
    @ObservedObject var controller: ChatWindowController
    var hover: Bool
    var over: Bool
    @ObservedObject private var crew = Crew.shared
    @State private var carried = false

    var body: some View {
        let own = crew.sessions.filter { $0.agent.id == agent.id }, helping = SubagentHub.shared.children.contains { $0.status == "running" && $0.parent?.agent.id == agent.id }
        let shown = own.first { $0.phase == .awaitingApproval } ?? own.first { $0.isBusy }
        let on = controller.route == .chat && controller.groupID == nil && controller.agentID == agent.id
        // A real button: it also takes the click that brings the window to the front.
        Button { if !carried { controller.look(at: agent.id) } } label: {
            RailFace(members: [agent], phase: { _ in shown?.phase ?? (helping ? .acting : .idle) }, on: on, hover: hover, unread: !(on && controller.isFront) && controller.unread(agent.id),
                     needsYou: shown?.phase == .awaitingApproval, over: over)
            .opacity(carried ? 0.35 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Off the rail and onto a folder, a file, a window or another face, as from the dock.
        .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in carried = true; controller.onCarry?(agent) }
            .onEnded { _ in
                controller.onLetGo?(agent, controller.railCenter(agent.id))
                DispatchQueue.main.async { carried = false }   // letting go over the face itself is no click
            })
        .accessibilityLabel("\(agent.name): \(Background.shared.line(for: agent))")
        .contextMenu {
            Button("About \(agent.name)") { controller.look(at: agent.id); controller.toggle(.details) }
            Button("Start fresh") { controller.look(at: agent.id); controller.newChat() }.disabled(shown != nil)
            if shown != nil { Button("Stop") { own.filter(\.isBusy).forEach { $0.cancel() } } }
        }
    }
}

/// A group's place on the rail.
private struct RoomCell: View {
    @ObservedObject var room: GroupChat
    @ObservedObject var controller: ChatWindowController
    var hover: Bool
    var over: Bool
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        let on = controller.route == .chat && controller.groupID == room.id
        Button { controller.showGroup(room.id) } label: {
            RailFace(members: room.members, phase: { room.liveSession($0.id)?.phase ?? .idle }, on: on, hover: hover, unread: !(on && controller.isFront) && controller.unread(room.id),
                     needsYou: room.members.contains { room.liveSession($0.id)?.phase == .awaitingApproval }, over: over)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(room.title): \(GroupChats.list(room.members.map(\.name)))")
        .contextMenu {
            Button("Rename…") { name = room.title; naming = true }
            if room.busy { Button("Stop everyone") { GroupChats.shared.stop(room) } }
            Button("Delete chat", role: .destructive) { controller.leave(room: room.id); GroupChats.shared.delete(room) }
        }
        .popover(isPresented: $naming, arrowEdge: .trailing) {
            TextField("Name", text: $name).textFieldStyle(.tile).frame(width: 200).padding(12)
                .onSubmit { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty { GroupChats.shared.rename(room, to: n) }; naming = false }
        }
    }
}

/// Files can be let go over a face, and one agent over another: that makes a group of them, or adds one to it.
private struct TakesDrops: ViewModifier {
    let id: String
    @Binding var over: String?
    let take: ([URL]) -> Void
    func body(content: Content) -> some View {
        content.dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            take(files); return true
        } isTargeted: { on in if on { over = id } else if over == id { over = nil } }
    }
}
