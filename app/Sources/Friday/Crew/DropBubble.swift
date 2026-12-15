import AppKit
import SwiftUI

/// The glass bubble that appears where an orb lands: "Maya → Deal_Room — what should I do?" with smart suggestions.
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
    private var panel: KeyPanel!

    init() {
        panel = PanelFactory.make(KeyPanel.self, root: DropBubbleView(controller: self), size: NSSize(width: 460, height: 220))
        panel.level = .floating
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(s) }
    }

    var isOpen: Bool { visible }
    var frame: NSRect { panel.frame }

    func open(team members: [AgentProfile], target: DropTarget, at p: NSPoint) {
        guard let first = members.first else { return }
        open(agent: first, target: target, at: p)
        team = members.count > 1 ? members : []
    }

    func open(agent: AgentProfile, target: DropTarget, at p: NSPoint) {
        self.agent = agent; self.target = target; text = ""; team = []
        let size = panel.frame.size
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        let x = min(max(p.x - 40, vf.minX + 8), vf.maxX - size.width - 8)
        let y = min(max(p.y - size.height - 24, vf.minY + 8), vf.maxY - size.height - 8)
        panel.setFrame(PanelFactory.clamp(NSRect(origin: NSPoint(x: x, y: y), size: size)), display: true)
        panel.makeKeyAndOrderFront(nil)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) { visible = true }
    }

    func close() {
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
        let tint = controller.agent?.tint ?? Palette.cyan
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if let a = controller.agent, let t = controller.target {
                HStack(spacing: 10) {
                    if controller.isGroup { AvatarStack(members: controller.team, size: 24) }
                    else { FridayOrb(phase: .idle, size: 26, tint: tint, colored: true) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(controller.isGroup ? GroupChats.list(controller.team.map(\.name)) : a.name).foregroundStyle(.primary)
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.primary.opacity(0.5))
                            Image(systemName: t.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.primary.opacity(0.8))
                            Text(t.shortLabel).foregroundStyle(.primary).lineLimit(1)
                        }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Text(t.kind == .web ? (t.url ?? "") : t.kind == .dropped ? t.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") : (t.path ?? t.appName))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.4)).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { controller.close() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.primary.opacity(0.5)) }.help("Close")
                        .buttonStyle(.plain)
                }
                HStack {
                    TextField(controller.isGroup ? "What should the group do here?" : "What should \(a.name) do here?", text: $controller.text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, weight: .light, design: .rounded))
                        .foregroundStyle(.primary)
                        .focused($focused)
                        .onSubmit { controller.submit() }
                        .onExitCommand { controller.close() }
                    Keycap(text: "↩")
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.well))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(focused ? 0.28 : 0.12), lineWidth: 0.8))
                FlowChips(items: t.suggestions(for: a), tint: tint) { controller.submit($0) }
                Text(controller.isGroup ? "They'll work on it together in a group chat · or hold Right ⌥ and say it" : "or hold Right ⌥ and say it")
                    .font(.system(size: 10.5, design: .rounded)).foregroundStyle(Color.primary.opacity(0.35))
            }
        }
        .padding(16)
        .frame(width: 460)
        .glass(shape, tint: tint)
        .panelShadow()
        .scaleEffect(controller.visible ? 1 : 0.85, anchor: .topLeading)
        .opacity(controller.visible ? 1 : 0)
        .padding(20)
        .fixedSize()
        .reportSize { controller.resize($0) }
        .onChange(of: controller.visible) { _, v in if v { DispatchQueue.main.async { focused = true } } }
    }
}

/// Wrapping row of suggestion chips.
struct FlowChips: View {
    var items: [String]
    var tint: Color
    var onTap: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { s in
                Button { onTap(s) } label: {
                    Text(s)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(0.88))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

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
