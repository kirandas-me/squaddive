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
            Divider().opacity(0.5)
            memberStrip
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
                    .padding(.horizontal, 28).padding(.vertical, 20)
                    .frame(maxWidth: 820)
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
            Text(room.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            if let t = room.target {
                HStack(spacing: 4) {
                    Image(systemName: t.symbol).font(.system(size: 9.5, weight: .semibold))
                    Text(t.label).font(.system(size: 11)).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .help(t.context)
            }
            Spacer()
            let cost = room.members.compactMap { room.liveSession($0.id)?.costUSD }.reduce(0, +)
            if cost > 0 { Text(String(format: "$%.3f", cost)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary) }
            if room.busy {
                Button { GroupChats.shared.stop(room) } label: { Label("Stop all", systemImage: "stop.fill").font(.system(size: 11.5)) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            ChatFilesButton(controller: controller, conversationIDs: Array(room.conversations.values))
            Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.canvasVisible.toggle() } } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.borderless).help("Canvas")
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
            .padding(.horizontal, 24).padding(.vertical, 8)
        }
        .background(Color.white.opacity(0.02))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            AvatarStack(members: room.members, size: 36)
            Text("Group chat with \(GroupChats.list(room.members.map(\.name)))").font(.system(size: 17, weight: .semibold))
            Text("Say what the group should do. Start with a name (\"\(room.members.first?.name ?? "Maya"), …\") or @mention someone to address only them; \(room.name(room.leadID)) leads.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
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
            Text(agent.name).font(.system(size: 11.5, weight: .semibold))
            if lead { Text("lead").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(agent.tint) }
            Text("idle").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.05)))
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
            Text(agent.name).font(.system(size: 11.5, weight: .semibold))
            if agent.id == room.leadID { Text("lead").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(agent.tint) }
            Text(status).font(.system(size: 11)).foregroundStyle(session.phase == .awaitingApproval ? Palette.amber : .secondary).lineLimit(1)
                .frame(maxWidth: 260, alignment: .leading)
            if session.isBusy {
                Button { session.cancel() } label: { Image(systemName: "stop.fill").font(.system(size: 8)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Stop \(agent.name)")
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Capsule().fill(session.isBusy ? agent.tint.opacity(0.12) : Color.white.opacity(0.05)))
        .overlay(Capsule().strokeBorder(session.phase == .awaitingApproval ? Palette.amber.opacity(0.7) : agent.tint.opacity(session.isBusy ? 0.4 : 0), lineWidth: 0.8))
    }
}

/// A member's run in progress, shown under the messages (steps, approvals), like the live turn in a normal chat.
private struct GroupLiveRow: View {
    @ObservedObject var session: AgentSession
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 22)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.agent.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(session.agent.tint)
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
            Text(message.text).font(.system(size: 11)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.attachments.isEmpty { AttachmentChips(paths: message.attachments) }
                    MarkdownView(text: message.text, fontSize: 14, fill: false)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.09)))
                }
            }
        case .post, .reply:
            let agent = Crew.shared.agents.first { $0.id == message.from }
            HStack(alignment: .top, spacing: 10) {
                if let agent { AgentAvatar(agent: agent, size: 22) } else { Circle().fill(.gray).frame(width: 22, height: 22) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(room.name(message.from)).font(.system(size: 12, weight: .semibold)).foregroundStyle(agent?.tint ?? .secondary)
                        if message.kind == .post {
                            Text("to the group").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                        }
                        Text(message.at.formatted(date: .omitted, time: .shortened)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    MarkdownView(text: message.text, fontSize: message.kind == .post ? 13 : 14)
                    let files = PathFinder.paths(in: message.text)
                    if !files.isEmpty { AttachmentChips(paths: files) }
                }
            }
            .padding(message.kind == .post ? 10 : 0)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(message.kind == .post ? Color.white.opacity(0.035) : .clear))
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
            HStack(spacing: 12) {
                Button { pickFiles() } label: { Image(systemName: "paperclip") }.buttonStyle(.borderless).help("Attach files")
                ForEach(room.members) { a in
                    Button { controller.draft = "@\(a.name) " + controller.draft; focused = true } label: {
                        Text("@\(a.name)").font(.system(size: 11)).foregroundStyle(a.tint)
                    }
                    .buttonStyle(.borderless).help("Address \(a.name) only")
                }
                Spacer()
                Button { voice.toggle() } label: { Image(systemName: voice.state == .listening ? "waveform" : "mic") }
                    .buttonStyle(.borderless).foregroundStyle(voice.state == .listening ? Palette.accent : .secondary).help("Talk (or hold Right ⌥)")
                if room.busy {
                    Button { GroupChats.shared.stop(room) } label: { Image(systemName: "stop.fill") }.buttonStyle(.bordered).controlSize(.small)
                        .help("Stop everyone")
                }
                Button { controller.send() } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(room.busy ? "Send — working members get it after their current step" : "Send")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.2 : 0.1), lineWidth: 0.8))
        .padding(.horizontal, 24).padding(.bottom, 18).padding(.top, 6)
        .frame(maxWidth: 860)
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
                    .textFieldStyle(.roundedBorder).font(.system(size: 12.5))
            } else {
                HStack(spacing: 6) {
                    HStack(spacing: -3) { ForEach(room.members) { a in Circle().fill(a.tint).frame(width: 7, height: 7) } }
                    Text(room.title).font(.system(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 0)
                    if room.busy { ProgressView().controlSize(.mini) }
                }
            }
            Text(preview).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.white.opacity(0.1) : hover ? Color.white.opacity(0.04) : .clear))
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
