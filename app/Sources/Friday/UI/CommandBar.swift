import AppKit
import SwiftUI

@MainActor
final class CommandBarController: ObservableObject {
    private var panel: KeyPanel!
    private let session: AgentSession
    @Published var text = ""
    @Published var visible = false
    var hotkeyLabel = "⌥Space"

    init(session: AgentSession) {
        self.session = session
        panel = PanelFactory.make(KeyPanel.self, root: CommandBarView(controller: self, session: session), size: NSSize(width: 760, height: 120))
    }

    var frame: NSRect { panel.frame }

    func toggle() { visible ? hide() : show() }

    func show() {
        let screen = PanelFactory.activeScreen()
        let size = panel.frame.size
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - screen.frame.height * 0.24 - size.height)
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { visible = true }
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.16; panel.animator().alphaValue = 1 }
    }

    func hide() {
        guard visible else { return }
        withAnimation(.easeIn(duration: 0.14)) { visible = false }
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.14; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            Task { @MainActor in if self?.visible == false { self?.panel.orderOut(nil) } }
        })
    }

    func submit() {
        let cmd = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        if session.isBusy { return }
        text = ""
        hide()
        session.run(cmd)
    }

    /// Keep the panel hugging its content, anchored at the top edge so it grows downward.
    func resize(to size: CGSize) {
        guard size.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: 760, height: ceil(size.height))
        f.origin.y = top - f.size.height
        panel.setFrame(f, display: true, animate: false)
    }
}

struct CommandBarView: View {
    @ObservedObject var controller: CommandBarController
    @ObservedObject var session: AgentSession
    @ObservedObject var settings = Settings.shared
    @FocusState private var focused: Bool

    private let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    FridayOrb(phase: session.isBusy ? session.phase : .idle, size: 34)
                    ZStack(alignment: .leading) {
                        if controller.text.isEmpty {
                            ShimmerText(text: session.isBusy ? "Working — I'll show progress up top" : "What should I do?",
                                        font: .system(size: 22, weight: .light, design: .rounded),
                                        active: true, base: .white.opacity(0.38))
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $controller.text)
                            .textFieldStyle(.plain)
                            .font(.system(size: 22, weight: .light, design: .rounded))
                            .foregroundStyle(.white)
                            .focused($focused)
                            .onSubmit { controller.submit() }
                            .onExitCommand { controller.hide() }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Text(Settings.models.first { $0.id == settings.model }?.label.components(separatedBy: " —").first?.replacingOccurrences(of: "Claude ", with: "") ?? "")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.5))
                        Keycap(text: "↩")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                if !session.steps.isEmpty || !session.finalText.isEmpty {
                    Rectangle().fill(LinearGradient(colors: [.clear, .white.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(height: 0.8)
                    RecentRunView(session: session)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(width: 720)
            .glass(shape)
            .overlay(BorderBeam(shape: shape, intensity: focused ? 0.55 : 0.25, speed: 0.22))
            .shadow(color: Palette.cyan.opacity(0.22), radius: 30, y: 10)
            .shadow(color: .black.opacity(0.35), radius: 18, y: 12)
            .scaleEffect(controller.visible ? 1 : 0.965)
            .opacity(controller.visible ? 1 : 0)
            .blur(radius: controller.visible ? 0 : 6)
        }
        .padding(20)
        .reportSize { controller.resize(to: $0) }
        .onChange(of: controller.visible) { _, v in
            if v { DispatchQueue.main.async { focused = true } }
        }
        .preferredColorScheme(.dark)
    }
}

/// Last command's trail, shown under the input so a follow-up has context.
struct RecentRunView: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.lastCommand.isEmpty {
                Text("“\(session.lastCommand)”")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }
            ForEach(session.steps.suffix(6)) { step in StepRow(step: step) }
            if !session.finalText.isEmpty {
                Text(session.finalText)
                    .font(.system(size: 13.5, weight: .regular, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            HStack {
                Text("Follow-ups continue this thread for 5 min")
                Spacer()
                if session.costUSD > 0 { Text(String(format: "$%.3f", session.costUSD)) }
            }
            .font(.system(size: 10.5, design: .rounded))
            .foregroundStyle(.white.opacity(0.32))
        }
    }
}

struct StepRow: View {
    var step: Step

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(color.opacity(0.16)).frame(width: 20, height: 20)
                Image(systemName: step.icon).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(color)
            }
            if step.state == .running {
                ShimmerText(text: step.title, font: .system(size: 12, weight: .regular, design: .monospaced))
            } else {
                Text(step.title)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(step.state == .failed || step.state == .blocked ? 0.55 : 0.78))
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let ms = step.ms {
                Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
    }

    private var color: Color {
        switch step.state {
        case .running: return Palette.cyan
        case .ok: return Palette.mint
        case .failed: return Palette.red
        case .blocked: return Palette.amber
        }
    }
}
