import AppKit
import SwiftUI

/// The squad's rail on the desktop: the same pieces as the window's. Drag it anywhere; it snaps to an edge (turning vertical or
/// horizontal) and can auto-hide. A click on a face opens that chat; a drag hands the agent whatever it is let go on.
@MainActor
final class DockController: ObservableObject {
    enum Edge: String { case left, right, top, bottom, floating }

    /// What the pointer is on: the lens glides there, and what is next to it swells a little.
    @Published var pointed: String?
    @Published var edge: Edge
    @Published var vertical: Bool
    @Published var autoHide: Bool {
        didSet {
            guard autoHide != oldValue else { return }
            Self.save(["dock.autoHide": autoHide])
            // Hiding takes an edge to hide at.
            if autoHide, edge == .floating { snap(to: nearestEdge.edge) } else { place(animated: true) }
            hideIfAway()
        }
    }
    @Published var collapsed = false                 // auto-hidden into the edge
    /// Tucked away where another display goes on past the edge, so there is nowhere to slide to and only a strip takes the pointer.
    @Published private(set) var unseen = false
    /// Shrunk to one small circle, until it is clicked.
    @Published private(set) var small: Bool
    /// On its way between the two: everything on it draws together where the circle is.
    @Published private(set) var folding = false
    @Published var draggingAgent: AgentProfile?
    @Published var hoveredTarget: DropTarget?

    var onTalk: ((AgentProfile) -> Void)?
    var onDrop: ((AgentProfile, DropTarget, NSPoint) -> Void)?
    var onNewAgent: (() -> Void)?
    var onBoard: (() -> Void)?
    var onChat: ((AgentProfile) -> Void)?
    /// The board. Without one set, the drop on top opens the tasks.
    var onDashboard: (() -> Void)?
    /// The faces of the window's own rail, in screen coordinates and named as in `orbFrames`, so an agent can be let go on them too.
    var railFrames: () -> [String: NSRect] = { [:] }
    var onFilesDropped: ((AgentProfile, [URL]) -> Void)?
    /// A basket of agents (shift-drag orbs into it) dropped on a target, or opened as a chat.
    var onGroupDrop: (([AgentProfile], DropTarget, NSPoint) -> Void)?
    var onGroupChat: (([AgentProfile]) -> Void)?
    @Published var basket: [AgentProfile] = []
    /// Who was in the tray when it was emptied, while it fades away.
    @Published var trayLeaving: [AgentProfile] = []
    var basketPanel: HUDPanel?
    var basketMoveOrigin: (mouse: NSPoint, panel: NSPoint)?
    let ghostModel = GhostModel()
    /// The face a held agent is over: an agent's id, or "group.<id>".
    @Published var overFace: String?
    /// The tray is on screen, is being carried, is about to take one more, and what it is over.
    @Published var trayShown = false
    @Published var trayCarried = false
    @Published var trayTakes = false
    @Published var trayOver: DropTarget?
    /// The latest member came in just now (it slides in; the first ones arrive with the tray).
    var trayJoined: String?
    let hint = HintBar()

    var panel: HUDPanel!
    /// The display it was put on, by the name macOS keeps for it. It waits elsewhere while that one is away.
    private var display: String?
    private var anchor: CGPoint            // floating: top-left in Cocoa coords; edges: center along the edge (fraction 0…1 in x)
    private var hideWork: DispatchWorkItem?
    private var moveOrigin: NSPoint?
    private var panelOrigin: NSPoint?

    // Drag-to-target machinery
    var ghost: HUDPanel?
    var highlight: HUDPanel?
    var lastProbe = Date.distantPast
    /// A question about what's under the pointer is out, the point that comes next, and how often the answer stopped mattering.
    private var probing = false, probes = 0
    private var probeWaits: (CGPoint, (DropTarget?) -> Void)?
    let highlightModel = HighlightModel()
    /// Where the drag is and whether ⇧ is held. `--drops-probe` stands in for the user's hand here.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    var shiftHeld: () -> Bool = { NSEvent.modifierFlags.contains(.shift) }

    init() {
        let d = UserDefaults.standard
        edge = Edge(rawValue: d.string(forKey: "dock.edge") ?? "") ?? .left
        vertical = d.object(forKey: "dock.vertical") as? Bool ?? true
        autoHide = d.object(forKey: "dock.autoHide") as? Bool ?? false
        anchor = CGPoint(x: d.double(forKey: "dock.anchorX"), y: d.object(forKey: "dock.anchorY") as? Double ?? 0.5)
        display = d.string(forKey: "dock.display")
        small = d.bool(forKey: "dock.small")
        if edge == .left || edge == .right { vertical = true } else if edge != .floating { vertical = false }
        panel = PanelFactory.make(HUDPanel.self, root: DockView(controller: self), size: NSSize(width: 100, height: 460))
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        PanelFactory.onContentSize(panel) { [weak self] s in self?.contentSizeChanged(s) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(animated: false) }
        }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    func show() {
        Self.save(["dock.hidden": false])
        ScreenPrivacy.shared.dockDidChange(visible: true)
        place(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        hideIfAway()
        guard !aside else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
    }

    /// The window has a rail of its own: while it is in front, the dock steps aside. It keeps its place, so what pours out of it
    /// and what flies home to it still knows where that is.
    private(set) var aside = false
    func setAside(_ away: Bool, animated: Bool = true) {
        guard away != aside else { return }
        aside = away
        panel.ignoresMouseEvents = away
        if away { hideTip() }
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = animated ? 0.25 : 0; panel.animator().alphaValue = away ? 0 : 1 }
    }

    func hide() {
        Self.save(["dock.hidden": true])
        ScreenPrivacy.shared.dockDidChange(visible: false)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }, completionHandler: { [weak self] in
            Task { @MainActor in self?.panel.orderOut(nil) }
        })
    }

    func toggle() {
        let hiding = panel.isVisible
        hiding ? hide() : show()
        // The window's own rail is there instead, so nothing would seem to happen.
        guard aside else { return }
        hint.show(hiding ? "Dock off" : "Dock on: it shows when the window is away", down: false, near: NSEvent.mouseLocation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in if self?.draggingAgent == nil { self?.hint.hide() } }
    }

    /// Shrinks it to one circle where it stands, or opens it again.
    func shrink(_ on: Bool) {
        guard small != on, !folding else { return }
        hideTip()
        pointed = nil
        Self.save(["dock.small": on])
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(.easeIn(duration: still ? 0 : 0.15)) { folding = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + (still ? 0 : 0.15)) { [weak self] in
            guard let self else { return }
            self.small = on
            // The panel takes its new size first, so nothing is cut off while it opens.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { withAnimation(still ? nil : .spring(response: 0.36, dampingFraction: 0.74)) { self.folding = false } }
        }
    }

    /// Where the circle is on the full dock, and so where it opens from.
    var fold: UnitPoint {
        if edge == .floating { return vertical ? .top : .leading }
        return vertical ? UnitPoint(x: 0.5, y: 1 - anchor.y) : UnitPoint(x: anchor.x, y: 0.5)
    }

    // MARK: Layout

    /// The display it belongs on, or the one it is on. None for a moment while displays change.
    private var screen: NSScreen? {
        NSScreen.screens.first { $0.uuid == display && display != nil } ?? under ?? NSScreen.main ?? NSScreen.screens.first
    }
    private var under: NSScreen? { panel.flatMap { p in NSScreen.screens.first { $0.frame.contains(p.frame.center) } } }

    /// What the dock's content needs. The panel's own size lags behind it while a move is animating.
    private var contentSize: NSSize?

    func contentSizeChanged(_ size: CGSize) {
        guard size.width > 10 else { return }
        contentSize = NSSize(width: ceil(size.width), height: ceil(size.height))
        place(animated: false)
    }

    /// Where the dock goes on a display. Tucked in, it slides over the edge up to a sliver, unless another display goes on there:
    /// then the sliver is all there is of it.
    nonisolated static func spot(_ edge: Edge, anchor: CGPoint, size s: NSSize, tucked: Bool, on sf: NSRect, visible vf: NSRect, others: [NSRect]) -> (frame: NSRect, unseen: Bool) {
        let sliver: CGFloat = 7
        var o: NSPoint, gone: NSRect
        switch edge {
        case .left:
            o = NSPoint(x: vf.minX + 8, y: vf.minY + (vf.height - s.height) * anchor.y)
            gone = NSRect(x: sf.minX - s.width + sliver, y: o.y, width: s.width, height: s.height)
        case .right:
            o = NSPoint(x: vf.maxX - s.width - 8, y: vf.minY + (vf.height - s.height) * anchor.y)
            gone = NSRect(x: sf.maxX - sliver, y: o.y, width: s.width, height: s.height)
        case .top:
            o = NSPoint(x: vf.minX + (vf.width - s.width) * anchor.x, y: vf.maxY - s.height - 8)
            gone = NSRect(x: o.x, y: vf.maxY - sliver, width: s.width, height: s.height)
        case .bottom:
            o = NSPoint(x: vf.minX + (vf.width - s.width) * anchor.x, y: vf.minY + 8)
            gone = NSRect(x: o.x, y: sf.minY - s.height + sliver, width: s.width, height: s.height)
        case .floating:
            o = NSPoint(x: min(max(anchor.x, vf.minX), vf.maxX - s.width), y: min(max(anchor.y - s.height, vf.minY), vf.maxY - s.height))
            return (NSRect(origin: o, size: s), false)
        }
        guard tucked else { return (NSRect(origin: o, size: s), false) }
        // Under the menu bar, `gone` is still on this display, which is as it always was.
        guard others.contains(where: { $0.intersects(gone) }) else { return (gone, false) }
        return (gone.intersection(sf), true)
    }

    /// Positions the panel for the current edge/anchor, honoring auto-hide (leaving a 7 pt sliver on screen).
    func place(animated: Bool) {
        guard let screen else { return }
        let r = Self.spot(edge, anchor: anchor, size: contentSize ?? panel.frame.size, tucked: autoHide && collapsed, on: screen.frame, visible: screen.visibleFrame,
                          others: NSScreen.screens.filter { $0 != screen }.map(\.frame))
        if unseen != r.unseen { unseen = r.unseen }
        let target = r.frame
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

    /// How many faces fit along the dock with the drops and tools around them.
    var faces: Int {
        guard let vf = screen?.visibleFrame else { return 2 }
        let long: CGFloat = vertical ? vf.height : vf.width, tools: CGFloat = vertical ? 114 : 132
        // Around the faces: the shadow's room, two drops and the small button, the gaps between the pieces, and the capsules' ends.
        let around: CGFloat = 36 + 92 + 28 + 32 + 32
        return max(2, Int((long - around - tools) / 58))
    }

    // MARK: Moving the dock

    func dockDragChanged() {
        let m = NSEvent.mouseLocation
        if moveOrigin == nil { moveOrigin = m; panelOrigin = panel.frame.origin; collapsed = false; hideTip() }
        guard let mo = moveOrigin, let po = panelOrigin else { return }
        panel.setFrameOrigin(NSPoint(x: po.x + m.x - mo.x, y: po.y + m.y - mo.y))
    }

    func dockDragEnded() {
        moveOrigin = nil; panelOrigin = nil
        display = (under ?? screen)?.uuid
        let f = panel.frame, vf = screen?.visibleFrame ?? f
        let nearest = nearestEdge
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            if nearest.away < 110 || autoHide {
                edge = nearest.edge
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

    private var nearestEdge: (edge: Edge, away: CGFloat) {
        let f = panel.frame, vf = screen?.visibleFrame ?? f
        return [(.left, f.minX - vf.minX), (.right, vf.maxX - f.maxX), (.top, vf.maxY - f.maxY), (.bottom, f.minY - vf.minY)].min { $0.1 < $1.1 }!
    }

    func setOrientation(vertical v: Bool) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { vertical = v }
        if edge != .floating { edge = v ? (edge == .top || edge == .bottom ? .left : edge) : (edge == .left || edge == .right ? .bottom : edge) }
        persist(); DispatchQueue.main.async { self.place(animated: true) }
    }

    func snap(to e: Edge) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)   // a trackpad tick as it docks
        if e == .floating { autoHide = false }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            edge = e; vertical = e == .left || e == .right || (e == .floating && vertical)
            anchor = e == .floating ? CGPoint(x: panel.frame.minX, y: panel.frame.maxY) : CGPoint(x: 0.5, y: 0.5)
        }
        persist(); DispatchQueue.main.async { self.place(animated: true) }
    }

    private func persist() {
        if let display { Self.save(["dock.display": display]) }
        Self.save(["dock.edge": edge.rawValue, "dock.vertical": vertical, "dock.anchorX": Double(anchor.x), "dock.anchorY": Double(anchor.y)])
    }

    /// A copy running on a data folder of its own (a check, a gallery) shares these with the user's app, so it leaves them alone.
    private static func save(_ values: [String: Any]) {
        guard Brand.dataDir == Brand.workspace(in: FileManager.default.homeDirectoryForCurrentUser) else { return }
        for (k, v) in values { UserDefaults.standard.set(v, forKey: k) }
    }

    // MARK: Auto-hide

    /// Away it goes without the pointer having to come by first.
    private func hideIfAway() {
        if !autoHide { collapsed = false; place(animated: true) } else if !panel.frame.contains(NSEvent.mouseLocation) { hoverChanged(false) }
    }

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

    // MARK: Tips (in a panel of their own, so the dock's bounds never cut them)

    private var labelPanel: HUDPanel?
    private let tip = DockTipModel()
    private var tipWork: DispatchWorkItem?

    private var labelOrb: NSRect = .zero
    /// Each agent's place in the dock (window coordinates, origin top-left): where its cursor leaves from and returns to.
    var orbFrames: [String: CGRect] = [:]

    func orbCenter(_ agentID: String) -> NSPoint? {
        guard panel.isVisible, !(autoHide && collapsed), let r = orbFrames[small ? Self.circle : agentID], r.width > 0 else { return nil }
        return NSPoint(x: panel.frame.minX + r.midX, y: panel.frame.maxY - r.midY)
    }

    /// The small dock's one circle, which everything pours from and flies home to.
    static let circle = "tool.dock"

    /// The button clicked last, so what it opens comes out of that button.
    var pressed: (id: String, at: Date)?

    /// Where glass pours from and back to: an agent, or a button as "tool.<name>". A dock tucked into the edge pours from the edge.
    func spout(_ id: String) -> NSRect? {
        // The board's drop stands for what used to have buttons of their own.
        let id = small ? Self.circle : orbFrames[id] == nil && ["tool.tasks", "tool.chats"].contains(id) ? "tool.board" : id
        guard panel.isVisible, let r = orbFrames[id], r.width > 0 else { return nil }
        var c = NSPoint(x: panel.frame.minX + r.midX, y: panel.frame.maxY - r.midY)
        if autoHide, collapsed {
            guard let s = screen?.frame else { return nil }
            c = NSPoint(x: min(max(c.x, s.minX), s.maxX), y: min(max(c.y, s.minY), s.maxY))
        }
        return NSRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)
    }

    /// Shows what something on the dock is, after a moment under the pointer.
    func pointAt(_ id: String, _ on: Bool, title: String = "", detail: String = "") {
        withAnimation(Motion.hover) { if on { pointed = id } else if pointed == id { pointed = nil } }
        tipWork?.cancel()
        guard on, draggingAgent == nil, let r = orbFrames[id] else { hideTip(); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pointed == id, self.draggingAgent == nil, self.moveOrigin == nil else { return }
            self.showTip(title, detail, at: r)
        }
        tipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RailTip.delay, execute: work)
    }

    func showTip(_ title: String, _ detail: String, at r: CGRect) {
        guard r.width > 0 else { return }
        if labelPanel == nil {
            let lp = PanelFactory.make(HUDPanel.self, root: DockTipView(model: tip), size: NSSize(width: 260, height: 80))
            lp.ignoresMouseEvents = true
            lp.level = .popUpMenu
            PanelFactory.onContentSize(lp) { [weak self] s in self?.placeLabel(size: s) }
            labelPanel = lp
        }
        tip.title = title; tip.detail = detail
        // SwiftUI's global space starts at the window's top left.
        let pf = panel.frame
        labelOrb = NSRect(x: pf.minX + r.minX, y: pf.maxY - r.maxY, width: r.width, height: r.height)
        placeLabel(size: labelPanel?.contentView?.fittingSize ?? NSSize(width: 200, height: 72))
        labelPanel?.orderFrontRegardless()
        withAnimation(RailTip.animation) { tip.visible = true }
    }

    func showLabel(for agent: AgentProfile, orbInWindow r: CGRect) {
        guard draggingAgent == nil else { return }
        showTip(agent.name, DockLine.of(agent), at: r)
    }

    /// Puts the tip beside its face, on the side facing into the screen.
    private func placeLabel(size: CGSize) {
        guard let lp = labelPanel, labelOrb.width > 0, size.width > 1 else { return }
        // The tip starts 66 from the face's edge, less the margin its shadow needs.
        let orb = labelOrb, m = DockTipView.margin, gap = 12 + max(0, (54 - orb.width) / 2)
        var side = edge
        if edge == .floating {
            guard let vf = screen?.visibleFrame else { return }
            side = vertical ? (orb.maxX + gap + size.width < vf.maxX ? .left : .right) : (orb.maxY + gap + size.height < vf.maxY ? .bottom : .top)
        }
        let origin: NSPoint
        switch side {
        case .right: origin = NSPoint(x: orb.minX - gap - size.width + m, y: orb.midY - size.height / 2)
        case .top: origin = NSPoint(x: orb.midX - size.width / 2, y: orb.minY - gap - size.height + m)
        case .bottom: origin = NSPoint(x: orb.midX - size.width / 2, y: orb.maxY + gap - m)
        default: origin = NSPoint(x: orb.maxX + gap - m, y: orb.midY - size.height / 2)
        }
        tip.from = side == .right ? .trailing : side == .top ? .top : side == .bottom ? .bottom : .leading
        lp.setFrame(PanelFactory.clamp(NSRect(origin: origin, size: size)), display: true)
    }

    /// Test hook: shows the tip of the n-th agent.
    func demoLabel(index: Int) -> NSRect? {
        guard let a = Crew.shared.agents[safe: index], let r = orbFrames[a.id] else { return nil }
        showLabel(for: a, orbInWindow: r)
        return labelPanel?.frame
    }

    func hideLabel(_ agent: AgentProfile) { hideTip() }

    func hideTip() {
        tipWork?.cancel(); tipWork = nil
        guard tip.visible else { return }
        withAnimation(.easeOut(duration: 0.12)) { tip.visible = false }
        let lp = labelPanel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in if self?.tip.visible == false { lp?.orderOut(nil) } }
    }

    // MARK: Dragging an orb onto a target

    /// The face at a point, on the dock or on the window's rail.
    private func face(at m: NSPoint, except id: String) -> String? {
        if panel.isVisible, !aside {
            let pf = panel.frame
            if let hit = orbFrames.first(where: { k, r in
                !k.hasPrefix("tool.") && k != id && NSRect(x: pf.minX + r.minX, y: pf.maxY - r.maxY, width: r.width, height: r.height).contains(m)
            }) { return hit.key }
        }
        return railFrames().first { !$0.key.hasPrefix("tool.") && $0.key != id && $0.value.contains(m) }?.key
    }

    /// Whether a point is on one of the rails, where there is nothing to hand over.
    func onRail(_ m: NSPoint) -> Bool {
        panel.isVisible && !aside && panel.frame.insetBy(dx: 10, dy: 10).contains(m) || railFrames().values.contains { $0.contains(m) }
    }

    /// Call it all through a drag of an agent's face, wherever that face is. Only the pointer matters.
    func orbDragChanged(_ agent: AgentProfile) {
        let m = pointer()
        if draggingAgent?.id != agent.id {
            draggingAgent = agent
            hideTip()
            lift([agent])
        }
        carry(to: m)
        // Holding ⇧ (or being over the tray) puts the agent in the tray instead of on something.
        let grouping = shiftHeld() || overBasket(m), over = grouping ? nil : face(at: m, except: agent.id)
        if ghostModel.grouping != grouping { withAnimation(Motion.snap) { ghostModel.grouping = grouping } }
        if trayTakes != (grouping && !basket.isEmpty) { withAnimation(.easeInOut(duration: 0.25)) { trayTakes = grouping && !basket.isEmpty } }
        if overFace != over {
            overFace = over
            withAnimation(Motion.snap) { ghostModel.label = over.flatMap(Self.joining) }
            if over != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
        hint.show(DragHint.text(grouping: grouping, name: agent.name, tray: basket.map(\.name)), down: grouping, near: m)
        guard Date().timeIntervalSince(lastProbe) > 0.06 else { return }
        lastProbe = Date()
        probe(grouping || over != nil || onRail(m) ? nil : m.cgPoint) { [weak self] t in
            guard let self, self.draggingAgent?.id == agent.id, t != self.hoveredTarget else { return }
            self.hoveredTarget = t
            self.showHighlight(t, agent: agent)
            if t != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    /// What's under a point, for a drag. One question at a time: while an app takes its time, only the newest point waits.
    func probe(_ p: CGPoint?, _ found: @escaping (DropTarget?) -> Void) {
        guard let p else { probeWaits = nil; probes += 1; found(nil); return }
        guard !probing else { probeWaits = (p, found); return }
        probing = true
        let n = probes
        Task {
            let t = await TargetDetector.under(p)
            probing = false
            if n == probes { found(t) }
            if let w = probeWaits { probeWaits = nil; probe(w.0, w.1) }
        }
    }

    /// "Group with Juno", or "Add to Launch".
    static func joining(_ face: String) -> String? {
        if face.hasPrefix("group.") { return GroupChats.shared.room(String(face.dropFirst(6))).map { "Add to \($0.title)" } }
        return Crew.shared.agents.first { $0.id == face }.map { "Group with \($0.name)" }
    }

    /// `home` is where the face flies back to when it wasn't let go on anything; without one, its place in the dock.
    func orbDragEnded(_ agent: AgentProfile, home: NSPoint? = nil) {
        let m = pointer(), over = overFace, held = hoveredTarget
        hint.hide()
        showHighlight(nil, agent: agent)
        hoveredTarget = nil; draggingAgent = nil; overFace = nil; trayTakes = false; ghostModel.label = nil
        let g = ghost; ghost = nil
        if shiftHeld() || overBasket(m) {
            ghostModel.grouping = false
            addToBasket(agent, at: m, ghost: g)
            return
        }
        ghostModel.grouping = false
        guard let g else { return }
        if let over {
            settle(g, at: m, tint: DS.accentNS)
            join(agent, with: over)
        } else if onRail(m) {
            flyHome(g, agent, home)
        } else {
            Task {
                guard let target = await TargetDetector.under(m.cgPoint) ?? held else { flyHome(g, agent, home); return }
                settle(g, at: m, tint: DS.accentNS)
                onDrop?(agent, target, m)
            }
        }
    }

    private func flyHome(_ g: NSPanel, _ agent: AgentProfile, _ home: NSPoint?) {
        let to = home ?? orbCenter(agent.id) ?? panel.frame.center
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            g.animator().alphaValue = 0
            g.animator().setFrame(NSRect(x: to.x - g.frame.width / 2, y: to.y - g.frame.height / 2, width: g.frame.width, height: g.frame.height), display: true)
        }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
    }

    /// Let go on another agent, the two become a group. Let go on a group, it joins.
    func join(_ agent: AgentProfile, with face: String) {
        guard face.hasPrefix("group.") else {
            if let other = Crew.shared.agents.first(where: { $0.id == face }) { pressed = (other.id, Date()); onGroupChat?([other, agent]) }
            return
        }
        guard let g = GroupChats.shared.room(String(face.dropFirst(6))) else { return }
        pressed = (face, Date())
        if !g.memberIDs.contains(agent.id) {
            g.memberIDs.append(agent.id)
            g.messages.append(GroupMessage(from: "you", kind: .notice, text: "\(agent.name) joined."))
            g.updated = Date()
            GroupChats.shared.save(g)
        }
        GroupChats.shared.onShow?(g)
    }

    /// Picks agents up: their faces under the pointer, with one label that says who they are and what they're over.
    func lift(_ members: [AgentProfile]) {
        ghostModel.target = nil; ghostModel.grouping = false; ghostModel.label = nil
        let g = PanelFactory.make(HUDPanel.self, root: Carried(members: members, model: ghostModel), size: Carried.size)
        g.ignoresMouseEvents = true
        g.level = .popUpMenu
        g.orderFrontRegardless()
        ghost = g
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func carry(to m: NSPoint) { ghost?.setFrameOrigin(NSPoint(x: m.x - Carried.size.width / 2, y: m.y - Carried.size.height / 2)) }

    /// Test hook: takes the carried agents off the screen.
    func dropGhost() { ghost?.orderOut(nil); ghost = nil; ghostModel.target = nil; ghostModel.grouping = false; ghostModel.label = nil }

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
        let r = t.frame.cocoaRect, item = min(r.width, r.height) < 160
        highlight?.setFrame(r.insetBy(dx: -TargetHighlight.margin, dy: -TargetHighlight.margin), display: true)
        highlightModel.tint = DS.accent
        highlightModel.item = item
        highlightModel.radius = item ? 14 : 16
        highlight?.orderFrontRegardless()
        ghost?.orderFrontRegardless()
        withAnimation(Motion.snap) { highlightModel.visible = true }
    }
}

extension NSRect { var center: NSPoint { NSPoint(x: midX, y: midY) } }

extension NSScreen {
    /// The name macOS keeps for a display, also after it was unplugged or the Mac restarted.
    var uuid: String? {
        guard let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID, let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String
    }
}
