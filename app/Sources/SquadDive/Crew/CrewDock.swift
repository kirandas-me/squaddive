import AppKit
import SwiftUI

/// The always-available rail of agent orbs. Drag it anywhere; it snaps to an edge (turning vertical or horizontal),
/// can auto-hide to a glowing sliver, and every orb can be clicked (talk) or dragged onto any folder, file, tab or window.
@MainActor
final class DockController: ObservableObject {
    enum Edge: String { case left, right, top, bottom, floating }

    /// What the pointer is on: the lens glides there, and what is next to it swells a little.
    @Published var pointed: String?
    @Published var edge: Edge
    @Published var vertical: Bool
    @Published var autoHide: Bool { didSet { UserDefaults.standard.set(autoHide, forKey: "dock.autoHide"); place(animated: true) } }
    @Published var collapsed = false                 // auto-hidden into the edge
    @Published var draggingAgent: AgentProfile?
    @Published var hoveredTarget: DropTarget?

    var onTalk: ((AgentProfile) -> Void)?
    var onDrop: ((AgentProfile, DropTarget, NSPoint) -> Void)?
    var onNewAgent: (() -> Void)?
    var onBoard: (() -> Void)?
    var onChat: ((AgentProfile) -> Void)?
    var onFilesDropped: ((AgentProfile, [URL]) -> Void)?
    /// A basket of agents (shift-drag orbs into it) dropped on a target, or opened as a chat.
    var onGroupDrop: (([AgentProfile], DropTarget, NSPoint) -> Void)?
    var onGroupChat: (([AgentProfile]) -> Void)?
    @Published var basket: [AgentProfile] = []
    var basketPanel: HUDPanel?
    var basketMoveOrigin: (mouse: NSPoint, panel: NSPoint)?
    let ghostModel = GhostModel()

    var panel: HUDPanel!
    private var anchor: CGPoint            // floating: top-left in Cocoa coords; edges: center along the edge (fraction 0…1 in x)
    private var hideWork: DispatchWorkItem?
    private var moveOrigin: NSPoint?
    private var panelOrigin: NSPoint?

    // Drag-to-target machinery
    var ghost: HUDPanel?
    var highlight: HUDPanel?
    var lastProbe = Date.distantPast
    let highlightModel = HighlightModel()
    /// Where the drag is and whether ⇧ is held. `--drops-probe` stands in for the user's hand here.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    var shiftHeld: () -> Bool = { NSEvent.modifierFlags.contains(.shift) }

    init() {
        let d = UserDefaults.standard
        edge = Edge(rawValue: d.string(forKey: "dock.edge") ?? "") ?? .right
        vertical = d.object(forKey: "dock.vertical") as? Bool ?? true
        autoHide = d.object(forKey: "dock.autoHide") as? Bool ?? false
        anchor = CGPoint(x: d.double(forKey: "dock.anchorX"), y: d.object(forKey: "dock.anchorY") as? Double ?? 0.5)
        if edge == .left || edge == .right { vertical = true } else if edge != .floating { vertical = false }
        panel = PanelFactory.make(HUDPanel.self, root: DockView(controller: self), size: NSSize(width: 90, height: 360))
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        PanelFactory.onContentSize(panel) { [weak self] s in self?.contentSizeChanged(s) }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    func show() {
        UserDefaults.standard.set(false, forKey: "dock.hidden")
        ScreenPrivacy.shared.dockDidChange(visible: true)
        place(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
    }

    func hide() {
        UserDefaults.standard.set(true, forKey: "dock.hidden")
        ScreenPrivacy.shared.dockDidChange(visible: false)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }, completionHandler: { [weak self] in
            Task { @MainActor in self?.panel.orderOut(nil) }
        })
    }

    func toggle() { panel.isVisible ? hide() : show() }

    // MARK: Layout

    private var screen: NSScreen { NSScreen.screens.first { $0.frame.contains(panel.frame.center) } ?? NSScreen.main ?? NSScreen.screens[0] }

    /// What the dock's content needs. The panel's own size lags behind it while a move is animating.
    private var contentSize: NSSize?

    func contentSizeChanged(_ size: CGSize) {
        guard size.width > 10 else { return }
        contentSize = NSSize(width: ceil(size.width), height: ceil(size.height))
        place(animated: false)
    }

    /// Positions the panel for the current edge/anchor, honoring auto-hide (leaving a 7 pt sliver on screen).
    func place(animated: Bool) {
        let vf = screen.visibleFrame, sf = screen.frame
        let s = contentSize ?? panel.frame.size
        var o = NSPoint.zero
        let sliver: CGFloat = 7
        let tucked = autoHide && collapsed && edge != .floating
        switch edge {
        case .left:
            o = NSPoint(x: tucked ? sf.minX - s.width + sliver : vf.minX + 6, y: vf.minY + (vf.height - s.height) * anchor.y)
        case .right:
            o = NSPoint(x: tucked ? sf.maxX - sliver : vf.maxX - s.width - 6, y: vf.minY + (vf.height - s.height) * anchor.y)
        case .top:
            o = NSPoint(x: vf.minX + (vf.width - s.width) * anchor.x, y: tucked ? vf.maxY - sliver : vf.maxY - s.height - 4)
        case .bottom:
            o = NSPoint(x: vf.minX + (vf.width - s.width) * anchor.x, y: tucked ? sf.minY - s.height + sliver : vf.minY + 6)
        case .floating:
            o = NSPoint(x: min(max(anchor.x, vf.minX), vf.maxX - s.width), y: min(max(anchor.y - s.height, vf.minY), vf.maxY - s.height))
        }
        let target = NSRect(origin: o, size: s)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.32; ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            // Through the animator, so a move still under way ends here instead of finishing at the old size.
            NSAnimationContext.runAnimationGroup { $0.duration = 0; panel.animator().setFrame(target, display: true) }
        }
    }

    // MARK: Moving the dock

    func dockDragChanged() {
        let m = NSEvent.mouseLocation
        if moveOrigin == nil { moveOrigin = m; panelOrigin = panel.frame.origin; collapsed = false }
        guard let mo = moveOrigin, let po = panelOrigin else { return }
        panel.setFrameOrigin(NSPoint(x: po.x + m.x - mo.x, y: po.y + m.y - mo.y))
    }

    func dockDragEnded() {
        moveOrigin = nil; panelOrigin = nil
        let f = panel.frame, vf = screen.visibleFrame
        let snap: CGFloat = 110
        let distances: [(Edge, CGFloat)] = [(.left, f.minX - vf.minX), (.right, vf.maxX - f.maxX), (.top, vf.maxY - f.maxY), (.bottom, f.minY - vf.minY)]
        let nearest = distances.min { $0.1 < $1.1 }!
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            if nearest.1 < snap {
                edge = nearest.0
                vertical = edge == .left || edge == .right
                if vertical { anchor = CGPoint(x: 0, y: max(0, min(1, (f.minY - vf.minY) / max(1, vf.height - f.height)))) }
                else { anchor = CGPoint(x: max(0, min(1, (f.minX - vf.minX) / max(1, vf.width - f.width))), y: 0) }
            } else {
                edge = .floating
                anchor = CGPoint(x: f.minX, y: f.maxY)
            }
        }
        persist()
        DispatchQueue.main.async { self.place(animated: true) }
    }

    func setOrientation(vertical v: Bool) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { vertical = v }
        if edge != .floating { edge = v ? (edge == .top || edge == .bottom ? .right : edge) : (edge == .left || edge == .right ? .bottom : edge) }
        persist(); DispatchQueue.main.async { self.place(animated: true) }
    }

    func snap(to e: Edge) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)   // a trackpad tick as it docks
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            edge = e; vertical = e == .left || e == .right || (e == .floating && vertical)
            anchor = e == .floating ? CGPoint(x: panel.frame.minX, y: panel.frame.maxY) : CGPoint(x: 0.5, y: 0.5)
        }
        persist(); DispatchQueue.main.async { self.place(animated: true) }
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(edge.rawValue, forKey: "dock.edge"); d.set(vertical, forKey: "dock.vertical")
        d.set(Double(anchor.x), forKey: "dock.anchorX"); d.set(Double(anchor.y), forKey: "dock.anchorY")
    }

    // MARK: Auto-hide

    func hoverChanged(_ inside: Bool) {
        hideWork?.cancel()
        if inside {
            if collapsed { collapsed = false; place(animated: true) }
        } else if autoHide, edge != .floating, draggingAgent == nil {
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.draggingAgent == nil else { return }
                self.collapsed = true; self.place(animated: true)
            }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
        }
    }

    // MARK: Name labels (own panel, so they're never clipped by the dock's bounds)

    private var labelPanel: HUDPanel?
    private let labelModel = DockLabelModel()

    private var labelOrb: NSRect = .zero
    /// Each agent's place in the dock (window coordinates, origin top-left): where its cursor leaves from and returns to.
    var orbFrames: [String: CGRect] = [:]

    func orbCenter(_ agentID: String) -> NSPoint? {
        guard panel.isVisible, !(autoHide && collapsed), let r = orbFrames[agentID], r.width > 0 else { return nil }
        return NSPoint(x: panel.frame.minX + r.midX, y: panel.frame.maxY - r.midY)
    }

    /// The button clicked last, so what it opens comes out of that button.
    var pressed: (id: String, at: Date)?

    /// Where glass pours from and back to: an agent, or a button as "tool.<name>". A dock tucked into the edge pours from the edge.
    func spout(_ id: String) -> NSRect? {
        guard panel.isVisible, let r = orbFrames[id], r.width > 0 else { return nil }
        var c = NSPoint(x: panel.frame.minX + r.midX, y: panel.frame.maxY - r.midY)
        if autoHide, collapsed {
            let s = screen.frame
            c = NSPoint(x: min(max(c.x, s.minX), s.maxX), y: min(max(c.y, s.minY), s.maxY))
        }
        return NSRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)
    }

    func showLabel(for agent: AgentProfile, orbInWindow r: CGRect) {
        guard draggingAgent == nil, r.width > 0 else { return }
        if labelPanel == nil {
            let lp = PanelFactory.make(HUDPanel.self, root: DockLabelView(model: labelModel), size: NSSize(width: 260, height: 80))
            lp.ignoresMouseEvents = true
            lp.level = .popUpMenu
            // Re-place whenever the label's measured size changes (e.g. a longer role text).
            PanelFactory.onContentSize(lp) { [weak self] s in self?.placeLabel(size: s) }
            labelPanel = lp
        }
        labelModel.agent = agent
        // Orb rect in screen coordinates (SwiftUI's global space is top-left within the window).
        let pf = panel.frame
        labelOrb = NSRect(x: pf.minX + r.minX, y: pf.maxY - r.maxY, width: r.width, height: r.height)
        placeLabel(size: labelPanel?.contentView?.fittingSize ?? NSSize(width: 240, height: 70))
        labelPanel?.orderFrontRegardless()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { labelModel.visible = true }
    }

    /// Puts the label beside the orb on the side facing into the screen, clamped to the visible area.
    private func placeLabel(size: CGSize) {
        guard let lp = labelPanel, labelOrb.width > 0, size.width > 1 else { return }
        let orb = labelOrb, gap: CGFloat = 0      // the label carries its own margin
        var origin: NSPoint
        switch edge {
        case .right: origin = NSPoint(x: orb.minX - size.width - gap, y: orb.midY - size.height / 2)
        case .left: origin = NSPoint(x: orb.maxX + gap, y: orb.midY - size.height / 2)
        case .top: origin = NSPoint(x: orb.midX - size.width / 2, y: orb.minY - size.height - gap)
        case .bottom: origin = NSPoint(x: orb.midX - size.width / 2, y: orb.maxY + gap)
        case .floating:
            let vf = screen.visibleFrame
            origin = vertical
                ? (orb.maxX + gap + size.width < vf.maxX ? NSPoint(x: orb.maxX + gap, y: orb.midY - size.height / 2)
                                                         : NSPoint(x: orb.minX - size.width - gap, y: orb.midY - size.height / 2))
                : (orb.maxY + gap + size.height < vf.maxY ? NSPoint(x: orb.midX - size.width / 2, y: orb.maxY + gap)
                                                          : NSPoint(x: orb.midX - size.width / 2, y: orb.minY - size.height - gap))
        }
        lp.setFrame(PanelFactory.clamp(NSRect(origin: origin, size: size)), display: true)
    }

    /// Test hook: shows the label for the n-th orb using the dock's known layout.
    func demoLabel(index: Int) -> NSRect? {
        guard Crew.shared.agents.indices.contains(index) else { return nil }
        let top: CGFloat = 18 + 12 + 14 + 10 + CGFloat(index) * 58
        showLabel(for: Crew.shared.agents[index], orbInWindow: CGRect(x: 18 + 9, y: top, width: 48, height: 48))
        return labelPanel?.frame
    }

    func hideLabel(_ agent: AgentProfile) {
        guard labelModel.agent?.id == agent.id || agent.id.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.12)) { labelModel.visible = false }
        let lp = labelPanel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in if self?.labelModel.visible == false { lp?.orderOut(nil) } }
    }

    // MARK: Dragging an orb onto a target

    func orbDragChanged(_ agent: AgentProfile) {
        let m = pointer()
        if draggingAgent?.id != agent.id {
            draggingAgent = agent
            lift([agent])
        }
        carry(to: m)
        // Holding ⇧ (or hovering the basket) puts the agent in the group basket instead of on a target.
        let grouping = shiftHeld() || overBasket(m)
        if ghostModel.grouping != grouping { withAnimation(Motion.snap) { ghostModel.grouping = grouping } }
        guard Date().timeIntervalSince(lastProbe) > 0.06 else { return }
        lastProbe = Date()
        let overDock = panel.frame.insetBy(dx: -8, dy: -8).contains(m)
        let t = overDock || grouping ? nil : TargetDetector.target(at: m.cgPoint)
        if t != hoveredTarget {
            hoveredTarget = t
            showHighlight(t, agent: agent)
            if t != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    func orbDragEnded(_ agent: AgentProfile) {
        let m = pointer()
        if shiftHeld() || overBasket(m) {
            showHighlight(nil, agent: agent)
            hoveredTarget = nil; draggingAgent = nil; ghostModel.grouping = false
            let g = ghost; ghost = nil
            addToBasket(agent, at: m, ghost: g)
            return
        }
        ghostModel.grouping = false
        let overDock = panel.frame.insetBy(dx: -8, dy: -8).contains(m)
        let target = overDock ? nil : (TargetDetector.target(at: m.cgPoint) ?? hoveredTarget)
        showHighlight(nil, agent: agent)
        hoveredTarget = nil
        draggingAgent = nil
        guard let g = ghost else { return }
        ghost = nil
        if let target {
            Ripple.play(at: m, tint: agent.nsTint)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                g.animator().alphaValue = 0
                g.animator().setFrame(NSRect(x: m.x - 12, y: m.y - 12, width: 24, height: 24), display: true)
            }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
            onDrop?(agent, target, m)
        } else {
            // Not dropped on anything: fly back to the dock.
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                g.animator().alphaValue = 0
                g.animator().setFrameOrigin(NSPoint(x: panel.frame.midX - g.frame.width / 2, y: panel.frame.midY - g.frame.height / 2))
            }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
        }
    }

    /// Picks agents up: their faces under the pointer, with one label that says who they are and what they're over.
    func lift(_ members: [AgentProfile]) {
        ghostModel.target = nil; ghostModel.grouping = false
        let g = PanelFactory.make(HUDPanel.self, root: Carried(members: members, model: ghostModel), size: Carried.size)
        g.ignoresMouseEvents = true
        g.level = .popUpMenu
        g.orderFrontRegardless()
        ghost = g
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func carry(to m: NSPoint) { ghost?.setFrameOrigin(NSPoint(x: m.x - Carried.size.width / 2, y: m.y - Carried.size.height / 2)) }

    /// Test hook: takes the carried agents off the screen.
    func dropGhost() { ghost?.orderOut(nil); ghost = nil; ghostModel.target = nil; ghostModel.grouping = false }

    func showHighlight(_ t: DropTarget?, agent: AgentProfile) {
        withAnimation(Motion.snap) { ghostModel.target = t }
        guard let t else {
            withAnimation(.easeOut(duration: 0.15)) { highlightModel.visible = false }
            let h = highlight
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { if self.hoveredTarget == nil { h?.orderOut(nil) } }
            return
        }
        if highlight == nil {
            highlight = PanelFactory.make(HUDPanel.self, root: TargetHighlight(model: highlightModel), size: NSSize(width: 100, height: 100))
            highlight?.ignoresMouseEvents = true
            highlight?.level = .floating
        }
        let r = t.frame.cocoaRect.insetBy(dx: -6, dy: -6)
        highlight?.setFrame(r, display: true)
        highlightModel.tint = basket.count > 1 && draggingAgent == nil ? DS.accent : agent.face
        highlightModel.radius = min(r.width, r.height) < 160 ? 12 : 16
        highlight?.orderFrontRegardless()
        ghost?.orderFrontRegardless()
        withAnimation(Motion.snap) { highlightModel.visible = true }
    }
}

final class DockLabelModel: ObservableObject {
    @Published var agent: AgentProfile?
    @Published var visible = false
}

struct DockLabelView: View {
    @ObservedObject var model: DockLabelModel
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.agent?.name ?? "").text(.bodyMedium)
            Text(model.agent?.role ?? "").font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                .lineLimit(3).frame(width: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Text("Click to talk, drag to hand over, ⇧-drag to group").font(.system(size: 10.5)).foregroundStyle(DS.ink2).padding(.top, 3)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(14)
        .fixedSize()
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(model.visible ? 1 : 0.96)
    }
}

final class HighlightModel: ObservableObject {
    @Published var tint: Color = DS.accent
    @Published var radius: CGFloat = 16
    @Published var visible = false
}

extension NSRect { var center: NSPoint { NSPoint(x: midX, y: midY) } }

// MARK: Views

struct DockView: View {
    @ObservedObject var bg = BackgroundMode.shared
    @ObservedObject var controller: DockController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var voice = VoiceEngine.shared
    @ObservedObject var live = LiveMode.shared
    @ObservedObject var demo = Demonstration.shared
    @Namespace private var lens

    /// What an agent's orb reflects: a run waiting for the user first, then any run in progress (delegated and board
    /// tasks too), then its main chat.
    private func shownSession(for agent: AgentProfile) -> AgentSession? {
        let own = crew.sessions.filter { $0.agent.id == agent.id }
        return own.first { $0.phase == .awaitingApproval } ?? own.first { $0.isBusy } ?? own.first { !$0.isSubtask }
    }

    /// A row or column, along the dock.
    private func line(_ spacing: CGFloat) -> AnyLayout {
        controller.vertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
    }

    private func ends(_ along: CGFloat, _ across: CGFloat) -> EdgeInsets {
        controller.vertical ? EdgeInsets(top: along, leading: across, bottom: along, trailing: across) : EdgeInsets(top: across, leading: along, bottom: across, trailing: along)
    }

    private func swell(_ i: Int) -> CGFloat {
        guard let p = controller.pointed, let at = crew.agents.firstIndex(where: { $0.id == p }) else { return 1 }
        return [1.14, 1.05][safe: abs(at - i)] ?? 1
    }

    /// Three pieces of glass: the squad, the tools, and a drop to add someone.
    var body: some View {
        let shape = Capsule(style: .continuous)
        let working = !crew.busySessions.isEmpty
        let pieces = line(7), squad = line(10), tools = line(4)
        pieces {
            squad {
                Grip(vertical: controller.vertical)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { _ in controller.dockDragChanged() }
                        .onEnded { _ in controller.dockDragEnded() })
                    .help("Drag to move · snaps to screen edges")
                ForEach(Array(crew.agents.enumerated()), id: \.element.id) { i, agent in
                    DockOrb(agent: agent, controller: controller, session: shownSession(for: agent), swell: swell(i))
                        .onHover { point(agent.id, $0) }
                }
            }
            .padding(ends(12, 9))
            .clearGlass(shape)
            // The beam and its halo appear only while an agent works, so an idle dock costs no animation frames.
            .overlay(BorderBeam(shape: shape, intensity: working ? 0.7 : 0, speed: 0.3))
            .shadow(color: DS.accent.opacity(working ? 0.22 : 0), radius: 8)

            tools {
                tool("talk", voice.state == .listening ? "waveform" : "mic.fill", "Talk", "Talk (or hold Right ⌥)", active: voice.state == .listening) { voice.toggle() }
                tool("live", "dot.radiowaves.left.and.right", "Live mode",
                     live.isOn ? "Live mode is ON — always listening, acting as you talk. Click to stop (⌃⌥L · Esc Esc)" : "Go Live — keeps listening and acts as you talk, until you stop it (⌃⌥L)",
                     active: live.isOn, tint: DS.red, pulsing: live.state == .listening) { live.toggle() }
                tool("teach", "hand.point.up.left.and.text", "Watch and learn",
                     demo.recording ? "Watching — click when you're done to turn it into a skill (⌃⌥W)" : "Watch and learn — do a task once and \(Brand.appName) learns it (⌃⌥W)",
                     active: demo.recording, tint: DS.red, pulsing: demo.recording) { AppDelegate.toggleTeach() }
                tool("chats", "bubble.left.and.bubble.right.fill", "Chats", "Chats & canvas (⌃⌥F)") { controller.onChat?(Crew.shared.chief) }
                tool("tasks", "checklist", "Tasks", "Tasks (⌃⌥T)") { controller.onBoard?() }
                tool("quiet", bg.isOn ? "moon.fill" : "moon", "Background mode",
                     bg.isOn ? "Background mode is ON — agents work silently, no pop-ups (⌃⌥B)" : "Background mode — agents work without pop-ups (⌃⌥B)", active: bg.isOn) { bg.toggle() }
            }
            .padding(ends(10, 15))
            .clearGlass(shape)

            tool("new", "plus", "New agent", "Hire a new agent") { controller.onNewAgent?() }
                .padding(15)
                .clearGlass(Circle())
        }
        .padding(18)
        .onHover { h in controller.hoverChanged(h) }
        .contextMenu {
            Button("Snap Left") { controller.snap(to: .left) }
            Button("Snap Right") { controller.snap(to: .right) }
            Button("Snap Top") { controller.snap(to: .top) }
            Button("Snap Bottom") { controller.snap(to: .bottom) }
            Button("Float Freely") { controller.snap(to: .floating) }
            Divider()
            Button(controller.vertical ? "Make Horizontal" : "Make Vertical") { controller.setOrientation(vertical: !controller.vertical) }
            Toggle("Auto-hide at Edge", isOn: $controller.autoHide)
            Toggle("Hide from Screen Sharing (⌃⌥H)", isOn: Binding(get: { ScreenPrivacy.shared.hideFromCapture }, set: { ScreenPrivacy.shared.setHideFromCapture($0) }))
            Button("Hide Dock (⌃⌥D)") { controller.hide() }
        }
        .fixedSize()
        .reportSize { controller.contentSizeChanged($0) }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: controller.vertical)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: crew.agents.map(\.id))
    }

    private func point(_ id: String, _ on: Bool) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) {
            if on { controller.pointed = id } else if controller.pointed == id { controller.pointed = nil }
        }
    }

    private func tool(_ id: String, _ symbol: String, _ name: String, _ help: String, active: Bool = false, tint: Color = DS.accent, pulsing: Bool = false,
                      action: @escaping () -> Void) -> some View {
        DockButton(symbol: symbol, active: active, tint: tint, pulsing: pulsing, hover: controller.pointed == id) { controller.pressed = ("tool." + id, Date()); action() }
            .background { if controller.pointed == id, !(active && pulsing) { GlassLens(shape: Circle()).matchedGeometryEffect(id: "lens", in: lens) } }
            .background(GeometryReader { g in Color.clear.onAppear { controller.orbFrames["tool." + id] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in controller.orbFrames["tool." + id] = f } })
            .onHover { point(id, $0) }
            .help(help).accessibilityLabel(name)
    }
}

struct Grip: View {
    var vertical: Bool
    var body: some View {
        let dots = (0..<3).map { _ in Circle().fill(DS.ink3).frame(width: 3, height: 3) }
        Group {
            if vertical { HStack(spacing: 3) { ForEach(0..<3, id: \.self) { i in dots[i] } } }
            else { VStack(spacing: 3) { ForEach(0..<3, id: \.self) { i in dots[i] } } }
        }
        .frame(width: vertical ? 40 : 14, height: vertical ? 14 : 40)
        .contentShape(Rectangle())
        .onHover { $0 ? NSCursor.openHand.push() : NSCursor.pop() }
    }
}

struct DockButton: View {
    var symbol: String
    var active = false
    /// Colour when active (defaults to violet).
    var tint: Color = DS.accent
    /// A soft ring that breathes while something is running (Live mode listening, a lesson being watched).
    var pulsing = false
    var hover = false
    var action: () -> Void
    @State private var breathe = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? (pulsing ? Color.white : tint) : DS.ink.opacity(hover ? 1 : 0.72))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
                .background(Circle().fill(active && pulsing ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(active ? 0.16 : 0))))
                .background(
                    Circle().stroke(tint.opacity(0.7), lineWidth: 2)
                        .scaleEffect(breathe ? 1.45 : 1).opacity(pulsing && breathe ? 0 : (pulsing ? 0.8 : 0))
                )
        }
        .onAppear { if pulsing { startBreathing() } }
        .onChange(of: pulsing) { _, on in if on { startBreathing() } else { breathe = false } }
        .buttonStyle(.plain)
    }

    private func startBreathing() {
        breathe = false
        withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { breathe = true }
    }
}

struct DockOrb: View {
    let agent: AgentProfile
    @ObservedObject var controller: DockController
    var session: AgentSession?
    var swell: CGFloat = 1
    @State private var hover = false
    @State private var dragging = false
    @State private var frameInWindow: CGRect = .zero
    @State private var fileTargeted = false

    var body: some View {
        let phase = session?.phase ?? .idle
        let busy = session?.isBusy ?? false
        ZStack {
            AgentAvatar(agent: agent, phase: busy ? phase : .idle, size: 40, orbMotion: true)
            if phase == .awaitingApproval {
                Circle().fill(DS.amber).frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(DS.tile, lineWidth: 1.5))
                    .offset(x: 15, y: -15)
            }
        }
        .frame(width: 48, height: 48)
        .overlay(alignment: .bottomTrailing) {
            if busy, hover, !dragging {
                Button { session?.cancel() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.page)
                        .frame(width: 20, height: 20).background(Circle().fill(DS.ink)).overlay(Circle().strokeBorder(DS.tile, lineWidth: 2).padding(-1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).help("Stop \(agent.name)").accessibilityLabel("Stop \(agent.name)")
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .overlay(Circle().strokeBorder(DS.accent, lineWidth: 2).padding(-3).opacity(fileTargeted ? 1 : 0))
        .scaleEffect(fileTargeted ? 1.16 : swell)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: fileTargeted)
        // Files and folders dragged from Finder onto an agent: attach them and ask what to do.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            controller.onFilesDropped?(agent, files)
            return true
        } isTargeted: { on in
            fileTargeted = on
            if on { controller.showLabel(for: agent, orbInWindow: frameInWindow) } else { controller.hideLabel(agent) }
        }
        .opacity(dragging ? 0.35 : 1)
        .background(GeometryReader { g in Color.clear.onAppear { frameInWindow = g.frame(in: .global); controller.orbFrames[agent.id] = frameInWindow }
            .onChange(of: g.frame(in: .global)) { _, f in frameInWindow = f; controller.orbFrames[agent.id] = f } })
        .contentShape(Circle())
        .onHover { h in
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hover = h }
            if h && !dragging { controller.showLabel(for: agent, orbInWindow: frameInWindow) } else { controller.hideLabel(agent) }
        }
        .onTapGesture { controller.hideLabel(agent); controller.onTalk?(agent) }
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in dragging = true; controller.hideLabel(agent); controller.orbDragChanged(agent) }
            .onEnded { _ in dragging = false; controller.orbDragEnded(agent) })
        .contextMenu {
            Button("Talk to \(agent.name)") { controller.onTalk?(agent) }
            Button("Open \(agent.name)'s Chats") { controller.onChat?(agent) }
            if let s = session, s.isBusy { Button("Stop \(agent.name)") { s.cancel() } }
            Button("Open \(agent.name)'s Folder (SOUL.md, MEMORY.md)") { Crew.shared.openFolder(agent.id) }
            if !agent.isChief && !agent.id.hasPrefix("plugin-") {
                Divider()
                Button("Remove \(agent.name)") { Crew.shared.remove(agent.id) }
            }
        }
        // The hover label already names the agent; a tooltip on top of it would show the same thing twice.
        .accessibilityLabel("\(agent.name), \(agent.role)")
        .accessibilityHint("Click to talk. Drag onto a folder, file, tab or window to hand it over.")
    }
}

final class GhostModel: ObservableObject {
    @Published var grouping = false
    @Published var target: DropTarget?
}

/// What travels with the pointer while agents are dragged: their faces, and one label under them. The label is the same
/// pill their cursors wear. It says who they are, then what they're over, so nothing else on screen needs a caption.
struct Carried: View {
    static let size = NSSize(width: 320, height: 150)
    let members: [AgentProfile]
    @ObservedObject var model: GhostModel
    @State private var up = false

    private var label: (symbol: String?, text: String) {
        if model.grouping { return ("plus", members.count == 1 ? "Add \(members[0].name)" : "Add to group") }
        if let t = model.target { return (t.symbol, t.shortLabel) }
        return (nil, members.count <= 3 ? members.map(\.name).joined(separator: ", ") : "\(members.count) agents")
    }

    var body: some View {
        let team = members.count > 1
        AvatarStack(members: members, size: team ? 42 : 48, surface: .white)
            .overlay { if !team { Circle().strokeBorder(.white, lineWidth: 2.5).padding(-2.5) } }
            .shadow(color: .black.opacity(up ? 0.28 : 0), radius: 12, y: 8)
            .scaleEffect(up ? 1 : 0.8)
            .overlay(alignment: .bottom) {
                HStack(spacing: 5) {
                    if let s = label.symbol { Image(systemName: s).font(.system(size: 10.5, weight: .semibold)) }
                    Text(label.text).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule(style: .continuous).fill(team ? DS.accent : members[0].face))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                .frame(maxWidth: 260)
                .fixedSize()
                .contentTransition(.opacity)
                .offset(y: 34)
                .opacity(up ? 1 : 0)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .onAppear { withAnimation(Motion.arrive) { up = true } }
    }
}

/// A calm outline around whatever the agents would land on.
struct TargetHighlight: View {
    @ObservedObject var model: HighlightModel
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.radius, style: .continuous)
        shape.fill(model.tint.opacity(0.10))
            .overlay(shape.strokeBorder(.white.opacity(0.9), lineWidth: 4.5))
            .overlay(shape.inset(by: 1).strokeBorder(model.tint, lineWidth: 2.5))
            .opacity(model.visible ? 1 : 0)
            .scaleEffect(model.visible ? 1 : 0.985)
    }
}

/// One soft ring where agents land.
enum Ripple {
    @MainActor
    static func play(at p: NSPoint, tint: NSColor) {
        let size: CGFloat = 140
        let panel = PanelFactory.make(HUDPanel.self, root: RippleView(tint: Color(nsColor: tint.carryingWhite), size: size), size: NSSize(width: size, height: size))
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.setFrameOrigin(NSPoint(x: p.x - size / 2, y: p.y - size / 2))
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { panel.orderOut(nil) }
    }
}

struct RippleView: View {
    var tint: Color
    var size: CGFloat
    @State private var go = false
    var body: some View {
        Circle().fill(tint.opacity(0.16)).overlay(Circle().strokeBorder(tint, lineWidth: 2))
            .scaleEffect(go ? 1 : 0.2).opacity(go ? 0 : 1)
            .frame(width: size, height: size)
            .onAppear { withAnimation(.easeOut(duration: 0.5)) { go = true } }
    }
}
