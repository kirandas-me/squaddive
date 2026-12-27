import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The main window: every agent's conversations with full history, a composer, and the canvas.
@MainActor
final class ChatWindowController: ObservableObject {
    static let shared = ChatWindowController()
    @Published var agentID: String = Crew.shared.chief.id
    @Published var canvasVisible = false
    /// What is written but not sent, and the files with it: every chat keeps its own, also over a restart.
    struct Draft: Codable, Equatable { var text = "", files: [String] = [] }
    @Published private var drafts: [String: Draft] = (UserDefaults.standard.data(forKey: "chat.drafts").flatMap { try? JSONDecoder().decode([String: Draft].self, from: $0) }) ?? [:]
    private var place: String { groupID ?? agentID }
    var draft: String { get { drafts[place]?.text ?? "" } set { drafts[place, default: Draft()].text = newValue } }
    var pendingAttachments: [String] { get { drafts[place]?.files ?? [] } set { drafts[place, default: Draft()].files = newValue } }
    func keepDrafts() { UserDefaults.standard.set(try? JSONEncoder().encode(drafts.filter { $0.value != Draft() }), forKey: "chat.drafts") }
    @Published var route: MainRoute = .chat
    /// What lies over the window: what runs in the background, or everything about the agent in view.
    @Published var over: Over?
    enum Over { case background, details }
    /// Keep going until the next message is done, however many steps that takes.
    @Published var asGoal = false
    /// The widget the next message is about, clicked on the board.
    @Published var about: DashWidget?
    /// Flips to put the cursor in the message box.
    @Published var wantsFocus = false
    /// Where each thing on the rail is, from the window's top left.
    var railSpots: [String: CGRect] = [:]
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
        if d.route == .settings { settingsModel.tab = d.settings ?? .general }
        if let t = d.activity { activityTab = t }
        if let t = d.memory { memoryTab = t }
        route = d.route
        withAnimation(Motion.sheet) { over = d.details ? .details : nil }
        show()
    }

    /// An agent's chat, from the rail or the background list.
    func look(at id: String) {
        guard let a = Crew.shared.agents.first(where: { $0.id == id }) else { return }
        withAnimation(Motion.sheet) { over = nil }
        route = .chat
        show(agent: a)
        saw(id)
    }

    /// Opens or closes what lies over the page.
    func toggle(_ o: Over) { withAnimation(o == .details ? Motion.sheet : Motion.pop) { over = over == o ? nil : o } }
    func closeOver() { withAnimation(.easeOut(duration: 0.2)) { over = nil } }

    // MARK: Read and unread

    /// When the user last had each chat in front of them.
    @Published private var seen = (UserDefaults.standard.dictionary(forKey: "chat.seen") as? [String: Date]) ?? [:]
    private lazy var since: Date = {
        if let d = UserDefaults.standard.object(forKey: "chat.seenSince") as? Date { return d }
        let now = Date(); UserDefaults.standard.set(now, forKey: "chat.seenSince"); return now
    }()

    func saw(_ id: String) { seen[id] = Date(); UserDefaults.standard.set(seen, forKey: "chat.seen") }

    /// Whether something was said here since then.
    func unread(_ id: String) -> Bool {
        let last = GroupChats.shared.room(id).map { $0.messages.last { $0.from != "you" }?.at } ?? Crew.shared.mainSession(of: id)?.transcript.last { $0.role == .assistant }?.at
        return last.map { $0 > seen[id] ?? since } ?? false
    }

    /// Something was let go over a face on the rail.
    func dropped(_ files: [URL], on id: String) {
        if GroupChats.shared.room(id) != nil { showGroup(id); saw(id) } else { look(at: id) }
        attach(files); wantsFocus.toggle()
    }

    func pickFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        if p.runModal() == .OK { attach(p.urls) }
    }

    /// The window makes room, and what the user does next is watched for the agent in view.
    func watchAndLearn() { AppDelegate.toggleTeach() }

    /// Where something on the rail is on screen.
    func railCenter(_ id: String) -> NSPoint? {
        guard let w = window, let r = railSpots[id] else { return nil }
        return NSPoint(x: w.frame.minX + r.midX, y: w.frame.maxY - r.midY)
    }

    func go(_ r: MainRoute, settingsTab: SettingsTab? = nil) { go(Destination(route: r, settings: settingsTab)) }
    func goFiles() { go(Destination(route: .activity, activity: .files)) }

    var frame: NSRect? { window?.frame }
    /// For pictures at a known size.
    func place(_ r: NSRect) { window?.setFrame(r, display: true) }
    var isKey: Bool { window?.isKeyWindow ?? false }
    var agent: AgentProfile { Crew.shared.agents.first { $0.id == agentID } ?? Crew.shared.chief }
    var session: AgentSession { Crew.shared.session(for: agent) }

    init() {
        CanvasModel.shared.onShow = { [weak self] reveal in
            guard let self else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.canvasVisible = true }
            // The canvas lives beside the chat: switch there and bring the window forward so the result is in
            // front of the user — unless background mode is on or this came from a background run.
            // What the user is typing in stays in front; the result waits in the chat.
            guard reveal, !Front.isTheirs || self.isKey else { return }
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
        if over != nil { withAnimation(Motion.sheet) { over = nil } }
        route = .chat
        show()
        saw(id)
    }

    func show(agent: AgentProfile? = nil, conversation: String? = nil) {
        if let agent { if agentID != agent.id { about = nil }; agentID = agent.id; groupID = nil }
        if let conversation { session.open(conversation) }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 480)
            w.title = Brand.appName
            // The root view draws the whole window as glass; an opaque window would stand between it and the desktop.
            w.isOpaque = false
            w.backgroundColor = .clear
            // An empty toolbar gives the window the large corners that go with the rail.
            let bar = NSToolbar(identifier: "rail"); bar.showsBaselineSeparator = false
            w.toolbar = bar; w.toolbarStyle = .unified; w.titlebarSeparatorStyle = .none
            let host = NSHostingView(rootView: ChatRootView(controller: self))
            host.sizingOptions = []
            w.contentView = host
            if let vf = NSScreen.main?.visibleFrame {
                let s = NSSize(width: min(1240, vf.width - 40), height: min(820, vf.height - 40))
                w.setFrame(NSRect(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2, width: s.width, height: s.height), display: false)
            }
            w.setFrameAutosaveName("SquadDiveWindow")
            w.delegate = MainMenu.shared
            MainMenu.shared.controller = self
            window = w
            for n in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.placeLights() } }
            }
            for n in [NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
                NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in DispatchQueue.main.async { self?.frontChanged() } }
            }
            for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSApplication.willTerminateNotification] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.keepDrafts(); self?.frontChanged() } }
            }
            ConversationStore.shared.reloadIndex()
        }
        bringToFront()
        placeLights()
    }

    // MARK: One rail

    /// The window's rail and the dock are the same thing, so only one of them shows: the window's while the window is in front.
    var onFront: ((Bool) -> Void)?
    private var arriving = false
    private(set) var isFront = false

    private func frontChanged() {
        guard let w = window else { return }
        let front = NSApp.isActive && w.isVisible && !w.isMiniaturized && w.isOnActiveSpace && !closing && !arriving
        guard front != isFront else { return }
        isFront = front
        onFront?(front)
        if front, route == .chat { saw(place) }
    }

    /// The faces on the window's rail, where they are on screen, by the names the dock knows them by.
    var railFrames: [String: NSRect] {
        guard isFront, let w = window else { return [:] }
        return Dictionary(uniqueKeysWithValues: railSpots.map { id, r in
            let known = GroupChats.shared.room(id) != nil ? "group." + id : Crew.shared.agents.contains { $0.id == id } ? id : "tool." + id
            return (known, NSRect(x: w.frame.minX + r.minX, y: w.frame.maxY - r.maxY, width: r.width, height: r.height))
        })
    }

    /// An agent's face, carried off the window's rail.
    var onCarry: ((AgentProfile) -> Void)?, onLetGo: ((AgentProfile, NSPoint?) -> Void)?

    /// The window's three buttons sit above the rail, in line with it.
    private func placeLights() {
        guard let w = window, !w.styleMask.contains(.fullScreen) else { return }
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = w.standardWindowButton(kind), let bar = b.superview else { continue }
            let up = bar.isFlipped ? 22 - b.frame.height / 2 : bar.bounds.height - 22 - b.frame.height / 2
            let at = NSPoint(x: 25 + CGFloat(i) * 20 - b.frame.width / 2, y: up)
            if b.frame.origin != at { b.setFrameOrigin(at) }
        }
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

    /// What in the dock the window came out of.
    private var openedFrom = "tool.board"
    /// Closing goes into what was in view, or back to where it came from when that has no place in the dock.
    private var goesTo: String {
        let shown = route == .dashboard ? "tool.board" : route == .chat ? groupID ?? agentID : openedFrom
        return Pour.shared.spout(shown) == nil ? openedFrom : shown
    }
    private var closing = false

    /// Opens the window out of the dock, from an agent or a button. When it is open already it only comes forward.
    func pour(from place: String, _ open: (ChatWindowController) -> Void) {
        finishClosing()     // still on its way out: it turns around
        let hidden = !isVisible && window?.isMiniaturized != true
        if hidden { window?.alphaValue = 0; arriving = true }
        open(self)
        guard hidden, let w = window else { return }
        openedFrom = place
        w.alphaValue = 0
        let reveal = { [weak self] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; w.animator().alphaValue = 1 }
            self?.arriving = false; self?.frontChanged()
        }
        if !Pour.shared.out("window", from: Pour.shared.spout(place), to: { w.frame }, corner: 26, tint: glassTint(place), landed: reveal) { w.alphaValue = 1; arriving = false; frontChanged() }
    }

    private func glassTint(_ place: String) -> Color { Crew.shared.agents.first { $0.id == place }?.glow ?? Silver.glass }

    /// Closes the window into the dock. False when there is no dock to go to, and then nothing has happened.
    func pourAway() -> Bool {
        guard !closing, let w = window, w.isVisible, w.isOnActiveSpace, !w.styleMask.contains(.fullScreen),
              // The glass is in place before the window goes, so the desktop doesn't flash through.
              Pour.shared.back("window", from: w.frame, to: Pour.shared.spout(goesTo), corner: 26, tint: glassTint(goesTo), covered: { [weak self] in
                  if self?.closing == true { w.alphaValue = 0; w.ignoresMouseEvents = true }
              }, home: { [weak self] in self?.finishClosing() }) else { return false }
        closing = true
        frontChanged()
        return true
    }

    /// Taking a window away holds the app up for a few frames, so it waits until the glass is home.
    private func finishClosing(_ close: Bool = true) {
        guard closing, let w = window else { return }
        closing = false; arriving = false
        if close { w.close() }
        w.alphaValue = 1; w.ignoresMouseEvents = false
    }

    static func activateApp() {
        guard NSApp != nil else { return }   // unit tests have no app
        if #available(macOS 14.0, *) { NSApp.activate() }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func close() { if !pourAway() { window?.orderOut(nil) } }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingAttachments.isEmpty else { return }
        let files = pendingAttachments
        let widget = about.map { Dashboard.shared.widget($0.id) ?? $0 }, subject = widget.map { "the “\($0.title)” widget [\($0.id)] on the user's board" }, shows = widget.map { "It shows: \($0.data.prefix(3000))" }, goal = asGoal
        draft = ""; pendingAttachments = []; about = nil; asGoal = false; keepDrafts()
        // What they have in front of them comes along, unless they took it out.
        let alone = InFront.shared.leftOut
        let moment: Task<ScreenMoment, Never>? = alone ? Task { ScreenMoment(world: await WorldState.shared.reading(app: false)) } : nil
        if let g = group { GroupChats.shared.post(text, to: g, attachments: files); return }
        // While the agent works, a message steers the current run (after the current step).
        if session.isBusy { session.steer(text.isEmpty ? "See the attached files." : text, attachments: files, moment: moment, about: subject.map { "\($0). \(shows ?? "")" }); return }
        session.run(text.isEmpty ? "Take a look at the attached file\(files.count == 1 ? "" : "s")." : text,
                    context: subject.map { "The user is asking about \($0). \(shows ?? "")" }, asGoal: goal, attachments: files, keepThread: true, moment: moment, about: subject)
    }

    /// Stops what is running in the chat in view. False when nothing is.
    func stopWhatShows() -> Bool {
        guard route == .chat else { return false }
        if let g = group { guard g.busy else { return false }; GroupChats.shared.stop(g); return true }
        guard session.isBusy else { return false }
        session.cancel(); return true
    }

    func newChat() { groupID = nil; guard !session.isBusy else { return }; session.startNewConversation(); session.steps = []; session.finalText = "" }

    func attach(_ urls: [URL]) { pendingAttachments += urls.map(\.path).filter { !pendingAttachments.contains($0) } }
}

struct ChatRootView: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var crew = Crew.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            page.padding(.leading, WindowRail.width).padding([.top, .trailing, .bottom], 8)
            if controller.over == .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { controller.closeOver() }
                BackgroundList(controller: controller)
                    .padding(.leading, 90).padding(.bottom, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .transition(.pop(UnitPoint(x: 0, y: 0.85)))
            }
            WindowRail(controller: controller).environment(\.onGlass, true)
        }
        .ignoresSafeArea()
        .background { WindowSheet() }
        .onExitCommand { if controller.over != nil { controller.closeOver() } }
    }

    private var page: some View {
        let sheet = RoundedRectangle(cornerRadius: 19, style: .continuous)
        return ZStack {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if controller.over == .details, controller.route == .chat, controller.group == nil {
                Scrim().onTapGesture { controller.closeOver() }.transition(.opacity.animation(.easeOut(duration: 0.25)))
                AgentDetails(controller: controller, agent: controller.agent).id(controller.agentID)
                    .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .transition(.slideIn)
            }
        }
        .background(DS.page)
        .clipShape(sheet)
        .overlay { sheet.strokeBorder(DS.line, lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
    }

    @ViewBuilder private var content: some View {
        switch controller.route {
        case .chat:
            HStack(spacing: 0) {
                Group {
                    if let g = controller.group { GroupChatView(controller: controller, room: g).id(g.id) }
                    else { AgentChat(controller: controller, session: controller.session).id(controller.agentID) }
                }
                .frame(minWidth: 420, maxWidth: .infinity)
                if controller.canvasVisible {
                    // The canvas floats as an inset sheet beside the chat, not a split pane.
                    CanvasView(conversationIDs: controller.group.map { Array($0.conversations.values) } ?? [controller.session.conversationID],
                               controller: controller) { withAnimation(Motion.sheet) { controller.canvasVisible = false } }
                        .background(DS.tile)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(DS.line, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.07), radius: 24, x: -4, y: 8)
                        .padding(.vertical, 10).padding(.trailing, 10)
                        .frame(minWidth: 380, idealWidth: 540, maxWidth: .infinity)
                        .transition(.slideIn)
                }
            }
        case .dashboard: DashboardPage()
        case .connectors: ConnectorsPage()
        case .settings: SettingsPage(model: controller.settingsModel, controller: controller)
        case .tasks: TasksPage()
        case .memory: MemoryPage(controller: controller)
        case .activity: ActivityPage(controller: controller)
        }
    }
}

/// Dims the page behind a sheet.
struct Scrim: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { (scheme == .dark ? Color.black.opacity(0.36) : Color(red: 0.04, green: 0.04, blue: 0.08).opacity(0.10)).contentShape(Rectangle()) }
}

/// The window itself: glass with the desktop behind it, tinted just enough to read on.
private struct WindowSheet: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        let tint = (dark ? Color(red: 0.086, green: 0.086, blue: 0.125) : Color(red: 0.925, green: 0.933, blue: 0.98)).opacity(solid ? 1 : dark ? 0.5 : 0.34)
        Group {
            if solid { tint } else { Rectangle().fill(.ultraThinMaterial).overlay(tint) }
        }
        .ignoresSafeArea()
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
