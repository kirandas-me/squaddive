import AppKit
import SwiftUI

// One agent, one chat. What was said before stays above, however many conversations the agent has kept it in, and what it is doing
// now sits at the end as a small board of jobs while you keep talking.

/// An agent's whole history, joined up: its saved conversations with the user, oldest first, read as they are needed.
@MainActor
final class ChatThread: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: String
        var day: Date?
        var item: ChatItem?
    }

    @Published private(set) var earlier: [ChatItem] = []
    @Published private(set) var more = false
    /// The end of what was said before has been read, if there is any.
    @Published private(set) var ready = false
    /// Counts up each time a talk has been opened and its end read.
    @Published private(set) var opened = 0
    /// Counts up each time an earlier talk has been read, so that the top of the talk looks again whether it needs more.
    @Published private(set) var loads = 0
    /// The first message of each earlier talk.
    private(set) var starts: [String: String] = [:]
    private var agentID = "", current = "", read: Set<String> = [], loading = false

    /// Its own talks with the user. What it did for others, on a clock or in a group has its own place.
    static func belongs(_ m: ConversationStore.Meta) -> Bool { ConversationStore.chatOrigins.contains(m.origin) }

    private var waiting: [ConversationStore.Meta] { waiting(but: current) }
    private func waiting(but open: String) -> [ConversationStore.Meta] {
        ConversationStore.shared.list(agentID).filter { Self.belongs($0) && $0.id != open && !read.contains($0.id) }
    }

    /// Whether there is something to show that hasn't been read yet, so that nobody is greeted as if for the first time.
    func isReading(for agentID: String) -> Bool { !ready && (!ConversationStore.shared.loaded || ConversationStore.shared.lastChat(agentID) != nil) }

    /// What comes before `now`, when the end of `earlier` is how `now` begins.
    nonisolated static func above(_ now: [ChatItem], in earlier: [ChatItem]) -> [ChatItem]? {
        guard let first = now.first, let i = earlier.firstIndex(where: { $0.id == first.id }) else { return nil }
        let end = earlier[i...].map(\.id)
        return Array(now.prefix(end.count).map(\.id)) == end ? Array(earlier[..<i]) : nil
    }

    /// Everything to show, each message once: for a moment the session and what was read before can both have it.
    nonisolated static func joined(_ earlier: [ChatItem], _ now: [ChatItem]) -> [ChatItem] {
        let own = Set(now.map(\.id))
        return earlier.filter { !own.contains($0.id) } + now
    }

    /// Follows `session`. When it starts another conversation, the one before joins what is above it.
    func follow(_ session: AgentSession) async {
        // A run apart from the chat is only itself.
        guard session.isMain else { if !ready { ready = true; opened += 1 }; return }
        guard session.agent.id != agentID || session.conversationID != current else { return }
        await ConversationStore.shared.known()
        if Task.isCancelled { return }
        let other = session.agent.id != agentID
        defer { ready = true; if other { opened += 1 } }
        if session.agent.id == agentID, read.contains(session.conversationID), let rest = Self.above(session.transcript, in: earlier), !waiting(but: session.conversationID).contains(where: { $0.id == current }) {
            // The talk went on where it ended, as after a restart: it is the session's own again, and all above it stays.
            earlier = rest; current = session.conversationID; read.remove(current)
            return
        }
        if session.agent.id != agentID || read.contains(session.conversationID) { earlier = []; read = []; starts = [:] }
        agentID = session.agent.id; current = session.conversationID
        // The one that was open a moment ago is the newest of what came before.
        if let newest = waiting.first, !read.isEmpty { await take(newest, atEnd: true) }
        if read.isEmpty { while earlier.count < 12, !loading, !waiting.isEmpty { await loadMore() } }
        more = !waiting.isEmpty
    }

    /// Reads back until a talk is here. Returns its first message.
    func reach(_ conversation: String) async -> String? {
        while !read.contains(conversation), more, !Task.isCancelled { if loading { try? await Task.sleep(for: .milliseconds(20)) } else { await loadMore() } }
        return starts[conversation]
    }

    func loadMore() async {
        guard !loading, let next = waiting.first else { return }
        loading = true
        await take(next, atEnd: false)
        loading = false
    }

    private func take(_ m: ConversationStore.Meta, atEnd: Bool) async {
        let of = agentID
        read.insert(m.id)
        let items = await ConversationStore.shared.transcript(m.id, agentID: m.agentID)
        guard of == agentID else { return }
        starts[m.id] = items.first { !$0.isEmpty }?.id
        if atEnd { earlier += items } else { earlier = items + earlier }
        more = !waiting.isEmpty
        loads += 1
    }

    /// The messages with a day over each stretch of talk.
    static func rows(_ items: [ChatItem]) -> [Row] {
        var out: [Row] = [], last: Date?
        for i in items where !i.isEmpty {
            if last.map({ !Calendar.current.isDate($0, inSameDayAs: i.at) || i.at.timeIntervalSince($0) > 4 * 3600 }) ?? true { out.append(Row(id: "day-" + i.id, day: i.at)) }
            out.append(Row(id: i.id, item: i)); last = i.at
        }
        return out
    }

    static func day(_ d: Date) -> String {
        let cal = Calendar.current, time = d.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)).minute())
        if cal.isDateInToday(d) { return "Today, \(time)" }
        if cal.isDateInYesterday(d) { return "Yesterday, \(time)" }
        let day = cal.component(.year, from: d) == cal.component(.year, from: Date()) ? d.formatted(.dateTime.weekday(.wide).day().month(.wide)) : d.formatted(.dateTime.day().month(.wide).year())
        return "\(day), \(time)"
    }
}

struct AgentChat: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var session: AgentSession
    @ObservedObject private var hub = SubagentHub.shared
    @ObservedObject private var crew = Crew.shared
    @StateObject private var thread = ChatThread()
    @State private var atEnd = true

    /// What was said in the session itself. A run that nobody typed starts with what it is for: its brief is between the app and the agent.
    private var now: [ChatItem] {
        guard session.isSubtask, !session.origin.isEmpty, let i = session.transcript.firstIndex(where: { $0.role == .user }) else { return session.transcript }
        var t = session.transcript
        t[i].role = .notice; t[i].text = Background.title(of: session)
        return t
    }

    /// Other work of this agent that has a question for the user.
    private var asking: [AgentSession] {
        crew.sessions.filter { $0 !== session && $0.groupID == nil && $0.approval != nil && ($0.agent.parentID ?? $0.agent.id) == controller.agentID }
    }

    var body: some View {
        let rows = ChatThread.rows(ChatThread.joined(thread.earlier, now)), helpers = hub.children(of: session).filter { $0.status == "running" }
        ZStack(alignment: .top) {
            let works = !helpers.isEmpty || session.isBusy && session.phase != .awaitingApproval
            if works { Aura(tint: session.agent.tint) }
            VStack(spacing: 0) {
                if rows.isEmpty, !session.isBusy { if thread.isReading(for: session.agent.id) { Color.clear } else { hello } } else { talk(rows, helpers) }
                ForEach(asking) { AskingRow(session: $0, controller: controller).transition(.riseUp) }
                ChatComposer(controller: controller, session: session, working: works)
            }
            .animation(Motion.row, value: asking.map(\.id))
            WhoPill(controller: controller, session: session).padding(.top, 12)
        }
        .animation(.easeInOut(duration: 0.3), value: session.isBusy || !helpers.isEmpty)
        .task(id: session.conversationID + session.agent.id) { await thread.follow(session) }
        .dropDestination(for: URL.self) { urls, _ in controller.take(urls) }
    }

    // MARK: Nothing said yet

    private var hello: some View {
        let you = Personality.shared.callMe, a = session.agent
        return VStack(spacing: 18) {
            HeroFace(name: a.name).frame(width: 112, height: 112)
            Text("\(you.isEmpty ? "Hi," : "Hi \(you),") I’m \(a.name). What should I take care of?")
                .font(.system(size: 23, weight: .medium)).tracking(-0.6).lineSpacing(2).foregroundStyle(DS.ink)
            Text("Tell me in your own words, or drop me on a file, folder or window. I’ll learn the rest as we go.")
                .font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(DS.ink2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440).padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.settle)
    }

    // MARK: The talk

    private func talk(_ rows: [ChatThread.Row], _ helpers: [SubagentHub.Child]) -> some View {
        GeometryReader { g in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 15) {
                        if thread.more {
                            Color.clear.frame(height: 1).onAppear {
                                let top = rows.first?.id
                                Task { await thread.loadMore(); if atEnd { proxy.scrollTo("end", anchor: .bottom) } else if let top { proxy.scrollTo(top, anchor: .top) } }
                            }
                            .id("more \(thread.loads)")
                        }
                        ForEach(rows) { r in
                            if let d = r.day { DayLabel(text: ChatThread.day(d)) }
                            else if let i = r.item { MessageRow(item: i, agent: session.agent, session: session, phase: !helpers.isEmpty && !session.isBusy && r.id == rows.last?.id ? .acting : .idle).id(i.id).transition(.riseUp) }
                        }
                        if session.isBusy { LiveRow(session: session, helpers: helpers, controller: controller).id("live").transition(.riseUp) }
                        else if !helpers.isEmpty { JobsNow(session: nil, helpers: helpers).padding(.leading, 42).padding(.top, -4).frame(maxWidth: .infinity, alignment: .leading).id("live") }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 716)
                    .padding(.top, 66).padding(.horizontal, 28).padding(.bottom, 0)
                    .frame(maxWidth: .infinity, minHeight: g.size.height, alignment: .bottom)
                    .animation(Motion.allowed ? Motion.row : nil, value: session.transcript.count)
                    .watchesEnd($atEnd, of: g.size.height)
                }
                .coordinateSpace(name: EndWatch.space)
                .scrollIndicators(.never)
                .defaultScrollAnchor(.bottom)
                .mask { TopFade() }
                .overlay(alignment: .bottom) { ZStack { if !atEnd { ToEnd { atEnd = true; withAnimation(Motion.row) { proxy.scrollTo("end", anchor: .bottom) } } } }.animation(Motion.snap, value: atEnd) }
                // It follows along only while the newest is in view: somebody reading back isn't pulled away.
                .onChange(of: session.transcript.count) { _, _ in
                    if session.transcript.last?.role == .user { atEnd = true }
                    if controller.isFront { controller.saw(session.agent.id) }
                    if atEnd { withAnimation(Motion.row) { proxy.scrollTo("end", anchor: .bottom) } }
                }
                .onChange(of: session.steps.count) { _, _ in if atEnd { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: session.liveText.count / 80) { _, _ in if atEnd { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: session.phase) { _, _ in if atEnd { withAnimation(Motion.row) { proxy.scrollTo("end", anchor: .bottom) } } }
                .onChange(of: thread.earlier.isEmpty) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                // Rows get their real heights only once they are drawn, so the end of a long talk moves a little while it opens.
                .task(id: thread.opened) {
                    for ms in [0, 40, 80, 160] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        if Task.isCancelled { return }
                        atEnd = true; proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                // Back to a talk somebody asked for, once the chat has opened at its end.
                .task(id: "\(thread.opened) \(controller.wanted ?? "")") {
                    guard let w = controller.wanted, thread.opened > 0 else { return }
                    guard let first = await thread.reach(w) else { controller.wanted = nil; return }
                    for ms in [240, 60, 120] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        if Task.isCancelled { return }
                        atEnd = false; proxy.scrollTo(first, anchor: UnitPoint(x: 0.5, y: 0.12))
                    }
                    controller.wanted = nil
                }
            }
        }
    }
}

/// Whether the newest message is in view. Only the reader scrolling up says it isn't: a reply growing under it doesn't, nor does
/// something above it going away.
struct EndWatch: ViewModifier {
    static let space = "talk"
    @Binding var atEnd: Bool
    var height: CGFloat
    func body(content: Content) -> some View {
        content.background(GeometryReader { g in
            Color.clear.onChange(of: g.frame(in: .named(Self.space))) { old, new in
                if new.maxY - height < 80 { if !atEnd { atEnd = true } } else if new.minY > old.minY + 0.5, abs(new.height - old.height) < 0.5, atEnd { atEnd = false }
            }
        })
    }
}

extension View {
    func watchesEnd(_ atEnd: Binding<Bool>, of height: CGFloat) -> some View { modifier(EndWatch(atEnd: atEnd, height: height)) }
}

/// Back down to the newest message, while it is out of view.
struct ToEnd: View {
    var go: () -> Void
    var body: some View {
        Button(action: go) {
            Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.ink)
                .frame(width: 32, height: 32).background(Circle().fill(DS.tile).shadow(color: .black.opacity(0.12), radius: 6, y: 2).overlay(Circle().strokeBorder(DS.line, lineWidth: 0.5))).contentShape(Circle())
        }
        .buttonStyle(.plain).help("Newest message").accessibilityLabel("Newest message")
        .padding(.bottom, 10).transition(.scale(scale: 0.7).combined(with: .opacity))
    }
}

/// Messages fade out under the name at the top.
struct TopFade: View {
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 26)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 48)
            Color.black
        }
    }
}

struct DayLabel: View {
    var text: String
    var body: some View { Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3).padding(.top, 4).frame(maxWidth: .infinity) }
}

/// Whose chat this is, and what it is at. A click opens everything about it.
private struct WhoPill: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var session: AgentSession
    @ObservedObject private var hub = SubagentHub.shared
    @ObservedObject private var crew = Crew.shared

    var body: some View {
        let doing = Background.shared.pill(for: session.agent)
        Button { controller.toggle(.details) } label: {
            HStack(spacing: 9) {
                AgentAvatar(agent: session.agent, phase: session.isBusy ? session.phase : doing.isEmpty ? .idle : .acting, size: 29)
                Text(session.agent.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(DS.ink)
                if !doing.isEmpty { Text(doing).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink2).contentTransition(.numericText()).transition(.opacity) }
                LineIcon(.down, size: 12).foregroundStyle(DS.ink3).padding(.leading, -3)
            }
            .padding(.leading, 5).padding(.trailing, 13).frame(height: 38)
            .glass(Capsule(style: .continuous)).contentShape(Capsule())
        }
        .buttonStyle(.plain).help("About \(session.agent.name)")
        .accessibilityLabel("\(session.agent.name)\(doing.isEmpty ? "" : ", \(doing)"). Details")
        .animation(Motion.snap, value: doing)
    }
}

// MARK: Messages

/// What somebody said to somebody else in the squad.
struct SquadNote: Identifiable, Equatable {
    let id: String
    var from: String, to: String, text: String

    /// What `me` told and heard back during a turn, from its use of the crew tool.
    static func of(_ steps: [ChatItem.StepRecord], me: String) -> [SquadNote] {
        steps.enumerated().flatMap { i, s -> [SquadNote] in
            guard s.tool == "crew", let d = s.input?.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  j["action"] as? String == "tell", let to = j["agent"] as? String, let m = j["message"] as? String else { return [] }
            var out = [SquadNote(id: "\(i)a", from: me, to: to, text: m)]
            if let o = s.output, let a = o.range(of: ">\n"), o.hasPrefix("<crew_reply"), let b = o.range(of: "\n</crew_reply>") { out.append(SquadNote(id: "\(i)b", from: to, to: me, text: String(o[a.upperBound..<b.lowerBound]))) }
            return out
        }
    }

    /// A message another agent sent, kept as "Juno: …". Talks from before it was noted who said something only have the name to go by.
    @MainActor static func received(_ i: ChatItem, by me: AgentProfile) -> SquadNote? {
        guard i.role == .user, i.from != "you", let c = i.text.range(of: ": ") else { return nil }
        let name = String(i.text[..<c.lowerBound])
        guard i.from != nil || Crew.shared.agents.contains(where: { $0.name == name && $0.id != me.id }) else { return nil }
        return SquadNote(id: i.id, from: name, to: me.name, text: String(i.text[c.upperBound...]))
    }
}

struct SquadNotes: View {
    var notes: [SquadNote]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(notes) { n in
                HStack(alignment: .top, spacing: 10) {
                    if let a = Crew.shared.agents.first(where: { $0.name == n.from }) { AgentAvatar(agent: a, size: 22) }
                    VStack(alignment: .leading, spacing: 0) {
                        (Text(n.from).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink) + Text(" to \(n.to)").font(.system(size: 12.5)).foregroundStyle(DS.ink2)).leaded(12.5)
                        Text(MD.inline(n.text)).font(.system(size: 13)).leaded(13).foregroundStyle(DS.ink).lineLimit(8).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: 520, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DS.board))
        .padding(.leading, 42).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// What the user said, on the right.
struct MyBubble: View {
    var text: String
    var attachments: [String] = []
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 186)
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty { AttachmentChips(paths: attachments) }
                MarkdownView(text: text, fontSize: 13.5, fill: false, leading: Leading.spare(13.5))
                    .padding(.horizontal, 15).padding(.vertical, 9 + Leading.spare(13.5) / 2)
                    .background(UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 5, topTrailingRadius: 18, style: .continuous).fill(DS.board))
            }
        }
    }
}

struct MessageRow: View {
    let item: ChatItem
    let agent: AgentProfile
    var session: AgentSession?
    var phase = AgentSession.Phase.idle
    @State private var hover = false
    @State private var steps = false

    var body: some View {
        switch item.role {
        case .user:
            if let n = SquadNote.received(item, by: agent) { SquadNotes(notes: [n]) }
            else if let quiet { DayLabel(text: quiet) }
            else { MyBubble(text: LiveMode.withoutNote(item.text), attachments: item.attachments) }
        case .notice: DayLabel(text: item.text)
        case .assistant: answer
        }
    }

    /// Something that woke the agent, not something the user said.
    private var quiet: String? {
        for p in ["⏰ ", "↻ "] where item.text.hasPrefix(p) { return String(item.text.dropFirst(p.count)).firstUppercased }
        return nil
    }

    @ViewBuilder private var answer: some View {
        let notes = SquadNote.of(item.steps, me: agent.name)
        VStack(alignment: .leading, spacing: 15) {
            if !notes.isEmpty { SquadNotes(notes: notes) }
            HStack(alignment: .top, spacing: 12) {
                AgentAvatar(agent: agent, phase: phase, size: 30)
                VStack(alignment: .leading, spacing: 11) {
                    if steps { TurnView(steps: item.steps.enumerated().map { TraceStep($1, index: $0) }, text: "", live: true).transition(.blurFade) }
                    if item.text.isEmpty, !steps, notes.isEmpty, !item.steps.isEmpty { Text("Done").font(.system(size: 13.5)).foregroundStyle(DS.ink) }
                    if !item.text.isEmpty { MarkdownView(text: item.text.contains(AgentSession.silent) ? "Nothing new." : item.text, fontSize: 13.5, leading: Leading.spare(13.5)).padding(.vertical, Leading.spare(13.5) / 2).foregroundStyle(item.failed ? DS.red : DS.ink) }
                    let paths = PathFinder.paths(in: item.text)
                    if !paths.isEmpty { AttachmentChips(paths: paths, label: "Open") }
                    if let g = item.undoGroup { UndoRun(group: g) }
                    ForEach(item.offers ?? []) { OfferCard(offer: $0, session: session) }
                }
                .padding(.top, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .overlay(alignment: .bottomLeading) {
            // Under the message, in the space between two, so nothing moves when it shows.
            if hover || steps {
                HStack(spacing: 4) {
                    MessageActions(text: item.text, seconds: item.seconds, costUSD: item.costUSD)
                    if !item.steps.isEmpty { Button(steps ? "Hide the steps" : "How I did it") { withAnimation(Motion.soft) { steps.toggle() } }.buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2) }
                }
                .padding(.leading, 40).offset(y: 20).transition(.opacity)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .zIndex(hover ? 1 : 0)
    }
}

// MARK: What it does now

/// The turn under way: what it has said so far, what it is at, and anything it has to ask.
struct LiveRow: View {
    @ObservedObject var session: AgentSession
    var helpers: [SubagentHub.Child]
    var controller: ChatWindowController

    var body: some View {
        let said = session.liveText.isEmpty ? session.steps.last { $0.kind == .text }?.detail ?? "" : session.liveText
        let notes = SquadNote.of(session.steps.map { ChatItem.StepRecord(icon: $0.icon, title: $0.title, ok: $0.state != .failed, tool: $0.tool, input: $0.input, output: $0.output) }, me: session.agent.name)
        let jobs = session.approval == nil && (!helpers.isEmpty || session.steps.contains { $0.kind == .tool } || session.goal != nil)
        VStack(alignment: .leading, spacing: 15) {
            if !notes.isEmpty { SquadNotes(notes: notes) }
            HStack(alignment: .top, spacing: 12) {
                AgentAvatar(agent: session.agent, phase: session.phase, size: 30)
                VStack(alignment: .leading, spacing: 11) {
                    if !said.isEmpty { MarkdownView(text: said, fontSize: 13.5, leading: Leading.spare(13.5)).padding(.vertical, Leading.spare(13.5) / 2).foregroundStyle(DS.ink) }
                    if let a = session.approval { AskRow(session: session, approval: a, controller: controller).transition(.riseUp) }
                    else if jobs { JobsNow(session: session, helpers: helpers).transition(.riseUp) }
                    else if said.isEmpty { TypingDots() }
                    ForEach(session.offers) { OfferCard(offer: $0, session: session) }
                }
                .padding(.top, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(Motion.row, value: jobs)
        .animation(Motion.row, value: session.approval)
    }
}

/// The board of jobs: the turn itself, and every helper that works for it.
struct JobsNow: View {
    var session: AgentSession?
    var helpers: [SubagentHub.Child]
    var body: some View {
        JobBoard {
            if let session { SessionJob(session: session, title: session.goal?.objective ?? ConversationStore.title(from: session.asked).firstUppercased, started: Date().addingTimeInterval(-session.elapsed)) { session.cancel() } }
            ForEach(helpers, id: \.id) { c in SessionJob(session: c.session, title: c.name.firstUppercased, started: c.started, tint: session?.agent.tint) { SubagentHub.shared.stop(c) }.transition(.riseUp) }
        }
        .frame(maxWidth: 600)
        .animation(Motion.row, value: helpers.map(\.id))
    }
}

private struct SessionJob: View {
    @ObservedObject var session: AgentSession
    var title: String
    var started: Date
    var tint: Color?
    var stop: () -> Void

    var body: some View {
        JobRow(title: title, detail: Background.doing(session)) { JobRing(tint: tint ?? session.agent.tint) } trail: {
            HStack(spacing: 13) {
                TimelineView(.periodic(from: started, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(started)))
                    Text(s < 3600 ? String(format: "%d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(DS.ink3)
                }
                RoundButton(symbol: "xmark", label: "Stop", action: stop)
            }
        }
    }
}

/// Other work of the agent in view that waits for a yes. A click goes to it.
private struct AskingRow: View {
    @ObservedObject var session: AgentSession
    var controller: ChatWindowController
    var body: some View {
        Button { controller.show(run: session) } label: {
            JobRow(title: session.approval?.title ?? "", detail: "Waiting for your OK, in “\(Background.title(of: session))”") { AgentAvatar(agent: session.agent, phase: .awaitingApproval, size: 30) } trail: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2).frame(width: 30, height: 30)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).frame(maxWidth: 660).padding(.horizontal, 28).padding(.top, 6)
    }
}

/// Something the agent won't do without a yes.
struct AskRow: View {
    @ObservedObject var session: AgentSession
    var approval: Approval
    var controller: ChatWindowController

    var body: some View {
        let (yes, no) = Self.words(approval.title)
        VStack(alignment: .leading, spacing: 10) {
            JobBoard {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(approval.title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                        if !approval.detail.isEmpty { Text(approval.detail).font(.system(size: 12)).lineSpacing(3).foregroundStyle(DS.ink2).lineLimit(14).textSelection(.enabled) }
                    }
                    ApprovalPreview(a: approval)
                }
                .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background { let s = RoundedRectangle(cornerRadius: 15, style: .continuous); s.fill(DS.tile).overlay(s.strokeBorder(DS.line, lineWidth: 0.5)) }
            }
            .frame(maxWidth: 600)
            HStack(spacing: 7) {
                Button(yes) { session.resolveApproval(true) }.buttonStyle(AskButton(main: true)).keyHint("⌥↩", session)
                Button("Edit") { controller.wantsFocus.toggle() }.buttonStyle(AskButton()).help("Say what to change")
                Button(no) { session.resolveApproval(false) }.buttonStyle(AskButton()).keyHint("⌥⎋", session)
            }
        }
    }

    /// The buttons say what happens: "Send" and "Don't send".
    static func words(_ title: String) -> (String, String) {
        let verbs: Set<String> = ["send", "delete", "buy", "pay", "post", "submit", "publish", "move", "run", "install", "share", "book", "order", "reply", "remove", "open", "edit", "click"]
        guard let v = title.split(separator: " ").first.map({ $0.lowercased() }), verbs.contains(v) else { return ("Go ahead", "Don’t") }
        return (v == "edit" ? "Change it" : v.firstUppercased, v == "edit" ? "Leave it" : "Don’t \(v)")
    }
}

/// The buttons under a question: one blue, the others quiet.
struct AskButton: ButtonStyle {
    var main = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: main ? .semibold : .medium)).foregroundStyle(main ? .white : DS.ink)
            .padding(.horizontal, main ? 16 : 14).frame(height: 30)
            .background { if main { Capsule().fill(DS.accent) } else { Capsule().fill(DS.tile).shadow(color: .black.opacity(0.04), radius: 1, y: 1).overlay(Capsule().strokeBorder(DS.lineStrong, lineWidth: 0.5)) } }
            .contentShape(Capsule())
            .scaleEffect(c.isPressed ? 0.97 : 1).opacity(c.isPressed ? 0.85 : 1).animation(Motion.snap, value: c.isPressed)
    }
}

// MARK: Writing

/// What the user has in front of them, which goes along with a message unless they take it out.
@MainActor
final class InFront: ObservableObject {
    static let shared = InFront()
    struct Thing: Equatable { var app: String; var title: String; var detail: String; var pid: pid_t }
    @Published private(set) var thing: Thing?
    @Published private(set) var out: String?
    private var reading: Task<Void, Never>?

    var leftOut: Bool { thing != nil && out == key }
    private var key: String { thing.map { $0.app + "|" + $0.title } ?? "" }

    func leaveOut() { out = key }

    func refresh() {
        reading?.cancel()
        guard ScreenAwareness.enabled, AXIsProcessTrusted(), let a = WorldState.shared.lastUserApp, !a.isTerminated, a.bundleIdentifier != Bundle.main.bundleIdentifier, !PrivateApps.hides(a.bundleIdentifier),
              !OffLimits.isPrompt(bundleID: a.bundleIdentifier) else { thing = nil; return }
        let pid = a.processIdentifier, app = a.localizedName ?? ""
        reading = Task {
            let (title, picked) = await Task.detached(priority: .userInitiated) { (AX.focusedWindowTitle(pid: pid) ?? "", AX.focus(pid: pid).selection) }.value
            guard !Task.isCancelled else { return }
            guard !title.isEmpty else { thing = nil; return }
            let words = picked.map { $0.split(whereSeparator: \.isWhitespace).count } ?? 0
            let t = title.hasSuffix(" - " + app) || title.hasSuffix(" — " + app) ? String(title.dropLast(app.count + 3)) : title
            thing = Thing(app: app, title: t.count > 38 ? t.prefix(36) + "…" : t, detail: words > 0 ? "\(words) word\(words == 1 ? "" : "s") selected" : t == app ? "" : app, pid: pid)
        }
    }
}

/// A small label in the message box: something that goes along with the message.
private struct GoesAlong<Icon: View>: View {
    var title: String
    var detail: String = ""
    var out: String = "Leave this out"
    @ViewBuilder var icon: () -> Icon
    var remove: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            icon()
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
            if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1) }
            RoundButton(symbol: "xmark", label: out, size: 20, action: remove)
        }
        .padding(.leading, 4).padding(.trailing, 5).frame(height: 28)
        .background(Capsule().fill(DS.well))
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }
}

struct ChatComposer: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var session: AgentSession
    var working: Bool
    @ObservedObject private var voice = VoiceEngine.shared
    @ObservedObject private var front = InFront.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if anything {
                FlowLayout(spacing: 6) {
                    if let a = controller.about {
                        GoesAlong(title: a.heading, detail: "from your board") {
                            LineIcon(.board, size: 12).foregroundStyle(.white).frame(width: 20, height: 20)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LinearGradient(colors: [Color(red: 0.36, green: 0.76, blue: 1), Color(red: 0.12, green: 0.49, blue: 0.95)], startPoint: .top, endPoint: .bottom)))
                        } remove: { withAnimation(Motion.snap) { controller.about = nil } }
                    } else if let t = front.thing, !front.leftOut {
                        GoesAlong(title: t.title, detail: t.detail) {
                            if let i = NSRunningApplication(processIdentifier: t.pid)?.icon { Image(nsImage: i).resizable().frame(width: 20, height: 20) }
                        } remove: { withAnimation(Motion.snap) { front.leaveOut() } }
                            .help("What you have in front of you goes along with your message")
                    }
                    ForEach(controller.pendingAttachments, id: \.self) { p in
                        GoesAlong(title: (p as NSString).lastPathComponent) { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 20, height: 20) } remove: {
                            withAnimation(Motion.snap) { controller.pendingAttachments.removeAll { $0 == p } }
                        }
                    }
                    if controller.asGoal {
                        GoesAlong(title: "Until it’s done", out: "Just once") { LineIcon(.check, size: 13).foregroundStyle(DS.accent).frame(width: 20, height: 20) } remove: { withAnimation(Motion.snap) { controller.asGoal = false } }
                    }
                }
                .padding(.horizontal, 2).padding(.top, 2).padding(.bottom, 6)
            }
            HStack(alignment: .bottom, spacing: 3) {
                IconTool(icon: .plus, label: "Add files") { controller.pickFiles() }
                    .contextMenu {
                        Button("Add files…") { controller.pickFiles() }
                        Toggle("Keep going until it’s done", isOn: $controller.asGoal)
                    }
                TextField("", text: $controller.draft, prompt: Text("Message \(session.agent.name)").foregroundStyle(DS.ink3), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13.5)).lineLimit(1...9)
                    .focused($focused)
                    .onSubmit { controller.send() }
                    .padding(.horizontal, 6).padding(.vertical, 10).frame(minHeight: 38)
                    .accessibilityLabel("Message \(session.agent.name)")
                if session.isBusy { RoundButton(symbol: "stop.fill", label: "Stop", size: 36) { session.cancel() }.help("Stop (⌥⎋)").transition(.scale(scale: 0.6).combined(with: .opacity)) }
                IconTool(icon: .learn, label: "Show it how: watch and learn") { controller.watchAndLearn() }
                IconTool(icon: .talk, label: "Talk", on: voice.state == .listening) { voice.toggle() }
                LiveButton().padding(.leading, 3).padding(.bottom, 1)
            }
        }
        .modifier(SlashList(controller: controller, place: .chat) { controller.send() })
        .composerBox(working: working)
        .padding(.top, 6).padding(.horizontal, 28).padding(.bottom, 18)
        .animation(Motion.snap, value: anything).animation(Motion.snap, value: session.isBusy)
        .onAppear { focused = true; front.refresh() }
        .onChange(of: controller.agentID) { _, _ in focused = true }
        .onChange(of: controller.wantsFocus) { _, _ in focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in front.refresh() }
    }

    private var anything: Bool { controller.about != nil || front.thing != nil && !front.leftOut || !controller.pendingAttachments.isEmpty || controller.asGoal }
}

/// A round button with a line icon in the message box.
struct IconTool: View {
    var icon: LineIcon.Name
    var label: String
    var on = false
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            LineIcon(icon).foregroundStyle(on ? .white : hover ? DS.ink : DS.ink2)
                .frame(width: 36, height: 36).background(Circle().fill(on ? DS.red : hover ? DS.well : .clear)).contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label).padding(.vertical, 1)
    }
}
