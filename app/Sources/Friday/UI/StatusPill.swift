import AppKit
import SwiftUI

/// The JARVIS-style HUD under the menu bar: live progress, approvals, and the result. Never steals focus.
@MainActor
final class StatusPillController: ObservableObject {
    private var panel: HUDPanel!
    private let session: AgentSession
    @Published var shown = false
    @Published var hovering = false { didSet { if !hovering { scheduleAutoHide() } } }
    private var hideWork: DispatchWorkItem?
    var onOpenBar: (() -> Void)?

    init(session: AgentSession) {
        self.session = session
        panel = PanelFactory.make(HUDPanel.self, root: StatusPillView(controller: self, session: session), size: NSSize(width: 560, height: 80))
    }

    var frame: NSRect { panel.frame }

    func phaseChanged(_ p: AgentSession.Phase) {
        switch p {
        case .idle: hide()
        case .thinking, .acting, .awaitingApproval: hideWork?.cancel(); show()
        case .done, .failed: show(); scheduleAutoHide()
        }
    }

    func show() {
        if !shown {
            reposition(size: panel.frame.size)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { shown = true }
    }

    func hide() {
        hideWork?.cancel()
        withAnimation(.easeIn(duration: 0.22)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.shown else { return }
            self.panel.orderOut(nil)
        }
    }

    private func scheduleAutoHide() {
        hideWork?.cancel()
        guard session.phase == .done || session.phase == .failed else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering, self.session.phase == .done || self.session.phase == .failed else { return }
            self.hide()
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (session.phase == .failed ? 12 : 8), execute: w)
    }

    func resize(to size: CGSize) {
        guard size.height > 10 else { return }
        reposition(size: NSSize(width: ceil(size.width), height: ceil(size.height)))
    }

    private func reposition(size: NSSize) {
        let screen = NSScreen.main ?? PanelFactory.activeScreen()
        let vf = screen.visibleFrame
        panel.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 4, width: size.width, height: size.height), display: true)
    }
}

struct StatusPillView: View {
    @ObservedObject var controller: StatusPillController
    @ObservedObject var session: AgentSession
    @State private var started = Date()

    private var tint: Color {
        switch session.phase {
        case .awaitingApproval: return Palette.amber
        case .failed: return Palette.red
        case .done: return Palette.mint
        default: return Palette.cyan
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: session.approval != nil || isResult ? 22 : 24, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            header
            if let a = session.approval { approvalCard(a) }
            else if isResult { resultBody }
            else if controller.hovering, session.steps.count > 1 {
                VStack(alignment: .leading, spacing: 6) { ForEach(session.steps.suffix(5)) { StepRow(step: $0) } }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: isExpanded ? 520 : 440, alignment: .leading)
        .glass(shape, tint: tint)
        .overlay(BorderBeam(shape: shape, colors: session.phase == .awaitingApproval ? [Palette.amber, .white, Palette.red] : [Palette.cyan, .white, Palette.violet],
                            intensity: session.isBusy ? 1 : 0, speed: session.phase == .awaitingApproval ? 0.9 : 0.6))
        .shadow(color: tint.opacity(0.35), radius: 22, y: 6)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
        .scaleEffect(controller.shown ? 1 : 0.9, anchor: .top)
        .offset(y: controller.shown ? 0 : -24)
        .opacity(controller.shown ? 1 : 0)
        .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 30)
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.hovering = h } }
        .onTapGesture { if isResult { controller.onOpenBar?() } }
        .reportSize { controller.resize(to: $0) }
        .onChange(of: session.lastCommand) { _, _ in started = Date() }
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: session.approval)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: session.phase)
        .preferredColorScheme(.dark)
    }

    private var isResult: Bool { session.phase == .done || session.phase == .failed }
    private var isExpanded: Bool { session.approval != nil || isResult || controller.hovering }

    private var header: some View {
        HStack(spacing: 10) {
            FridayOrb(phase: session.phase, size: 24)
            Group {
                if isResult {
                    Text(session.phase == .done ? "Done" : "Stopped")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint)
                } else {
                    ShimmerText(text: currentLine, font: .system(size: 13, weight: .medium, design: .rounded), active: session.isBusy)
                }
            }
            Spacer(minLength: 6)
            if session.isBusy {
                TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                    Text(String(format: "%.1fs", ctx.date.timeIntervalSince(started)))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Keycap(text: "⌥⎋")
            } else if session.costUSD > 0 {
                Text(String(format: "$%.3f", session.costUSD))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
    }

    private var currentLine: String {
        if session.phase == .awaitingApproval { return "Needs your OK" }
        if let running = session.steps.last(where: { $0.state == .running }) { return running.title }
        if !session.note.isEmpty { return session.note.replacingOccurrences(of: "\n", with: " ") }
        return session.phase == .thinking ? "Thinking…" : "Working…"
    }

    private var resultBody: some View {
        Text(session.finalText)
            .font(.system(size: 13.5, weight: .regular, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(8)
            .textSelection(.enabled)
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    private func approvalCard(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(a.title)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            if !a.detail.isEmpty {
                // The exact payload (recipient, command, script). Shown verbatim so injected content can't disguise it.
                Text(a.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(10)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.30)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.amber.opacity(0.25), lineWidth: 0.7))
            }
            HStack(spacing: 8) {
                Button { session.resolveApproval(true) } label: {
                    HStack(spacing: 6) { Text("Approve"); Keycap(text: "⌥↩") }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Palette.amber.opacity(0.28)))
                        .overlay(Capsule().strokeBorder(Palette.amber.opacity(0.6), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                Button { session.resolveApproval(false) } label: {
                    HStack(spacing: 6) { Text("Deny"); Keycap(text: "⌥⎋") }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
