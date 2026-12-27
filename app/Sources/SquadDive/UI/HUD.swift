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
        Crew.shared.objectWillChange.merge(with: VoiceEngine.shared.objectWillChange, WakeWord.shared.objectWillChange, LiveMode.shared.objectWillChange, BackgroundMode.shared.objectWillChange, ScreenRecorder.shared.objectWillChange, Demonstration.shared.objectWillChange)
            .merge(with: Speaker.shared.$speaking.removeDuplicates().map { _ in () })
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.refresh() }.store(in: &bag)
    }

    var frame: NSRect { panel.frame }

    // MARK: Pouring

    /// Pills whose glass has arrived; the others are laid out but not shown yet.
    @Published private(set) var landed: Set<String> = []
    /// Each pill's place in the panel (origin top left).
    var pillFrames: [String: CGRect] = [:]
    /// The dock button clicked last.
    var pressed: () -> (id: String, at: Date)? = { nil }
    private var pills: [String] = []
    private var changed = Date.distantPast, voiceLeft = Date.distantPast

    /// A pill on screen. The panel hangs from the top of the screen, centered, whatever size it is about to be.
    private func place(ofPill key: String) -> NSRect {
        guard let f = pillFrames[key] else { return .zero }
        let vf = (NSScreen.main ?? PanelFactory.activeScreen()).visibleFrame
        return NSRect(x: vf.midX - f.width / 2, y: vf.maxY - 2 - f.maxY, width: f.width, height: f.height)
    }

    private func isVoice(_ key: String) -> Bool { key == "voice" || key == "wake" }

    /// Who in the dock a pill belongs to.
    private func home(_ key: String) -> (spout: String, tint: Color) {
        let crew = Crew.shared
        if let s = crew.sessions.first(where: { $0.id.uuidString == key }) { return (s.agent.id, s.agent.glow) }
        if key == "live" { return ("tool.live", DS.red) }
        if let p = pressed(), p.id == "tool.talk", p.at.timeIntervalSinceNow > -0.6 { return (p.id, crew.chief.glow) }
        let who = WakeWord.shared.called.flatMap(crew.agent(named:)) ?? crew.chief
        return (who.id, who.glow)
    }

    private var homes: [String: (spout: String, tint: Color)] = [:]

    func pillsChanged(to now: [String]) {
        let added = now.filter { !pills.contains($0) }, removed = pills.filter { !now.contains($0) }
        pills = now
        guard !added.isEmpty || !removed.isEmpty else { return }
        if !added.isEmpty { changed = Date() }
        for key in removed {
            let at = place(ofPill: key), home = homes[key] ?? home(key)
            landed.remove(key); homes[key] = nil; pillFrames[key] = nil
            let back = { _ = Pour.shared.back(key, from: at, to: Pour.shared.spout(home.spout), corner: 24, tint: home.tint) }
            if isVoice(key) {
                // What you said usually becomes an agent's pill in the same spot. Only when it doesn't, the glass goes back.
                voiceLeft = Date()
                let left = Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in if let self, self.changed < left { back() } }
            } else if !Pour.shared.isPouring("window") { back() }
        }
        for key in added {
            let home = home(key)
            homes[key] = home
            if isVoice(key) ? false : voiceLeft.timeIntervalSinceNow > -0.6 { landed.insert(key); continue }
            // After this layout pass, when the pill has a size; and after glass on its way back to the same agent.
            let wait = Pour.shared.spout(home.spout).map(Pour.shared.busy(at:)) ?? 0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.pills.contains(key) else { return }
                if !Pour.shared.out(key, from: Pour.shared.spout(home.spout), to: { [weak self] in self?.place(ofPill: key) ?? .zero }, corner: 24, tint: home.tint,
                                    landed: { [weak self] in self?.land(key) }) { self.land(key) }
            }
        }
    }

    private func land(_ key: String) {
        guard pills.contains(key) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { _ = landed.insert(key) }
    }

    var hasContent: Bool {
        LiveMode.shared.isOn || VoiceEngine.shared.isActive || WakeWord.shared.isHeard || ScreenRecorder.shared.recording || Speaker.shared.speaking || Self.voiceError != nil || !Self.shownSessions.isEmpty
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
        // Whatever happens to the glass, a pill is never left unseen: it may be asking for an OK.
        if changed.timeIntervalSinceNow < -1.8 { for key in pills where !landed.contains(key) { land(key) } }
        let ids = Self.shownSessions.map(\.id)
        if ids != visibleIDs { visibleIDs = ids; DispatchQueue.main.async { [weak self] in self?.layout() } }
        if ProcessInfo.processInfo.environment["SQUADDIVE_HUD_TRACE"] == "1" {
            let line = "\(Date().timeIntervalSince1970) content=\(hasContent) visible=\(panel.isVisible) frame=\(panel.frame) onScreen=\(panel.isOnActiveSpace) sessions=\(Crew.shared.sessions.map { "\($0.agent.name):\($0.phase):\($0.hudVisible)" })\n"
            if let h = FileHandle(forWritingAtPath: "/tmp/squaddive-hud.log") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? line.write(toFile: "/tmp/squaddive-hud.log", atomically: true, encoding: .utf8) }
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
    @ObservedObject var recorder = ScreenRecorder.shared
    @ObservedObject var demo = Demonstration.shared
    @ObservedObject var live = LiveMode.shared
    @ObservedObject var speaker = Speaker.shared

    var body: some View {
        let shown = crew.sessions.filter { controller.visibleIDs.contains($0.id) }
        let talking = voice.isActive || HUDController.voiceError != nil
        let pills = (live.isOn ? ["live"] : []) + (wake.isHeard ? ["wake"] : []) + (talking ? ["voice"] : []) + shown.map(\.id.uuidString)
        VStack(spacing: 10) {
            if live.isOn {
                LivePill(live: live, session: crew.session(for: crew.chief)).modifier(Poured(controller: controller, key: "live"))
            }
            if recorder.recording {
                RecordingPill().transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
            if case .heard(let text) = wake.state {
                WakePill(text: text).modifier(Poured(controller: controller, key: "wake"))
            }
            if talking {
                VoicePill(voice: voice).modifier(Poured(controller: controller, key: "voice"))
            }
            if speaker.speaking, !live.isOn, !voice.isActive { SpeakingPill(speaker: speaker).transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top))) }
            ForEach(shown) { s in
                SessionPill(session: s, onOpen: { if let g = s.groupID { controller.onOpenGroup?(g) } else { controller.onOpenBar?(s.agent) } })
                    .modifier(Poured(controller: controller, key: s.id.uuidString))
            }
            if shown.count > 1 { AllPill(sessions: shown).transition(.opacity) }
        }
        .padding(.horizontal, 26).padding(.top, 6).padding(.bottom, 30)
        .fixedSize()                     // measure the natural height so the panel can grow to fit every pill
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: controller.visibleIDs)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: voice.isActive)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: live.isOn)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: speaker.speaking)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: wake.isHeard)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: recorder.recording)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: demo.recording)
        .reportSize { controller.resize(to: $0) }
        .onChange(of: pills, initial: true) { _, now in controller.pillsChanged(to: now) }
    }
}

/// A pill that shows once its glass has arrived from the dock.
private struct Poured: ViewModifier {
    @ObservedObject var controller: HUDController
    let key: String

    func body(content: Content) -> some View {
        let shown = controller.landed.contains(key)
        content
            .opacity(shown ? 1 : 0).scaleEffect(shown ? 1 : 0.97, anchor: .top).allowsHitTesting(shown)
            .background(GeometryReader { g in Color.clear.onAppear { controller.pillFrames[key] = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in controller.pillFrames[key] = f } })
            .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.12))))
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
                    Text("LIVE").font(.system(size: 9.5, weight: .heavy)).tracking(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(DS.red))
                    Text(status).font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.ink2)
                        .lineLimit(1).fixedSize()
                }
                Group {
                    switch live.state {
                    case .loading:
                        ShimmerText(text: "Getting the realtime speech model ready…", font: .system(size: 13, weight: .medium))
                    case .failed(let m):
                        Text(m).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.amber)
                    default:
                        if !live.caption.isEmpty {
                            Text(live.caption).font(.system(size: 13.5, weight: .medium)).foregroundStyle(.primary)
                        } else if let p = live.problem {
                            Text(p).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.amber).lineLimit(3)
                        } else if live.userHasControl {
                            Text("You have control — I'll continue when you pause").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.amber)
                        } else {
                            Text(live.lastHeard.isEmpty ? "Just talk — I'm listening" : "“\(live.lastHeard)”")
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.primary.opacity(live.lastHeard.isEmpty ? 0.85 : 0.6))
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
                Image(systemName: "hare.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.ink2)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Speed: \(live.speed.label)")
            CloseX { live.stop() }.help("Stop Live mode — ⌃⌥L, or Esc twice")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: 500)
        .glass(shape, tint: DS.accent)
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

/// Shown after "Hey SquadDive": the words heard so far, sent when you pause.
struct WakePill: View {
    let text: String
    private let shape = Capsule(style: .continuous)
    var body: some View {
        HStack(spacing: 12) {
            VoiceRing(level: 0.6, size: 30, active: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(text.isEmpty ? "I'm listening" : text).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(2)
                Text("Pause to send").font(.system(size: 10.5)).foregroundStyle(DS.ink2)
            }
            Spacer(minLength: 8)
            CloseX { WakeWord.shared.cancelHeard() }.help("Stop listening")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(width: 440)
        .glass(shape, tint: DS.accent)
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
                    if let p = voice.problem {
                        Text(p).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.amber).lineLimit(3)
                    } else {
                        Text("Listening").text(.bodyMedium)
                        Text("Release ⌥ to send").font(.system(size: 11)).foregroundStyle(DS.ink3).lineLimit(1).fixedSize()
                    }
                case .transcribing:
                    ShimmerText(text: voice.modelsReady ? "Transcribing…" : "Loading speech model (first time only)…",
                                font: .system(size: 13, weight: .medium))
                case .failed(let m):
                    Text(m).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.amber).lineLimit(3)
                case .idle:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            if voice.state == .listening { Waveform(levels: voice.levels, height: 24).frame(maxWidth: 190).clipped() }
            HStack(spacing: 4) {
                CloseX { voice.cancel() }.help(voice.isActive ? "Cancel (Esc). Nothing is sent." : "Dismiss")
                if voice.state == .listening {
                    Button { voice.stop(submit: true) } label: { SendDisc(symbol: "arrow.up", enabled: true) }
                        .buttonStyle(.plain).help("Send").accessibilityLabel("Send")
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 9).padding(.vertical, 9)
        .frame(width: 460)
        .glass(shape, tint: DS.accent)
    }
}

// MARK: Session pill

struct SessionPill: View {
    @ObservedObject var session: AgentSession
    var onOpen: () -> Void

    private var agentTint: Color { session.agent.tint }
    private var tint: Color {
        switch session.phase {
        case .awaitingApproval: return DS.amber
        case .failed: return DS.red
        case .done: return DS.green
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
                    .font(.system(size: 12.5)).foregroundStyle(DS.ink)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if session.hudHovering, session.steps.count > 0, session.approval == nil {
                VStack(alignment: .leading, spacing: 6) { ForEach(session.steps.suffix(6)) { StepRow(step: $0) } }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let g = session.goal, session.isBusy, let last = g.progress.last {
                HStack(spacing: 6) {
                    Image(systemName: "target").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.ink2)
                    Text(last).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: isExpanded ? 540 : 460, alignment: .leading)
        .glass(shape, tint: tint)
        .onHover { h in withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { session.hudHovering = h } }
        .onTapGesture { onOpen() }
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
                    Text(session.agent.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink2)
                    if session.goal != nil { Tag(text: "GOAL", color: DS.ink2) }
                    if !session.origin.isEmpty { Tag(text: session.origin, color: DS.ink2) }
                    else if session.isSubtask { Tag(text: "DELEGATED", color: DS.ink2) }
                }
                Group {
                    if isResult {
                        Label(session.phase == .done ? "Done" : "Stopped", systemImage: session.phase == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DS.ink)
                            .labelStyle(TintedIconLabel(color: session.phase == .done ? DS.green : DS.red))
                    } else {
                        ShimmerText(text: currentLine, font: .system(size: 13, weight: .medium), active: session.isBusy)
                    }
                }
            }
            Spacer(minLength: 6)
            if session.isBusy {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(String(format: "%d:%02d", Int(session.elapsed) / 60, Int(session.elapsed) % 60))
                        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(DS.ink3).fixedSize()
                }
                // A clock that ticks during another animation would crossfade over Stop.
                .transaction { $0.animation = nil }
                Button { session.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(.pill(.secondary, small: true)).help("Stop (⌥⎋)")
            } else if session.costUSD > 0, !session.showsNotice {
                Text(String(format: "$%.3f", session.costUSD)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink3)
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
                .foregroundStyle(DS.ink)
            if cut {
                Button { ChatWindowController.shared.show(agent: session.agent) } label: {
                    Label("Read the full reply in chat", systemImage: "text.bubble").font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(DS.accent)
            }
            ForEach(session.offers) { OfferCard(offer: $0, session: session, compact: true) }
            if session.canUndo, let g = UndoJournal.shared.group(session.undoGroupID) {
                HStack(spacing: 8) {
                    Button { session.undo() } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.pill).controlSize(.small)
                    Text("\(g.ops.count) file change\(g.ops.count == 1 ? "" : "s") · ⌃⌥Z")
                        .font(.system(size: 11)).foregroundStyle(DS.ink2)
                }
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    private func approvalCard(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(a.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(.primary)
            if !a.detail.isEmpty {
                // The exact payload (recipient, command, script). Shown verbatim so injected content can't disguise it.
                Text(a.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(DS.ink)
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.well))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
            }
            ApprovalPreview(a: a)
            HStack(spacing: 8) {
                Button { session.resolveApproval(true) } label: {
                    HStack(spacing: 7) { Text("Approve"); Text("⌥↩").font(.system(size: 10.5, weight: .medium)).opacity(0.6) }
                        .foregroundStyle(DS.page)
                        .padding(.horizontal, 13).frame(height: 30)
                        .background(Capsule(style: .continuous).fill(DS.ink))
                }
                .buttonStyle(.plain)
                Button { session.resolveApproval(false) } label: {
                    HStack(spacing: 7) { Text("Deny"); Text("⌥⎋").font(.system(size: 10.5, weight: .medium)).opacity(0.5) }
                        .foregroundStyle(DS.ink)
                        .padding(.horizontal, 13).frame(height: 30)
                        .background(Capsule(style: .continuous).fill(DS.ink.opacity(0.06)))
                        .overlay(Capsule(style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text.count > 1 && text == text.uppercased() ? text.capitalized : text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6).frame(height: 18)
            .background(Capsule(style: .continuous).fill(color.opacity(0.1)))
            .lineLimit(1)
    }
}

/// Label whose icon takes a status color while the title stays neutral.
struct TintedIconLabel: LabelStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon.symbolRenderingMode(.palette).foregroundStyle(.white, color); configuration.title }
    }
}

/// The round ✕ used to dismiss overlays. The whole 28-point circle takes the click.
struct CloseX: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "xmark") }
            .buttonStyle(.icon(28))
            .accessibilityLabel("Close")
    }
}

/// Everything on screen at once: stop it all, or clear it all away.
private struct AllPill: View {
    let sessions: [AgentSession]
    var body: some View { TimelineView(.periodic(from: .now, by: 0.5)) { _ in pill } }

    @ViewBuilder private var pill: some View {
        let busy = sessions.filter(\.isBusy)
        HStack(spacing: 4) {
            if !busy.isEmpty {
                Text("\(busy.count) working").font(.system(size: 11.5)).foregroundStyle(DS.ink2).padding(.leading, 8).padding(.trailing, 4)
                Button("Stop all") { busy.forEach { $0.cancel() } }.buttonStyle(.pill(.quiet, small: true))
                Hairline(vertical: true).frame(height: 14)
            }
            Button(busy.isEmpty ? "Clear all" : "Hide all") { sessions.filter { $0.approval == nil }.forEach { $0.dismissHUD() } }
                .buttonStyle(.pill(.quiet, small: true)).help(busy.isEmpty ? "Clear these results" : "Hide these. The work goes on.")
        }
        .padding(4)
        .glass(Capsule(style: .continuous))
    }
}

/// Shown while a reply is read aloud, so it can be hushed.
private struct SpeakingPill: View {
    @ObservedObject var speaker: Speaker
    var body: some View {
        HStack(spacing: 10) {
            Waveform(levels: Array(speaker.levels.suffix(12)), height: 16)
            Text("Speaking").text(.bodyMedium)
            CloseX { speaker.stop() }.help("Stop speaking")
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 5)
        .glass(Capsule(style: .continuous))
    }
}
