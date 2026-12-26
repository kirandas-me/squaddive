import AppKit
import SwiftUI

/// The pages of the single main window. Chats and work come first; setup lives in Settings.
enum MainRoute: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard", chat = "Chats", tasks = "Tasks", memory = "Memory", agents = "Agents", activity = "Activity", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .chat: return "bubble.left.and.bubble.right"
        case .tasks: return "checklist"
        case .memory: return "brain"
        case .agents: return "person.3"
        case .activity: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
    var shortcut: String {
        switch self {
        case .dashboard: return "0"
        case .chat: return "1"
        case .tasks: return "2"
        case .memory: return "3"
        case .agents: return "4"
        case .activity: return "5"
        case .settings: return ","
        }
    }
}

enum ActivityTab: String, CaseIterable { case runs = "Runs", files = "Files" }
enum MemoryTab: String, CaseIterable { case knowledge = "Knowledge", people = "People" }

/// A place in the window: a page, and the tab to open on it. `named` understands the words people and agents use.
struct Destination {
    var route: MainRoute
    var settings: SettingsTab? = nil
    var activity: ActivityTab? = nil
    var memory: MemoryTab? = nil

    var label: String { settings?.rawValue ?? activity?.rawValue ?? memory?.rawValue ?? route.rawValue }

    static func named(_ name: String) -> Destination? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if let r = MainRoute.allCases.first(where: { $0.rawValue.lowercased() == n || "\($0)" == n }) { return Destination(route: r) }
        if let t = SettingsTab.allCases.first(where: { $0.rawValue.lowercased() == n || "\($0)" == n }) { return Destination(route: .settings, settings: t) }
        switch n {
        case "home", "widgets": return Destination(route: .dashboard)
        case "conversation", "canvas": return Destination(route: .chat)
        case "board", "task board", "schedule", "goals": return Destination(route: .tasks)
        case "graph", "knowledge", "knowledge graph": return Destination(route: .memory, memory: .knowledge)
        case "people", "contacts": return Destination(route: .memory, memory: .people)
        case "crew": return Destination(route: .agents)
        case "files", "documents", "artifacts": return Destination(route: .activity, activity: .files)
        case "audit", "runs", "log", "history": return Destination(route: .activity, activity: .runs)
        case "plugins", "skills", "mcp": return Destination(route: .settings, settings: .extensions)
        case "spend", "costs": return Destination(route: .settings, settings: .usage)
        case "secrets", "passwords": return Destination(route: .settings, settings: .vault)
        case "preferences", "shortcuts": return Destination(route: .settings, settings: .general)
        default: return nil
        }
    }
}

// MARK: Sidebar navigation

struct SidebarNavItem: View {
    let route: MainRoute
    var badge: Int = 0
    @ObservedObject var controller: ChatWindowController
    @State private var hover = false

    var body: some View {
        let on = controller.route == route
        Button { controller.go(route) } label: {
            HStack(spacing: 9) {
                Image(systemName: route.symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(on ? DS.accent : DS.ink2)
                    .frame(width: 18)
                Text(route.rawValue)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(on ? DS.ink : DS.ink2)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(on ? .white : DS.ink2)
                        .padding(.horizontal, 6).frame(minWidth: 18, minHeight: 17)
                        .background(Capsule().fill(on ? DS.accent : DS.ink.opacity(0.07)))
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.tile)
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                } else if hover {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DS.ink.opacity(0.045))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("\(route.rawValue) (⌘\(route.shortcut))")
    }
}

/// Bottom of the sidebar: who is working, the model, today's spend and settings.
struct SidebarFooter: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var settings = Settings.shared
    @ObservedObject var crew = Crew.shared
    @ObservedObject var spend = Spend.shared
    @ObservedObject private var gateway = Gateway.shared

    var body: some View {
        let busy = crew.busySessions.count
        HStack(spacing: 9) {
            SquadDiveOrb(phase: busy == 0 ? .idle : .acting, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.modelName(settings.model)).lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink)
                HStack(spacing: 4) {
                    StatusDot(color: busy == 0 ? DS.green : DS.accent, pulse: busy > 0, size: 5)
                    Text(busy == 0 ? "Ready" : "\(busy) working").font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.ink2)
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 4)
            Button { controller.go(.settings, settingsTab: .usage) } label: {
                Text(String(format: "$%.2f", spend.today) + (spend.unpricedToday > 0 ? "+" : "")).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(spend.blocked(agentID: crew.chief.id) != nil ? DS.red : DS.ink2)
                    .padding(.horizontal, 7).frame(height: 22)
                    .background(Capsule().fill(DS.ink.opacity(0.05)))
            }
            .buttonStyle(.plain).help(spend.unpricedToday > 0 ? "Spent today, plus \(spend.unpricedToday) calls to models with an unknown price — open Usage" : "Spent today — open Usage")
            let waiting = gateway.pending.count   // people asking to pair on a channel
            Button { controller.go(.settings, settingsTab: waiting > 0 ? .channels : nil) } label: { Image(systemName: "gearshape") }
                .buttonStyle(.icon(26, active: controller.route == .settings))
                .overlay(alignment: .topTrailing) { if waiting > 0 { StatusDot(color: DS.accent, size: 6).padding(3) } }
                .help(waiting > 0 ? "\(waiting) waiting to pair in Channels" : "Settings (⌘,)")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .tile(radius: 12)
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 6)
    }

    static func modelName(_ id: String) -> String {
        if Settings.allModels.contains(where: { $0.id == id }) { return Settings.shortLabel(id).replacingOccurrences(of: "Claude ", with: "") }
        if Settings.provider(of: id).isOther { return ModelCatalog.shared.name(id) }
        if Settings.provider(of: id) == .openai { return id.replacingOccurrences(of: "gpt", with: "GPT") }
        return id.replacingOccurrences(of: "claude-", with: "").split(separator: "-").enumerated()
            .map { $0.offset == 0 ? $0.element.capitalized : String($0.element) }.joined(separator: " ")
            .replacingOccurrences(of: #"(\d) (\d)"#, with: "$1.$2", options: .regularExpression)
    }
}

// MARK: Pages

private struct EmbeddedPageKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set when a page is shown as a tab of another one: it drops its title and scroller and keeps its subtitle and actions.
    var embeddedPage: Bool {
        get { self[EmbeddedPageKey.self] }
        set { self[EmbeddedPageKey.self] = newValue }
    }
}

/// The standard page: a title row and a scrolling column. Header and content share one centered column, so
/// actions line up with the content's right edge instead of drifting to the window's edge on wide windows.
struct PageScaffold<Content: View, Actions: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content
    static var columnWidth: CGFloat { DS.column }
    @Environment(\.embeddedPage) private var embedded

    var body: some View {
        if embedded { tab } else { page }
    }

    private var tab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(subtitle).text(.body, DS.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                actions().buttonStyle(.pill).controlSize(.small)
            }
            content()
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).text(.title)
                        if !subtitle.isEmpty {
                            Text(subtitle).text(.body, DS.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.numericText())
                        }
                    }
                    Spacer(minLength: 12)
                    actions()
                        .buttonStyle(.pill)
                        .controlSize(.small)
                }
                .padding(.top, 44).padding(.bottom, 22)
                VStack(alignment: .leading, spacing: 16) { content() }
                    .padding(.bottom, 36)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: Self.columnWidth + 64, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
    }
}

struct SettingsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        PageScaffold(title: "Settings", actions: {
            PillTabs(selection: $model.tab, options: SettingsTab.allCases.map { ($0, $0.rawValue) })
        }) {
            Group {
                switch model.tab {
                case .general: GeneralTab()
                case .extensions: ExtensionsPage()
                case .channels: ChannelsPage()
                case .vault: VaultPage()
                case .usage: UsagePage()
                case .permissions: AccessMapView()
                }
            }
            .environment(\.embeddedPage, true)
        }
    }
}

/// What the crew did: every run with its steps and undo, and every file it made or changed.
struct ActivityPage: View {
    @ObservedObject var controller: ChatWindowController
    var body: some View {
        switch controller.activityTab {
        case .runs: AuditPage(controller: controller)
        case .files: FilesPage(controller: controller)
        }
    }
}

struct ActivityTabs: View {
    @ObservedObject var controller: ChatWindowController
    var body: some View { PillTabs(selection: $controller.activityTab, options: ActivityTab.allCases.map { ($0, $0.rawValue) }) }
}

struct AgentsPage: View {
    @ObservedObject var crew = Crew.shared
    var body: some View {
        PageScaffold(title: "Agents", subtitle: "\(crew.agents.count == 1 ? "One agent, with its" : "\(crew.agents.count) agents, each with their") own soul, memory, model and permissions",
                     actions: { EmptyView() }) {
            CrewTab()
        }
    }
}

struct MemoryPage: View {
    @ObservedObject var controller: ChatWindowController
    var body: some View {
        switch controller.memoryTab {
        case .knowledge: KnowledgePage(controller: controller)
        case .people: PeoplePage(controller: controller)
        }
    }
}

struct MemoryTabs: View {
    @ObservedObject var controller: ChatWindowController
    var body: some View { PillTabs(selection: $controller.memoryTab, options: MemoryTab.allCases.map { ($0, $0.rawValue) }) }
}

struct KnowledgePage: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var memory = MemoryStore.shared
    @ObservedObject var crew = Crew.shared
    @State private var query = ""
    @State private var graphMode = 0
    @State private var result = ""

    var body: some View {
        PageScaffold(title: "Memory",
                     subtitle: "\(memory.nodes.count) facts · \(memory.edges.count) links · " +
                        (memory.lastDream.map { "dreamt \($0.formatted(.relative(presentation: .named)))" } ?? "hasn't dreamt yet"),
                     actions: {
                         HStack(spacing: 8) {
                             if !result.isEmpty { Text(result).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1).frame(maxWidth: 260) }
                             Menu {
                                 Button("Open folder") { NSWorkspace.shared.open(memory.knowledgeDir) }
                                 Menu("Backups") {
                                     let list = memory.backups
                                     if list.isEmpty { Text("No backups yet") }
                                     ForEach(list.prefix(15), id: \.self) { b in
                                         Button("Restore \(b.lastPathComponent)") { result = memory.restore(b) }
                                     }
                                 }
                             } label: { Image(systemName: "ellipsis") }
                             .menuIndicator(.hidden).fixedSize().help("Folder and backups")
                             Button { Task { result = await memory.dream() } } label: {
                                 Label(memory.dreaming ? "Dreaming…" : "Dream now", systemImage: "moon")
                             }
                             .fixedSize().disabled(memory.dreaming)
                             MemoryTabs(controller: controller)
                         }
                         .controlSize(.small)
                     }) {
            card("Knowledge graph", subtitle: "People, places, projects and facts — learned automatically from conversations, kept with their history") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(DS.ink2)
                        TextField("Filter facts", text: $query).textFieldStyle(.plain).font(.system(size: 12.5))
                        PillTabs(selection: $graphMode, options: [(0, "Map"), (1, "List"), (2, "History")], small: true)
                        if memory.extracting { ProgressView().controlSize(.mini).help("Learning from recent conversations") }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(DS.board))
                    if graphMode == 0 { KnowledgeGraphView(filter: query).frame(height: 580) }
                    if graphMode == 2 { GraphHistoryView() }
                    let list = graphMode == 1 ? nodes : []
                    if graphMode == 1 && list.isEmpty {
                        Text(query.isEmpty ? "No knowledge yet." : "No matches.").font(.system(size: 12)).foregroundStyle(DS.ink2)
                    }
                    ForEach(list.prefix(150)) { n in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(n.name).font(.system(size: 12.5, weight: .medium))
                                Text(n.type).font(.system(size: 10.5)).foregroundStyle(DS.ink2)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                                if n.owner != nil { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(DS.ink3) }
                                Spacer()
                                Text(n.updated.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(DS.ink3)
                            }
                            if !n.summary.isEmpty { Text(n.summary).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(3) }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            card("Core memory", subtitle: "What every agent starts with — consolidated by dreaming") {
                Text(memory.coreMemory.isEmpty ? "Nothing consolidated yet. Dreaming runs nightly or after lots of activity." : memory.coreMemory)
                    .font(.system(size: 12.5)).foregroundStyle(memory.coreMemory.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
            }

            card("Agent notes", subtitle: "Each agent's MEMORY.md and dated daily logs") {
                VStack(spacing: 0) {
                    ForEach(crew.agents) { a in
                        HStack(spacing: 10) {
                            AgentMark(agent: a, size: 13).frame(width: 100, alignment: .leading)
                                            Text(a.memory.isEmpty ? "No notes yet" : a.memory.trimmingCharacters(in: .whitespacesAndNewlines)
                                .split(separator: "\n").last.map(String.init) ?? "")
                                .font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1)
                            Spacer()
                            let rules = crew.learnedRules(a.id).count
                            if rules > 0 { Text("\(rules) rule\(rules == 1 ? "" : "s")").font(.system(size: 10.5)).foregroundStyle(DS.ink2).help(crew.learnedRules(a.id).joined(separator: "\n")) }
                            Text("\(a.memory.count * 100 / Crew.memoryLimit)%").font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(a.memory.count > Crew.memoryLimit * 9 / 10 ? DS.amber : Color.secondary).help("MEMORY.md: \(a.memory.count)/\(Crew.memoryLimit) characters")
                            if a.privateMemory { Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(DS.ink2).help("Private memory") }
                            Button { NSWorkspace.shared.open(memory.memoryDir(a.id)) } label: { Image(systemName: "folder") }
                                .buttonStyle(.borderless).help("Open \(a.name)'s memory folder")
                        }
                        .padding(.vertical, 7)
                        if a.id != crew.agents.last?.id { Divider().opacity(0.4) }
                    }
                }
            }


            if !memory.lastDreamSummary.isEmpty {
                card("Last dream", subtitle: "") {
                    Text(memory.lastDreamSummary).font(.system(size: 12)).foregroundStyle(DS.ink2).textSelection(.enabled)
                }
            }
        }
    }

    private var nodes: [KGNode] {
        let all = memory.nodes.sorted { $0.updated > $1.updated }
        guard !query.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.summary.localizedCaseInsensitiveContains(query) || $0.type.localizedCaseInsensitiveContains(query) }
    }

    private func card<C: View>(_ title: String, subtitle: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).text(.headline)
                if !subtitle.isEmpty { Text(subtitle).text(.caption, DS.ink3) }
            }
            content()
        }
        .board(padding: 16)
    }
}

// MARK: App menu

/// SquadDive is a regular app while it runs: an icon in the Mac's Dock, ⌘Tab, and a menu bar with the standard commands.
/// With "Show in the Mac's Dock" off, that lasts only while the main window is open.
@MainActor
final class MainMenu: NSObject, NSWindowDelegate {
    static let shared = MainMenu()
    weak var controller: ChatWindowController?

    var inDock: Bool {
        get { UserDefaults.standard.object(forKey: "showInMacDock") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "showInMacDock")
            let windowOpen = ChatWindowController.shared.isVisible
            NSApp.setActivationPolicy(newValue || windowOpen ? .regular : .accessory)
            // Changing the policy can drop the window behind others.
            if windowOpen { ChatWindowController.shared.show() }
        }
    }

    /// The number of things waiting for the user's OK, on the Dock icon.
    func badge(_ waiting: Int) {
        let label = waiting > 0 ? "\(waiting)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    func activate() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if NSApp.mainMenu?.item(withTitle: "View") == nil { NSApp.mainMenu = build() }
    }

    func windowWillClose(_ notification: Notification) {
        if !inDock { NSApp.setActivationPolicy(.accessory) }
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                      target: AnyObject? = nil, responder: Bool = false) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = responder ? nil : (target ?? self)
        return i
    }

    private func build() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            top.submenu = m
            main.addItem(top)
        }
        submenu(Brand.appName, [
            item("About \(Brand.appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp),
            item("Check for Updates…", #selector(checkForUpdates)),
            .separator(),
            item("Settings…", #selector(openSettings), ","),
            .separator(),
            item("Hide \(Brand.appName)", #selector(NSApplication.hide(_:)), "h", target: NSApp),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp),
            .separator(),
            item("Quit \(Brand.appName)", #selector(NSApplication.terminate(_:)), "q", target: NSApp),
        ])
        submenu("File", [
            item("New Chat", #selector(newChat), "n"),
            item("New Task", #selector(openTasks), "n", [.command, .shift]),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", responder: true),
        ])
        // Standard Edit items go to the first responder (text fields get copy/paste/undo for free).
        let edit: [NSMenuItem] = [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            { let i = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z"); i.keyEquivalentModifierMask = [.command, .shift]; return i }(),
            .separator(),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ]
        submenu("Edit", edit)
        submenu("View", [
            item("Chats", #selector(openChats), "1"),
            item("Tasks", #selector(openTasks), "2"),
            item("Memory", #selector(openMemory), "3"),
            item("Agents", #selector(openAgents), "4"),
            item("Activity", #selector(openActivity), "5"),
            item("Dashboard", #selector(openDashboard), "0"),
            .separator(),
            item("Toggle Sidebar", #selector(toggleSidebar), "s", [.command, .control]),
            item("Toggle Canvas", #selector(toggleCanvas), "c", [.command, .option]),
        ])
        submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", responder: true),
            item("Zoom", #selector(NSWindow.performZoom(_:)), "", responder: true),
        ])
        return main
    }

    @objc func newChat() { controller?.go(.chat); controller?.newChat() }
    @objc func openChats() { controller?.go(.chat) }
    @objc func openTasks() { controller?.go(.tasks) }
    @objc func openMemory() { controller?.go(.memory) }
    @objc func openAgents() { controller?.go(.agents) }
    @objc func openActivity() { controller?.go(.activity) }
    @objc func openDashboard() { controller?.go(.dashboard) }
    @objc func openSettings() { controller?.go(.settings) }
    @objc func checkForUpdates() { Updater.shared.check() }
    @objc func toggleSidebar() { withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { controller?.sidebarVisible.toggle() } }
    @objc func toggleCanvas() {
        controller?.go(.chat)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller?.canvasVisible.toggle() }
    }
}
