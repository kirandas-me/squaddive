import AppKit
import SwiftUI

/// The group tray: ⇧-drag agents out of the dock to collect them, then drag the tray onto a folder, file, tab or window
/// (or press Chat) to start a group chat where they work on it together.
extension DockController {
    func overBasket(_ p: NSPoint) -> Bool {
        guard let b = basketPanel, b.isVisible, !basket.isEmpty else { return false }
        return b.frame.insetBy(dx: 10, dy: 10).contains(p)
    }

    func addToBasket(_ agent: AgentProfile, at m: NSPoint, ghost g: HUDPanel?) {
        let fresh = basketPanel?.isVisible != true || basket.isEmpty
        if !basket.contains(where: { $0.id == agent.id }) {
            withAnimation(Motion.arrive) { basket.append(agent) }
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
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        guard let g else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            g.animator().alphaValue = 0
            g.animator().setFrame(NSRect(x: b.frame.midX - 15, y: b.frame.midY - 15, width: 30, height: 30), display: true)
        }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
    }

    func removeFromBasket(_ agent: AgentProfile) {
        withAnimation(Motion.snap) { basket.removeAll { $0.id == agent.id } }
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
        let m = pointer()
        if basketMoveOrigin == nil { basketMoveOrigin = (m, b.frame.origin) }
        guard let o = basketMoveOrigin else { return }
        b.setFrameOrigin(NSPoint(x: o.panel.x + m.x - o.mouse.x, y: o.panel.y + m.y - o.mouse.y))
    }

    func basketMoveEnded() { basketMoveOrigin = nil }

    // Dragging the tray's agents onto a target.

    func basketDragChanged() {
        guard let lead = basket.first else { return }
        let m = pointer()
        if ghost == nil {
            lift(basket)
        }
        carry(to: m)
        guard Date().timeIntervalSince(lastProbe) > 0.06 else { return }
        lastProbe = Date()
        let t = overOwnPanels(m) ? nil : TargetDetector.target(at: m.cgPoint)
        if t != hoveredTarget {
            hoveredTarget = t
            showHighlight(t, agent: lead)
            if t != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    func basketDragEnded() {
        guard let lead = basket.first else { return }
        let m = pointer()
        let target = overOwnPanels(m) ? nil : (TargetDetector.target(at: m.cgPoint) ?? hoveredTarget)
        showHighlight(nil, agent: lead)
        hoveredTarget = nil
        guard let g = ghost else { return }
        ghost = nil
        if let target {
            let members = basket
            Ripple.play(at: m, tint: basket.count > 1 ? DS.accentNS : lead.nsTint)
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
    func demoBasket(_ agents: [AgentProfile]) {
        let p = NSPoint(x: panel.frame.minX - 170, y: panel.frame.midY)
        for a in agents { addToBasket(a, at: p, ghost: nil) }
    }
}

/// The tray: who's in the group, a way to talk to them, and nothing else. Drag the faces onto something to hand it over.
struct BasketView: View {
    @ObservedObject var controller: DockController
    @State private var hover = false
    @State private var over: String?
    @State private var dragging = false

    var body: some View {
        let team = controller.basket
        HStack(spacing: 12) {
            HStack(spacing: 11) {
                HStack(spacing: hover ? 6 : -9) {
                    ForEach(Array(team.enumerated()), id: \.element.id) { i, a in face(a).zIndex(Double(team.count - i)) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(team.count > 3 ? "\(team.count) agents" : team.map(\.name).joined(separator: ", ")).text(.bodyMedium)
                    Text(team.count < 2 ? "⇧-drag another one here" : "Drag onto anything").font(.system(size: 11)).foregroundStyle(DS.ink2)
                }
                .lineLimit(1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { _ in dragging = true; controller.basketDragChanged() }
                .onEnded { _ in dragging = false; controller.basketDragEnded() })
            Hairline(vertical: true).frame(height: 24)
            HStack(spacing: 2) {
                Button { controller.openBasketChat() } label: { Image(systemName: "bubble.left.and.bubble.right") }
                    .buttonStyle(.icon(30)).help("Open a group chat").accessibilityLabel("Open a group chat")
                Button { controller.clearBasket() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.icon(30)).help("Clear the group").accessibilityLabel("Clear the group")
            }
        }
        .padding(.leading, 16).padding(.trailing, 9).padding(.vertical, 9)
        .overlay(alignment: .leading) {
            Grip(vertical: false)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in controller.basketMoveChanged() }
                    .onEnded { _ in controller.basketMoveEnded() })
                .opacity(hover ? 1 : 0)
                .offset(x: 1)
        }
        .glass(Capsule(style: .continuous))
        .opacity(dragging ? 0.45 : 1)
        .onHover { h in withAnimation(Motion.snap) { hover = h; if !h { over = nil } } }
        .padding(18)
        .fixedSize()
        .animation(Motion.arrive, value: team.map(\.id))
    }

    private func face(_ a: AgentProfile) -> some View {
        AgentAvatar(agent: a, size: 34)
            .background(Circle().fill(DS.tile).padding(-2))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(DS.page)
                    .frame(width: 14, height: 14).background(Circle().fill(DS.ink))
                    .offset(x: 3, y: -3)
                    .opacity(over == a.id ? 1 : 0).scaleEffect(over == a.id ? 1 : 0.5)
            }
            .onHover { h in withAnimation(Motion.snap) { over = h ? a.id : (over == a.id ? nil : over) } }
            .onTapGesture { controller.removeFromBasket(a) }
            .help("Take \(a.name) out")
            .transition(.scale(scale: 0.4).combined(with: .opacity))
    }
}
