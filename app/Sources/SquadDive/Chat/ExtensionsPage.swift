import AppKit
import SwiftUI

/// Where Connectors is. Kept outside the page so a chat button can point into it, and it's still there on return.
@MainActor
final class ExtensionsNav: ObservableObject {
    static let shared = ExtensionsNav()
    @Published var tab: ExtensionsPage.Tab = .connectors
    @Published var place: ExtensionsPage.Place = .list
    @Published var query = ""

    func open(_ p: ExtensionsPage.Place) { withAnimation(Motion.soft) { place = p } }
}

/// The connectors page of the window.
struct ConnectorsPage: View {
    var body: some View {
        ScrollView {
            ExtensionsPage(titled: true).frame(maxWidth: 900).padding(.top, 34).padding(.horizontal, 28).padding(.bottom, 26).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }
}

/// Services to connect, skills and plugins. Opening one shows its own page in the same place.
struct ExtensionsPage: View {
    enum Tab: String, CaseIterable { case connectors = "Connectors", skills = "Skills", plugins = "Plugins" }

    /// What's on screen: the lists, or the page of one thing in them.
    enum Place: Hashable {
        case list, service(String), entry(Catalog.MCPEntry), custom, skill(SkillPage.Item)
    }

    /// With its name above, as a page of its own.
    var titled = false
    @ObservedObject private var nav = ExtensionsNav.shared
    @State private var adding = false
    @State private var note: String?
    @State private var overTitle = false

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
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                if titled { Text("Connectors").font(.system(size: 23, weight: .medium)).tracking(-0.6).foregroundStyle(DS.ink).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader) }
                Menu { addMenu } label: { LineIcon(.plus, size: 15).foregroundStyle(DS.ink2).frame(width: 30, height: 30).background(Circle().fill(DS.board)).contentShape(Circle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Add your own").accessibilityLabel("Add your own")
                    .opacity(overTitle || !titled ? 1 : 0)
                Spacer(minLength: 12)
                FindField(prompt: nav.tab == .connectors ? "Search \(Connector.all.count) services" : nav.tab == .skills ? "Search skills" : "Search plugins", text: $nav.query)
                SegmentSwitch(selection: $nav.tab, options: [(.connectors, "Services"), (.skills, "Skills")] + (nav.tab == .plugins ? [(.plugins, "Plugins")] : []))
            }
            .contentShape(Rectangle()).onHover { h in withAnimation(.easeOut(duration: 0.15)) { overTitle = h } }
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

    @ViewBuilder private var addMenu: some View {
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
        if nav.tab != .plugins { Divider(); Button("Plugins") { withAnimation(Motion.soft) { nav.tab = .plugins } } }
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

/// Two columns of cards, one on a narrow window. Things that need little room go three in a row.
struct ExtensionGrid<Content: View>: View {
    var small = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: small ? 240 : 320), spacing: 8)], spacing: 8, content: content)
    }
}

/// The name of a group of cards.
struct CardHeading<Accessory: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var accessory: () -> Accessory
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(DS.ink2) }
            Spacer(minLength: 0)
            accessory()
        }
        .padding(.leading, 4).accessibilityAddTraits(.isHeader)
    }
}

extension CardHeading where Accessory == EmptyView {
    init(_ title: String, detail: String? = nil) { self.init(title: title, detail: detail) { EmptyView() } }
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
    @Environment(\.displayScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous), lifted = hover && open != nil
        HStack(spacing: 13) {
            icon()
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink).lineLimit(1).frame(height: 18)
                Text(line).font(.system(size: 12)).foregroundStyle(warn ? DS.amber : DS.ink2).lineLimit(1).frame(height: 16).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.leading, 12).padding(.trailing, 10).frame(height: 58)
        .background(shape.fill(DS.tile).shadow(color: .black.opacity(lifted ? 0.08 : 0.03), radius: lifted ? 8 : 1, y: lifted ? 6 : 1))
        .overlay(shape.strokeBorder(DS.lineStrong, lineWidth: max(0.5, 1 / scale)))
        .offset(y: lifted && Motion.allowed ? -1 : 0)
        .contentShape(shape)
        .onTapGesture { open?() }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.2), value: hover)
        .help(line)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAction { open?() }
    }
}

/// Where a list is searched.
struct FindField: View {
    var prompt: String
    @Binding var text: String
    @FocusState private var typing: Bool
    var body: some View {
        HStack(spacing: 7) {
            LineIcon(.search, size: 14).foregroundStyle(DS.ink3)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(DS.ink).focused($typing).onExitCommand { text = ""; typing = false }
            if !text.isEmpty {
                Button { text = "" } label: { LineIcon(.close, size: 11).foregroundStyle(DS.ink2).iconHitArea(18) }.buttonStyle(.plain).help("Clear").accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 13).frame(minWidth: 110, idealWidth: 220, maxWidth: 220).frame(height: 34)
        .background(Capsule(style: .continuous).fill(DS.board)).contentShape(Capsule()).onTapGesture { typing = true }
    }
}

/// Two or three names side by side; the chosen one sits on a small tile that slides.
struct SegmentSwitch<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(Value, String)]
    @Namespace private var space
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                let on = value == selection
                Button { withAnimation(Motion.soft) { selection = value } } label: {
                    Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(on ? DS.ink : DS.ink2)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background {
                            if on {
                                Capsule(style: .continuous).fill(DS.tile).shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                                    .overlay(Capsule(style: .continuous).strokeBorder(DS.line, lineWidth: 0.5)).matchedGeometryEffect(id: "on", in: space)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(Capsule(style: .continuous).fill(DS.board)).fixedSize()
    }
}

/// The round button at the end of a row: add, busy, or done.
struct RowAction: View {
    enum State { case add, busy, done }
    var state: State
    var help: String
    var act: () -> Void
    @SwiftUI.State private var over = false

    var body: some View {
        ZStack {
            switch state {
            case .add:
                Button(action: act) { LineIcon(.plus, size: 16).foregroundStyle(over ? DS.ink : DS.ink2).frame(width: 30, height: 30).background(Circle().fill(over ? DS.well : .clear)).contentShape(Circle()) }
                    .buttonStyle(.plain).onHover { over = $0 }.help(help).accessibilityLabel(help).transition(.blurFade)
            case .busy: ProgressView().controlSize(.small).transition(.blurFade)
            case .done:
                Image(systemName: "checkmark").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(DS.ink3).transition(.blurFade)
                    .accessibilityLabel("Added")
            }
        }
        .frame(width: 30, height: 30)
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
        VStack(alignment: .leading, spacing: 20) {
            if searching {
                let found = Connector.matching(query)
                let own = mine.filter { $0.connector == nil && $0.name.localizedCaseInsensitiveContains(query) }
                if !own.isEmpty { section("Connected", small: true) { ForEach(own) { serviceRow($0) } } }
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
                if !mine.isEmpty { section("Connected", small: true) { ForEach(mine) { serviceRow($0) } } }
                VStack(alignment: .leading, spacing: 8) {
                    // The heading is also how to see one kind of service.
                    Menu {
                        Picker("Show", selection: $category.animation(Motion.soft)) {
                            Text("Popular").tag(Connector.Category?.none)
                            ForEach(Connector.Category.allCases, id: \.self) { Text($0.rawValue).tag(Connector.Category?.some($0)) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } label: {
                        HStack(spacing: 5) {
                            Text(category?.rawValue ?? "Popular").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink)
                            LineIcon(.down, size: 11).foregroundStyle(DS.ink3)
                        }
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(.leading, 4).help("Show one kind of service")
                    ExtensionGrid {
                        ForEach(category == nil ? Connector.featured.compactMap(Connector.find).filter { !connected.contains($0.id) } : Connector.all.filter { $0.category == category }) { row($0, connected) }
                    }
                    .id(category).transition(.blurFade)
                    Text("Every agent can use what you connect. You can also just ask one of them to connect something.")
                        .font(.system(size: 12)).foregroundStyle(DS.ink2).padding(.leading, 4)
                }
            }
        }
        .task(id: query) {
            guard searching else { cat.mcpResults = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { await cat.searchMCP(query) }
        }
    }

    private func section<C: View>(_ title: String, detail: String? = nil, small: Bool = false, @ViewBuilder _ rows: @escaping () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CardHeading(title, detail: detail)
            ExtensionGrid(small: small, content: rows)
        }
    }

    private func row(_ c: Connector, _ connected: Set<String>) -> some View {
        ExtensionRow(title: c.name, line: c.line, open: { open(.service(c.id)) }) { Logo(c, size: 36) } trailing: {
            RowAction(state: connections.busy(c.id) ? .busy : connected.contains(c.id) ? .done : .add, help: "Connect \(c.name)") {
                open(.service(c.id))
                if c.readyToConnect { Task { await connections.connect(c) } }
            }
        }
    }

    private func serviceRow(_ s: Connections.Service) -> some View {
        let state = Health(s, hub)
        return ExtensionRow(title: s.name, line: state.line, warn: state.color == DS.amber, open: { open(.service(s.id)) }) {
            if let c = s.connector { Logo(c, size: 36) } else { Logo(name: s.name, size: 36) }
        } trailing: {
            StatusDot(color: state.color, pulse: state.working, size: 8).padding(.trailing, 6)
        }
    }

    private func entryRow(_ e: Catalog.MCPEntry) -> some View {
        ExtensionRow(title: e.title, line: e.description, open: { open(.entry(e)) }) { Logo(name: e.title, url: e.icon, size: 36) } trailing: {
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
            line = Connections.usesKey(a.servers[0]) ? "The key stopped working" : "Needs you to sign in again"; color = DS.amber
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
