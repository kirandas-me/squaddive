import AppKit
import SwiftUI

/// A group chat: the user and several agents. Messages from everyone, and each member's live work underneath.
struct GroupChatView: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var room: GroupChat
    @ObservedObject var crew = Crew.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            memberStrip
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if !room.messages.contains(where: { $0.kind != .notice }) { emptyState }
                        ForEach(room.messages) { m in GroupMessageRow(message: m, room: room).id(m.id) }
                        ForEach(room.members.filter { room.liveSession($0.id)?.isBusy == true }) { a in
                            if let s = room.liveSession(a.id) { GroupLiveRow(session: s).id("live-\(a.id)") }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 32).padding(.vertical, 24)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: room.messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            GroupComposer(controller: controller, room: room)
        }
        .dropDestination(for: URL.self) { urls, _ in controller.attach(urls.filter(\.isFileURL)); return true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AvatarStack(members: room.members, size: 20)
            Text(room.title).text(.bodyMedium).lineLimit(1)
            if let t = room.target { Chip(text: t.label, symbol: t.symbol).help(t.context) }
            if room.busy { Chip(text: "Working", dot: DS.accent, pulse: true) }
            Spacer()
            let cost = room.members.compactMap { room.liveSession($0.id)?.costUSD }.reduce(0, +)
            if cost > 0 { Text(String(format: "$%.3f", cost)).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink3) }
            if room.busy {
                Button { GroupChats.shared.stop(room) } label: { Label("Stop all", systemImage: "stop.fill") }
                    .buttonStyle(.pill(.secondary, small: true))
            }
            if !controller.canvasVisible { CanvasToggle(controller: controller, conversationIDs: Array(room.conversations.values)) }
        }
        .padding(.horizontal, 18).frame(height: 44).padding(.top, 8)
    }

    private var memberStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(room.members) { a in
                    if let s = room.liveSession(a.id) { MemberChip(agent: a, room: room, session: s) }
                    else { MemberChipIdle(agent: a, lead: a.id == room.leadID) }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 10)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            AvatarStack(members: room.members, size: 36)
            Text("Group chat with \(GroupChats.list(room.members.map(\.name)))").text(.title)
            Text("Say what the group should do. Start with a name (\"\(room.members.first?.name ?? "Maya"), …\") or @mention someone to address only them; \(room.name(room.leadID)) leads.")
                .font(.system(size: 12.5)).foregroundStyle(DS.ink2).multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity).padding(.top, 60)
    }
}

private struct MemberChipIdle: View {
    let agent: AgentProfile
    var lead: Bool
    var body: some View {
        HStack(spacing: 6) {
            AgentAvatar(agent: agent, size: 18)
            Text(agent.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink)
            if lead { Text("lead").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.ink3) }
            Text("idle").font(.system(size: 11)).foregroundStyle(DS.ink3)
        }
        .padding(.leading, 4).padding(.trailing, 10).frame(height: 26)
        .background(Capsule(style: .continuous).fill(DS.board))
    }
}

private struct MemberChip: View {
    let agent: AgentProfile
    @ObservedObject var room: GroupChat
    @ObservedObject var session: AgentSession

    var body: some View {
        let status = room.status(agent.id)
        HStack(spacing: 6) {
            AgentAvatar(agent: agent, phase: session.phase, size: 18)
            Text(agent.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink)
            if agent.id == room.leadID { Text("lead").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.ink3) }
            Text(status).font(.system(size: 11)).foregroundStyle(session.phase == .awaitingApproval ? DS.amber : DS.ink2).lineLimit(1)
                .frame(maxWidth: 260, alignment: .leading)
            if session.isBusy {
                Button { session.cancel() } label: { Image(systemName: "stop.fill").font(.system(size: 8)) }
                    .buttonStyle(.plain).foregroundStyle(DS.ink2).help("Stop \(agent.name)")
            }
        }
        .padding(.leading, 4).padding(.trailing, 10).frame(height: 26)
        .background(Capsule(style: .continuous).fill(session.isBusy ? DS.tile : DS.board))
        .overlay(Capsule(style: .continuous).strokeBorder(session.phase == .awaitingApproval ? DS.amber.opacity(0.6) : session.isBusy ? DS.lineStrong : .clear, lineWidth: 1))
    }
}

/// A member's run in progress, shown under the messages (steps, approvals), like the live turn in a normal chat.
private struct GroupLiveRow: View {
    @ObservedObject var session: AgentSession
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 22)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.agent.name).text(.label, DS.ink)
                LiveTurnView(session: session)
            }
        }
    }
}

struct GroupMessageRow: View {
    let message: GroupMessage
    @ObservedObject var room: GroupChat

    var body: some View {
        switch message.kind {
        case .notice:
            HStack(spacing: 10) {
                Hairline()
                Text(message.text).text(.caption, DS.ink3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Hairline()
            }
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.attachments.isEmpty { AttachmentChips(paths: message.attachments) }
                    MarkdownView(text: message.text, fontSize: 14, fill: false)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous).fill(DS.board))
                }
            }
        case .post, .reply:
            let agent = Crew.shared.agents.first { $0.id == message.from }
            HStack(alignment: .top, spacing: 10) {
                if let agent { AgentAvatar(agent: agent, size: 22) } else { Circle().fill(DS.board).frame(width: 22, height: 22) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(room.name(message.from)).text(.label, DS.ink)
                        if message.kind == .post {
                            Text("to the group").font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.ink3)
                        }
                        Text(message.at.formatted(date: .omitted, time: .shortened)).font(.system(size: 10.5)).foregroundStyle(DS.ink3)
                    }
                    MarkdownView(text: message.text, fontSize: message.kind == .post ? 13 : 14)
                    let files = PathFinder.paths(in: message.text)
                    if !files.isEmpty { AttachmentChips(paths: files) }
                }
            }
            .padding(message.kind == .post ? 12 : 0)
            .background(RoundedRectangle(cornerRadius: DS.rTile + 2, style: .continuous).fill(message.kind == .post ? DS.board : .clear))
        }
    }
}

private struct GroupComposer: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var room: GroupChat
    @ObservedObject var voice = VoiceEngine.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !controller.pendingAttachments.isEmpty { AttachmentChips(paths: controller.pendingAttachments) }
            TextField("Message the group · start with a name or @mention to address one of them", text: $controller.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...10)
                .focused($focused)
                .onSubmit { controller.send() }
            HStack(spacing: 6) {
                Button { pickFiles() } label: { Image(systemName: "plus") }.buttonStyle(.icon(28)).help("Attach files")
                ForEach(room.members) { a in
                    Button { controller.draft = "@\(a.name) " + controller.draft; focused = true } label: {
                        HStack(spacing: 4) { AgentAvatar(agent: a, size: 14); Text(a.name) }
                    }
                    .buttonStyle(.pill(.quiet, small: true)).help("Address \(a.name) only")
                }
                Spacer()
                Button { voice.toggle() } label: { Image(systemName: voice.state == .listening ? "waveform" : "mic") }
                    .buttonStyle(.icon(28, active: voice.state == .listening)).help("Talk (or hold Right ⌥)")
                if room.busy {
                    Button { GroupChats.shared.stop(room) } label: { SendDisc(symbol: "stop.fill", enabled: true) }.buttonStyle(.plain)
                        .help("Stop everyone")
                }
                let empty = controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty
                Button { controller.send() } label: { SendDisc(symbol: "arrow.up", enabled: !empty) }
                    .buttonStyle(.plain)
                    .disabled(controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(room.busy ? "Send — working members get it after their current step" : "Send")
            }
        }
        .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 9)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(DS.tile)
            .shadow(color: .black.opacity(focused ? 0.08 : 0.05), radius: focused ? 18 : 10, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(focused ? DS.lineStrong : DS.line, lineWidth: 1))
        .animation(Motion.snap, value: focused)
        .padding(.horizontal, 24).padding(.bottom, 18).padding(.top, 6)
        .frame(maxWidth: 840)
        .onAppear { focused = true }
    }

    private func pickFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        if p.runModal() == .OK { controller.attach(p.urls) }
    }
}

/// A group in the sidebar.
struct GroupRow: View {
    @ObservedObject var room: GroupChat
    @ObservedObject var controller: ChatWindowController
    @State private var hover = false
    @State private var renaming = false
    @State private var newTitle = ""

    var body: some View {
        let active = controller.route == .chat && controller.groupID == room.id
        VStack(alignment: .leading, spacing: 2) {
            if renaming {
                TextField("Title", text: $newTitle, onCommit: { GroupChats.shared.rename(room, to: newTitle); renaming = false })
                    .textFieldStyle(.plain).font(.system(size: 12.5, weight: .medium))
            } else {
                HStack(spacing: 6) {
                    HStack(spacing: -4) { ForEach(room.members) { a in AgentAvatar(agent: a, size: 14).overlay(Circle().strokeBorder(DS.rail, lineWidth: 1.5)) } }
                    Text(room.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(active ? DS.ink : DS.ink.opacity(0.85)).lineLimit(1)
                    Spacer(minLength: 0)
                    if room.busy { StatusDot(color: DS.accent, pulse: true, size: 6) }
                }
            }
            Text(preview).font(.system(size: 11)).foregroundStyle(DS.ink3).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.tile)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
            } else if hover { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.ink.opacity(0.045)) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { controller.showGroup(room.id) }
        .contextMenu {
            Button("Rename") { newTitle = room.title; renaming = true }
            if room.busy { Button("Stop Everyone") { GroupChats.shared.stop(room) } }
            Button("Delete", role: .destructive) {
                if controller.groupID == room.id { controller.groupID = nil }
                GroupChats.shared.delete(room)
            }
        }
    }

    private var preview: String {
        guard let m = room.messages.last(where: { $0.kind != .notice }) else { return GroupChats.list(room.members.map(\.name)) }
        return "\(room.name(m.from)): \(m.text.replacingOccurrences(of: "\n", with: " "))"
    }
}
