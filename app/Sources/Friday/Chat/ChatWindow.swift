import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The main window: every agent's conversations with full history, a composer, and the canvas.
@MainActor
final class ChatWindowController: ObservableObject {
    static let shared = ChatWindowController()
    @Published var agentID: String = "friday"
    @Published var canvasVisible = false
    @Published var draft = ""
    @Published var pendingAttachments: [String] = []
    @Published var route: MainRoute = .chat
    @Published var sidebarVisible = true
    /// The group chat shown instead of an agent's chat, if any.
    @Published var groupID: String?
    var group: GroupChat? { groupID.flatMap { GroupChats.shared.room($0) } }
    let settingsModel = SettingsModel()
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible ?? false }
    var windowNumber: Int? { window?.windowNumber }

    /// Switches the main window to a section (opening the window if needed).
    func go(_ r: MainRoute, settingsTab: SettingsTab? = nil) {
        if let t = settingsTab { settingsModel.tab = t == .crew ? .general : t }
        withAnimation(.easeOut(duration: 0.15)) { route = settingsTab == .crew ? .agents : settingsTab == .extensions ? .extensions : r }
        show()
    }

    var frame: NSRect? { window?.frame }
    var isKey: Bool { window?.isKeyWindow ?? false }
    var agent: AgentProfile { Crew.shared.agents.first { $0.id == agentID } ?? Crew.shared.chief }
    var session: AgentSession { Crew.shared.session(for: agent) }

    init() {
        CanvasModel.shared.onShow = { [weak self] reveal in
            guard let self else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.canvasVisible = true }
            // The canvas lives beside the chat: switch there and bring the window forward so the result is in
            // front of the user — unless background mode is on or this came from a background run.
            guard reveal else { return }
            // The Files page has its own canvas beside the list; everywhere else the canvas lives beside the chat.
            if self.route != .chat && self.route != .files { withAnimation(.easeOut(duration: 0.15)) { self.route = .chat } }
            self.show()
        }
    }

    /// Opens one of an agent's saved chats (from Files, for example).
    func openChat(agentID: String, conversation: String?) {
        guard let a = Crew.shared.agents.first(where: { $0.id == agentID }) else { return }
        withAnimation(.easeOut(duration: 0.15)) { route = .chat }
        show(agent: a, conversation: conversation)
    }

    func showGroup(_ id: String) {
        groupID = id
        withAnimation(.easeOut(duration: 0.15)) { route = .chat }
        show()
    }

    func show(agent: AgentProfile? = nil, conversation: String? = nil) {
        if let agent { agentID = agent.id; groupID = nil }
        if let conversation { session.open(conversation) }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 480)
            w.title = Brand.appName
            // Clear so the sidebar's glass shows the desktop; the content area paints its own page colour.
            w.isOpaque = false
            w.backgroundColor = .clear
            let host = NSHostingView(rootView: ChatRootView(controller: self))
            host.sizingOptions = []
            w.contentView = host
            if let vf = NSScreen.main?.visibleFrame {
                let s = NSSize(width: min(1280, vf.width - 40), height: min(820, vf.height - 40))
                w.setFrame(NSRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height), display: false)
            }
            w.setFrameAutosaveName("FridayChatWindow")
            w.delegate = MainMenu.shared
            MainMenu.shared.controller = self
            window = w
            ConversationStore.shared.reloadIndex()
        }
        bringToFront()
    }

    /// Reliably brings the window in front of other apps, onto the current Space. Called from non-activating panels
    /// (the crew dock), hotkeys and agents — cases where a plain `makeKeyAndOrderFront` leaves it behind.
    func bringToFront() {
        guard let w = window else { return }
        MainMenu.shared.activate()
        w.collectionBehavior.insert(.moveToActiveSpace)
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.orderFrontRegardless()
        w.makeKeyAndOrderFront(nil)
        Self.activateApp()
        // Activation can be refused in the same turn the activation policy flips to .regular; retry next turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if !NSApp.isActive { Self.activateApp() }
            w.makeKeyAndOrderFront(nil)
            guard !NSApp.isActive else { return }
            // macOS can refuse activation (cooperative activation). Still put the window on top of
            // everything: lift it for a moment, then drop back to normal level once it is in front.
            w.level = .floating
            w.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                w.level = .normal
                w.orderFrontRegardless()
                if !NSApp.isActive { Self.activateApp() }
            }
        }
    }

    static func activateApp() {
        if #available(macOS 14.0, *) { NSApp.activate() }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func close() { window?.orderOut(nil) }

    func send(asGoal: Bool = false) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingAttachments.isEmpty else { return }
        let files = pendingAttachments
        draft = ""; pendingAttachments = []
        if let g = group { GroupChats.shared.post(text, to: g, attachments: files); return }
        // While the agent works, a message steers the current run (after the current step).
        if session.isBusy { session.steer(text.isEmpty ? "See the attached files." : text, attachments: files); return }
        session.run(text.isEmpty ? "Take a look at the attached file\(files.count == 1 ? "" : "s")." : text,
                    asGoal: asGoal, attachments: files, keepThread: true)
    }

    func newChat() { groupID = nil; guard !session.isBusy else { return }; session.startNewConversation(); session.steps = []; session.finalText = "" }

    func attach(_ urls: [URL]) { pendingAttachments += urls.map(\.path).filter { !pendingAttachments.contains($0) } }
}

struct ChatRootView: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var crew = Crew.shared

    var body: some View {
        HStack(spacing: 0) {
            if controller.sidebarVisible {
                ChatSidebar(controller: controller)
                    .frame(width: 250)
                    .transition(.move(edge: .leading))
                Divider()
            }
            Group {
                switch controller.route {
                case .chat:
                    HStack(spacing: 0) {
                        if let g = controller.group {
                            GroupChatView(controller: controller, room: g).id(g.id)
                                .frame(minWidth: 420, maxWidth: .infinity)
                        } else {
                            ConversationView(controller: controller, session: controller.session)
                                .frame(minWidth: 420, maxWidth: .infinity)
                        }
                        if controller.canvasVisible {
                            Divider()
                            CanvasView(conversationIDs: controller.group.map { Array($0.conversations.values) } ?? [controller.session.conversationID],
                                       controller: controller) { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.canvasVisible = false } }
                                .frame(minWidth: 360, idealWidth: 520, maxWidth: .infinity)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                case .files: FilesPage(controller: controller)
                case .tasks: TaskBoardView()
                case .memory: MemoryPage()
                case .agents: AgentsPage()
                case .extensions: ExtensionsPage()
                case .usage: UsagePage()
                case .audit: AuditPage()
                case .channels: ChannelsPage()
                case .vault: VaultPage()
                case .dashboard: DashboardPage()
                case .features: FeaturesPage()
                case .people: PeoplePage()
                case .settings: SettingsPage(model: controller.settingsModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.page.ignoresSafeArea())
            .overlay(alignment: .topLeading) {
                // With the sidebar hidden, keep a way back next to the window buttons.
                if !controller.sidebarVisible {
                    Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { controller.sidebarVisible = true } } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(.borderless).help("Show sidebar (⌃⌘S)")
                    .padding(.leading, 84).padding(.top, 14)
                }
            }
        }
    }
}

// MARK: Sidebar

struct ChatSidebar: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var store = ConversationStore.shared
    @ObservedObject var rooms = GroupChats.shared
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Spacer()
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { controller.sidebarVisible = false } } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.borderless).help("Hide sidebar (⌃⌘S)")
                Button { controller.go(.chat); controller.newChat() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.borderless).help("New chat (⌘N)")
            }
            .padding(.horizontal, 14).padding(.top, 12).frame(height: 40)

            VStack(spacing: 1) {
                SidebarNavItem(route: .dashboard, controller: controller)
                SidebarNavItem(route: .chat, controller: controller)
                SidebarNavItem(route: .files, controller: controller)
                SidebarNavItem(route: .tasks, badge: TaskBoard.shared.openCount, controller: controller)
                SidebarNavItem(route: .memory, controller: controller)
                SidebarNavItem(route: .people, controller: controller)
                SidebarNavItem(route: .agents, controller: controller)
                SidebarNavItem(route: .extensions, controller: controller)
                SidebarNavItem(route: .usage, controller: controller)
                SidebarNavItem(route: .audit, controller: controller)
                SidebarNavItem(route: .channels, badge: Gateway.shared.pending.count, controller: controller)
                SidebarNavItem(route: .vault, controller: controller)
                SidebarNavItem(route: .features, controller: controller)
            }
            .padding(.horizontal, 8).padding(.bottom, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Search all chats", text: $query).textFieldStyle(.plain).font(.system(size: 12.5))
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 12).padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !query.isEmpty {
                        SectionLabel("Results")
                        ForEach(store.search(query)) { m in ConversationRow(meta: m, controller: controller, showAgent: true) }
                    } else {
                        SectionLabel("Crew")
                        ForEach(crew.agents) { a in
                            let busy = crew.sessions.contains { $0.agent.id == a.id && $0.isBusy }
                            Button { controller.agentID = a.id; controller.groupID = nil; controller.go(.chat) } label: {
                                HStack(spacing: 8) {
                                    if a.avatar != nil { AgentAvatar(agent: a, size: 18) } else { Circle().fill(a.tint).frame(width: 8, height: 8) }
                                    Text(a.name).font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    let chats = store.list(a.id).count
                                    if busy { ProgressView().controlSize(.mini).help("\(a.name) is working") }
                                    if chats > 0 { Text("\(chats)").font(.system(size: 11)).foregroundStyle(.tertiary).help("\(chats) chat\(chats == 1 ? "" : "s")") }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(controller.agentID == a.id && controller.groupID == nil ? Color.primary.opacity(0.09) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Chat with \(a.name) — \(a.role)")
                        }
                        if !rooms.rooms.isEmpty {
                            SectionLabel("Groups")
                            ForEach(rooms.rooms.prefix(12)) { g in GroupRow(room: g, controller: controller) }
                        }
                        ForEach(groups, id: \.0) { g in
                            SectionLabel(g.0)
                            ForEach(g.1) { m in ConversationRow(meta: m, controller: controller, showAgent: false) }
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
            SidebarFooter(controller: controller)
        }
        .background(WindowGlass(material: .sidebar).ignoresSafeArea())
    }

    private var groups: [(String, [ConversationStore.Meta])] {
        let cal = Calendar.current
        let metas = store.list(controller.agentID)
        var today: [ConversationStore.Meta] = [], yesterday: [ConversationStore.Meta] = [], week: [ConversationStore.Meta] = [], older: [ConversationStore.Meta] = []
        for m in metas {
            if cal.isDateInToday(m.updated) { today.append(m) }
            else if cal.isDateInYesterday(m.updated) { yesterday.append(m) }
            else if m.updated > Date().addingTimeInterval(-7 * 86_400) { week.append(m) }
            else { older.append(m) }
        }
        return [("Today", today), ("Yesterday", yesterday), ("Previous 7 days", week), ("Older", older)].filter { !$0.1.isEmpty }
    }
}

struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
    }
}

struct ConversationRow: View {
    let meta: ConversationStore.Meta
    @ObservedObject var controller: ChatWindowController
    var showAgent: Bool
    @State private var hover = false
    @State private var renaming = false
    @State private var newTitle = ""

    var body: some View {
        let active = controller.route == .chat && controller.groupID == nil && controller.agentID == meta.agentID && controller.session.conversationID == meta.id
        VStack(alignment: .leading, spacing: 2) {
            if renaming {
                TextField("Title", text: $newTitle, onCommit: {
                    ConversationStore.shared.rename(meta.id, agentID: meta.agentID, to: newTitle)
                    if active { controller.session.title = newTitle }
                    renaming = false
                }).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
            } else {
                HStack(spacing: 5) {
                    if showAgent, let a = Crew.shared.agents.first(where: { $0.id == meta.agentID }) { Circle().fill(a.tint).frame(width: 6, height: 6) }
                    if !meta.origin.isEmpty { Image(systemName: meta.origin.hasPrefix("Task") ? "rectangle.3.group" : "arrow.triangle.branch").font(.system(size: 9)).foregroundStyle(.tertiary) }
                    Text(meta.title).font(.system(size: 12.5)).lineLimit(1)
                }
            }
            Text(meta.preview).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.primary.opacity(0.1) : hover ? Color.primary.opacity(0.04) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            controller.agentID = meta.agentID
            controller.groupID = nil
            controller.session.open(meta.id)
            controller.go(.chat)
        }
        .contextMenu {
            Button("Rename") { newTitle = meta.title; renaming = true }
            Button("Delete", role: .destructive) { ConversationStore.shared.delete(meta.id, agentID: meta.agentID) }
        }
    }
}

// MARK: Conversation

struct ConversationView: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var session: AgentSession
    @ObservedObject var voice = VoiceEngine.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if session.transcript.isEmpty && !session.isBusy { emptyState }
                        ForEach(session.transcript) { item in ChatItemView(item: item, agent: session.agent, session: session).id(item.id) }
                        if session.isBusy { LiveTurnView(session: session).id("live") }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 28).padding(.vertical, 20)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: session.transcript.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: session.steps.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.conversationID) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Composer(controller: controller, session: session)
        }
        .dropDestination(for: URL.self) { urls, _ in controller.attach(urls.filter(\.isFileURL)); return true }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AgentMark(agent: session.agent, size: 13)
            Text(session.title.isEmpty ? "New chat" : session.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if session.costUSD > 0 { Text(String(format: "$%.3f", session.costUSD)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary) }
            if !controller.canvasVisible { CanvasToggle(controller: controller, conversationIDs: [session.conversationID]) }
        }
        .padding(.horizontal, 18).frame(height: 44).padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            AgentAvatar(agent: session.agent, size: 40)
            Text("Chat with \(session.agent.name)").font(.system(size: 17, weight: .semibold))
            Text(session.agent.role).font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity).padding(.top, 90)
    }
}

/// Finds local file paths in text so they can be opened in the canvas.
enum PathFinder {
    static func paths(in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"(~|/Users|/private/tmp|/tmp|/Volumes|/Applications)/[^\s"'`),;]+\.[A-Za-z0-9]{1,6}"#) else { return [] }
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            var p = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            p = (p as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: p), !out.contains(p) { out.append(p) }
        }
        return Array(out.prefix(6))
    }
}

struct ChatItemView: View {
    let item: ChatItem
    let agent: AgentProfile
    var session: AgentSession? = nil
    @State private var hovering = false

    var body: some View {
        switch item.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 6) {
                    if !item.attachments.isEmpty { AttachmentChips(paths: item.attachments) }
                    MarkdownView(text: item.text, fontSize: 14, fill: false)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.09)))
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                TurnView(steps: item.steps.enumerated().map { TraceStep($1, index: $0) }, text: item.text, failed: item.failed)
                let paths = PathFinder.paths(in: item.text)
                if !paths.isEmpty { AttachmentChips(paths: paths, label: "Open") }
                if let g = item.undoGroup, UndoJournal.shared.canUndo(g) {
                    Button { _ = UndoJournal.shared.undo(g) } label: { Label("Undo these changes", systemImage: "arrow.uturn.backward").font(.system(size: 11.5)) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                ForEach(item.offers ?? []) { OfferCard(offer: $0, session: session) }
                if !item.text.isEmpty {
                    MessageActions(text: item.text, seconds: item.seconds, costUSD: item.costUSD).opacity(hovering ? 1 : 0).padding(.leading, -4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        case .notice:
            Text(item.text).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
    }
}

struct MarkdownText: View {
    let text: String
    var body: some View { MarkdownView(text: text) }
}

struct AttachmentChips: View {
    let paths: [String]
    var label: String? = nil
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(paths, id: \.self) { p in
                Button { CanvasModel.shared.open(p) } label: {
                    HStack(spacing: 5) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 14, height: 14)
                        Text((p as NSString).lastPathComponent).font(.system(size: 11.5)).lineLimit(1)
                        if let label { Text(label).font(.system(size: 10.5)).foregroundStyle(Palette.accent) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help("Open in canvas: \(p)")
            }
        }
    }
}

struct LiveTurnView: View {
    @ObservedObject var session: AgentSession
    private var activity: String {
        if session.phase == .awaitingApproval { return "Needs your OK" }
        if let r = session.steps.last(where: { $0.state == .running }) { return r.kind == .thought ? "Thinking…" : r.title }
        return session.liveText.isEmpty ? "Thinking…" : "Writing…"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TurnView(steps: session.steps.suffix(60).map(TraceStep.init), text: "", live: true)
            // Nothing visibly running yet (waiting on the model): a shimmering status line, like the Claude app.
            if session.approval == nil, session.liveText.isEmpty, !session.steps.contains(where: { $0.state == .running }) {
                HStack(spacing: 6) {
                    AgentAvatar(agent: session.agent, phase: session.phase, size: 16, colored: false).frame(width: 16)
                    ShimmerText(text: activity, font: .system(size: 12.5))
                    Text(MessageActions.duration(session.elapsed)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                }
            }
            if let a = session.approval {
                VStack(alignment: .leading, spacing: 8) {
                    Text(a.title).font(.system(size: 13, weight: .semibold))
                    Text(a.detail).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(14)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.well))
                    ApprovalPreview(a: a)
                    HStack {
                        Button("Approve") { session.resolveApproval(true) }.buttonStyle(.borderedProminent).tint(Palette.amber)
                        Button("Deny") { session.resolveApproval(false) }.buttonStyle(.bordered)
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.amber.opacity(0.5), lineWidth: 1))
            }
            if !session.liveText.isEmpty { MarkdownText(text: session.liveText) }
            if session.isBusy { ForEach(session.offers) { OfferCard(offer: $0, session: session) } }
        }
    }
}

struct Composer: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var session: AgentSession
    @ObservedObject var voice = VoiceEngine.shared
    @State private var goal = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !controller.pendingAttachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(controller.pendingAttachments, id: \.self) { p in
                        HStack(spacing: 4) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 13, height: 13)
                            Text((p as NSString).lastPathComponent).font(.system(size: 11)).lineLimit(1)
                            Button { controller.pendingAttachments.removeAll { $0 == p } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove attachment")
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                    }
                }
            }
            TextField(goal ? "Describe the goal — \(session.agent.name) will work until it's done" : "Message \(session.agent.name)…",
                      text: $controller.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...10)
                .focused($focused)
                .onSubmit { controller.send(asGoal: goal); goal = false }
            HStack(spacing: 12) {
                Button { pickFiles() } label: { Image(systemName: "paperclip") }.buttonStyle(.borderless).help("Attach files")
                Button { goal.toggle() } label: { Label("Goal", systemImage: "target").labelStyle(.titleAndIcon).font(.system(size: 11.5)) }
                    .buttonStyle(.borderless).foregroundStyle(goal ? Palette.accent : .secondary)
                ModelEffortMenu(session: session)
                    .help("Goal mode: keep working until it's verifiably done")
                Spacer()
                Button { voice.toggle() } label: { Image(systemName: voice.state == .listening ? "waveform" : "mic") }
                    .buttonStyle(.borderless).foregroundStyle(voice.state == .listening ? Palette.accent : .secondary).help("Talk (or hold Right ⌥)")
                if session.isBusy {
                    if !controller.draft.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button { controller.send() } label: { Image(systemName: "arrow.turn.down.right") }
                            .buttonStyle(.bordered).controlSize(.small).help("Steer the current run (⌘↩)")
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                    Button { session.cancel() } label: { Image(systemName: "stop.fill") }.buttonStyle(.borderedProminent).controlSize(.small).help("Stop")
                } else {
                    Button { controller.send(asGoal: goal); goal = false } label: { Image(systemName: "arrow.up") }
                        .buttonStyle(.borderedProminent).controlSize(.small).help(goal ? "Send as a goal (↩)" : "Send (↩)")
                        .disabled(controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(focused ? 0.2 : 0.1), lineWidth: 0.8))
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


/// Per-chat model and effort, like the model picker in Claude and Codex. Applies to this conversation only.
struct ModelEffortMenu: View {
    @ObservedObject var session: AgentSession
    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    var body: some View {
        Menu {
            Section("Model for this chat") {
                Button { session.modelOverride = nil } label: { check(session.modelOverride == nil, "Default (\(SidebarFooter.modelName(session.agent.model ?? Settings.shared.model)))") }
                let models = Settings.models
                let both = Set(models.map { Settings.provider(of: $0.id) }).count > 1
                ForEach(models, id: \.id) { m in
                    Button { session.modelOverride = m.id } label: { check(session.modelOverride == m.id, m.label) }
                    if both, m.id == models.last(where: { Settings.provider(of: $0.id) == .anthropic })?.id { Divider() }
                }
            }
            Section("Effort") {
                Button { session.effortOverride = nil } label: { check(session.effortOverride == nil, "Default (\(session.agent.effort ?? Settings.shared.effort))") }
                ForEach(Self.efforts, id: \.self) { e in
                    Button { session.effortOverride = e } label: { check(session.effortOverride == e, e.capitalized) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(SidebarFooter.modelName(session.effectiveModel))
                if let e = session.effortOverride { Text("· \(e)").foregroundStyle(.tertiary) }
                if !session.lastModel.isEmpty, session.lastModel != session.effectiveModel {
                    Image(systemName: "arrow.triangle.branch").help("The last turn fell back to \(SidebarFooter.modelName(session.lastModel))")
                }
            }
            .font(.system(size: 11.5))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .foregroundStyle(session.modelOverride != nil || session.effortOverride != nil ? Palette.accent : .secondary)
        .help("Model and effort for this chat")
    }

    @ViewBuilder private func check(_ on: Bool, _ title: String) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}


/// Shows the canvas (and the chat's files in it). Hidden while the canvas is open: the canvas has its own hide button.
struct CanvasToggle: View {
    @ObservedObject var controller: ChatWindowController
    let conversationIDs: [String]
    @ObservedObject var history = FileHistory.shared

    var body: some View {
        let count = history.records(conversations: conversationIDs).count
        Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.canvasVisible = true } } label: {
            HStack(spacing: 4) {
                Image(systemName: "sidebar.right")
                if count > 0 { Text("\(count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.mint) }
            }
            .padding(.horizontal, 5).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hint(count > 0 ? "Show canvas · \(count) file\(count == 1 ? "" : "s") from this chat" : "Show canvas", edge: .leading)
    }
}
