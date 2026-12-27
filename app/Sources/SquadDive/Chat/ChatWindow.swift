import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The main window: every agent's conversations with full history, a composer, and the canvas.
@MainActor
final class ChatWindowController: ObservableObject {
    static let shared = ChatWindowController()
    @Published var agentID: String = Crew.shared.chief.id
    @Published var canvasVisible = false
    @Published var draft = ""
    @Published var pendingAttachments: [String] = []
    @Published var route: MainRoute = .chat
    @Published var sidebarVisible = true
    /// The group chat shown instead of an agent's chat, if any.
    @Published var groupID: String?
    var group: GroupChat? { groupID.flatMap { GroupChats.shared.room($0) } }
    let settingsModel = SettingsModel()
    @Published var activityTab: ActivityTab = .runs
    @Published var memoryTab: MemoryTab = .knowledge
    private var window: NSWindow?
    var isVisible: Bool { !closing && window?.isVisible == true }
    /// Visible and not fully covered by other windows.
    var isOnScreen: Bool { isVisible && window?.occlusionState.contains(.visible) == true }
    var windowNumber: Int? { window?.windowNumber }

    /// Switches the main window to a page, and to one of its tabs when given (opening the window if needed).
    func go(_ d: Destination) {
        if let t = d.settings { settingsModel.tab = t }
        if let t = d.activity { activityTab = t }
        if let t = d.memory { memoryTab = t }
        withAnimation(Motion.soft) { route = d.route }
        show()
    }

    func go(_ r: MainRoute, settingsTab: SettingsTab? = nil) { go(Destination(route: r, settings: settingsTab)) }
    func goFiles() { go(Destination(route: .activity, activity: .files)) }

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
            // Activity › Files has its own canvas beside the list; everywhere else the canvas lives beside the chat.
            let onFiles = self.route == .activity && self.activityTab == .files
            if self.route != .chat && !onFiles { withAnimation(.easeOut(duration: 0.15)) { self.route = .chat } }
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
            // The root view draws the whole window as glass; an opaque window would stand between it and the desktop.
            w.isOpaque = false
            w.backgroundColor = .clear
            let host = NSHostingView(rootView: ChatRootView(controller: self))
            host.sizingOptions = []
            w.contentView = host
            if let vf = NSScreen.main?.visibleFrame {
                let s = NSSize(width: min(1280, vf.width - 40), height: min(820, vf.height - 40))
                w.setFrame(NSRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height), display: false)
            }
            w.setFrameAutosaveName("SquadDiveChatWindow")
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
        finishClosing(false)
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

    /// What in the dock the window came out of; closing it goes back there.
    private var openedFrom = "tool.chats"
    private var closing = false

    /// Opens the window out of the dock, from an agent or a button. When it is open already it only comes forward.
    func pour(from place: String, _ open: (ChatWindowController) -> Void) {
        finishClosing()     // still on its way out: it turns around
        let hidden = !isVisible && window?.isMiniaturized != true
        if hidden { window?.alphaValue = 0 }
        open(self)
        guard hidden, let w = window else { return }
        openedFrom = place
        w.alphaValue = 0
        let reveal = { NSAnimationContext.runAnimationGroup { $0.duration = 0.2; w.animator().alphaValue = 1 } }
        if !Pour.shared.out("window", from: Pour.shared.spout(place), to: { w.frame }, corner: 16, tint: glassTint, landed: reveal) { w.alphaValue = 1 }
    }

    private var glassTint: Color { Crew.shared.agents.first { $0.id == openedFrom }?.glow ?? Silver.glass }

    /// Closes the window into the dock. False when there is no dock to go to, and then nothing has happened.
    func pourAway() -> Bool {
        guard !closing, let w = window, w.isVisible, w.isOnActiveSpace, !w.styleMask.contains(.fullScreen),
              // The glass is in place before the window goes, so the desktop doesn't flash through.
              Pour.shared.back("window", from: w.frame, to: Pour.shared.spout(openedFrom), corner: 16, tint: glassTint, covered: { [weak self] in
                  if self?.closing == true { w.alphaValue = 0; w.ignoresMouseEvents = true }
              }, home: { [weak self] in self?.finishClosing() }) else { return false }
        closing = true
        return true
    }

    /// Taking a window away holds the app up for a few frames, so it waits until the glass is home.
    private func finishClosing(_ close: Bool = true) {
        guard closing, let w = window else { return }
        closing = false
        if close { w.close() }
        w.alphaValue = 1; w.ignoresMouseEvents = false
    }

    static func activateApp() {
        guard NSApp != nil else { return }   // unit tests have no app
        if #available(macOS 14.0, *) { NSApp.activate() }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func close() { if !pourAway() { window?.orderOut(nil) } }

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
                    .frame(width: 244)
                    .transition(.move(edge: .leading))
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
                            // The canvas floats as an inset sheet beside the chat (Kobra's sheet), not a split pane.
                            CanvasView(conversationIDs: controller.group.map { Array($0.conversations.values) } ?? [controller.session.conversationID],
                                       controller: controller) { withAnimation(Motion.soft) { controller.canvasVisible = false } }
                                .background(DS.tile)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                                .shadow(color: .black.opacity(0.07), radius: 24, x: -4, y: 8)
                                .padding(.vertical, 10).padding(.trailing, 10)
                                .frame(minWidth: 380, idealWidth: 540, maxWidth: .infinity)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                case .tasks: TasksPage()
                case .memory: MemoryPage(controller: controller)
                case .agents: AgentsPage()
                case .activity: ActivityPage(controller: controller)
                case .dashboard: DashboardPage()
                case .settings: SettingsPage(model: controller.settingsModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.page)
            // Beside the sidebar the page is a sheet lying on the window's glass; without it, the page fills the window.
            .clipShape(sheet)
            .overlay { if controller.sidebarVisible { sheet.strokeBorder(DS.line, lineWidth: 1).allowsHitTesting(false) } }
            .shadow(color: .black.opacity(controller.sidebarVisible ? 0.10 : 0), radius: 10, y: 3)
            .padding(controller.sidebarVisible ? 8 : 0)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                // With the sidebar hidden, keep a way back next to the window buttons.
                if !controller.sidebarVisible {
                    Button { withAnimation(Motion.soft) { controller.sidebarVisible = true } } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .buttonStyle(.icon(26)).help("Show sidebar (⌃⌘S)")
                    .padding(.leading, 80).padding(.top, 9)
                }
            }
        }
        .background { WindowSheet() }
    }

    private var sheet: RoundedRectangle { RoundedRectangle(cornerRadius: controller.sidebarVisible ? 16 : 0, style: .continuous) }
}

/// The window itself: glass with the desktop behind it, tinted just enough to read on.
private struct WindowSheet: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let tint = DS.rail.opacity(solid ? 1 : scheme == .dark ? 0.50 : 0.42)
        Group {
            if #available(macOS 26.0, *), !solid { Rectangle().fill(tint).glassEffect(.regular, in: Rectangle()) } else { ZStack { WindowGlass(material: .sidebar); tint } }
        }
        .ignoresSafeArea()
    }
}

// MARK: Sidebar

struct ChatSidebar: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var store = ConversationStore.shared
    @ObservedObject var rooms = GroupChats.shared
    @State private var query = ""
    @State private var results: [ConversationStore.Meta] = []
    @ObservedObject private var board = TaskBoard.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                HStack(spacing: 7) {
                    SquadDiveMarkView(size: 22)
                    Text(Brand.appName).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(DS.ink)
                }
                .padding(.leading, 8)
                .accessibilityElement(children: .combine)
                Spacer()
                Button { withAnimation(Motion.soft) { controller.sidebarVisible = false } } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(.icon(26)).help("Hide sidebar (⌃⌘S)")
                Button { controller.go(.chat); controller.newChat() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.icon(26)).help("New chat (⌘N)")
            }
            .padding(.horizontal, 10).padding(.top, 9).frame(height: 40)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SearchField(prompt: "Search chats", text: $query, onGlass: true)
                        .padding(.bottom, 10)
                        .task(id: query) {
                            // Searching reads chats from disk: wait for a pause in typing.
                            guard !query.isEmpty else { results = []; return }
                            try? await Task.sleep(nanoseconds: 180_000_000)
                            guard !Task.isCancelled else { return }
                            results = store.search(query)
                        }

                    if !query.isEmpty {
                        SectionLabel("Results")
                        if results.isEmpty { Text("No chats match.").text(.caption, DS.ink3).padding(.horizontal, 10).padding(.vertical, 6) }
                        ForEach(results) { m in ConversationRow(meta: m, controller: controller, showAgent: true) }
                    } else {
                        ForEach(MainRoute.inSidebar) { r in
                            SidebarNavItem(route: r, badge: r == .tasks ? board.openCount : 0, controller: controller)
                        }

                        SectionLabel("Squad")
                        ForEach(crew.agents) { a in CrewRow(agent: a, controller: controller) }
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
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            SidebarFooter(controller: controller)
        }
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

/// One agent in the sidebar: avatar, lit while it works, name, and how many chats it has.
struct CrewRow: View {
    let agent: AgentProfile
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var crew = Crew.shared
    @ObservedObject var store = ConversationStore.shared
    @State private var hover = false

    var body: some View {
        let a = agent
        let working = crew.sessions.filter { $0.agent.id == a.id && $0.isBusy }
        let phase = (working.first { $0.phase == .awaitingApproval } ?? working.first)?.phase
        let on = controller.route == .chat && controller.agentID == a.id && controller.groupID == nil
        Button { controller.agentID = a.id; controller.groupID = nil; controller.go(.chat) } label: {
            HStack(spacing: 9) {
                AgentAvatar(agent: a, phase: phase ?? .idle, size: 20)
                Text(a.name).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink.opacity(on ? 1 : 0.78))
                Spacer(minLength: 4)
                let chats = store.list(a.id).count
                if phase == .awaitingApproval { Text("needs you").font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.amber).fixedSize() }
                else if phase != nil { ShimmerText(text: "working", font: .system(size: 10.5, weight: .medium), base: DS.ink2).fixedSize() }
                else if chats > 0 { Text("\(chats)").font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3).help("\(chats) chat\(chats == 1 ? "" : "s")") }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background { SidebarPick(on: on, hover: hover) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Chat with \(a.name) — \(a.role)")
    }
}

/// What marks a sidebar row: a glass lens when it is open, a breath of ink under the pointer.
struct SidebarPick: View {
    var on: Bool
    var hover: Bool
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if on { GlassLens(shape: shape) } else if hover { shape.fill(DS.ink.opacity(0.06)) }
    }
}

struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2)
            .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 5)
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
                }).textFieldStyle(.plain).font(.system(size: 12.5, weight: .medium))
            } else {
                HStack(spacing: 5) {
                    if showAgent, let a = Crew.shared.agents.first(where: { $0.id == meta.agentID }) { AgentAvatar(agent: a, size: 14) }
                    if !meta.origin.isEmpty { Image(systemName: meta.origin.hasPrefix("Task") ? "rectangle.3.group" : "arrow.triangle.branch").font(.system(size: 9)).foregroundStyle(DS.ink3) }
                    Text(meta.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(active ? DS.ink : DS.ink.opacity(0.85)).lineLimit(1)
                }
            }
            Text(meta.preview).font(.system(size: 11)).foregroundStyle(DS.ink3).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { SidebarPick(on: active, hover: hover) }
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
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if session.transcript.isEmpty && !session.isBusy { emptyState }
                        ForEach(session.transcript) { item in ChatItemView(item: item, agent: session.agent, session: session).id(item.id) }
                        if session.isBusy {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    AgentAvatar(agent: session.agent, phase: session.phase, size: 20)
                                    Text(session.agent.name).text(.label, DS.ink)
                                }
                                LiveTurnView(session: session)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("live")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 32).padding(.vertical, 24)
                    .frame(maxWidth: 800)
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
        HStack(spacing: 9) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 22)
            Text(session.agent.name).text(.bodyMedium)
            Text(session.title.isEmpty ? "New chat" : session.title).text(.body, DS.ink2).lineLimit(1)
            if session.isBusy { Chip(text: session.phase == .awaitingApproval ? "Needs you" : "Working", dot: session.phase == .awaitingApproval ? DS.amber : DS.accent, pulse: true) }
            Spacer()
            if session.costUSD > 0 { Text(String(format: "$%.3f", session.costUSD)).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink3) }
            if !controller.canvasVisible { CanvasToggle(controller: controller, conversationIDs: [session.conversationID]) }
        }
        .padding(.horizontal, 18).frame(height: 44).padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            AgentAvatar(agent: session.agent, size: 48)
            Text("Chat with \(session.agent.name)").text(.title)
            Text(session.agent.role).text(.body, DS.ink2).multilineTextAlignment(.center).frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity).padding(.top, 110)
        .transition(.blurFade)
    }
}

/// Finds local file paths in text so they can be opened in the canvas.
enum PathFinder {
    private static let re = try! NSRegularExpression(pattern: #"(~|/Users|/private/tmp|/tmp|/Volumes|/Applications)/[^\s"'`),;]+\.[A-Za-z0-9]{1,6}"#)
    private static let memo = Memo<[String]>()

    /// Existing files mentioned in a reply (shown as "Open" chips). Memoized: it checks the disk.
    static func paths(in text: String) -> [String] { memo.value(for: text) { find(in: text) } }

    private static func find(in text: String) -> [String] {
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
                        .background(UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous).fill(DS.board))
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    AgentAvatar(agent: agent, size: 20)
                    Text(agent.name).text(.label, DS.ink)
                }
                TurnView(steps: item.steps.enumerated().map { TraceStep($1, index: $0) }, text: item.text, failed: item.failed, seconds: item.seconds)
                let paths = PathFinder.paths(in: item.text)
                if !paths.isEmpty { AttachmentChips(paths: paths, label: "Open") }
                if let g = item.undoGroup, UndoJournal.shared.canUndo(g) {
                    Button { _ = UndoJournal.shared.undo(g) } label: { Label("Undo these changes", systemImage: "arrow.uturn.backward").font(.system(size: 11.5)) }
                        .buttonStyle(.pill).controlSize(.small)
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
            HStack(spacing: 10) {
                Hairline()
                Text(item.text).text(.caption, DS.ink3).fixedSize()
                Hairline()
            }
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
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 15, height: 15)
                        Text((p as NSString).lastPathComponent).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
                        if let label { Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.accent) }
                    }
                    .padding(.horizontal, 8).frame(height: 26)
                    .tile(radius: DS.rControl)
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
                AgentThinking(label: activity, since: Date().addingTimeInterval(-session.elapsed))
            }
            if let a = session.approval {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Chip(text: "Needs your OK", dot: DS.amber, tint: DS.amber, pulse: true)
                        Text(a.title).text(.headline)
                    }
                    Text(a.detail).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(DS.ink2).lineLimit(14)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .tile(radius: DS.rControl)
                    ApprovalPreview(a: a)
                    HStack {
                        Button("Approve") { session.resolveApproval(true) }.buttonStyle(.pill(.primary))
                        Button("Deny") { session.resolveApproval(false) }.buttonStyle(.pill)
                    }
                    .controlSize(.small)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous).fill(DS.amber.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous).strokeBorder(DS.amber.opacity(0.35), lineWidth: 1))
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
                            Button { controller.pendingAttachments.removeAll { $0 == p } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)) }
                                .buttonStyle(.plain).foregroundStyle(DS.ink2).help("Remove attachment")
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: DS.rChip, style: .continuous).fill(DS.board))
                    }
                }
            }
            TextField(goal ? "Describe the goal — \(session.agent.name) will work until it's done" : "Message \(session.agent.name)…",
                      text: $controller.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...10)
                .focused($focused)
                .onSubmit { controller.send(asGoal: goal); goal = false }
            HStack(spacing: 6) {
                Button { pickFiles() } label: { Image(systemName: "plus") }.buttonStyle(.icon(28)).help("Attach files").accessibilityLabel("Attach files")
                Button { withAnimation(Motion.snap) { goal.toggle() } } label: { Label("Goal", systemImage: "scope") }
                    .buttonStyle(.pill(goal ? .secondary : .quiet, small: true))
                    .foregroundStyle(goal ? DS.accent : DS.ink2)
                    .help("Goal mode: keep working until it's verifiably done")
                ModelEffortMenu(session: session)
                Spacer()
                Button { voice.toggle() } label: { Image(systemName: voice.state == .listening ? "waveform" : "mic").accessibilityLabel("Talk") }
                    .buttonStyle(.icon(28, active: voice.state == .listening)).help("Talk (or hold Right ⌥)")
                if session.isBusy {
                    if !controller.draft.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button { controller.send() } label: { Image(systemName: "arrow.turn.down.right") }
                            .buttonStyle(.pill(.secondary, small: true)).help("Steer the current run (⌘↩)")
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                    Button { session.cancel() } label: { SendDisc(symbol: "stop.fill", enabled: true) }.buttonStyle(.plain)
                        .help("Stop (⌘.)").accessibilityLabel("Stop").keyboardShortcut(".", modifiers: .command)
                } else {
                    let empty = controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty
                    Button { controller.send(asGoal: goal); goal = false } label: { SendDisc(symbol: "arrow.up", enabled: !empty).accessibilityLabel("Send") }
                        .buttonStyle(.plain).help(goal ? "Send as a goal (↩)" : "Send (↩)")
                        .disabled(controller.draft.trimmingCharacters(in: .whitespaces).isEmpty && controller.pendingAttachments.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 9)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(DS.tile)
            .shadow(color: .black.opacity(focused ? 0.08 : 0.05), radius: focused ? 18 : 10, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(goal ? DS.accent.opacity(0.6) : focused ? DS.lineStrong : DS.line, lineWidth: 1))
        .overlay(IridescentRim(shape: RoundedRectangle(cornerRadius: 20, style: .continuous), active: session.isBusy))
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


/// The round send / stop button at the end of the composer.
struct SendDisc: View {
    var symbol: String
    var enabled: Bool
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(enabled ? DS.page : DS.ink3)
            .frame(width: 28, height: 28)
            .background(Circle().fill(enabled ? DS.ink : DS.ink.opacity(0.08)))
            .contentShape(Circle())
            .animation(Motion.snap, value: enabled)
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
                ForEach(Array(models.enumerated()), id: \.element.id) { i, m in
                    Button { session.modelOverride = m.id } label: { check(session.modelOverride == m.id, m.label) }
                    if i + 1 < models.count, Settings.provider(of: models[i + 1].id) != Settings.provider(of: m.id) { Divider() }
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
                if let e = session.effortOverride { Text("· \(e)").foregroundStyle(DS.ink3) }
                if !session.lastModel.isEmpty, session.lastModel != session.effectiveModel {
                    Image(systemName: "arrow.triangle.branch").help("The last turn fell back to \(SidebarFooter.modelName(session.lastModel))")
                }
            }
            .font(.system(size: 11.5, weight: .medium))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .foregroundStyle(session.modelOverride != nil || session.effortOverride != nil ? DS.accent : DS.ink2)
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
                if count > 0 { Text("\(count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(DS.ink2) }
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink2)
            .padding(.horizontal, 7).frame(height: 26).contentShape(Rectangle())
            .background(Capsule(style: .continuous).fill(count > 0 ? DS.board : .clear))
        }
        .buttonStyle(.plain)
        .hint(count > 0 ? "Show canvas · \(count) file\(count == 1 ? "" : "s") from this chat" : "Show canvas", edge: .leading)
    }
}
