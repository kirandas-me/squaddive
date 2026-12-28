import AppKit
import SwiftUI

@MainActor
final class CommandBarController: ObservableObject {
    private var panel: KeyPanel!
    private let clickAway = ClickAway()
    @Published var text = "" { didSet { if text != oldValue { problem = nil } } }
    /// Why what is typed can't be done.
    @Published var problem: String?
    @Published var visible = false
    /// When set, the command goes to this agent; otherwise it is routed by name ("Maya, …") or to the chief.
    @Published var target: AgentProfile?
    /// Slash-command suggestions matching what's typed.
    var slashMatches: [Slash.Hint] { Slash.hints(for: text, in: .bar) }

    init() {
        panel = PanelFactory.make(KeyPanel.self, root: CommandBarView(controller: self), size: NSSize(width: CommandBarView.width + 2 * CommandBarView.margin, height: 120))
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(to: s) }
    }

    var frame: NSRect { panel.frame }
    var session: AgentSession { Crew.shared.session(for: target ?? Crew.shared.chief) }

    func toggle() { visible ? hide() : show() }

    /// The bar itself, inside the margin its shadow needs.
    private var body: NSRect { panel.frame.insetBy(dx: CommandBarView.margin, dy: CommandBarView.margin) }
    /// The agent in the dock it came out of, and goes back to.
    private var home = AgentProfile(id: "", name: "", color: "", icon: "", role: "")

    func show(target: AgentProfile? = nil) {
        self.target = target
        home = target ?? Crew.shared.chief
        if let fit = panel.contentView?.fittingSize { resize(to: fit) }
        let screen = PanelFactory.activeScreen()
        let size = panel.frame.size
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - screen.frame.height * 0.24 - size.height)
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { visible = true }
        clickAway.watch(panel) { [weak self] in self?.hide() }      // what was typed is still there next time
        let reveal = { [panel] in NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.2; panel?.animator().alphaValue = 1 } }
        // It takes the keyboard at once; the glass only decides when it shows.
        if !Pour.shared.out("bar", from: Pour.shared.spout(home.id), to: { [weak self] in self?.body ?? .zero }, corner: 30, tint: home.glow, landed: reveal) { reveal() }
    }

    func hide() {
        guard visible else { return }
        clickAway.stop()
        Pour.shared.back("bar", from: body, to: Pour.shared.spout(home.id), corner: 30, tint: home.glow)
        withAnimation(.easeIn(duration: 0.14)) { visible = false }
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.14; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            Task { @MainActor in if self?.visible == false { self?.panel.orderOut(nil) } }
        })
    }

    func submit() {
        let cmd = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        if case .wrong(let why) = CommandRouter.slash(in: target == nil ? Crew.shared.route(cmd).1 : cmd) { problem = why; Slash.goOnTyping(); return }
        text = ""
        hide()
        CommandRouter.handle(cmd, explicitAgent: target, viaVoice: false)
    }

    /// Keep the panel hugging its content, anchored at the top edge so it grows downward.
    func resize(to size: CGSize) {
        guard size.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: CommandBarView.width + 2 * CommandBarView.margin, height: ceil(size.height))
        f.origin.y = top - f.size.height
        panel.setFrame(PanelFactory.clamp(f), display: true, animate: false)
    }
}

/// Turns typed or spoken input into work: slash commands, name routing, then a run on the right agent.
@MainActor
enum CommandRouter {
    static func slash(in text: String, group: Bool = false) -> Slash? {
        text.hasPrefix("/") ? Slash.read(text, skills: Extensions.shared.skills.map(\.name), group: group) : nil
    }

    /// Does what a command says. `alone`: no agent was named, so it isn't about one. `said` gets what came of it where that shows,
    /// otherwise the agent's pill does.
    static func perform(_ command: Slash, by agent: AgentProfile, alone: Bool, viaVoice: Bool = false, context: String? = nil, attachments: [String] = [],
                        said: ((String) -> Void)? = nil) {
        let crew = Crew.shared, say = said ?? { toast(agent, $0) }
        func add(_ what: String, _ r: TaskItem.Recurrence? = nil) -> TaskItem {
            var t = TaskItem(title: String(what.prefix(80)), notes: what, agentID: alone && agent.isChief && r == nil ? nil : agent.id)
            if !attachments.isEmpty { t.notes += "\n\nAttached files:\n" + attachments.map { "- \($0)" }.joined(separator: "\n") }
            t.recurrence = r; t.createdBy = "You"
            TaskBoard.shared.add(t)
            return t
        }
        switch command {
        case .new(let text):
            crew.session(for: agent).reset()
            if !text.isEmpty { run(agent, text, viaVoice: viaVoice, context: context, asGoal: false, attachments: attachments) }
        case .goal(let what): run(agent, what, viaVoice: viaVoice, context: context, asGoal: true, attachments: attachments)
        case .repeated(let r, let what): _ = add(what, r); say("On the board: \(r.label) — \(what)")
        case .task(let what): say("Added to the board: \(add(what).title)")
        case .undo: say(UndoJournal.shared.undoLast(by: alone ? nil : agent.name))
        case .dream: Task { say("🌙 " + (await MemoryStore.shared.dream())) }
        case .chat: ChatWindowController.shared.show(agent: agent)
        case .board: TaskBoard.shared.onOpenBoard?()
        case .skill(let name, let rest): run(agent, use(skill: name, rest), viaVoice: viaVoice, context: context, asGoal: false, attachments: attachments)
        case .wrong(let why): say(why)
        }
    }

    static func use(skill name: String, _ rest: String) -> String { "Use the `\(name)` workflow (load_skill it first). \(rest)" }

    static func handle(_ raw: String, explicitAgent: AgentProfile?, viaVoice: Bool, context: String? = nil, attachments: [String] = [],
                       moment: Task<ScreenMoment, Never>? = nil, about: String? = nil, settled: Bool = false) {
        let crew = Crew.shared
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var agent = explicitAgent
        if agent == nil { let r = crew.route(text); agent = r.0; text = r.1 }
        guard let agent else { return }
        if let c = slash(in: text) {
            perform(c, by: agent, alone: explicitAgent == nil && agent.isChief, viaVoice: viaVoice, context: context, attachments: attachments)
            return
        }
        // Plain direct commands need no model and no key. Dropped files and a chosen agent mean more than the words say.
        if context == nil, attachments.isEmpty {
            if stopped(text, agent, named: explicitAgent != nil || text != raw.trimmingCharacters(in: .whitespacesAndNewlines)) { return }
            // Several agents, the group basket, "drop Maya on this": as certain as a drag, so nobody has to think about it first.
            // What's asked in the drop box is already for the agents that were dropped.
            if !settled, context == nil {
                let said = explicitAgent.map { $0.name + (raw.lowercased().hasPrefix("and ") ? " " : ", ") + raw } ?? raw
                if SquadHands.shared.take(said, spoken: viaVoice, moment: moment, otherwise: {
                    handle(raw, explicitAgent: explicitAgent, viaVoice: viaVoice, moment: moment, settled: true)
                }) { return }
            }
            let chief = crew.session(for: crew.chief)
            if agent.isChief, let c = LiveInstant.command(for: text, to: chief, spoken: viaVoice) {
                Task { chief.showNotice(await LiveInstant.run(c) ?? c.done) }
                return
            }
        }

        if text.lowercased().hasPrefix("goal:") {
            run(agent, String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces), viaVoice: viaVoice, context: context, asGoal: true, attachments: attachments); return
        }
        run(agent, text, viaVoice: viaVoice, context: context, asGoal: false, attachments: attachments,
            moment: moment ?? Task { await WorldState.shared.moment(for: text, pointing: viaVoice) }, about: about)
    }

    /// "Stop" and "cancel" end speech and work at once: the agent addressed, or the one that started last.
    /// Someone called by name stops all they have going.
    private static func stopped(_ text: String, _ agent: AgentProfile, named: Bool) -> Bool {
        let crew = Crew.shared, s = crew.session(for: agent)
        guard let stop = LiveInstant.stop(in: text), Teach.shared.command(in: text) == nil else { return false }
        let talking = Speaker.shared.speaking || Date().timeIntervalSince(Speaker.shared.lastSpoke) < 5, working = working(stop, for: agent)
        if working.isEmpty, !talking, s.awaitsAnswer { return false }
        Speaker.shared.stop()
        if stop == .all { crew.stopEverything() } else { for w in working { w.cancel() } }
        if working.isEmpty, !talking { toast(agent, "Nothing is running.") }
        return true
    }

    /// Whose work a "stop" ends: the agent it was said to, wherever they are working. For the lead that is their own run, or the
    /// one that started last.
    static func working(_ stop: LiveInstant.Stop, for agent: AgentProfile) -> [AgentSession] {
        let crew = Crew.shared, busy = crew.busySessions
        if stop == .all { return busy }
        guard agent.isChief else { return busy.filter { ($0.agent.parentID ?? $0.agent.id) == agent.id } }
        let s = crew.session(for: agent)
        return s.isBusy ? [s] : Array(busy.suffix(1))
    }

    private static func run(_ agent: AgentProfile, _ text: String, viaVoice: Bool, context: String?, asGoal: Bool, attachments: [String] = [],
                            moment: Task<ScreenMoment, Never>? = nil, about: String? = nil) {
        let crew = Crew.shared
        var s = crew.session(for: agent)
        // A message to a busy agent steers its current run (after the current step); "new:" or a goal starts a parallel session.
        if s.isBusy, !asGoal, !text.lowercased().hasPrefix("new:") { s.steer(text, attachments: attachments, moment: moment, about: about); return }
        if s.isBusy { s = crew.subtaskSession(for: agent) }
        let text = text.lowercased().hasPrefix("new:") ? String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces) : text
        s.run(text, context: context, viaVoice: viaVoice, asGoal: asGoal, attachments: attachments, moment: moment, about: about)
    }

    /// Minutes, from "30m", "45min", "2h", "1d" or "15": one at least, and no more than ten years.
    nonisolated static func parseInterval(_ s: String) -> Int? {
        let l = s.lowercased(), digits = l.prefix { $0.isNumber }
        guard let n = Int(digits), let unit = ["": 1, "m": 1, "min": 1, "h": 60, "d": 1440][String(l.dropFirst(digits.count))],
              n >= 1, n <= 5_256_000 / unit else { return nil }
        return n * unit
    }

    static func toast(_ agent: AgentProfile, _ message: String) {
        let s = Crew.shared.session(for: agent)
        s.showNotice(message)
    }
}

/// The voice bar's twin for typing: who gets it, what they should do, and what the last command came to.
struct CommandBarView: View {
    static let width: CGFloat = 590, margin: CGFloat = 30
    @ObservedObject var controller: CommandBarController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var settings = Settings.shared
    @FocusState private var focused: Bool

    private let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

    var body: some View {
        let session = controller.session
        let agent = controller.target ?? (controller.text.isEmpty ? crew.chief : crew.route(controller.text).0)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Button { VoiceEngine.shared.toggle(to: controller.target ?? (controller.text.isEmpty ? nil : agent)); controller.hide() } label: {
                    AgentAvatar(agent: agent, phase: session.isBusy ? session.phase : .idle, size: 34)
                        .id(agent.id).transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                .buttonStyle(.plain)
                .help("Talk instead (or hold Right ⌥)").accessibilityLabel("Talk to \(agent.name)")
                TextField("What should \(agent.name) do?", text: $controller.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .medium)).tracking(-0.3)
                    .foregroundStyle(DS.ink)
                    .focused($focused)
                    .onSubmit { controller.submit() }
                    .onExitCommand { controller.hide() }
                Text(SidebarFooter.modelName(settings.resolve(agent.model ?? settings.model)))
                    .font(.system(size: 12)).foregroundStyle(DS.ink3).lineLimit(1).fixedSize()
                Button { controller.submit() } label: { SendDisc(symbol: "arrow.up", enabled: !controller.text.isEmpty) }
                    .buttonStyle(.plain).disabled(controller.text.isEmpty).help("Send (↩)").accessibilityLabel("Send")
            }
            .frame(minHeight: 44)
            .padding(.leading, 18).padding([.trailing, .vertical], 13)
            .animation(Motion.snap, value: agent.id)

            if !controller.slashMatches.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(controller.slashMatches) { m in
                        Button { controller.text = "/\(m.word)" + (m.more ? " " : "") } label: {
                            HStack(spacing: 10) {
                                Text("/\(m.word)").font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.accent)
                                Text(m.detail).font(.system(size: 13)).foregroundStyle(DS.ink2).lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 66).padding(.trailing, 20).padding(.bottom, 18)
            } else if let p = controller.problem {
                Text(p).font(.system(size: 13)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 66).padding(.trailing, 20).padding(.bottom, 18)
            } else if !session.steps.isEmpty || !session.finalText.isEmpty {
                RecentRunView(session: session)
                    .padding(.leading, 66).padding(.trailing, 20).padding(.bottom, 18)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.width)
        .glass(shape)
        .overlay(BorderBeam(shape: shape, intensity: session.isBusy ? 0.6 : 0, speed: 0.3))
        .scaleEffect(controller.visible ? 1 : 0.965)
        .opacity(controller.visible ? 1 : 0)
        .padding(Self.margin)
        .fixedSize()
        .reportSize { controller.resize(to: $0) }
        .onChange(of: controller.visible) { _, v in
            if v { DispatchQueue.main.async { focused = true } }
        }
    }
}

/// Last command's trail, shown under the input so a follow-up has context.
struct RecentRunView: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.asked.isEmpty {
                Text("“\(session.asked)”")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.ink2)
                    .lineLimit(1)
            }
            ForEach(session.steps.suffix(6)) { step in StepRow(step: step) }
            if !session.finalText.isEmpty {
                Text(session.finalText.contains(AgentSession.silent) ? "Nothing new." : session.finalText)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(DS.ink)
                    .textSelection(.enabled)
                    .lineLimit(14)   // long answers would push the bar off screen; the full text is in Chats (⌃⌥F)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            HStack {
                Text("Follow-ups continue this thread for 5 min")
                Spacer()
                if session.costUSD > 0 { Text(String(format: "$%.3f", session.costUSD)) }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(DS.ink3)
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
                    .foregroundStyle(Color.primary.opacity(step.state == .failed || step.state == .blocked ? 0.55 : 0.78))
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if let ms = step.ms {
                Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DS.ink3)
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
    }

    private var color: Color {
        switch step.state {
        case .running: return DS.accent
        case .ok: return DS.green
        case .failed: return DS.red
        case .blocked: return DS.amber
        }
    }
}
