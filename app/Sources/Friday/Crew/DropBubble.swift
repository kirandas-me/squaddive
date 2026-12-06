import AppKit
import SwiftUI

/// The glass bubble that appears where an orb lands: "Maya → Deal_Room — what should I do?" with smart suggestions.
@MainActor
final class DropBubbleController: ObservableObject {
    @Published var agent: AgentProfile?
    @Published var target: DropTarget?
    @Published var text = ""
    @Published var visible = false
    var onRun: ((AgentProfile, DropTarget, String) -> Void)?
    private var panel: KeyPanel!

    init() {
        panel = PanelFactory.make(KeyPanel.self, root: DropBubbleView(controller: self), size: NSSize(width: 460, height: 220))
        panel.level = .floating
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(s) }
    }

    var isOpen: Bool { visible }
    var frame: NSRect { panel.frame }

    func open(agent: AgentProfile, target: DropTarget, at p: NSPoint) {
        self.agent = agent; self.target = target; text = ""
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
        onRun?(a, t, p)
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
                    FridayOrb(phase: .acting, size: 26, tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(a.name).foregroundStyle(tint)
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                            Image(systemName: t.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                            Text(t.shortLabel).foregroundStyle(.white).lineLimit(1)
                        }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Text(t.kind == .web ? (t.url ?? "") : (t.path ?? t.appName))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.white.opacity(0.4)).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { controller.close() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.5)) }
                        .buttonStyle(.plain)
                }
                HStack {
                    TextField("What should \(a.name) do here?", text: $controller.text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16, weight: .light, design: .rounded))
                        .foregroundStyle(.white)
                        .focused($focused)
                        .onSubmit { controller.submit() }
                        .onExitCommand { controller.close() }
                    Keycap(text: "↩")
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.25)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(focused ? 0.6 : 0.2), lineWidth: 0.8))
                FlowChips(items: t.suggestions(for: a), tint: tint) { controller.submit($0) }
                Text("or hold Right ⌥ and say it")
                    .font(.system(size: 10.5, design: .rounded)).foregroundStyle(.white.opacity(0.35))
            }
        }
        .padding(16)
        .frame(width: 460)
        .glass(shape, tint: tint)
        .overlay(BorderBeam(shape: shape, colors: [tint, .white, Palette.violet], intensity: 0.8, speed: 0.5))
        .shadow(color: tint.opacity(0.35), radius: 26, y: 8)
        .scaleEffect(controller.visible ? 1 : 0.85, anchor: .topLeading)
        .opacity(controller.visible ? 1 : 0)
        .padding(20)
        .fixedSize()
        .reportSize { controller.resize($0) }
        .onChange(of: controller.visible) { _, v in if v { DispatchQueue.main.async { focused = true } } }
        .preferredColorScheme(.dark)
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
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(tint.opacity(0.16)))
                        .overlay(Capsule().strokeBorder(tint.opacity(0.4), lineWidth: 0.7))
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
