import AppKit
import SwiftUI

@MainActor
final class CommandBarController: ObservableObject {
    private var panel: KeyPanel!
    private let clickAway = ClickAway()
    @Published var text = ""
    @Published var visible = false
    /// When set, the command goes to this agent; otherwise it is routed by name ("Maya, …") or to the chief.
    @Published var target: AgentProfile?
    /// Slash-command suggestions matching what's typed.
    var slashMatches: [(String, String)] {
        guard text.hasPrefix("/"), !text.contains(" ") else { return [] }
        let q = text.dropFirst().lowercased()
        let builtins = [("goal", "Work autonomously until an objective is done"), ("task", "Add a task to the board: /task <title>"),
                        ("tasks", "Open Tasks"), ("every", "Repeat on an interval: /every 30m <task>"),
                        ("daily", "Repeat every day: /daily 09:00 <task>"), ("undo", "Undo the last agent action"), ("dream", "Consolidate memory into the knowledge graph now"), ("new", "Start a fresh conversation")]
        let wf = Extensions.shared.skills.map { ($0.name, String($0.description.prefix(70))) }
        return (builtins + wf).filter { q.isEmpty || $0.0.lowercased().hasPrefix(q) }.prefix(6).map { $0 }
    }

    init() {
        panel = PanelFactory.make(KeyPanel.self, root: CommandBarView(controller: self), size: NSSize(width: 760, height: 120))
        PanelFactory.onContentSize(panel) { [weak self] s in self?.resize(to: s) }
    }

    var frame: NSRect { panel.frame }
    var session: AgentSession { Crew.shared.session(for: target ?? Crew.shared.chief) }

    func toggle() { visible ? hide() : show() }

    /// The bar itself, inside the margin its shadow needs.
    private var body: NSRect { panel.frame.insetBy(dx: 20, dy: 20) }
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
        if !Pour.shared.out("bar", from: Pour.shared.spout(home.id), to: { [weak self] in self?.body ?? .zero }, corner: 26, tint: home.glow, landed: reveal) { reveal() }
    }

    func hide() {
        guard visible else { return }
        clickAway.stop()
        Pour.shared.back("bar", from: body, to: Pour.shared.spout(home.id), corner: 26, tint: home.glow)
        withAnimation(.easeIn(duration: 0.14)) { visible = false }
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.14; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            Task { @MainActor in if self?.visible == false { self?.panel.orderOut(nil) } }
        })
    }

    func submit() {
        let cmd = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        text = ""
        hide()
        CommandRouter.handle(cmd, explicitAgent: target, viaVoice: false)
    }

    /// Keep the panel hugging its content, anchored at the top edge so it grows downward.
    func resize(to size: CGSize) {
        guard size.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: 760, height: ceil(size.height))
        f.origin.y = top - f.size.height
        panel.setFrame(PanelFactory.clamp(f), display: true, animate: false)
    }
}

/// Turns typed or spoken input into work: slash commands, name routing, then a run on the right agent.
@MainActor
enum CommandRouter {
    static func handle(_ raw: String, explicitAgent: AgentProfile?, viaVoice: Bool, context: String? = nil, attachments: [String] = [],
                       moment: Task<ScreenMoment, Never>? = nil, about: String? = nil, settled: Bool = false) {
        let crew = Crew.shared
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var agent = explicitAgent
        if agent == nil { let r = crew.route(text); agent = r.0; text = r.1 }
        guard let agent else { return }
        // Plain direct commands need no model and no key. Dropped files and a chosen agent mean more than the words say.
        if context == nil, attachments.isEmpty {
            if stopped(text, agent) { return }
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

        if text.hasPrefix("/") {
            let parts = text.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
            let cmd = parts.first?.lowercased() ?? ""
            let rest = parts.count > 1 ? parts[1] : ""
            switch cmd {
            case "new":
                crew.session(for: agent).reset(); return
            case "goal":
                guard !rest.isEmpty else { return }
                run(agent, rest, viaVoice: viaVoice, context: context, asGoal: true); return
            case "every", "daily":
                let p = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard p.count == 2 else { return }
                var t = TaskItem(title: String(p[1].prefix(80)), notes: p[1], agentID: agent.id)
                if cmd == "every", let mins = parseInterval(p[0]) { t.recurrence = .init(everyMinutes: mins) }
                else if cmd == "daily", p[0].contains(":") { t.recurrence = .init(dailyAt: p[0]) }
                else { return }
                t.createdBy = "You"
                TaskBoard.shared.add(t)
                toast(agent, "On the board: \(t.recurrence!.label) — \(p[1])")
                return
            case "task", "todo":
                guard !rest.isEmpty else { return }
                var t = TaskItem(title: String(rest.prefix(80)), notes: rest, agentID: explicitAgent?.id ?? (agent.isChief ? nil : agent.id))
                t.createdBy = "You"
                TaskBoard.shared.add(t)
                toast(agent, "Added to the board: \(t.title)")
                return
            case "undo":
                if let s = crew.sessions.last(where: { $0.canUndo }) { s.undo(); s.hudVisible = true }
                else { toast(agent, UndoJournal.shared.undoLast()) }
                return
            case "dream":
                Task { let r = await MemoryStore.shared.dream(); toast(agent, "🌙 " + r) }
                return
            case "chat", "chats":
                ChatWindowController.shared.show(agent: agent); return
            case "tasks", "board":
                TaskBoard.shared.onOpenBoard?(); return
            default:
                if Extensions.shared.skills.contains(where: { $0.name.lowercased() == cmd }) {
                    run(agent, "Use the `\(cmd)` workflow (load_skill it first). \(rest)", viaVoice: viaVoice, context: context, asGoal: false)
                    return
                }
            }
        }
        if text.lowercased().hasPrefix("goal:") {
            run(agent, String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces), viaVoice: viaVoice, context: context, asGoal: true); return
        }
        run(agent, text, viaVoice: viaVoice, context: context, asGoal: false, attachments: attachments,
            moment: moment ?? Task { await WorldState.shared.moment(for: text, pointing: viaVoice) }, about: about)
    }

    /// "Stop" and "cancel" end speech and work at once: the agent addressed, or the one that started last.
    private static func stopped(_ text: String, _ agent: AgentProfile) -> Bool {
        let crew = Crew.shared, s = crew.session(for: agent)
        guard let stop = LiveInstant.stop(in: text), Teach.shared.command(in: text) == nil else { return false }
        let talking = Speaker.shared.speaking || Date().timeIntervalSince(Speaker.shared.lastSpoke) < 5
        let working = stop == .all ? crew.busySessions : s.isBusy ? [s] : agent.isChief ? Array(crew.busySessions.suffix(1)) : []
        if working.isEmpty, !talking, s.awaitsAnswer { return false }
        Speaker.shared.stop()
        for w in working { w.cancel() }
        if working.isEmpty, !talking { toast(agent, "Nothing is running.") }
        return true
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

    static func parseInterval(_ s: String) -> Int? {
        let l = s.lowercased()
        if l.hasSuffix("h"), let n = Int(l.dropLast()) { return n * 60 }
        if l.hasSuffix("m"), let n = Int(l.dropLast()) { return n }
        if l.hasSuffix("min"), let n = Int(l.dropLast(3)) { return n }
        return Int(l)
    }

    static func toast(_ agent: AgentProfile, _ message: String) {
        let s = Crew.shared.session(for: agent)
        s.showNotice(message)
    }
}

struct CommandBarView: View {
    @ObservedObject var controller: CommandBarController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var settings = Settings.shared
    @FocusState private var focused: Bool

    private let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        let session = controller.session
        let routed = controller.target ?? (controller.text.isEmpty ? nil : crew.route(controller.text).0)
        let tint = routed?.glow ?? DS.accent
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Button { VoiceEngine.shared.toggle(); controller.hide() } label: {
                        SquadDiveOrb(phase: session.isBusy ? session.phase : .idle, size: 34)
                    }
                    .buttonStyle(.plain)
                    .help("Click to talk (or hold Right ⌥)")
                    if let a = routed, !a.isChief || controller.target != nil {
                        AgentMark(agent: a, size: 12)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .transition(.scale.combined(with: .opacity))
                    }
                    ZStack(alignment: .leading) {
                        if controller.text.isEmpty {
                            ShimmerText(text: controller.target.map { "What should \($0.name) do?" } ?? "What should I do?  ·  try \(Crew.shared.exampleName.map { "“\($0), …” or " } ?? "")/goal",
                                        font: .system(size: 22, weight: .light),
                                        active: true, base: Color.primary.opacity(0.38))
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $controller.text)
                            .textFieldStyle(.plain)
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(.primary)
                            .focused($focused)
                            .onSubmit { controller.submit() }
                            .onExitCommand { controller.hide() }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Text(SidebarFooter.modelName(settings.resolve(routed?.model ?? settings.model)))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DS.ink2)
                        Keycap(text: "↩")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: routed?.id)

                if !controller.slashMatches.isEmpty {
                    Rectangle().fill(LinearGradient(colors: [.clear, Color.primary.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)).frame(height: 0.8)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(controller.slashMatches, id: \.0) { m in
                            Button { controller.text = "/\(m.0) " } label: {
                                HStack(spacing: 10) {
                                    Text("/\(m.0)").font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(DS.accent)
                                    Text(m.1).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                } else if !session.steps.isEmpty || !session.finalText.isEmpty {
                    Rectangle().fill(LinearGradient(colors: [.clear, Color.primary.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(height: 0.8)
                    RecentRunView(session: session)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(width: 720)
            .glass(shape, tint: tint)
            .overlay(BorderBeam(shape: shape, intensity: session.isBusy ? 0.6 : 0, speed: 0.3))
            .scaleEffect(controller.visible ? 1 : 0.965)
            .opacity(controller.visible ? 1 : 0)
            .blur(radius: controller.visible ? 0 : 6)
        }
        .padding(20)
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
            if !session.lastCommand.isEmpty {
                Text("“\(session.lastCommand)”")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.ink2)
                    .lineLimit(1)
            }
            ForEach(session.steps.suffix(6)) { step in StepRow(step: step) }
            if !session.finalText.isEmpty {
                Text(session.finalText)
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
