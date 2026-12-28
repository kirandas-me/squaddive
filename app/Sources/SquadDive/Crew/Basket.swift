import AppKit
import SwiftUI

/// The tray: hold ⇧ while letting an agent go and it waits here for others. Then drag the tray onto a folder, file or window, or
/// press Chat, and they work on it together.
extension DockController {
    func overBasket(_ p: NSPoint) -> Bool {
        guard trayShown, !basket.isEmpty, let b = basketPanel else { return false }
        let m = 14 - BasketView.margin
        return b.frame.insetBy(dx: -m, dy: -m).contains(p)
    }

    /// `after`: a beat before the agent is taken in, when several come at once.
    func addToBasket(_ agent: AgentProfile, at m: NSPoint, ghost g: HUDPanel?, after: TimeInterval = 0) {
        let fresh = !trayShown || basket.isEmpty
        trayJoined = fresh ? nil : agent.id
        trayLeaving = []
        if !basket.contains(where: { $0.id == agent.id }) {
            withAnimation(fresh ? nil : Motion.bump) { basket.append(agent) }
        }
        if basketPanel == nil {
            let p = PanelFactory.make(HUDPanel.self, root: BasketView(controller: self), size: NSSize(width: 360, height: 128))
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            PanelFactory.onContentSize(p) { [weak self, weak p] s in
                guard let p, self?.trayCarried == false else { return }
                Self.fit(p, s)
            }
            basketPanel = p
        }
        guard let b = basketPanel else { return }
        if fresh {
            let s = b.contentView?.fittingSize ?? b.frame.size, edge = BasketView.margin
            let screen = (NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? b.frame
            // The face stays where it was let go: the first one in the tray is 40 in from its end.
            let x = min(m.x - 40, screen.maxX - 420), top = m.y + 38
            b.setFrame(PanelFactory.clamp(NSRect(x: x - edge, y: top + edge - s.height, width: s.width, height: s.height)), display: true)
            b.alphaValue = 1
            b.orderFrontRegardless()
            withAnimation(Motion.pop) { trayShown = true }
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        guard let g else { return }
        let far = hypot(g.frame.midX - b.frame.midX, g.frame.midY - b.frame.midY) > 220
        if !far { g.orderOut(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.42
                g.animator().alphaValue = 0
                g.animator().setFrame(NSRect(x: b.frame.midX - 15, y: b.frame.midY - 15, width: 30, height: 30), display: true)
            }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
        }
    }

    /// Grows a panel from its top left corner.
    static func fit(_ p: NSPanel, _ s: CGSize) {
        guard s.width > 10, s.height > 10 else { return }
        var f = p.frame
        let top = f.maxY
        f.size = NSSize(width: ceil(s.width), height: ceil(s.height))
        f.origin.y = top - f.height
        p.setFrame(PanelFactory.clamp(f), display: true)
    }

    func removeFromBasket(_ agent: AgentProfile) {
        if basket.map(\.id) == [agent.id] { clearBasket(); return }
        withAnimation(Motion.snap) { basket.removeAll { $0.id == agent.id } }
    }

    /// It is empty at once, so whoever comes next starts a new group; only the picture of it takes a moment to go.
    func clearBasket() {
        guard let b = basketPanel, trayShown else { basket = []; return }
        trayLeaving = basket
        basket = []
        withAnimation(.easeOut(duration: 0.18)) { trayShown = false }
        trayCarried = false; trayOver = nil; trayTakes = false; basketMoveOrigin = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            // Someone may have been let go here in the meantime.
            guard let self, !self.trayShown else { return }
            b.orderOut(nil)
            self.trayLeaving = []
        }
    }

    func openBasketChat() {
        guard trayShown, !basket.isEmpty else { return }
        let members = basket
        clearBasket()
        onGroupChat?(members)
    }

    // MARK: Carrying the tray onto something

    func basketDragChanged() {
        guard let lead = basket.first, let b = basketPanel else { return }
        let m = pointer()
        if basketMoveOrigin == nil {
            basketMoveOrigin = (m, b.frame.origin)
            withAnimation(.easeInOut(duration: 0.25)) { trayCarried = true }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        guard let o = basketMoveOrigin else { return }
        b.setFrameOrigin(NSPoint(x: o.panel.x + m.x - o.mouse.x, y: o.panel.y + m.y - o.mouse.y))
        guard Date().timeIntervalSince(lastProbe) > 0.06 else { return }
        lastProbe = Date()
        probe(onRail(m) ? nil : m.cgPoint) { [weak self] t in
            guard let self, self.basketMoveOrigin != nil, t != self.hoveredTarget else { return }
            self.hoveredTarget = t; self.trayOver = t
            self.showHighlight(t, agent: lead)
            if t != nil { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    func basketDragEnded() {
        guard let lead = basket.first, let b = basketPanel else { return }
        let m = pointer(), held = hoveredTarget
        showHighlight(nil, agent: lead)
        hoveredTarget = nil; trayOver = nil; basketMoveOrigin = nil
        withAnimation(.easeInOut(duration: 0.25)) { trayCarried = false }
        let rail = onRail(m)
        Task {
            guard !rail, let target = await TargetDetector.under(m.cgPoint) ?? held, !basket.isEmpty else {
                // It waits where it was let go.
                b.setFrame(PanelFactory.clamp(b.frame), display: true)
                return
            }
            let members = basket
            Ripple.play(at: m, tint: members.count > 1 ? DS.accentNS : lead.nsTint)
            clearBasket()
            onGroupDrop?(members, target, m)
        }
    }

    /// Test hook: fills the tray with these agents next to the dock.
    func demoBasket(_ agents: [AgentProfile], at p: NSPoint? = nil) {
        let p = p ?? NSPoint(x: panel.frame.midX > (NSScreen.main?.frame.midX ?? 0) ? panel.frame.minX - 400 : panel.frame.maxX + 60, y: panel.frame.midY)
        for a in agents { addToBasket(a, at: p, ghost: nil) }
    }
}

/// Who is in it, what to do next, and nothing else.
struct BasketView: View {
    static let margin: CGFloat = 26
    @ObservedObject var controller: DockController

    var body: some View {
        let team = controller.basket.isEmpty ? controller.trayLeaving : controller.basket, shape = Capsule(style: .continuous)
        HStack(spacing: 13) {
            HStack(spacing: 13) {
                HStack(spacing: -13) {
                    ForEach(team) { a in
                        AgentAvatar(agent: a, size: 46)
                            .onTapGesture { controller.removeFromBasket(a) }
                            .help("Take \(a.name) out")
                            .transition(controller.trayJoined == a.id ? .joins : .opacity)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(GroupChats.list(team.map(\.name))).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(DS.ink)
                        .contentTransition(.identity).fixedSize()
                    Text(controller.trayOver?.name ?? Self.next(team.count)).font(.system(size: 12)).foregroundStyle(DS.ink2)
                        .truncationMode(.middle).frame(maxWidth: 300, alignment: .leading).fixedSize()
                }
                .lineLimit(1)
            }
            .contentShape(Rectangle())
            if team.count > 1 {
                Button("Chat") { controller.openBasketChat() }.buttonStyle(ChipButton()).help("Open a group chat").transition(.opacity)
            }
            RoundButton(symbol: "xmark", label: "Clear") { controller.clearBasket() }
        }
        .padding(.leading, 15).padding(.trailing, 12).frame(height: 76)
        .glass(shape)
        .overlay(shape.inset(by: -2.5).strokeBorder(DS.accent, lineWidth: 2.5).opacity(controller.trayTakes ? 1 : 0))
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: 7, coordinateSpace: .global)
            .onChanged { _ in controller.basketDragChanged() }
            .onEnded { _ in controller.basketDragEnded() })
        .scaleEffect(controller.trayCarried ? 0.9 : controller.trayTakes ? 1.04 : 1)
        .modifier(PanelPop(shown: controller.trayShown))
        .padding(Self.margin)
        .fixedSize()
        .animation(Motion.bump, value: team.map(\.id))
    }

    static func next(_ count: Int) -> String { count > 1 ? "Drop on a folder, file or window" : "Hold ⇧ and bring another" }
}

/// The small blue button: 30 high.
struct ChipButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).frame(height: 30)
            .background(Capsule(style: .continuous).fill(DS.accent)).contentShape(Capsule())
            .opacity(enabled ? c.isPressed ? 0.8 : 1 : 0.4)
    }
}

/// A plain word that acts, next to the blue button.
struct WordButton: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { Word(configuration: c) }
    private struct Word: View {
        let configuration: Configuration
        @State private var hover = false
        var body: some View {
            configuration.label.font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink2)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? DS.well : .clear))
                .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
                .onHover { hover = $0 }
        }
    }
}
