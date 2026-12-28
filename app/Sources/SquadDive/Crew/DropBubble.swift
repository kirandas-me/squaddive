import AppKit
import Combine
import SwiftUI

/// The box that opens where agents land: who, on what, and one question. For several agents it shows who takes which part, and
/// after that how far each of them is.
@MainActor
final class DropBubbleController: ObservableObject {
    @Published var agent: AgentProfile?
    @Published var target: DropTarget?
    @Published var text = ""
    @Published var visible = false
    /// Two or more agents dropped together (from the tray).
    @Published var team: [AgentProfile] = []
    /// Parts of the request that were handed to someone else: its place in the text, and whose it is now.
    @Published var moved: [Int: Int] = [:]
    /// What the team is doing, once it has been asked.
    @Published private(set) var job: CrewJob?
    var onRun: ((AgentProfile, DropTarget, String) -> Void)?
    /// Starts the team on a request, and returns its group so the box can follow it. Without one, the box closes.
    var onRunGroup: (([AgentProfile], DropTarget, String) -> GroupChat?)?
    /// True while `onRun` or `onRunGroup` is called for something that was said rather than typed.
    private(set) var spoken = false
    var isGroup: Bool { team.count > 1 }
    /// The dock, which the box opens next to and never under.
    var beside: () -> NSRect? = { nil }
    private var panel: KeyPanel!
    private let clickAway = ClickAway()
    private let outline = HighlightModel()
    private var outlinePanel: HUDPanel?
    private var jobWatch: AnyCancellable?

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

    /// Where the box's top left corner goes: just below the pointer, or, for a team on a window, beside that window.
    static func corner(at p: NSPoint, team: Bool, window: NSRect?, in vf: NSRect) -> NSPoint {
        if team, let w = window { return NSPoint(x: max(vf.minX + 108, w.minX - 404), y: max(vf.minY + 330, min(vf.maxY - 8, w.maxY - 150))) }
        return NSPoint(x: max(vf.minX + 8, min(p.x + 18, vf.maxX - 440)), y: max(p.y - 26, vf.minY + (team ? 330 : 190)))
    }

    var isOpen: Bool { visible && job == nil }
    private var body: NSRect { panel.frame.insetBy(dx: DropBubbleView.margin, dy: DropBubbleView.margin) }
    var frame: NSRect { panel.frame }

    var parts: [WorkSplit.Part] { isGroup ? WorkSplit.parts(text, among: team, moved: moved) : [] }

    /// Hands a part to the next one in the team.
    func pass(_ part: WorkSplit.Part) { moved[part.id] = (part.member + 1) % max(1, team.count) }

    func open(team members: [AgentProfile], target: DropTarget, at p: NSPoint) {
        guard let first = members.first else { return }
        open(agent: first, target: target, at: p, team: members.count > 1 ? members : [])
    }

    /// `from` is the agent in the dock it comes out of when files were dropped there; otherwise it opens from where the agent landed.
    func open(agent: AgentProfile, target: DropTarget, at p: NSPoint, from: String? = nil, team: [AgentProfile] = []) {
        job = nil; jobWatch = nil
        self.agent = agent; self.target = target; text = ""; moved = [:]; self.team = team
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? panel.frame.size, edge = DropBubbleView.margin
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main!, vf = screen.visibleFrame
        let window = (target.kind == .app || target.kind == .web) && target.frame.width > 1 ? target.frame.cocoaRect : nil
        let c = Self.corner(at: p, team: isGroup, window: window, in: vf)
        let box = NSRect(x: c.x, y: c.y - (size.height - 2 * edge), width: size.width - 2 * edge, height: size.height - 2 * edge)
        let clear = beside().map { Self.clear(box, of: $0.insetBy(dx: 10, dy: 10), in: vf) } ?? box
        panel.setFrame(PanelFactory.clamp(clear.insetBy(dx: -edge, dy: -edge), margin: -edge + 4), display: true)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        frameTarget(true)
        let source = from.flatMap(Pour.shared.spout) ?? NSRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)
        let reveal = { [panel] in NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel?.animator().alphaValue = 1 } }
        if Pour.shared.out("bubble", from: source, to: { [weak self] in self?.body ?? .zero }, corner: 24, tint: agent.glow, landed: reveal) {
            visible = true
        } else {
            panel.alphaValue = 1
            withAnimation(Motion.pop) { visible = true }
        }
        // A click elsewhere closes it, unless something is already typed.
        clickAway.watch(panel) { [weak self] in if self?.text.isEmpty == true { self?.close() } }
    }

    /// The outline round what they landed on stays while the question is open.
    private func frameTarget(_ on: Bool) {
        guard on, let t = target, t.frame.width > 1 else {
            withAnimation(.easeOut(duration: 0.15)) { outline.visible = false }
            let o = outlinePanel
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if self?.outline.visible == false { o?.orderOut(nil) } }
            return
        }
        let r = t.frame.cocoaRect
        outline.item = min(r.width, r.height) < 160; outline.radius = outline.item ? 14 : 16
        let o = outlinePanel ?? PanelFactory.make(HUDPanel.self, root: TargetHighlight(model: outline), size: r.size)
        outlinePanel = o
        o.ignoresMouseEvents = true
        o.level = .floating
        o.setFrame(r.insetBy(dx: -TargetHighlight.margin, dy: -TargetHighlight.margin), display: true)
        o.orderFrontRegardless()
        outline.visible = true
    }

    func close() {
        clickAway.stop()
        frameTarget(false)
        if visible, let a = agent { Pour.shared.back("bubble", from: body, to: Pour.shared.spout(a.id), corner: 24, tint: a.glow) }
        withAnimation(.easeIn(duration: 0.15)) { visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.visible else { return }
            self.panel.orderOut(nil)
            self.job = nil; self.jobWatch = nil
        }
    }

    /// Sends what was typed, or `prompt`. Said rather than typed, the agents answer aloud.
    func submit(_ prompt: String? = nil, spoken: Bool = false) {
        if let prompt { text = prompt }
        let p = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, let a = agent, let t = target else { return }
        self.spoken = spoken
        defer { self.spoken = false }
        guard isGroup else {
            close()
            DropNotes.shared.landed(a, in: t)
            onRun?(a, t, p)
            WorkBadges.shared.show([a], on: t) { Crew.shared.session(for: $0) }
            return
        }
        let parts = parts
        guard let room = onRunGroup?(team, t, WorkSplit.request(p, parts: parts, names: team.map(\.name), moved: moved)) else { close(); return }
        follow(CrewJob(room: room, members: team, parts: parts, request: p))
        WorkBadges.shared.show(job?.rows.map(\.agent) ?? team, on: t) { [weak room] in room?.liveSession($0.id) }
    }

    /// Turns the box into the list of who does what.
    func follow(_ j: CrewJob) {
        clickAway.stop()
        frameTarget(false)
        // The keyboard goes back to the app the user was in.
        if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
        withAnimation(Motion.row) { job = j }
        jobWatch = j.$rows.map { $0.allSatisfy(\.state.over) }.removeDuplicates().filter { $0 }
            .debounce(for: .seconds(30), scheduler: RunLoop.main)
            .sink { [weak self, weak j] _ in if let self, let j, self.job === j, j.over { self.close() } }
    }

    func resize(_ s: CGSize) {
        guard s.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = NSSize(width: ceil(s.width), height: ceil(s.height))
        f.origin.y = top - f.height
        panel.setFrame(PanelFactory.clamp(f, margin: 4 - DropBubbleView.margin), display: true)
    }
}

extension WorkSplit {
    /// What the team is sent. Where the words alone don't say who does what, each part starts with a name.
    static func request(_ text: String, parts: [Part], names: [String], moved: [Int: Int] = [:]) -> String {
        guard parts.count > 1 else { return text }
        return parts.map { p in
            let who = names.indices.contains(p.member) ? names[p.member] : ""
            var t = p.text
            // "Juno, …" no longer holds once the part is someone else's.
            for n in names where moved[p.id] != nil && n != who {
                if let r = t.range(of: "^" + NSRegularExpression.escapedPattern(for: n) + #"\s*[,:]\s*"#, options: [.regularExpression, .caseInsensitive]) {
                    t.removeSubrange(r); t = t.prefix(1).uppercased() + t.dropFirst()
                }
            }
            return "@\(who.replacingOccurrences(of: " ", with: "")) \(t)"
        }.joined(separator: "\n")
    }
}

/// A team's work on one request, as the box shows it. It follows the agents' real sessions.
@MainActor
final class CrewJob: ObservableObject {
    enum State: Equatable {
        case starting, working, waiting, done, stopped
        var over: Bool { self == .done || self == .stopped }
        var label: String {
            switch self {
            case .starting: "Starting"
            case .working: "Working on it"
            case .waiting: "Needs your OK"
            case .done: "Done"
            case .stopped: "Stopped"
            }
        }
    }
    struct Row: Identifiable, Equatable { var id: String { agent.id }; let agent: AgentProfile; let text: String; var state = State.starting }

    let room: GroupChat
    let members: [AgentProfile]
    @Published private(set) var rows: [Row]
    private var watch: AnyCancellable?

    init(room: GroupChat, members: [AgentProfile], parts: [WorkSplit.Part], request: String) {
        self.room = room; self.members = members
        rows = Self.rows(members, parts: parts, request: request)
        watch = Timer.publish(every: 0.3, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.look() }
        look()
    }

    var over: Bool { rows.allSatisfy(\.state.over) }

    /// One row per agent: its parts, or the whole request when it wasn't split.
    static func rows(_ members: [AgentProfile], parts: [WorkSplit.Part], request: String) -> [Row] {
        guard parts.count > 1 else { return members.map { Row(agent: $0, text: plain(request)) } }
        return members.enumerated().compactMap { i, a in
            let mine = parts.filter { $0.member == i }.map { plain($0.text) }
            return mine.isEmpty ? nil : Row(agent: a, text: mine.joined(separator: ". "))
        }
    }

    private static func plain(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "[.!?]$", with: "", options: .regularExpression) }

    static func headline(_ names: [String], _ states: [State]) -> String {
        guard !states.isEmpty, states.allSatisfy(\.over) else { return GroupChats.list(names) }
        let done = states.filter { $0 == .done }.count
        if done < states.count { return "\(done) of \(states.count) are done" }
        return done == 1 ? "\(names.first ?? "") is done" : done == 2 ? "Both are done" : "All \([3: "three", 4: "four", 5: "five"][done] ?? "\(done)") are done"
    }

    static func state(after was: State, _ phase: AgentSession.Phase?, busy: Bool, begun: Bool) -> State {
        guard let phase else { return was }
        if phase == .awaitingApproval { return .waiting }
        if busy { return phase == .thinking && !begun && was == .starting ? .starting : .working }
        return was == .starting && phase == .idle ? .starting : phase == .failed ? .stopped : .done
    }

    private func look() {
        let now = rows.map { r -> Row in
            var r = r
            let s = room.liveSession(r.agent.id)
            r.state = Self.state(after: r.state, s?.phase, busy: s?.isBusy ?? false, begun: !(s?.steps.isEmpty ?? true) || !(s?.liveText.isEmpty ?? true))
            return r
        }
        if now != rows { withAnimation(Motion.soft) { rows = now } }
    }

    /// Test hook: shows these states.
    func demo(_ states: [State]) { watch = nil; for (i, s) in states.enumerated() where rows.indices.contains(i) { rows[i].state = s } }
}

struct DropBubbleView: View {
    static let margin: CGFloat = 26
    @ObservedObject var controller: DropBubbleController
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        Group {
            if let job = controller.job { CrewStatus(job: job, controller: controller).transition(.opacity) }
            else if let a = controller.agent, let t = controller.target { question(a, t).transition(.opacity) }
        }
        .frame(width: controller.isGroup ? 392 : 372)
        .glass(shape)
        .modifier(PanelPop(shown: controller.visible, anchor: UnitPoint(x: 0.3, y: 0)))
        .padding(Self.margin)
        .fixedSize()
        .reportSize { controller.resize($0) }
        .onChange(of: controller.visible) { _, v in if v { DispatchQueue.main.async { focused = true } } }
    }

    private func question(_ a: AgentProfile, _ t: DropTarget) -> some View {
        let ask = "What should \(controller.isGroup ? "they" : a.name) do here?", parts = controller.parts
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if controller.isGroup {
                    Faces(members: controller.team)
                    Text(GroupChats.list(controller.team.map(\.name))).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink).layoutPriority(1)
                } else {
                    AgentAvatar(agent: a, size: 28)
                    Text(a.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink).layoutPriority(1)
                }
                HStack(spacing: 6) {
                    TargetIcon(target: t, size: 16)
                    Text(t.name).font(.system(size: 13, weight: .medium)).truncationMode(.middle)
                }
                .foregroundStyle(DS.ink2).help(where: t)
                Spacer(minLength: 0)
                RoundButton(symbol: "xmark", label: "Close") { controller.close() }
            }
            .lineLimit(1)

            if parts.count > 1 {
                VStack(spacing: 0) {
                    ForEach(parts) { p in PartRow(agent: controller.team[p.member], text: p.text) { controller.pass(p) } }
                }
                .padding(.horizontal, -6).padding(.top, 10)
            }

            TextField("", text: $controller.text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 17, weight: .medium)).tracking(-0.3).foregroundStyle(DS.ink)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit { controller.submit() }
                .onExitCommand { controller.close() }
                // Drawn here because macOS fades its own placeholder until it can't be read in dark mode.
                .overlay(alignment: .leading) {
                    if controller.text.isEmpty {
                        Text(ask).font(.system(size: 17, weight: .medium)).tracking(-0.3).foregroundStyle(DS.ink3).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(ask)
                .padding(.horizontal, 2).padding(.top, 11).padding(.bottom, 12)

            Rectangle().fill(DS.line).frame(height: 0.5)
            HStack(spacing: 7) {
                LineIcon(.talk, size: 14)
                Text("Type it, or just say it").font(.system(size: 12))
            }
            .foregroundStyle(DS.ink2)
            .padding(.horizontal, 2).padding(.top, 9).padding(.bottom, 4)
            .help("Hold Right ⌥ to say it")
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 9)
        .animation(Motion.row, value: parts.map(\.id))
    }
}

/// Faces that overlap a little, as they stand together on a job.
private struct Faces: View {
    let members: [AgentProfile]
    var body: some View { HStack(spacing: -10) { ForEach(members) { AgentAvatar(agent: $0, size: 28) } } }
}

/// Who does what, and how far they are.
private struct CrewStatus: View {
    @ObservedObject var job: CrewJob
    let controller: DropBubbleController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Faces(members: job.members)
                Text(CrewJob.headline(job.members.map(\.name), job.rows.map(\.state))).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink)
                    .lineLimit(1).contentTransition(.opacity)
                Spacer(minLength: 0)
                RoundButton(symbol: "xmark", label: "Close") { controller.close() }
            }
            VStack(spacing: 6) {
                ForEach(job.rows) { r in
                    JobRow(title: r.text, detail: r.state.label) {
                        AgentAvatar(agent: r.agent, phase: r.state.over ? .idle : r.state == .waiting ? .awaitingApproval : .acting, size: 30)
                    } trail: {
                        Group {
                            switch r.state {
                            case .done: DoneMark()
                            case .stopped: Image(systemName: "minus.circle.fill").font(.system(size: 17)).foregroundStyle(DS.ink3)
                            default: JobRing(tint: r.agent.face)
                            }
                        }
                        .padding(.trailing, 6)
                    }
                }
            }
            .padding(.top, 13).padding(.bottom, 10)
            Button(job.over ? "Open their chat" : "Watch in chat") { controller.close(); GroupChats.shared.onShow?(job.room) }
                .buttonStyle(WordButton()).padding(.leading, -9)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 9)
        .accessibilityElement(children: .contain).accessibilityLabel("What they are doing")
    }
}

private extension View {
    /// The full place, for when the short name isn't enough.
    func help(where t: DropTarget) -> some View {
        help(t.kind == .web ? (t.url ?? t.title) : t.kind == .dropped ? t.paths.joined(separator: "\n") : (t.path ?? t.title))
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
