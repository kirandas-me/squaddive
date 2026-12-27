import AppKit
import Combine
import SwiftUI

/// The glass at the bottom of the screen: the voice bar while you talk, and above it a pill per working agent.
/// One click-through-safe panel that hugs its content; never steals focus.
@MainActor
final class HUDController: ObservableObject {
    private var panel: HUDPanel!
    /// Sessions currently shown. Published here because a session's own `hudVisible` flips don't make Crew publish,
    /// which left the stack view stale (an empty, 52×36 panel) while work and approvals were happening.
    @Published private(set) var visibleIDs: [UUID] = []
    /// What the voice bar shows. Nil while there is none.
    @Published private(set) var scene: VoiceScene?
    private var bag = Set<AnyCancellable>()
    var onOpenBar: ((AgentProfile) -> Void)?
    var onOpenGroup: ((String) -> Void)?

    init() {
        panel = PanelFactory.make(HUDPanel.self, root: HUDStackView(controller: self), size: NSSize(width: 600, height: 400))
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(to: s) }
        // Show/hide the panel whenever anything visible changes.
        Crew.shared.objectWillChange.merge(with: VoiceEngine.shared.objectWillChange, WakeWord.shared.objectWillChange, LiveMode.shared.objectWillChange, BackgroundMode.shared.objectWillChange, ScreenRecorder.shared.objectWillChange, Demonstration.shared.objectWillChange)
            .merge(with: Speaker.shared.$speaking.removeDuplicates().map { _ in () }, Speaker.shared.$saying.map { _ in () })
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        // The words of a recording land once, when they come.
        VoiceEngine.shared.$lastTranscript.dropFirst().sink { [weak self] in self?.transcribed = ($0, Date()) }.store(in: &bag)
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.refresh() }.store(in: &bag)
    }

    var frame: NSRect { panel.frame }

    // MARK: Pouring

    /// Pills whose glass has arrived; the others are laid out but not shown yet.
    @Published private(set) var landed: Set<String> = []
    /// Pills that came as liquid glass, which has their exact shape when they show. The others rise from below.
    @Published private(set) var poured: Set<String> = []
    /// Each pill's place in the stack (origin top left), and how high that is.
    var pillFrames: [String: CGRect] = [:]
    private var stackHeight: CGFloat = 0
    /// The dock button clicked last.
    var pressed: () -> (id: String, at: Date)? = { nil }
    private var pills: [String] = []
    private var changed = Date.distantPast, voiceLeft = Date.distantPast

    /// A pill on screen. The stack stands on the bottom of the screen, centered, whatever size it is about to be.
    private func place(ofPill key: String) -> NSRect {
        guard let f = pillFrames[key] else { return .zero }
        let vf = (NSScreen.main ?? PanelFactory.activeScreen()).visibleFrame
        return NSRect(x: vf.midX - f.width / 2, y: vf.minY + Self.bottom - HUDStackView.foot + stackHeight - f.maxY, width: f.width, height: f.height)
    }

    /// How far the lowest pill stands above the bottom of the screen.
    static let bottom: CGFloat = 34

    private func isVoice(_ key: String) -> Bool { key == "voice" }
    private func corner(_ key: String) -> CGFloat { isVoice(key) ? 30 : 24 }

    /// Who in the dock a pill belongs to.
    private func home(_ key: String) -> (spout: String, tint: Color) {
        let crew = Crew.shared
        if let s = crew.sessions.first(where: { $0.id.uuidString == key }) { return (s.agent.id, s.agent.glow) }
        if LiveMode.shared.isOn { return ("tool.live", DS.red) }
        if VoiceEngine.shared.isActive { return ("tool.talk", DS.accent) }
        if case .them(let id, _) = scene, let a = crew.agents.first(where: { $0.id == id }) { return (a.id, a.glow) }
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
            landed.remove(key); poured.remove(key); homes[key] = nil; pillFrames[key] = nil
            let back = { _ = Pour.shared.back(key, from: at, to: Pour.shared.spout(home.spout), corner: self.corner(key), tint: home.tint) }
            if isVoice(key) {
                // What you said has become an agent's pill in the same spot, or its glass is already on the way back.
                voiceLeft = Date()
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
                if Pour.shared.out(key, from: Pour.shared.spout(home.spout), to: { [weak self] in self?.place(ofPill: key) ?? .zero }, corner: self.corner(key), tint: home.tint,
                                   landed: { [weak self] in self?.land(key) }) { self.poured.insert(key) } else { self.land(key) }
            }
        }
    }

    private func land(_ key: String) {
        guard pills.contains(key) else { return }
        withAnimation(poured.contains(key) ? .spring(response: 0.3, dampingFraction: 0.85) : Motion.up) { _ = landed.insert(key) }
    }

    var hasContent: Bool {
        scene != nil || ScreenRecorder.shared.recording || !Self.shownSessions.isEmpty
    }

    /// Agent pills on screen. Background mode hides them all; proactive runs only surface when they need you.
    static var shownSessions: [AgentSession] {
        if BackgroundMode.shared.isOn { return [] }
        // A run you're already watching in the focused chat window doesn't also get a floating pill.
        let watching = watching
        return Crew.shared.sessions.filter { $0.hudVisible && ($0.origin.isEmpty || $0.approval != nil) && $0.agent.id != watching && !answersOnBar($0) }
    }

    /// The agent whose chat is in front of the user.
    private static var watching: String? {
        let chat = ChatWindowController.shared
        return NSApp.isActive && chat.isKey && chat.route == .chat ? chat.agentID : nil
    }

    /// A short answer to something said shows where the words were, on the voice bar.
    static func answersOnBar(_ s: AgentSession) -> Bool {
        s.viaVoice && s.phase == .done && s.origin.isEmpty && !s.isSubtask && !s.showsNotice && s.offers.isEmpty && !s.canUndo && VoiceScene.fits(s.finalText)
    }

    // MARK: The voice bar

    private var heard = (text: "", at: Date.distantPast), transcribed = (text: "", at: Date.distantPast)
    private var answered: [UUID: Date] = [:]
    /// For pictures: this instead of what is really said.
    var demoScene: VoiceScene? { didSet { refresh() } }

    private func look() -> VoiceScene? {
        if let demoScene { return demoScene }
        let live = LiveMode.shared, voice = VoiceEngine.shared, speaker = Speaker.shared, now = Date()
        VoiceHold.shared.look(voice.state)
        var s = VoiceScene.Sources()
        s.live = live.state; s.caption = live.caption; s.lastHeard = live.lastHeard; s.liveProblem = live.problem; s.userHasControl = live.userHasControl
        if live.lastHeard != heard.text { heard = (live.lastHeard, now) }
        s.heardAgo = now.timeIntervalSince(heard.at)
        s.onIt = Crew.shared.sessions.contains { $0.viaVoice && $0.isBusy }
        if case .heard(let t) = WakeWord.shared.state { s.called = t }
        s.talk = voice.state; s.talkProblem = voice.problem; s.held = VoiceHold.shared.held; s.modelsReady = voice.modelsReady
        s.transcript = transcribed.text; s.transcribedAgo = now.timeIntervalSince(transcribed.at)
        if speaker.speaking, let l = speaker.saying { s.saying = (l.agent.isEmpty ? Crew.shared.chief.id : l.agent, l.text) }
        // An answer stays as long as it takes to read. One that was said aloud has been on the bar already.
        for a in Crew.shared.sessions where !a.isBusy && a.hudVisible && Self.answersOnBar(a) {
            let since = answered[a.id] ?? now
            answered[a.id] = since
            let aloud = speaker.speaking || speaker.lastSpoke > since.addingTimeInterval(-4)
            if aloud ? !speaker.speaking && now.timeIntervalSince(since) > 1 : now.timeIntervalSince(since) > VoiceScene.reading(a.finalText) { a.dismissHUD(); continue }
            if !aloud, !BackgroundMode.shared.isOn { s.answer = (a.agent.id, Speaker.speakable(a.finalText)) }
        }
        answered = answered.filter { id, _ in Crew.shared.sessions.contains { $0.id == id && !$0.isBusy && $0.hudVisible } }
        return VoiceScene.of(s)
    }

    /// The bar's ✕ ends whatever it shows.
    func closeBar() {
        if LiveMode.shared.isOn { LiveMode.shared.stop(); return }
        transcribed.at = .distantPast
        if VoiceEngine.shared.state != .idle { VoiceEngine.shared.cancel() }
        if WakeWord.shared.isHeard { WakeWord.shared.cancelHeard() }
        if Speaker.shared.speaking { Speaker.shared.stop() }
        for a in Crew.shared.sessions where a.hudVisible && Self.answersOnBar(a) { a.dismissHUD() }
        refresh()
    }

    func refresh() {
        // Whatever happens to the glass, a pill is never left unseen: it may be asking for an OK.
        if changed.timeIntervalSinceNow < -1.8 { for key in pills where !landed.contains(key) { land(key) } }
        let now = look()
        // What was read in the chat doesn't come up again as a pill once the user looks at something else.
        if let w = Self.watching { for s in Crew.shared.sessions where s.agent.id == w && s.hudVisible && !s.isBusy && s.approval == nil { s.dismissHUD() } }
        let ids = Self.shownSessions.map(\.id)
        if now != nil { leaving = false }
        if now != scene {
            if now == nil, landed.contains("voice"), ids.allSatisfy(visibleIDs.contains) { leaveBar() } else { leaving = false; withAnimation(Motion.snap) { scene = now } }
        }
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

    private var leaving = false
    /// The voice bar goes once its glass covers it. It waits a moment first: what you said usually becomes an agent's pill there.
    private func leaveBar() {
        guard !leaving else { return }
        leaving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.leaving else { return }
            let home = self.homes["voice"] ?? self.home("voice")
            let go = { [weak self] in
                guard let self, self.leaving else { return }
                self.leaving = false; self.scene = nil
            }
            if !Pour.shared.back("voice", from: self.place(ofPill: "voice"), to: Pour.shared.spout(home.spout), corner: self.corner("voice"), tint: home.tint, covered: go) { go() }
        }
    }

    func resize(to size: CGSize) {
        guard size.height > 4 else { return }
        // Never resize the window inside a layout pass: AppKit can loop updating constraints and abort.
        DispatchQueue.main.async { [weak self] in self?.place(size) }
    }

    /// Measures the content and stands the panel on the bottom of the main screen, in the middle.
    func layout() {
        if let fit = panel.contentView?.fittingSize, fit.height > 4 { place(fit) }
    }

    private func place(_ size: CGSize) {
        let screen = NSScreen.main ?? PanelFactory.activeScreen()
        let vf = screen.visibleFrame
        let w = ceil(size.width), h = ceil(min(size.height, vf.height - 8))
        stackHeight = h
        let target = NSRect(x: vf.midX - w / 2, y: vf.minY + Self.bottom - HUDStackView.foot, width: w, height: h)
        guard panel.frame.integral != target.integral else { return }
        panel.setFrame(target, display: true)
    }
}

struct HUDStackView: View {
    /// Room for the shadow under the lowest pill.
    static let foot: CGFloat = 30
    @ObservedObject var controller: HUDController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var recorder = ScreenRecorder.shared
    @ObservedObject var demo = Demonstration.shared

    var body: some View {
        let shown = crew.sessions.filter { controller.visibleIDs.contains($0.id) }
        let pills = shown.map(\.id.uuidString) + (controller.scene == nil ? [] : ["voice"])
        VStack(spacing: 10) {
            if shown.count > 1 { AllPill(sessions: shown).transition(.opacity) }
            if recorder.recording { RecordingPill().transition(.fromBelow) }
            ForEach(shown) { s in
                SessionPill(session: s, onOpen: { if let g = s.groupID { controller.onOpenGroup?(g) } else { controller.onOpenBar?(s.agent) } })
                    .modifier(Poured(controller: controller, key: s.id.uuidString))
            }
            if let scene = controller.scene {
                VoiceBar(scene: scene) { controller.closeBar() }.modifier(Poured(controller: controller, key: "voice"))
            }
        }
        .padding(.horizontal, 30).padding(.top, 30).padding(.bottom, Self.foot)
        .coordinateSpace(name: "hud")
        .fixedSize()                     // measure the natural height so the panel can grow to fit every pill
        .animation(Motion.row, value: controller.visibleIDs)
        .animation(Motion.row, value: controller.scene == nil)
        .animation(Motion.row, value: recorder.recording)
        .reportSize { controller.resize(to: $0) }
        .onChange(of: pills, initial: true) { _, now in controller.pillsChanged(to: now) }
    }
}

/// A pill that shows once its glass has arrived from the dock. Without glass it rises from below.
private struct Poured: ViewModifier {
    @ObservedObject var controller: HUDController
    let key: String

    func body(content: Content) -> some View {
        let shown = controller.landed.contains(key), glass = controller.poured.contains(key) || !Motion.allowed
        content
            .scaleEffect(shown ? 1 : glass ? 0.97 : 0.9).offset(y: shown || glass ? 0 : 30).opacity(shown ? 1 : 0).allowsHitTesting(shown)
            .background(GeometryReader { g in Color.clear.onAppear { controller.pillFrames[key] = g.frame(in: .named("hud")) }
                .onChange(of: g.frame(in: .named("hud"))) { _, f in controller.pillFrames[key] = f } })
            .transition(.asymmetric(insertion: .identity, removal: key == "voice" ? .identity : .opacity.animation(.easeOut(duration: 0.12))))
    }
}

// MARK: Session pill

struct SessionPill: View {
    @ObservedObject var session: AgentSession
    var onOpen: () -> Void

    var body: some View {
        let open = isExpanded
        VStack(alignment: .leading, spacing: 11) {
            header
            if let a = session.approval { approvalCard(a) }
            else if isResult { resultBody }
            else if session.hudHovering { working }
        }
        .padding(.leading, open ? 16 : 12).padding(.trailing, open ? 12 : 16).padding(.top, open ? 13 : 10).padding(.bottom, open ? 15 : 11)
        .frame(width: open ? 540 : nil, alignment: .leading)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onHover { h in withAnimation(Motion.row) { session.hudHovering = h } }
        .onTapGesture { onOpen() }
        .contextMenu {
            if session.isBusy { Button("Stop") { session.cancel() } }
            Button("Dismiss") { session.dismissHUD() }
        }
        .animation(Motion.row, value: session.approval)
        .animation(Motion.row, value: session.phase)
    }

    private var isResult: Bool { session.phase == .done || session.phase == .failed }
    private var isExpanded: Bool { session.approval != nil || isResult || session.hudHovering }

    /// Who, and what they are doing. Under the pointer there is more: how long, and ways to stop it or put it away.
    private var header: some View {
        HStack(spacing: 11) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 30)
            if isExpanded {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(session.agent.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink)
                        if session.goal != nil { Tag(text: "GOAL", color: DS.ink2) }
                        if !session.origin.isEmpty { Tag(text: session.origin, color: DS.ink2) }
                        else if session.isSubtask { Tag(text: "DELEGATED", color: DS.ink2) }
                    }
                    Text(session.phase == .done ? "Done" : session.phase == .failed ? "Stopped" : currentLine)
                        .font(.system(size: 12)).foregroundStyle(DS.ink2).contentTransition(.opacity)
                }
                .lineLimit(1)
                Spacer(minLength: 6)
                if session.isBusy {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(String(format: "%d:%02d", Int(session.elapsed) / 60, Int(session.elapsed) % 60))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(DS.ink3).fixedSize()
                    }
                    // A clock that ticks during another animation would crossfade over Stop.
                    .transaction { $0.animation = nil }
                    Button("Stop") { session.cancel() }.buttonStyle(WordButton()).help("Stop (⌥⎋)")
                } else if session.costUSD > 0, !session.showsNotice {
                    Text(String(format: "$%.3f", session.costUSD)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(DS.ink3)
                }
                RoundButton(symbol: "xmark", label: session.isBusy ? "Hide (keeps working)" : "Dismiss") { session.dismissHUD() }
            } else {
                Text(currentLine).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 420, alignment: .leading).fixedSize()
                    .contentTransition(.opacity).animation(Motion.snap, value: currentLine)
                    .accessibilityLabel("\(session.agent.name): \(currentLine)")
            }
        }
    }

    /// The last steps, what is being written, and how far a goal is.
    @ViewBuilder private var working: some View {
        if !session.liveText.isEmpty, session.phase == .thinking {
            Text(session.liveText.suffix(280)).font(.system(size: 13)).foregroundStyle(DS.ink)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        if !session.steps.isEmpty { VStack(alignment: .leading, spacing: 6) { ForEach(session.steps.suffix(6)) { StepRow(step: $0) } } }
        if let last = session.goal?.progress.last {
            Text(last).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1)
        }
    }

    private var currentLine: String {
        if session.phase == .awaitingApproval { return "Needs your OK" }
        if let place = DropNotes.shared.place(session.agent.id) { return "On it, in \(place)" }
        if let running = session.steps.last(where: { $0.state == .running }) { return running.title }
        if !session.note.isEmpty { return session.note.replacingOccurrences(of: "\n", with: " ") }
        if session.phase == .thinking, let last = session.steps.last { return last.title }
        return session.phase == .thinking ? "Thinking" : "On it"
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
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Button("Don’t") { session.resolveApproval(false) }.buttonStyle(WordButton()).help("⌥⎋")
                Button("Approve") { session.resolveApproval(true) }.buttonStyle(ChipButton()).help("⌥↩")
            }
            .padding(.trailing, 4)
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
