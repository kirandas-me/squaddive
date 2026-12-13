import AppKit
import SwiftUI

/// The group basket: ⇧-drag orbs out of the dock to collect agents, then drag the basket onto a folder, file, tab or
/// window (or press Chat) to start a group chat where they work on it together.
extension DockController {
    func overBasket(_ p: NSPoint) -> Bool {
        guard let b = basketPanel, b.isVisible, !basket.isEmpty else { return false }
        return b.frame.insetBy(dx: 10, dy: 10).contains(p)
    }

    func addToBasket(_ agent: AgentProfile, at m: NSPoint, ghost g: HUDPanel?) {
        let fresh = basketPanel?.isVisible != true || basket.isEmpty
        if !basket.contains(where: { $0.id == agent.id }) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { basket.append(agent) }
        }
        if basketPanel == nil {
            let p = PanelFactory.make(HUDPanel.self, root: BasketView(controller: self), size: NSSize(width: 260, height: 130))
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            PanelFactory.onContentSize(p) { [weak self, weak p] s in
                guard let p, s.width > 10 else { return }
                var f = p.frame
                let top = f.maxY
                f.size = NSSize(width: ceil(s.width), height: ceil(s.height))
                f.origin.y = top - f.height
                p.setFrame(PanelFactory.clamp(f), display: true)
                _ = self
            }
            basketPanel = p
        }
        guard let b = basketPanel else { return }
        if fresh {
            let s = b.frame.size
            b.setFrame(PanelFactory.clamp(NSRect(x: m.x - s.width / 2, y: m.y - s.height / 2, width: s.width, height: s.height)), display: true)
            b.alphaValue = 0
            b.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; b.animator().alphaValue = 1 }
        }
        Ripple.play(at: NSPoint(x: b.frame.midX, y: b.frame.midY), tint: agent.nsTint)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        guard let g else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            g.animator().alphaValue = 0
            g.animator().setFrame(NSRect(x: b.frame.midX - 15, y: b.frame.midY - 15, width: 30, height: 30), display: true)
        }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
    }

    func removeFromBasket(_ agent: AgentProfile) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { basket.removeAll { $0.id == agent.id } }
        if basket.isEmpty { clearBasket() }
    }

    func clearBasket() {
        basket = []
        guard let b = basketPanel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; b.animator().alphaValue = 0 },
                                            completionHandler: { Task { @MainActor in b.orderOut(nil) } })
    }

    func openBasketChat() {
        let members = basket
        guard members.count >= 1 else { return }
        clearBasket()
        onGroupChat?(members)
    }

    // Moving the basket by its grip.
    func basketMoveChanged() {
        guard let b = basketPanel else { return }
        let m = NSEvent.mouseLocation
        if basketMoveOrigin == nil { basketMoveOrigin = (m, b.frame.origin) }
        guard let o = basketMoveOrigin else { return }
        b.setFrameOrigin(NSPoint(x: o.panel.x + m.x - o.mouse.x, y: o.panel.y + m.y - o.mouse.y))
    }

    func basketMoveEnded() { basketMoveOrigin = nil }

    // Dragging the basket's agents onto a target.
    var basketLabel: String { basket.count <= 3 ? basket.map(\.name).joined(separator: ", ") : "\(basket[0].name) + \(basket.count - 1)" }

    func basketDragChanged() {
        guard let lead = basket.first else { return }
        let m = NSEvent.mouseLocation
        if ghost == nil {
            ghost = PanelFactory.make(HUDPanel.self, root: GroupGhost(members: basket), size: NSSize(width: 180, height: 130))
            ghost?.ignoresMouseEvents = true
            ghost?.level = .popUpMenu
            ghost?.orderFrontRegardless()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if let g = ghost { g.setFrameOrigin(NSPoint(x: m.x - g.frame.width / 2, y: m.y - g.frame.height / 2)) }
        guard Date().timeIntervalSince(lastProbe) > 0.06 else { return }
        lastProbe = Date()
        let t = overOwnPanels(m) ? nil : TargetDetector.target(at: m.cgPoint)
        if t != hoveredTarget {
            hoveredTarget = t
            showHighlight(t, agent: lead, label: basketLabel)
            if t != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    func basketDragEnded() {
        guard let lead = basket.first else { return }
        let m = NSEvent.mouseLocation
        let target = overOwnPanels(m) ? nil : (TargetDetector.target(at: m.cgPoint) ?? hoveredTarget)
        showHighlight(nil, agent: lead)
        hoveredTarget = nil
        guard let g = ghost else { return }
        ghost = nil
        if let target {
            let members = basket
            Ripple.play(at: m, tint: lead.nsTint)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                g.animator().alphaValue = 0
                g.animator().setFrame(NSRect(x: m.x - 12, y: m.y - 12, width: 24, height: 24), display: true)
            }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
            clearBasket()
            onGroupDrop?(members, target, m)
        } else {
            let home = basketPanel?.frame ?? panel.frame
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                g.animator().alphaValue = 0
                g.animator().setFrameOrigin(NSPoint(x: home.midX - g.frame.width / 2, y: home.midY - g.frame.height / 2))
            }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
        }
    }

    private func overOwnPanels(_ m: NSPoint) -> Bool {
        panel.frame.insetBy(dx: -8, dy: -8).contains(m) || (basketPanel?.isVisible == true && basketPanel!.frame.contains(m))
    }

    /// Test hook: fills the basket with these agents near the dock.
    func demoBasket(_ agents: [AgentProfile]) -> NSRect? {
        let p = NSPoint(x: panel.frame.minX - 170, y: panel.frame.midY)
        for a in agents { addToBasket(a, at: p, ghost: nil) }
        return basketPanel?.frame
    }
}

struct GhostLabelStyle: LabelStyle {
    var icon: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if icon { configuration.icon }
            configuration.title
        }
    }
}

struct AvatarStack: View {
    let members: [AgentProfile]
    var size: CGFloat = 30
    var phase: AgentSession.Phase = .idle
    var body: some View {
        HStack(spacing: -size * 0.32) {
            ForEach(Array(members.enumerated()), id: \.element.id) { i, a in
                AgentAvatar(agent: a, phase: phase, size: size)
                    .background(Circle().fill(Color.black.opacity(0.55)).padding(-2))
                    .zIndex(Double(members.count - i))
            }
        }
    }
}

struct BasketView: View {
    @ObservedObject var controller: DockController
    @State private var hovered: String?
    @State private var dragging = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let tint = controller.basket.first?.tint ?? Palette.cyan
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Grip(vertical: true)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { _ in controller.basketMoveChanged() }
                        .onEnded { _ in controller.basketMoveEnded() })
                    .help("Drag to move the basket")
                Text("Group · \(controller.basket.count)")
                    .font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Spacer(minLength: 8)
                Button { controller.openBasketChat() } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.75))
                .help("Open a group chat with them")
                Button { controller.clearBasket() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5))
                    .help("Empty the basket")
            }
            HStack(spacing: 6) {
                ForEach(controller.basket) { a in
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 3) {
                            AgentAvatar(agent: a, phase: dragging ? .acting : .idle, size: 36)
                            Text(a.name).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.85))
                        }
                        if hovered == a.id {
                            Image(systemName: "minus.circle.fill").font(.system(size: 13)).foregroundStyle(.white, .black.opacity(0.7))
                                .offset(x: 4, y: -4)
                        }
                    }
                    .onHover { hovered = $0 ? a.id : (hovered == a.id ? nil : hovered) }
                    .onTapGesture { controller.removeFromBasket(a) }
                    .help("Click to take \(a.name) out")
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { _ in dragging = true; controller.basketDragChanged() }
                .onEnded { _ in dragging = false; controller.basketDragEnded() })
            Text(controller.basket.count < 2 ? "⇧-drag more agents here" : "Drag onto a folder, file, tab or window")
                .font(.system(size: 10, design: .rounded)).foregroundStyle(.white.opacity(0.45))
        }
        .padding(14)
        .frame(minWidth: 200)
        .glass(shape, tint: tint)
        .overlay(BorderBeam(shape: shape, intensity: dragging ? 0.9 : 0.4, speed: 0.4))
        .panelShadow()
        .opacity(dragging ? 0.6 : 1)
        .padding(16)
        .fixedSize()
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: controller.basket.map(\.id))
        .preferredColorScheme(.dark)
    }
}

struct GroupGhost: View {
    let members: [AgentProfile]
    @State private var appear = false
    var body: some View {
        let tint = members.first?.tint ?? Palette.cyan
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 70))
                .frame(width: 150, height: 110).blur(radius: 8)
            AvatarStack(members: members, size: 44, phase: .acting)
            Text(members.count <= 3 ? members.map(\.name).joined(separator: " · ") : "\(members.count) agents")
                .font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.75)))
                .overlay(Capsule().strokeBorder(tint.opacity(0.8), lineWidth: 1))
                .fixedSize()
                .offset(y: 44)
        }
        .frame(width: 180, height: 130)
        .scaleEffect(appear ? 1 : 0.6)
        .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { appear = true } }
        .preferredColorScheme(.dark)
    }
}
