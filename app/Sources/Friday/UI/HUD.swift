import AppKit
import Combine
import SwiftUI

/// The JARVIS-style HUD under the menu bar: a voice pill while you talk, then one live pill per working agent.
/// One click-through-safe panel that hugs its content; never steals focus.
@MainActor
final class HUDController: ObservableObject {
    private var panel: HUDPanel!
    /// Sessions currently shown. Published here because a session's own `hudVisible` flips don't make Crew publish,
    /// which left the stack view stale (an empty, 52×36 panel) while work and approvals were happening.
    @Published private(set) var visibleIDs: [UUID] = []
    private var bag = Set<AnyCancellable>()
    var onOpenBar: ((AgentProfile) -> Void)?
    var onOpenGroup: ((String) -> Void)?

    init() {
        panel = PanelFactory.make(HUDPanel.self, root: HUDStackView(controller: self), size: NSSize(width: 600, height: 400))
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(to: s) }
        // Show/hide the panel whenever anything visible changes.
        Crew.shared.objectWillChange.merge(with: VoiceEngine.shared.objectWillChange, WakeWord.shared.objectWillChange, LiveMode.shared.objectWillChange, BackgroundMode.shared.objectWillChange, MeetingCopilot.shared.objectWillChange, ScreenRecorder.shared.objectWillChange, Demonstration.shared.objectWillChange)
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.refresh() }.store(in: &bag)
    }

    var frame: NSRect { panel.frame }

    var hasContent: Bool {
        LiveMode.shared.isOn || VoiceEngine.shared.isActive || WakeWord.shared.isHeard || MeetingCopilot.shared.recording || ScreenRecorder.shared.recording || Self.voiceError != nil || !Self.shownSessions.isEmpty
    }

    /// Agent pills on screen. Background mode hides them all; proactive runs only surface when they need you.
    static var shownSessions: [AgentSession] {
        if BackgroundMode.shared.isOn { return [] }
        // A run you're already watching in the focused chat window doesn't also get a floating pill.
        let chat = ChatWindowController.shared
        let watching: String? = NSApp.isActive && chat.isKey && chat.route == .chat ? chat.agentID : nil
        return Crew.shared.sessions.filter { $0.hudVisible && ($0.origin.isEmpty || $0.approval != nil) && $0.agent.id != watching }
    }

    static var voiceError: String? {
        if case .failed(let m) = VoiceEngine.shared.state { return m }
        return nil
    }

    func refresh() {
        let ids = Self.shownSessions.map(\.id)
        if ids != visibleIDs { visibleIDs = ids; DispatchQueue.main.async { [weak self] in self?.layout() } }
        if ProcessInfo.processInfo.environment["FRIDAY_HUD_TRACE"] == "1" {
            let line = "\(Date().timeIntervalSince1970) content=\(hasContent) visible=\(panel.isVisible) frame=\(panel.frame) onScreen=\(panel.isOnActiveSpace) sessions=\(Crew.shared.sessions.map { "\($0.agent.name):\($0.phase):\($0.hudVisible)" })\n"
            if let h = FileHandle(forWritingAtPath: "/tmp/friday-hud.log") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? line.write(toFile: "/tmp/friday-hud.log", atomically: true, encoding: .utf8) }
        }
        if hasContent {
            if !panel.isVisible { layout(); panel.orderFrontRegardless() }
        } else if panel.isVisible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.hasContent else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    func resize(to size: CGSize) {
        guard size.height > 4 else { return }
        // Never resize the window inside a layout pass: AppKit can loop updating constraints and abort.
        DispatchQueue.main.async { [weak self] in self?.place(size) }
    }

    /// Measures the content and pins the panel to the top-center of the main screen, inside the visible area.
    func layout() {
        if let fit = panel.contentView?.fittingSize, fit.height > 4 { place(fit) }
    }

    private func place(_ size: CGSize) {
        let screen = NSScreen.main ?? PanelFactory.activeScreen()
        let vf = screen.visibleFrame
        let w = ceil(size.width), h = ceil(min(size.height, vf.height - 8))
        let target = PanelFactory.clamp(NSRect(x: vf.midX - w / 2, y: vf.maxY - h - 2, width: w, height: h))
        guard panel.frame.integral != target.integral else { return }
        panel.setFrame(target, display: true)
    }
}

struct HUDStackView: View {
    @ObservedObject var controller: HUDController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var voice = VoiceEngine.shared
    @ObservedObject var wake = WakeWord.shared
    @ObservedObject var meeting = MeetingCopilot.shared
    @ObservedObject var recorder = ScreenRecorder.shared
    @ObservedObject var demo = Demonstration.shared
    @ObservedObject var live = LiveMode.shared

    var body: some View {
        VStack(spacing: 10) {
            if live.isOn {
                LivePill(live: live, session: crew.session(for: crew.chief))
                    .transition(.asymmetric(insertion: .scale(scale: 0.85, anchor: .top).combined(with: .opacity), removal: .opacity))
            }
            if recorder.recording {
                RecordingPill().transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
            if meeting.recording {
                MeetingPill().transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
            if case .heard(let text) = wake.state {
                WakePill(text: text)
                    .transition(.asymmetric(insertion: .scale(scale: 0.85, anchor: .top).combined(with: .opacity), removal: .opacity))
            }
            if voice.isActive || HUDController.voiceError != nil {
                VoicePill(voice: voice)
                    .transition(.asymmetric(insertion: .scale(scale: 0.85, anchor: .top).combined(with: .opacity), removal: .opacity))
            }
            ForEach(crew.sessions.filter { controller.visibleIDs.contains($0.id) }) { s in
                SessionPill(session: s, onOpen: { if let g = s.groupID { controller.onOpenGroup?(g) } else { controller.onOpenBar?(s.agent) } })
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.92, anchor: .top)),
                                            removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))))
            }
        }
        .padding(.horizontal, 26).padding(.top, 6).padding(.bottom, 30)
        .fixedSize()                     // measure the natural height so the panel can grow to fit every pill
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: controller.visibleIDs)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: voice.isActive)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: live.isOn)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: wake.isHeard)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: meeting.recording)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: recorder.recording)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: demo.recording)
        .reportSize { controller.resize(to: $0) }
    }
}

// MARK: Live pill

/// Live mode: always listening. Shows what it hears as you speak, how fast it reacted, and how to stop.
struct LivePill: View {
    @ObservedObject var live: LiveMode
    @ObservedObject var session: AgentSession
    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        HStack(spacing: 12) {
            LiveMeterRing(meter: live.meter, active: live.state == .listening)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("LIVE").font(.system(size: 9.5, weight: .heavy, design: .rounded)).tracking(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Palette.red))
                    Text(status).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(Color.primary.opacity(0.55))
                        .lineLimit(1).fixedSize()
                }
                Group {
                    switch live.state {
                    case .loading:
                        ShimmerText(text: "Getting the realtime speech model ready…", font: .system(size: 13, weight: .medium, design: .rounded))
                    case .failed(let m):
                        Text(m).font(.system(size: 12.5, weight: .medium, design: .rounded)).foregroundStyle(Palette.amber)
                    default:
                        if !live.caption.isEmpty {
                            Text(live.caption).font(.system(size: 13.5, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
                        } else if live.userHasControl {
                            Text("You have control — I'll continue when you pause").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Palette.amber)
                        } else {
                            Text(live.lastHeard.isEmpty ? "Just talk — I'm listening" : "“\(live.lastHeard)”")
                                .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(Color.primary.opacity(live.lastHeard.isEmpty ? 0.85 : 0.6))
                        }
                    }
                }
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeOut(duration: 0.12), value: live.caption)
            }
            if live.state == .listening { LiveMeterWave(meter: live.meter) }
            Menu {
                Picker("Speed", selection: Binding(get: { live.speed }, set: { live.speed = $0 })) {
                    ForEach(LiveMode.Speed.allCases) { s in Text("\(s.label) — \(s.detail)").tag(s) }
                }
            } label: {
                Image(systemName: "hare.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.6))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Speed: \(live.speed.label)")
            CloseX { live.stop() }.help("Stop Live mode — ⌃⌥L, or Esc twice")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: 500)
        .glass(shape, tint: Palette.cyan)
        .overlay(BorderBeam(shape: shape, intensity: live.state == .listening ? 0.75 : 0.4, speed: 1.2))
        .panelShadow()
    }

    private var status: String {
        var parts: [String] = []
        switch session.phase {
        case .thinking: parts.append("Thinking")
        case .acting: parts.append("Acting")
        case .awaitingApproval: parts.append("Needs your OK")
        default: parts.append("Listening")
        }
        if let a = live.lastTiming?.actMs { parts.append(String(format: "reacted in %.1f s", Double(a) / 1000)) }
        parts.append(live.speed.label)
        return parts.joined(separator: " · ")
    }
}

private struct LiveMeterRing: View {
    @ObservedObject var meter: LiveMode.Meter
    var active: Bool
    var body: some View { VoiceRing(level: meter.level, size: 34, active: active) }
}

private struct LiveMeterWave: View {
    @ObservedObject var meter: LiveMode.Meter
    var body: some View { Waveform(levels: Array(meter.levels.suffix(14)), height: 22) }
}

// MARK: Voice pill

/// Shown after "Hey Friday": the words heard so far, sent when you pause.
struct WakePill: View {
    let text: String
    private let shape = Capsule(style: .continuous)
    var body: some View {
        HStack(spacing: 12) {
            VoiceRing(level: 0.6, size: 30, active: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(text.isEmpty ? "I'm listening" : text).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.primary).lineLimit(2)
                Text("Pause to send").font(.system(size: 10.5, design: .rounded)).foregroundStyle(Color.primary.opacity(0.5))
            }
            Spacer(minLength: 8)
            CloseX { WakeWord.shared.cancelHeard() }.help("Stop listening")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(width: 440)
        .glass(shape, tint: Palette.violet)
        .overlay(BorderBeam(shape: shape, intensity: 0.8, speed: 0.9))
        .panelShadow()
    }
}

struct VoicePill: View {
    @ObservedObject var voice: VoiceEngine
    private let shape = Capsule(style: .continuous)

    var body: some View {
        HStack(spacing: 12) {
            VoiceRing(level: voice.level, size: 30, active: voice.state == .listening)
            VStack(alignment: .leading, spacing: 3) {
                switch voice.state {
                case .listening:
                    Text("Listening").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
                    Text("Release ⌥ to send · say an agent's name to address them").font(.system(size: 10.5, design: .rounded)).foregroundStyle(Color.primary.opacity(0.5))
                case .transcribing:
                    ShimmerText(text: voice.modelsReady ? "Transcribing…" : "Loading speech model (first time only)…",
                                font: .system(size: 13, weight: .medium, design: .rounded))
                case .failed(let m):
                    Text(m).font(.system(size: 12.5, weight: .medium, design: .rounded)).foregroundStyle(Palette.amber).lineLimit(2)
                case .idle:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            if voice.state == .listening { Waveform(levels: voice.levels, height: 24) }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(width: 440)
        .glass(shape, tint: Palette.violet)
        .overlay(BorderBeam(shape: shape, intensity: voice.state == .listening ? 0.5 + voice.level * 0.5 : 0.4, speed: 0.9))
        .panelShadow()
    }
}

// MARK: Session pill

struct SessionPill: View {
    @ObservedObject var session: AgentSession
    var onOpen: () -> Void

    private var agentTint: Color { session.agent.tint }
    private var tint: Color {
        switch session.phase {
        case .awaitingApproval: return Palette.amber
        case .failed: return Palette.red
        case .done: return Palette.mint
        default: return agentTint
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: session.approval != nil || isResult ? 22 : 24, style: .continuous)
        VStack(alignment: .leading, spacing: 9) {
            header
            if let a = session.approval { approvalCard(a) }
            else if isResult { resultBody }
            else if !session.liveText.isEmpty, session.phase == .thinking {
                Text(session.liveText.suffix(280))
                    .font(.system(size: 12.5, design: .rounded)).foregroundStyle(Color.primary.opacity(0.8))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if session.hudHovering, session.steps.count > 0, session.approval == nil {
                VStack(alignment: .leading, spacing: 6) { ForEach(session.steps.suffix(6)) { StepRow(step: $0) } }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let g = session.goal, session.isBusy, let last = g.progress.last {
                HStack(spacing: 6) {
                    Image(systemName: "target").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.primary.opacity(0.5))
                    Text(last).font(.system(size: 11, design: .rounded)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: isExpanded ? 540 : 460, alignment: .leading)
        .glass(shape, tint: tint)
        .overlay(BorderBeam(shape: shape,
                            colors: session.phase == .awaitingApproval ? [Palette.amber, .white, Palette.amber] : [Palette.accent, .white, Palette.accent],
                            intensity: session.isBusy ? 1 : 0, speed: session.phase == .awaitingApproval ? 0.9 : 0.6))
        .panelShadow()
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { session.hudHovering = h } }
        .onTapGesture { if isResult { onOpen() } }
        .contextMenu {
            if session.isBusy { Button("Stop") { session.cancel() } }
            Button("Dismiss") { session.dismissHUD() }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: session.approval)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: session.phase)
    }

    private var isResult: Bool { session.phase == .done || session.phase == .failed }
    private var isExpanded: Bool { session.approval != nil || isResult || session.hudHovering }

    private var header: some View {
        HStack(spacing: 10) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 24, colored: false)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    AgentMark(agent: session.agent)
                    if session.goal != nil { Tag(text: "GOAL", color: Color.primary.opacity(0.6)) }
                    if !session.origin.isEmpty { Tag(text: session.origin.uppercased(), color: Color.primary.opacity(0.6)) }
                    else if session.isSubtask { Tag(text: "DELEGATED", color: Color.primary.opacity(0.6)) }
                }
                Group {
                    if isResult {
                        Label(session.phase == .done ? "Done" : "Stopped", systemImage: session.phase == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary.opacity(0.9))
                            .symbolRenderingMode(.palette)
                            .labelStyle(TintedIconLabel(color: session.phase == .done ? Palette.mint : Palette.red))
                    } else {
                        ShimmerText(text: currentLine, font: .system(size: 13, weight: .medium, design: .rounded), active: session.isBusy)
                    }
                }
            }
            Spacer(minLength: 6)
            if session.isBusy {
                Button { session.cancel() } label: { Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Color.primary.opacity(0.55)).help("Stop (⌥⎋)")
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    Text(String(format: "%.1fs", session.elapsed))
                        .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.45))
                }
                Keycap(text: "⌥⎋")
            } else if session.costUSD > 0 {
                Text(String(format: "$%.3f", session.costUSD)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.4))
            }
            CloseX { session.dismissHUD() }.help(session.isBusy ? "Hide (keeps working)" : "Dismiss")
        }
    }

    private var currentLine: String {
        if session.phase == .awaitingApproval { return "Needs your OK" }
        if let running = session.steps.last(where: { $0.state == .running }) { return running.title }
        if !session.note.isEmpty { return session.note.replacingOccurrences(of: "\n", with: " ") }
        if session.phase == .thinking, let last = session.steps.last { return last.title }
        return session.phase == .thinking ? "Thinking…" : "Working…"
    }

    private var resultBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            let (shown, cut) = MD.excerpt(session.finalText)
            MarkdownView(text: shown, fontSize: 13)
                .foregroundStyle(Color.primary.opacity(0.92))
            if cut {
                Button { ChatWindowController.shared.show(agent: session.agent) } label: {
                    Label("Read the full reply in chat", systemImage: "text.bubble").font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Palette.cyan)
            }
            ForEach(session.offers) { OfferCard(offer: $0, session: session, compact: true) }
            if session.canUndo, let g = UndoJournal.shared.group(session.undoGroupID) {
                HStack(spacing: 8) {
                    Button { session.undo() } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    Text("\(g.ops.count) file change\(g.ops.count == 1 ? "" : "s") · ⌃⌥Z")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    private func approvalCard(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(a.title).font(.system(size: 13.5, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
            if !a.detail.isEmpty {
                // The exact payload (recipient, command, script). Shown verbatim so injected content can't disguise it.
                Text(a.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.well))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.amber.opacity(0.25), lineWidth: 0.7))
            }
            ApprovalPreview(a: a)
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
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 8.5, weight: .heavy, design: .rounded)).kerning(0.6)
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.14)))
            .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 0.6))
            .lineLimit(1)
    }
}

/// Label whose icon takes a status color while the title stays neutral.
struct TintedIconLabel: LabelStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon.foregroundStyle(color); configuration.title }
    }
}

/// The small round ✕ used to dismiss overlays.
struct CloseX: View {
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Color.primary.opacity(hover ? 0.95 : 0.55))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(hover ? 0.18 : 0.08)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
