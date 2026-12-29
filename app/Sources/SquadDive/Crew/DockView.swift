import AppKit
import SwiftUI

/// The dock: the board on top, the squad, "+", and the tools. The same pieces as the window's rail.
struct DockView: View {
    @ObservedObject var controller: DockController
    @ObservedObject private var crew = Crew.shared
    @ObservedObject private var groups = GroupChats.shared
    @ObservedObject private var voice = VoiceEngine.shared
    @ObservedObject private var live = LiveMode.shared
    @ObservedObject private var teach = Teach.shared
    @ObservedObject private var bg = BackgroundMode.shared

    /// A row or column, along the dock.
    private func line(_ spacing: CGFloat) -> AnyLayout {
        controller.vertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
    }

    /// The latest groups, as many as leave room for every agent.
    private var rooms: [GroupChat] { Array(groups.rooms.filter { $0.members.count > 1 }.prefix(max(0, min(3, controller.faces - crew.agents.count)))) }

    var body: some View {
        Group { if controller.small { circle } else { full } }
            .scaleEffect(controller.folding ? (controller.small ? 0.6 : 0.3) : 1, anchor: controller.small ? .center : controller.fold)
            .padding(18)
            .opacity(controller.unseen || controller.folding ? 0 : 1).contentShape(Rectangle())
            .onHover { h in controller.hoverChanged(h) }
            .contextMenu { menu }
            .fixedSize()
            .reportSize { controller.contentSizeChanged($0) }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: controller.vertical)
            .environment(\.layoutDirection, .leftToRight)
    }

    private var working: Bool { !crew.busySessions.isEmpty || rooms.contains(where: \.busy) }

    /// All of it as one small circle. It says who works, and when somebody needs you.
    private var circle: some View {
        let waiting = crew.sessions.first { $0.phase == .awaitingApproval }, busy = crew.busySessions.count
        return RailBadge(working: working, needsYou: waiting != nil, hover: controller.pointed == DockController.circle)
            .modifier(DockItem(id: DockController.circle, title: Brand.appName, detail: waiting.map { DockLine.of($0.agent) } ?? (busy > 0 ? "\(busy) working" : "Open the dock"),
                               controller: controller) { controller.shrink(false) })
            .gesture(move)
    }

    @ViewBuilder private var full: some View {
        let rooms = rooms, count = crew.agents.count + rooms.count
        let pieces = line(8), squad = line(4), tools = line(0)
        pieces {
            drop("board", .board, "Board", "What your agents keep an eye on") { (controller.onDashboard ?? controller.onBoard)?() }

            Group {
                let faces = squad {
                    ForEach(crew.agents) { a in DockFace(id: a.id, members: [a], room: nil, controller: controller) }
                    ForEach(rooms) { g in DockFace(id: "group." + g.id, members: g.members, room: g, controller: controller) }
                }
                if count > controller.faces {
                    let long = CGFloat(controller.faces) * 58 - 4
                    ScrollView(controller.vertical ? .vertical : .horizontal, showsIndicators: false) { faces }
                        .frame(width: controller.vertical ? nil : long, height: controller.vertical ? long : nil)
                } else { faces }
            }
            .railCapsule(working: working, vertical: controller.vertical)
            .gesture(move)

            drop("new", .plus, "New agent", "Name it, and it joins the squad") { controller.onNewAgent?() }

            tools {
                tool("talk", .talk, "Talk", "Or hold Right ⌥", running: voice.isActive ? DS.accent : nil) { voice.toggle() }
                tool("live", .live, "Live", "Keeps listening, acts as you speak", running: live.isOn ? DS.red : nil) { live.toggle() }
                tool("teach", .learn, "Watch and learn", "Do it once, and it knows how", running: teach.phase == .idle ? nil : DS.red) { teachToggle() }
            }
            .railCapsule(vertical: controller.vertical)
            .gesture(move)

            RailFold(vertical: controller.vertical, hover: controller.pointed == "tool.shrink")
                .modifier(DockItem(id: "tool.shrink", title: "Shrink", detail: "To one small circle", controller: controller) { controller.shrink(true) })
                .gesture(move)
        }
        .animation(Motion.bump, value: crew.agents.map(\.id) + rooms.map(\.id))
    }

    private func teachToggle() {
        // The panel is open after a lesson too: then the button closes it.
        if case .watching = teach.phase { AppDelegate.toggleTeach() } else if teach.phase == .idle { AppDelegate.toggleTeach() } else { teach.close() }
    }

    /// Drag the dock by anything on it that isn't an agent.
    private var move: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in controller.dockDragChanged() }
            .onEnded { _ in controller.dockDragEnded() }
    }

    private func drop(_ id: String, _ icon: LineIcon.Name, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        let id = "tool." + id
        return RailDrop(icon: icon)
            .scaleEffect(controller.pointed == id ? 1.04 : 1)
            .modifier(DockItem(id: id, title: title, detail: detail, controller: controller, action: action))
            .gesture(move)
    }

    private func tool(_ id: String, _ icon: LineIcon.Name, _ title: String, _ detail: String, running: Color?, action: @escaping () -> Void) -> some View {
        let id = "tool." + id
        return RailTool(icon: icon, running: running, hover: controller.pointed == id)
            .modifier(DockItem(id: id, title: running == nil ? title : "", detail: detail, controller: controller, action: action))
            .accessibilityValue(running == nil ? "" : "On")
            .gesture(move)
    }

    @ViewBuilder private var menu: some View {
        Button("Chats (⌃⌥F)") { controller.onChat?(Crew.shared.chief) }
        Button("Tasks (⌃⌥T)") { controller.onBoard?() }
        Toggle("Background Mode (⌃⌥B)", isOn: Binding(get: { bg.isOn }, set: { _ in bg.toggle() }))
        Divider()
        Menu("Position") {
            Button("Left") { controller.snap(to: .left) }
            Button("Right") { controller.snap(to: .right) }
            Button("Top") { controller.snap(to: .top) }
            Button("Bottom") { controller.snap(to: .bottom) }
            Button("Anywhere") { controller.snap(to: .floating) }
            Divider()
            Button(controller.vertical ? "Make Horizontal" : "Make Vertical") { controller.setOrientation(vertical: !controller.vertical) }
        }
        Toggle("Hide at the Edge", isOn: $controller.autoHide)
        Toggle("Hide from Screen Sharing (⌃⌥H)", isOn: Binding(get: { ScreenPrivacy.shared.hideFromCapture }, set: { ScreenPrivacy.shared.setHideFromCapture($0) }))
        Button(controller.small ? "Open the Dock" : "Shrink to a Circle") { controller.shrink(!controller.small) }
        Button("Hide Dock (⌃⌥D)") { controller.hide() }
        if Showing.folder != nil { Divider(); Button("How It Works") { Showing.shared.show() } }
    }
}

/// Anything on the dock: it says what it is under the pointer, remembers where it is for what pours out of it, and takes a click.
private struct DockItem: ViewModifier {
    let id: String
    var title: String
    var detail: String
    let controller: DockController
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .modifier(DockPlace(id: id, controller: controller))
            .onHover { controller.pointAt(id, $0 && !title.isEmpty, title: title, detail: detail) }
            .onTapGesture(perform: press)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title.isEmpty ? detail : title).accessibilityHint(detail)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { press() }
    }

    private func press() { controller.hideTip(); controller.pressed = (id, Date()); action() }
}

/// Keeps a thing's place in the dock's window.
private struct DockPlace: ViewModifier {
    let id: String
    let controller: DockController
    func body(content: Content) -> some View {
        content.background(GeometryReader { g in
            Color.clear.onAppear { controller.orbFrames[id] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in controller.orbFrames[id] = f }
                .onDisappear { controller.orbFrames[id] = nil }
        })
    }
}

/// An agent on the dock, or a group's cluster of faces.
private struct DockFace: View {
    let id: String
    let members: [AgentProfile]
    let room: GroupChat?
    @ObservedObject var controller: DockController
    @ObservedObject private var crew = Crew.shared
    @State private var dragging = false
    @State private var files = false

    private var agent: AgentProfile { members[0] }

    /// What a face reflects: a run waiting for the user first, then any run in progress (delegated and board tasks too), then
    /// its main chat.
    private func session(of a: AgentProfile) -> AgentSession? {
        if let room { return room.liveSession(a.id) }
        let own = crew.sessions.filter { $0.agent.id == a.id }
        return own.first { $0.phase == .awaitingApproval } ?? own.first { $0.isBusy } ?? own.first { !$0.isSubtask }
    }

    var body: some View {
        let needs = members.contains { session(of: $0)?.phase == .awaitingApproval }
        RailFace(members: members, phase: { a in session(of: a).map { $0.isBusy ? $0.phase : .idle } ?? .idle },
                 hover: controller.pointed == id && !dragging, needsYou: needs, over: files || controller.overFace == id)
            .opacity(dragging ? 0.35 : 1)
            // Files and folders dragged from Finder onto an agent: attach them and ask what to do.
            .dropDestination(for: URL.self) { urls, _ in
                let dropped = urls.filter(\.isFileURL)
                guard room == nil, !dropped.isEmpty else { return false }
                controller.onFilesDropped?(agent, dropped)
                return true
            } isTargeted: { files = $0 && room == nil }
            .modifier(DockPlace(id: id, controller: controller))
            .onHover { controller.pointAt(id, $0 && !dragging, title: title, detail: room == nil ? DockLine.of(agent) : GroupChats.list(members.map(\.name))) }
            .onTapGesture(perform: open)
            .gesture(DragGesture(minimumDistance: 7, coordinateSpace: .global)
                .onChanged { _ in if room == nil { dragging = true; controller.orbDragChanged(agent) } else { controller.dockDragChanged() } }
                .onEnded { _ in if room == nil { dragging = false; controller.orbDragEnded(agent) } else { controller.dockDragEnded() } })
            .contextMenu { if room == nil { agentMenu } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title).accessibilityValue(room == nil ? DockLine.of(agent) : GroupChats.list(members.map(\.name)))
            .accessibilityHint(room == nil ? "Opens the chat. Drag onto a folder, file, tab or window to hand it over." : "Opens the group")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
    }

    private var title: String { room?.title ?? agent.name }

    private func open() {
        controller.hideTip()
        controller.pressed = (id, Date())
        if let room { GroupChats.shared.onShow?(room) } else { controller.onChat?(agent) }
    }

    @ViewBuilder private var agentMenu: some View {
        Button("Talk to \(agent.name)") { controller.onTalk?(agent) }
        Button("Open \(agent.name)'s Chat") { open() }
        if crew.busySessions.contains(where: { $0.agent.id == agent.id }) { Button("Stop \(agent.name)") { crew.stopWork(of: agent.id) } }
        Button("Open \(agent.name)'s Folder\(agent.id.hasPrefix("plugin-") ? "" : " (SOUL.md, MEMORY.md)")") { Crew.shared.openFolder(agent.id) }
        if !agent.isChief && !agent.id.hasPrefix("plugin-") {
            Divider()
            Button("Remove \(agent.name)") { Crew.shared.remove(agent.id) }
        }
    }
}

/// What an agent is doing, in one short line.
enum DockLine {
    static func text(waiting: String?, jobs: Int, doing: String) -> String {
        if let waiting { return waiting.isEmpty ? "Needs your OK" : "Needs your OK: \(short(waiting))" }
        if jobs > 1 { return "Doing \(jobs) things" }
        if jobs == 1 { return doing.isEmpty ? "Working" : short(doing) }
        return "Ready when you are"
    }

    @MainActor static func of(_ a: AgentProfile) -> String {
        let busy = Crew.shared.sessions.filter { $0.agent.id == a.id && $0.isBusy }
        return text(waiting: busy.first { $0.phase == .awaitingApproval }.map { $0.approval?.title ?? "" }, jobs: busy.count,
                    doing: busy.first?.steps.last { $0.state == .running }?.title ?? busy.first?.asked ?? "")
    }

    private static func short(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        return line.count > 46 ? line.prefix(45).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}

final class DockTipModel: ObservableObject {
    @Published var title = ""
    @Published var detail = ""
    @Published var visible = false
    @Published var from: UnitPoint = .leading
}

struct DockTipView: View {
    static let margin: CGFloat = 16
    @ObservedObject var model: DockTipModel
    var body: some View {
        RailTip(title: model.title, detail: model.detail)
            .scaleEffect(model.visible ? 1 : 0.92, anchor: model.from)
            .opacity(model.visible ? 1 : 0)
            .padding(Self.margin)
            .fixedSize()
    }
}
