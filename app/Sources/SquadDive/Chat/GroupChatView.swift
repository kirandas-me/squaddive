import AppKit
import SwiftUI

/// A group chat: the user and several agents in one conversation, and who is on what beside it.
struct GroupChatView: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var room: GroupChat
    @ObservedObject var crew = Crew.shared
    /// Members whose steps the user opened.
    @State private var opened: Set<String> = []
    @State private var atEnd = true
    @State private var width: CGFloat = 0

    private var said: [GroupMessage] { Array(room.messages.drop { $0.kind == .notice }) }
    /// Who's on what stands beside the talk while there is room for both. Without it, the talk shows who is working.
    private var hasParts: Bool { width >= Self.roomy && room.parts.contains { room.memberIDs.contains($0.agentID) } }
    private static let roomy: CGFloat = 740

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                conversation
                GroupComposer(controller: controller, room: room)
            }
            .overlay(alignment: .top) { GroupPill(controller: controller, room: room).padding(.top, 12) }
            .padding(.trailing, hasParts ? 276 : 0)
            if hasParts {
                GroupParts(room: room, opened: $opened)
                    .frame(width: 268).padding(14)
                    .transition(.pop(.trailing))
            }
        }
        .animation(Motion.slide, value: hasParts)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
        .dropDestination(for: URL.self) { urls, _ in controller.take(urls) }
    }

    @ViewBuilder private var conversation: some View {
        if said.isEmpty && !room.busy {
            empty.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { g in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            let all = said
                            ForEach(Array(all.enumerated()), id: \.element.id) { i, m in
                                let follows = i > 0 && m.kind != .user && m.kind != .notice && all[i - 1].from == m.from && all[i - 1].kind != .notice && all[i - 1].to == m.to
                                GroupMessageRow(message: m, room: room, follows: follows) { address(m.from) }
                                    .padding(.top, follows ? -8 : 0).transition(.riseUp)
                            }
                            ForEach(room.members) { a in
                                if let s = room.liveSession(a.id) {
                                    GroupLiveRow(session: s, room: room, listed: hasParts, open: opened.contains(a.id)) { toggle(a.id) }
                                }
                            }
                        }
                        .frame(maxWidth: 716)
                        .animation(Motion.row, value: room.messages.count)
                        .padding(.top, 66).padding(.horizontal, 28).padding(.bottom, 10)
                        .frame(maxWidth: .infinity, minHeight: g.size.height, alignment: .bottom)
                        .id("all")
                        .watchesEnd($atEnd, of: g.size.height)
                    }
                    .coordinateSpace(name: EndWatch.space)
                    .scrollIndicators(.never)
                    .defaultScrollAnchor(.bottom)
                    .overlay(alignment: .bottom) { ZStack { if !atEnd { ToEnd { atEnd = true; withAnimation(Motion.soft) { proxy.scrollTo("all", anchor: .bottom) } } } }.animation(Motion.snap, value: atEnd) }
                    .onChange(of: room.messages.count) { _, _ in
                        if room.messages.last?.from == "you" { atEnd = true }
                        if controller.isFront { controller.saw(room.id) }
                        if atEnd { withAnimation(Motion.allowed ? Motion.soft : nil) { proxy.scrollTo("all", anchor: .bottom) } }
                    }
                }
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 26 / max(80, g.size.height)),
                                             .init(color: .black, location: 74 / max(80, g.size.height)), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 18) {
            HStack(spacing: -14) {
                ForEach(Array(room.members.enumerated()), id: \.element.id) { i, a in
                    Button { address(a.id) } label: { LargeFace(agent: a, size: 72) }.buttonStyle(.plain)
                        .help("Talk to \(a.name)").risesIn(Motion.stagger(i))
                }
            }
            Text("\(GroupChats.list(room.members.map(\.name))) are here. What’s the job?")
                .font(.system(size: 23, weight: .medium)).tracking(-0.6).lineSpacing(1)
            Text("Say everything at once. Each thing goes to one of them, and they sort out the rest together.")
                .font(.system(size: 13.5)).foregroundStyle(DS.ink2).lineSpacing(3)
            if let t = room.target { Chip(text: t.label, symbol: t.symbol).help(t.context) }
        }
        .multilineTextAlignment(.center).foregroundStyle(DS.ink)
        .frame(maxWidth: 440).padding(.bottom, 20).padding(.top, 40)
    }

    private func toggle(_ id: String) { withAnimation(Motion.row) { if opened.remove(id) == nil { opened.insert(id) } } }

    /// Starts a message to one of them.
    private func address(_ id: String) {
        let call = "@\(room.name(id)) "
        if !controller.draft.hasPrefix(call) { controller.draft = call + controller.draft }
    }
}

/// An agent's letter at a size where `AgentAvatar` would show the orb.
private struct LargeFace: View {
    let agent: AgentProfile
    var size: CGFloat
    var body: some View {
        if agent.avatar.map(FileManager.default.fileExists(atPath:)) == true { AgentAvatar(agent: agent, size: size) } else { AgentMonogram(agent: agent, size: size) }
    }
}

// MARK: Name

/// Who the group is, floating over the conversation. A click offers what can be done with the group itself.
private struct GroupPill: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var room: GroupChat
    @State private var naming = false
    @State private var title = ""
    @FocusState private var typing: Bool

    var body: some View {
        let faces = FaceCluster(members: room.members).scaleEffect(0.72).frame(width: 32, height: 30)
        Group {
            if naming {
                HStack(spacing: 9) {
                    faces
                    TextField("Name", text: $title).textFieldStyle(.plain).frame(width: 170).focused($typing)
                        .onSubmit(rename).onExitCommand { naming = false }.onChange(of: typing) { _, on in if !on { rename() } }
                }
                .modifier(PillShape())
            } else {
                Menu {
                    if let t = room.target { Section { Label(t.label, systemImage: t.symbol) } }
                    Button("Rename…") { title = room.title; naming = true; typing = true }
                    Button(controller.canvasVisible ? "Hide Files" : "Show Files") { withAnimation(Motion.soft) { controller.canvasVisible.toggle() } }
                    if room.busy { Button("Stop Everyone") { GroupChats.shared.stop(room) } }
                    let cost = room.members.compactMap { room.liveSession($0.id)?.costUSD }.reduce(0, +)
                    if cost > 0 { Section { Text(String(format: "Used $%.2f since it was opened", cost)) } }
                } label: {
                    HStack(spacing: 9) { faces; Text(room.title).lineLimit(1).frame(maxWidth: 260).fixedSize() }
                        .modifier(PillShape())
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                .help("\(room.name(room.leadID)) leads")
            }
        }
        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(DS.ink)
    }

    private func rename() {
        guard naming else { return }
        naming = false
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { GroupChats.shared.rename(room, to: t) }
    }

    private struct PillShape: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(.leading, 8).padding(.trailing, 13).frame(height: 38).glass(Capsule(style: .continuous)).contentShape(Capsule())
        }
    }
}

// MARK: Messages

/// A member at work. The dots show while it writes; a question it has for the user, or steps the user opened, show in full.
private struct GroupLiveRow: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var room: GroupChat
    /// Who's on what is in view.
    var listed: Bool
    var open: Bool
    var toggle: () -> Void

    var body: some View {
        let asks = session.approval != nil || !session.offers.isEmpty
        // Its part already says it is working, so the conversation only shows it when there is something to see.
        let listed = listed && room.parts.contains { $0.agentID == session.agent.id && $0.state == .going }
        if session.isBusy, asks || open || !session.liveText.isEmpty || !listed {
            HStack(alignment: .top, spacing: 12) {
                AgentAvatar(agent: session.agent, phase: session.phase, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Button(action: toggle) { Text(session.agent.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink) }
                            .buttonStyle(.plain).help(open ? "Hide the steps" : "Show the steps")
                        if open {
                            Button("Stop") { session.cancel() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(DS.ink2)
                                .accessibilityLabel("Stop \(session.agent.name)")
                        }
                    }
                    if asks || open { LiveTurnView(session: session) } else { TypingDots() }
                }
                .padding(.top, 3)
                Spacer(minLength: 0)
            }
            .transition(.riseUp)
        }
    }
}

struct GroupMessageRow: View {
    let message: GroupMessage
    @ObservedObject var room: GroupChat
    /// Continues the message above it from the same agent, so the face and name aren't repeated.
    var follows = false
    /// Starts an answer to whoever said it.
    var address: () -> Void = {}

    var body: some View {
        switch message.kind {
        case .notice:
            Text(message.text).font(.system(size: 12)).foregroundStyle(DS.ink2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty { GroupFiles(paths: message.attachments) }
                bubble
            }
            .frame(maxWidth: 530, alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
        case .post, .reply:
            HStack(alignment: .top, spacing: 12) {
                Button(action: address) { face }.buttonStyle(.plain).disabled(agent == nil).help("Answer \(room.name(message.from))")
                    .opacity(follows ? 0 : 1).frame(height: follows ? 1 : 30, alignment: .top)
                VStack(alignment: .leading, spacing: 0) {
                    if !follows {
                        HStack(spacing: 5) {
                            Text(room.name(message.from)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink)
                            if let to = message.to, !to.isEmpty { Text("to \(GroupChats.list(to.map(room.name)))").font(.system(size: 12.5)).foregroundStyle(DS.ink2) }
                        }
                        .leaded(12.5)
                        .help(message.at.formatted(date: .abbreviated, time: .shortened))
                    }
                    if !message.text.isEmpty { MarkdownView(text: message.text, fontSize: 13.5, leading: Leading.spare(13.5)).padding(.vertical, Leading.spare(13.5) / 2) }
                    let files = message.attachments + PathFinder.paths(in: message.text).filter { !message.attachments.contains($0) }
                    if !files.isEmpty { GroupFiles(paths: files).padding(.top, 9) }
                    if let offers = message.offers, !offers.isEmpty { GroupOffers(offers: offers, room: room, from: message.from).padding(.top, 9) }
                }
                .padding(.top, follows ? 0 : 3)
                Spacer(minLength: 0)
            }
        }
    }

    private var agent: AgentProfile? { Crew.shared.agents.first { $0.id == message.from } }

    @ViewBuilder private var face: some View {
        if let agent { AgentAvatar(agent: agent, size: 30) } else { Circle().fill(DS.board).frame(width: 30, height: 30) }
    }

    @ViewBuilder private var bubble: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 5, topTrailingRadius: 18, style: .continuous)
        if let shares = message.shares, shares.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(shares.enumerated()), id: \.offset) { _, s in
                    HStack(spacing: 10) {
                        if let a = Crew.shared.agents.first(where: { $0.id == s.agentID }) { AgentAvatar(agent: a, size: 22) } else { Circle().fill(DS.well).frame(width: 22, height: 22) }
                        Text(s.text).font(.system(size: 13.5)).leaded(13.5).foregroundStyle(DS.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(room.name(s.agentID)): \(s.text)")
                }
            }
            .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 12).background(shape.fill(DS.board))
        } else {
            MarkdownView(text: message.text, fontSize: 13.5, fill: false, leading: Leading.spare(13.5)).padding(.horizontal, 15).padding(.vertical, 9 + Leading.spare(13.5) / 2).background(shape.fill(DS.board))
        }
    }
}

/// What a member offered under its reply. A choice goes to its seat in the group, which is opened again after a restart.
private struct GroupOffers: View {
    let offers: [Offer]
    let room: GroupChat
    let from: String
    @State private var session: AgentSession?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) { ForEach(offers) { OfferCard(offer: $0, session: session).disabled(session == nil) } }
            .task { session = GroupChats.shared.session(room, from) }
    }
}

/// Files in a message. A click opens one beside the chat.
private struct GroupFiles: View {
    var paths: [String]
    var remove: ((String) -> Void)?
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(paths, id: \.self) { p in
                HStack(spacing: 7) {
                    OpenFile(path: p) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 16, height: 16)
                        Text((p as NSString).lastPathComponent).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1).truncationMode(.middle).frame(maxWidth: 240).fixedSize()
                    }
                    if let remove {
                        Button { remove(p) } label: { LineIcon(.close, size: 11).foregroundStyle(DS.ink2).iconHitArea(18) }.buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \((p as NSString).lastPathComponent)")
                    }
                }
                .padding(.leading, 11).padding(.trailing, remove == nil ? 13 : 7).frame(height: 30)
                .background(Capsule().fill(DS.tile).shadow(color: .black.opacity(0.04), radius: 1, y: 1))
                .overlay(Capsule().strokeBorder(DS.lineStrong, lineWidth: 0.5))
            }
        }
    }
}

// MARK: Who's on what

private struct GroupParts: View {
    @ObservedObject var room: GroupChat
    @Binding var opened: Set<String>
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who’s on what").font(.system(size: 12.5, weight: .semibold)).leaded(12.5).foregroundStyle(DS.ink).padding(.horizontal, 11)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(room.parts) { p in
                        if let a = room.members.first(where: { $0.id == p.agentID }) {
                            Group {
                                if let s = room.liveSession(a.id) { LivePart(session: s, room: room, part: p) } else { PartTile(room: room, part: p, agent: a, phase: .idle, begun: false) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(Motion.row) { if opened.remove(a.id) == nil, p.state == .going { opened.insert(a.id) } } }
                            .accessibilityAddTraits(p.state == .going ? .isButton : [])
                            .transition(.riseUp)
                        }
                    }
                }
                .background(GeometryReader { g in Color.clear.preference(key: PartsHeight.self, value: g.size.height) })
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: height > 0 ? height : nil)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .padding(.top, 14).padding(.horizontal, 5).padding(.bottom, 5)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(DS.board))
        .onPreferenceChange(PartsHeight.self) { height = $0 }
        .animation(Motion.row, value: room.parts)
        .accessibilityElement(children: .contain).accessibilityLabel("Who’s on what")
    }
}

private struct PartsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct LivePart: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var room: GroupChat
    var part: GroupPart
    var body: some View {
        PartTile(room: room, part: part, agent: session.agent, phase: session.phase, begun: !session.steps.isEmpty || !session.liveText.isEmpty)
    }
}

private struct PartTile: View {
    @ObservedObject var room: GroupChat
    var part: GroupPart
    var agent: AgentProfile
    var phase: AgentSession.Phase
    var begun: Bool
    @Environment(\.displayScale) private var scale

    var body: some View {
        let going = part.state == .going, waits = going && room.waitingFor[agent.id] != nil
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        HStack(spacing: 11) {
            AgentAvatar(agent: agent, phase: going && !waits ? phase : .idle, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(part.title).font(.system(size: 13, weight: .medium)).leaded(13).foregroundStyle(DS.ink).lineLimit(1)
                Text(room.line(for: part, phase: phase, begun: begun)).font(.system(size: 12)).leaded(12).foregroundStyle(DS.ink2).lineLimit(1).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch part.state {
                case .done: DoneMark().transition(.scale(scale: 0.4).combined(with: .opacity))
                case .stopped: LineIcon(.close, size: 14).foregroundStyle(DS.ink3).frame(width: 20, height: 20)
                case .going where waits: WaitMark().frame(width: 20, height: 20)
                case .going: JobRing(tint: agent.face)
                }
            }
            .animation(Motion.bump, value: part.state)
        }
        .padding(.leading, 10).padding(.trailing, 13).padding(.vertical, 11)
        .background(shape.fill(DS.tile)).overlay(shape.strokeBorder(DS.line, lineWidth: max(0.5, 1 / scale)))
        .help(part.text)
        .accessibilityElement(children: .combine).accessibilityLabel("\(agent.name): \(part.title), \(room.line(for: part, phase: phase, begun: begun))")
    }
}

// MARK: Composer

/// Where the group is spoken to. Several sentences become several parts, each with the member who gets it.
private struct GroupComposer: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var room: GroupChat
    @ObservedObject var voice = VoiceEngine.shared
    @State private var moved: [Int: Int] = [:]
    @Environment(\.displayScale) private var scale
    @FocusState private var focused: Bool

    /// More sentences than this read as one long message, which everyone gets whole.
    private static let most = 8
    private var parts: [WorkSplit.Part] {
        guard CommandRouter.slash(in: controller.draft, group: true) == nil else { return [] }
        let all = WorkSplit.parts(controller.draft, among: room.members, moved: moved)
        return (2...Self.most).contains(all.count) ? all : []
    }

    var body: some View {
        let split = parts
        VStack(spacing: 0) {
            if !split.isEmpty {
                VStack(spacing: 0) {
                    ForEach(split) { p in
                        PartRow(agent: room.members[p.member], text: p.text) { withAnimation(Motion.snap) { moved[p.id] = (p.member + 1) % room.members.count }; focused = true }
                    }
                }
                .padding(.bottom, 5)
                .overlay(alignment: .bottom) { Rectangle().fill(DS.line).frame(height: max(0.5, 1 / scale)) }
                .padding(.bottom, 4)
            }
            if !controller.pendingAttachments.isEmpty {
                GroupFiles(paths: controller.pendingAttachments) { p in controller.pendingAttachments.removeAll { $0 == p } }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5).padding(.top, 3).padding(.bottom, 7)
            }
            HStack(alignment: .bottom, spacing: 3) {
                ComposerIcon(icon: .plus, label: "Add files", action: pickFiles)
                TextField("Give them things to do", text: $controller.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13.5)).lineLimit(1...8).focused($focused)
                    .padding(.horizontal, 6).padding(.vertical, 9).onSubmit(send)
                if room.busy { RoundButton(symbol: "stop.fill", label: "Stop everyone", size: 36) { GroupChats.shared.stop(room) }.transition(.scale(scale: 0.6).combined(with: .opacity)) }
                ComposerIcon(icon: .talk, label: "Talk", on: voice.state != .idle) { voice.toggle() }
                LiveButton()
            }
            .frame(minHeight: 38)
        }
        .animation(Motion.row, value: split.count).animation(Motion.snap, value: room.busy)
        .modifier(SlashList(controller: controller, place: .group, send: send))
        .composerBox()
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .padding(.top, 6).padding(.horizontal, 28).padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .onChange(of: controller.draft) { _, t in if t.isEmpty { moved = [:] } }
        .onAppear { focused = true }
        .onChange(of: controller.wantsFocus) { _, _ in focused = true }
    }

    private func send() {
        if controller.sendCommand() { focused = true; return }
        let split = parts, text = controller.draft.trimmingCharacters(in: .whitespacesAndNewlines), files = controller.pendingAttachments
        guard !text.isEmpty || !files.isEmpty else { return }
        controller.draft = ""; controller.pendingAttachments = []; moved = [:]
        GroupChats.shared.post(text, to: room, attachments: files, shares: split.map { GroupShare(agentID: room.members[$0.member].id, text: $0.text) })
        focused = true
    }

    private func pickFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        if p.runModal() == .OK { controller.attach(p.urls) }
    }
}
