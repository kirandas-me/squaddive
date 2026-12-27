import AppKit
import SwiftUI

/// Where Settings › Extensions is. Kept outside the page so a chat button can point into it, and it's still there on return.
@MainActor
final class ExtensionsNav: ObservableObject {
    static let shared = ExtensionsNav()
    @Published var tab: ExtensionsPage.Tab = .connectors
    @Published var place: ExtensionsPage.Place = .list
    @Published var query = ""

    func open(_ p: ExtensionsPage.Place) { withAnimation(Motion.soft) { place = p } }
}

/// Settings › Extensions: services to connect, skills and plugins. Opening one shows its own page in the same place.
struct ExtensionsPage: View {
    enum Tab: String, CaseIterable { case connectors = "Connectors", skills = "Skills", plugins = "Plugins" }

    /// What's on screen: the lists, or the page of one thing in them.
    enum Place: Hashable {
        case list, service(String), entry(Catalog.MCPEntry), custom, skill(SkillPage.Item)
    }

    @ObservedObject private var nav = ExtensionsNav.shared
    @State private var adding = false
    @State private var note: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch nav.place {
            case .list: list.transition(.blurFade)
            case .service(let id): ServicePage(id: id, back: back).id(id).transition(.rise)
            case .entry(let e): EntryPage(entry: e, open: open, back: back).transition(.rise)
            case .custom: CustomConnectorPage(open: open, back: back).transition(.rise)
            case .skill(let s): SkillPage(item: s, back: back).transition(.rise)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ScrollMemory(page: nav.place == .list ? "list" : "detail"))
    }

    private func open(_ p: Place) { nav.open(p) }
    private func back() { open(.list) }

    private var list: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                PillTabs(selection: $nav.tab, options: Tab.allCases.map { ($0, $0.rawValue) })
                Spacer(minLength: 12)
                SearchField(prompt: nav.tab == .connectors ? "Search services" : nav.tab == .skills ? "Search skills" : "Search plugins", text: $nav.query)
                    .frame(maxWidth: 230)
                Menu {
                    switch nav.tab {
                    case .connectors:
                        Button("Add your own…") { open(.custom) }
                        Button("Import from Claude", action: importServers)
                    case .skills:
                        Button("From GitHub or a folder…") { withAnimation(Motion.soft) { adding.toggle() } }
                        Button("Open skills folder") { NSWorkspace.shared.open(Extensions.shared.skillsDir) }
                    case .plugins:
                        Button("Add plugins or a marketplace…") { withAnimation(Motion.soft) { adding.toggle() } }
                    }
                } label: { Label("Add", systemImage: "plus") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill).fixedSize()
            }
            if let note { Notice(text: note, ok: true) { withAnimation(Motion.soft) { self.note = nil } } }
            Group {
                switch nav.tab {
                case .connectors: ConnectorList(query: nav.query, open: open)
                case .skills: SkillList(query: nav.query, adding: $adding, open: open)
                case .plugins: PluginList(query: nav.query, adding: $adding)
                }
            }
            .id(nav.tab).transition(.blurFade)
        }
        .onChange(of: nav.tab) { _, _ in nav.query = ""; adding = false; note = nil }
    }

    private func importServers() {
        let n = Extensions.shared.importFromClaude()
        withAnimation(Motion.soft) { note = n == 0 ? "Nothing new to import from Claude." : "Imported \(n) connector\(n == 1 ? "" : "s") from Claude." }
    }
}

/// Keeps the place in a long list while one of its items is open, and starts every item at the top.
private struct ScrollMemory: NSViewRepresentable {
    var page: String
    final class Coordinator { var page = ""; var kept: CGFloat = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let c = context.coordinator
        guard c.page != page else { return }
        let first = c.page.isEmpty
        c.page = page
        guard !first, let scroll = v.enclosingScrollView else { return }
        if page == "detail" { c.kept = scroll.contentView.bounds.origin.y }
        let y = page == "list" ? c.kept : 0
        DispatchQueue.main.async {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

// MARK: - Shared pieces

/// Two columns of rows, one on a narrow window.
struct ExtensionGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 8)], spacing: 8, content: content)
    }
}

/// One thing to connect or install: its picture, name and one line, with what can be done at the end.
struct ExtensionRow<Icon: View, Trailing: View>: View {
    var title: String
    var line: String
    var warn = false
    var open: (() -> Void)?
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var trailing: () -> Trailing
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).text(.bodyMedium).lineLimit(1)
                Text(line).text(.caption, warn ? DS.amber : DS.ink2).lineLimit(1).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.leading, 11).padding(.trailing, 10).frame(height: 56)
        .tile(radius: 14, hover: hover)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { open?() }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(line)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAction { open?() }
    }
}

/// The round button at the end of a row: add, busy, or done.
struct RowAction: View {
    enum State { case add, busy, done }
    var state: State
    var help: String
    var act: () -> Void

    var body: some View {
        ZStack {
            switch state {
            case .add:
                Button(action: act) { Image(systemName: "plus") }.buttonStyle(.icon(26)).help(help).accessibilityLabel(help).transition(.blurFade)
            case .busy: ProgressView().controlSize(.small).transition(.blurFade)
            case .done:
                Image(systemName: "checkmark").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(DS.ink3).transition(.blurFade)
                    .accessibilityLabel("Added")
            }
        }
        .frame(width: 26, height: 26)
        .animation(Motion.soft, value: state)
    }
}

/// A line about what just happened, with more under it when there's something to read.
struct Notice: View {
    var text: String
    var lines: [String] = []
    var ok: Bool
    var close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(ok ? DS.green : DS.amber)
            VStack(alignment: .leading, spacing: 4) {
                Text(text).text(.bodyMedium).fixedSize(horizontal: false, vertical: true)
                ForEach(lines.prefix(8), id: \.self) { Text($0).text(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if lines.count > 8 { Text("and \(lines.count - 8) more").text(.caption, DS.ink3) }
            }
            Spacer(minLength: 8)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.icon(20)).accessibilityLabel("Close")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .tile(radius: 14)
        .transition(.rise)
    }
}

/// The way back from one item's page to the list it came from.
struct BackButton: View {
    var title: String
    var back: () -> Void
    var body: some View {
        Button(action: back) { Label(title, systemImage: "chevron.left") }
            .buttonStyle(.pill(.quiet, small: true)).padding(.leading, -10)
            .keyboardShortcut(.cancelAction)
    }
}

/// The top of one item's page.
struct DetailHeader<Icon: View, Actions: View>: View {
    var title: String
    var line: String
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            icon()
            VStack(alignment: .leading, spacing: 4) {
                Text(title).text(.title).lineLimit(1)
                Text(line).text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            actions().controlSize(.regular)
        }
    }
}

// MARK: - Connectors

struct ConnectorList: View {
    var query: String
    var open: (ExtensionsPage.Place) -> Void
    @ObservedObject private var ext = Extensions.shared
    @ObservedObject private var hub = MCPHub.shared
    @ObservedObject private var cat = Catalog.shared
    @ObservedObject private var connections = Connections.shared
    @State private var category: Connector.Category?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let mine = connections.services(ext.servers), connected = Set(mine.map(\.id))
        VStack(alignment: .leading, spacing: 26) {
            if searching {
                let found = Connector.matching(query)
                let own = mine.filter { $0.connector == nil && $0.name.localizedCaseInsensitiveContains(query) }
                if !own.isEmpty { section("Connected") { ForEach(own) { serviceRow($0) } } }
                if !found.isEmpty { section("Services") { ForEach(found) { row($0, connected) } } }
                if !cat.mcpResults.isEmpty {
                    section("More", detail: "From the public MCP registry. We haven't checked these.") { ForEach(cat.mcpResults.prefix(40)) { entryRow($0) } }
                } else if cat.searchingMCP {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Searching the public registry").text(.caption) }
                } else if found.isEmpty && own.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "Nothing called “\(query)”", detail: "If the service has an MCP server, you can add it by its address.") {
                        Button("Add your own…") { open(.custom) }.buttonStyle(.pill)
                    }
                }
            } else {
                if !mine.isEmpty { section("Connected") { ForEach(mine) { serviceRow($0) } } }
                VStack(alignment: .leading, spacing: 16) {
                    PillTabs(selection: $category, options: [(nil, "Popular")] + Connector.Category.allCases.map { ($0, $0.rawValue) }, small: true)
                    ExtensionGrid {
                        ForEach(category == nil ? Connector.featured.compactMap(Connector.find) : Connector.all.filter { $0.category == category }) { row($0, connected) }
                    }
                    .id(category).transition(.blurFade)
                    if category == nil {
                        Text("\(Connector.all.count) services ready to connect, and thousands more by search. Every agent can use what you connect.").text(.caption, DS.ink3)
                    }
                }
            }
        }
        .task(id: query) {
            guard searching else { cat.mcpResults = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { await cat.searchMCP(query) }
        }
    }

    private func section<C: View>(_ title: String, detail: String? = nil, @ViewBuilder _ rows: @escaping () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title, detail: detail)
            ExtensionGrid(content: rows)
        }
    }

    private func row(_ c: Connector, _ connected: Set<String>) -> some View {
        ExtensionRow(title: c.name, line: c.line, open: { open(.service(c.id)) }) { Logo(c, size: 34) } trailing: {
            RowAction(state: connections.busy(c.id) ? .busy : connected.contains(c.id) ? .done : .add, help: "Connect \(c.name)") {
                open(.service(c.id))
                if c.readyToConnect { Task { await connections.connect(c) } }
            }
        }
    }

    private func serviceRow(_ s: Connections.Service) -> some View {
        let state = Health(s, hub)
        return ExtensionRow(title: s.name, line: state.line, warn: state.color == DS.amber, open: { open(.service(s.id)) }) {
            if let c = s.connector { Logo(c, size: 34) } else { Logo(name: s.name, size: 34) }
        } trailing: {
            StatusDot(color: state.color, pulse: state.working).padding(.trailing, 6)
        }
    }

    private func entryRow(_ e: Catalog.MCPEntry) -> some View {
        ExtensionRow(title: e.title, line: e.description, open: { open(.entry(e)) }) { Logo(name: e.title, url: e.icon, size: 34) } trailing: {
            RowAction(state: ext.servers.contains { $0.name == e.name } ? .done : .add, help: "Set up \(e.title)") { open(.entry(e)) }
        }
    }
}

extension Connector {
    /// Whether pressing + can start right away.
    @MainActor var readyToConnect: Bool { auth == .google ? GoogleAccount.shared.configured : oneClick && before == nil }
}

/// How a service or one of its accounts is doing, in a few words and a colour.
@MainActor
struct Health {
    var line: String
    var color: Color
    var working = false

    init(_ a: Connections.Account, _ hub: MCPHub) {
        guard a.on else { line = "Off"; color = DS.ink3; return }
        let clients = a.servers.compactMap { hub.clients[$0.name] }
        let tools = clients.reduce(0) { $0 + $1.tools.count }
        if clients.contains(where: \.needsAuth) {
            line = MCPAuth.token(for: a.id)?.isKey == true ? "The key stopped working" : "Needs you to sign in again"; color = DS.amber
        } else if let c = clients.first(where: { $0.status == "error" || $0.status == "stopped" }) {
            line = c.lastError.map { "Not working: \($0)" } ?? "Not working"; color = DS.red
        } else if clients.count < a.servers.count || clients.contains(where: { $0.status != "ready" }) {
            line = "Connecting"; color = DS.ink3; working = true
        } else { line = tools == 1 ? "1 tool" : "\(tools) tools"; color = DS.green }
    }

    init(_ s: Connections.Service, _ hub: MCPHub) {
        let all = s.accounts.map { Health($0, hub) }
        guard let first = all.first else { line = ""; color = DS.ink3; return }
        let worst = all.first { $0.color == DS.red } ?? all.first { $0.color == DS.amber } ?? all.first { $0.color == DS.green } ?? first
        color = worst.color; working = worst.working
        line = worst.color == DS.green ? (all.count > 1 ? "\(all.count) accounts" : s.accounts[0].label ?? first.line) : worst.line
    }
}

extension Connections {
    func busy(_ id: String) -> Bool {
        switch steps[id] { case .starting, .browser, .checking: return true; default: return false }
    }
}
