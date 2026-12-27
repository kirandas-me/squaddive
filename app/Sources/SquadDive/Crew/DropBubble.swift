import AppKit
import SwiftUI

/// The box that opens where agents land: who, on what, and one question.
@MainActor
final class DropBubbleController: ObservableObject {
    @Published var agent: AgentProfile?
    @Published var target: DropTarget?
    @Published var text = ""
    @Published var visible = false
    /// Two or more agents dropped together (from the group basket).
    @Published var team: [AgentProfile] = []
    var onRun: ((AgentProfile, DropTarget, String) -> Void)?
    var onRunGroup: (([AgentProfile], DropTarget, String) -> Void)?
    var isGroup: Bool { team.count > 1 }
    /// The dock, which the box opens next to and never under.
    var beside: () -> NSRect? = { nil }
    private var panel: KeyPanel!
    private let clickAway = ClickAway()

    init() {
        panel = PanelFactory.make(KeyPanel.self, root: DropBubbleView(controller: self), size: NSSize(width: 460, height: 220))
        panel.level = .statusBar
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(s) }
    }

    /// Moves `box` off the dock, towards the middle of the screen.
    static func clear(_ box: NSRect, of dock: NSRect, in screen: NSRect) -> NSRect {
        guard box.intersects(dock) else { return box }
        var b = box
        if dock.height > dock.width { b.origin.x = dock.midX > screen.midX ? dock.minX - b.width : dock.maxX }
        else { b.origin.y = dock.midY < screen.midY ? dock.maxY : dock.minY - b.height }
        return b
    }

    var isOpen: Bool { visible }
    private var body: NSRect { panel.frame.insetBy(dx: 20, dy: 20) }
    var frame: NSRect { panel.frame }

    func open(team members: [AgentProfile], target: DropTarget, at p: NSPoint) {
        guard let first = members.first else { return }
        open(agent: first, target: target, at: p)
        team = members.count > 1 ? members : []
    }

    /// `from` is the agent in the dock it comes out of when files were dropped there; otherwise it opens from where the agent landed.
    func open(agent: AgentProfile, target: DropTarget, at p: NSPoint, from: String? = nil) {
        self.agent = agent; self.target = target; text = ""; team = []
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let x = min(max(p.x - 60, vf.minX + 8), vf.maxX - size.width - 8)
        let y = min(max(p.y - size.height - 24, vf.minY + 8), vf.maxY - size.height - 8)
        let box = NSRect(origin: NSPoint(x: x, y: y), size: size)
        panel.setFrame(PanelFactory.clamp(beside().map { Self.clear(box, of: $0, in: vf) } ?? box), display: true)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        withAnimation(Motion.arrive) { visible = true }
        let reveal = { [panel] in NSAnimationContext.runAnimationGroup { $0.duration = 0.14; panel?.animator().alphaValue = 1 } }
        let source = from.flatMap(Pour.shared.spout) ?? NSRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)
        if !Pour.shared.out("bubble", from: source, to: { [weak self] in self?.body ?? .zero }, corner: 20, tint: agent.face, landed: reveal) { reveal() }
        // A click elsewhere closes it, unless something is already typed.
        clickAway.watch(panel) { [weak self] in if self?.text.isEmpty == true { self?.close() } }
    }

    func close() {
        clickAway.stop()
        if visible, let a = agent { Pour.shared.back("bubble", from: body, to: Pour.shared.spout(a.id), corner: 20, tint: a.face) }
        withAnimation(.easeIn(duration: 0.15)) { visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if self?.visible == false { self?.panel.orderOut(nil) } }
    }

    func submit(_ prompt: String? = nil) {
        let p = (prompt ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, let a = agent, let t = target else { return }
        close()
        if isGroup { onRunGroup?(team, t, p) } else { onRun?(a, t, p) }
    }

    func resize(_ s: CGSize) {
        guard s.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: ceil(s.width), height: ceil(s.height))
        f.origin.y = top - f.height
        panel.setFrame(PanelFactory.clamp(f), display: true)
    }
}

struct DropBubbleView: View {
    @ObservedObject var controller: DropBubbleController
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let a = controller.agent, let t = controller.target {
                HStack(spacing: 8) {
                    AvatarStack(members: controller.isGroup ? controller.team : [a], size: 22)
                    Text(controller.isGroup ? GroupChats.list(controller.team.map(\.name)) : a.name).text(.bodyMedium).layoutPriority(1)
                    HStack(spacing: 5) {
                        Image(systemName: t.symbol).font(.system(size: 11, weight: .medium))
                        Text(t.shortLabel).font(.system(size: 13)).truncationMode(.middle)
                    }
                    .foregroundStyle(DS.ink2).help(where: t)
                    Spacer(minLength: 0)
                    Button { controller.close() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.icon(24)).help("Close").accessibilityLabel("Close")
                }
                .lineLimit(1)
                .padding(.leading, 18).padding(.trailing, 12).padding(.top, 13)

                HStack(alignment: .center, spacing: 10) {
                    TextField("", text: $controller.text, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 18)).tracking(-0.2).foregroundStyle(DS.ink)
                        .lineLimit(1...5)
                        .focused($focused)
                        .onSubmit { controller.submit() }
                        .onExitCommand { controller.close() }
                        // Drawn here because macOS fades its own placeholder until it can't be read in dark mode.
                        .overlay(alignment: .leading) {
                            if controller.text.isEmpty {
                                Text(controller.isGroup ? "What should they do?" : "What should \(a.name) do?")
                                    .font(.system(size: 18)).tracking(-0.2).foregroundStyle(DS.ink3).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel(controller.isGroup ? "What should they do?" : "What should \(a.name) do?")
                    let empty = controller.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Group {
                        if empty {
                            HStack(spacing: 5) { Image(systemName: "mic").font(.system(size: 11)); Text("Hold right ⌥") }
                                .font(.system(size: 11.5)).foregroundStyle(DS.ink3).fixedSize()
                        } else {
                            Button { controller.submit() } label: { SendDisc(symbol: "arrow.up", enabled: true) }
                                .buttonStyle(.plain).help("Send (↩)").accessibilityLabel("Send")
                        }
                    }
                    .frame(height: 28).transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .animation(Motion.snap, value: empty)
                }
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 14)

                Hairline()
                VStack(spacing: 0) {
                    ForEach(t.suggestions(for: a).prefix(3), id: \.self) { s in SuggestionRow(text: s) { controller.submit(s) } }
                }
                .padding(7)
            }
        }
        .frame(width: 440)
        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .scaleEffect(controller.visible ? 1 : 0.94, anchor: .topLeading)
        .opacity(controller.visible ? 1 : 0)
        .padding(20)
        .fixedSize()
        .reportSize { controller.resize($0) }
        .onChange(of: controller.visible) { _, v in if v { DispatchQueue.main.async { focused = true } } }
    }
}

private extension View {
    /// The full place, for when the short name isn't enough.
    func help(where t: DropTarget) -> some View {
        help(t.kind == .web ? (t.url ?? t.title) : t.kind == .dropped ? t.paths.joined(separator: "\n") : (t.path ?? t.title))
    }
}

/// One thing they could do here. The arrow shows on hover.
private struct SuggestionRow: View {
    let text: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack {
                Text(text).font(.system(size: 13)).foregroundStyle(hover ? DS.ink : DS.ink2)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.ink3).opacity(hover ? 1 : 0)
            }
            .padding(.horizontal, 11).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.ink.opacity(hover ? 0.055 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Lays views out in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); w = max(w, x)
        }
        return CGSize(width: min(maxW, w), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}
