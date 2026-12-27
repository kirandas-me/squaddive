import AppKit
import SwiftUI

// MARK: - Skills

/// Installed skills, the popular ones, and a search over everything on skills.sh.
struct SkillList: View {
    var query: String
    @Binding var adding: Bool
    var open: (ExtensionsPage.Place) -> Void
    @ObservedObject private var ext = Extensions.shared
    @ObservedObject private var cat = Catalog.shared
    @ObservedObject private var installer = SkillInstaller.shared
    @State private var all = false

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let mine = ext.skills.filter { !searching || "\($0.name) \($0.description)".localizedCaseInsensitiveContains(query) }
        let popular = PopularSkill.all.filter { !searching || "\($0.name) \($0.title) \($0.line)".localizedCaseInsensitiveContains(query) }
        let known = Set(PopularSkill.all.map(\.id)), rest = cat.foundSkills.filter { !known.contains($0.id) }
        // Copies and experiments nobody uses only get in the way, unless there's nothing else.
        let used = rest.filter { $0.installs >= 100 }, found = used.isEmpty ? rest : used
        VStack(alignment: .leading, spacing: 26) {
            if adding {
                SourceForm(title: "Add skills", line: "From GitHub as owner/repo, or a folder on this Mac with a SKILL.md in it.", prompt: "owner/repo", choosesFolder: true) { s in
                    adding = false
                    await installer.addSource(s)
                }
            }
            if let n = installer.notice { Notice(text: n.text, lines: n.lines, ok: n.ok) { withAnimation(Motion.soft) { installer.notice = nil } } }
            if !mine.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "Installed", detail: mine.count > 6 ? "\(mine.count)" : nil) {
                        if mine.count > 6 { Button(all ? "Show fewer" : "Show all") { withAnimation(Motion.soft) { all.toggle() } }.buttonStyle(.pill(.quiet, small: true)) }
                    }
                    ExtensionGrid { ForEach(all ? mine : Array(mine.prefix(6))) { row(SkillPage.Item($0)) } }
                }
            }
            if !popular.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader("Popular")
                    ExtensionGrid { ForEach(popular) { row(SkillPage.Item($0)) } }
                }
            }
            if searching {
                if !found.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader("More", detail: "From skills.sh. We haven't checked these.")
                        ExtensionGrid { ForEach(found) { row(SkillPage.Item($0)) } }
                    }
                } else if cat.searchingSkills {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Searching skills.sh").text(.caption) }
                } else if mine.isEmpty && popular.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "Nothing called “\(query)”", detail: "Try a word for what it should do, or add one from GitHub.") {
                        Button("Add from GitHub…") { withAnimation(Motion.soft) { adding = true } }.buttonStyle(.pill)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use my Claude Code skills").text(.bodyMedium)
                        Text("Agents can also use what's in ~/.claude/skills.").text(.caption)
                    }
                    Spacer()
                    Toggle("Use my Claude Code skills", isOn: $ext.useClaudeSkills).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                .padding(.horizontal, 16).padding(.vertical, 12).tile(radius: 14)
            }
        }
        .task(id: query) {
            guard searching else { cat.foundSkills = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { await cat.searchSkills(query) }
        }
    }

    private func row(_ s: SkillPage.Item) -> some View {
        let there = ext.skills.contains { $0.name.caseInsensitiveCompare(s.name) == .orderedSame }
        return ExtensionRow(title: s.title, line: s.line, open: { open(.skill(s)) }) { SkillIcon(symbol: s.symbol, repo: s.repo, size: 34) } trailing: {
            HStack(spacing: 4) {
                if !there, s.installs > 0 { Text(PopularSkill.count(s.installs)).text(.caption, DS.ink3).help("\(s.installs.formatted()) installs on skills.sh") }
                RowAction(state: installer.busy.contains(s.id) ? .busy : there ? .done : .add, help: "Install \(s.title)") { Task { await installer.install(s) } }
            }
        }
    }
}

/// Installs skills, and says how it went on whichever page is open.
@MainActor
final class SkillInstaller: ObservableObject {
    static let shared = SkillInstaller()
    struct Message { var text: String, lines: [String] = [], ok = true }
    @Published var busy: Set<String> = []
    @Published var notice: Message?

    func install(_ s: SkillPage.Item) async {
        guard let repo = s.repo, busy.insert(s.id).inserted else { return }
        withAnimation(Motion.soft) { notice = nil }
        let (failure, warnings) = await Catalog.shared.installSkill(s.name, from: repo, path: s.path)
        busy.remove(s.id)
        report(failure, warnings, s.title)
    }

    func addSource(_ source: String) async {
        withAnimation(Motion.soft) { notice = Message(text: "Getting skills from \(source)…") }
        let (failure, warnings) = await Catalog.shared.installSkill(from: source)
        report(failure, warnings, "the skills from \(source)")
    }

    private func report(_ failure: String?, _ warnings: [String], _ what: String) {
        withAnimation(Motion.soft) {
            if let failure { notice = Message(text: "Couldn't install \(what)", lines: [failure], ok: false) }
            else if warnings.isEmpty { notice = Message(text: "Installed \(what). Agents can use it from their next message.") }
            else { notice = Message(text: "Installed \(what). Have a look at these first.", lines: warnings, ok: false) }
        }
    }
}

/// One skill: what it does, its instructions, and installing or removing it.
struct SkillPage: View {
    struct Item: Hashable, Identifiable {
        var id: String { (repo ?? "local") + "/" + name }
        var name: String, title: String, line: String, symbol: String
        var repo: String?
        var path = ""
        var installs = 0

        init(_ p: PopularSkill) { name = p.name; title = p.title; line = p.line; symbol = p.symbol; repo = p.repo; path = p.path; installs = p.installs }
        init(_ f: Catalog.FoundSkill) {
            name = f.name; title = Self.words(f.name); line = f.repo; symbol = "book.closed"; repo = f.repo; installs = f.installs
        }
        init(_ s: Extensions.Skill) {
            let known = PopularSkill.all.first { $0.name == s.name }
            name = s.name; title = known?.title ?? Self.words(s.name); line = known?.line ?? s.description.ifEmpty("No description")
            symbol = known?.symbol ?? "book.closed"; repo = known?.repo; path = known?.path ?? ""
        }

        /// "web-design-guidelines" as people would write it.
        static func words(_ name: String) -> String {
            let short: Set = ["ai", "api", "aws", "cli", "css", "csv", "html", "ios", "mcp", "pdf", "pr", "qa", "sdk", "seo", "sql", "ui", "ux"]
            let w = name.split { $0 == "-" || $0 == "_" }.map { short.contains($0.lowercased()) ? ($0.lowercased() == "ios" ? "iOS" : $0.uppercased()) : String($0) }.joined(separator: " ")
            return w.hasPrefix("iOS") ? w : w.prefix(1).uppercased() + w.dropFirst()
        }
    }

    let item: Item
    var back: () -> Void
    @ObservedObject private var ext = Extensions.shared
    @ObservedObject private var installer = SkillInstaller.shared
    @State private var text: String?
    @State private var loaded = false
    @State private var removing = false

    private var installed: Extensions.Skill? { ext.skills.first { $0.name.caseInsensitiveCompare(item.name) == .orderedSame } }

    var body: some View {
        let mine = installed, busy = installer.busy.contains(item.id)
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                BackButton(title: "Skills", back: back)
                DetailHeader(title: item.title, line: item.line) { SkillIcon(symbol: item.symbol, repo: item.repo, size: 56) } actions: {
                    if let mine {
                        HStack(spacing: 8) {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([mine.file ?? mine.dir]) }.buttonStyle(.pill)
                            if mine.source == "squaddive" { Button("Remove") { removing = true }.buttonStyle(.pill(.danger)) }
                        }
                    } else {
                        Button { Task { await installer.install(item) } } label: { HStack(spacing: 6) { if busy { ProgressView().controlSize(.mini) }; Text(busy ? "Installing" : "Install") } }
                            .buttonStyle(.pill(.primary)).disabled(busy)
                    }
                }
            }
            if let n = installer.notice { Notice(text: n.text, lines: n.lines, ok: n.ok) { withAnimation(Motion.soft) { installer.notice = nil } } }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("What agents are told")
                Group {
                    if let text { MarkdownView(text: Self.instructions(text), fontSize: 13).textSelection(.enabled).transition(.opacity) }
                    else if loaded { Text("Couldn't load the instructions. They're on its GitHub page.").text(.body, DS.ink2) }
                    else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading").text(.caption) } }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading).tile(radius: DS.rBoard)
            }
            HStack(spacing: 14) {
                if let repo = item.repo, let u = URL(string: "https://github.com/\(repo)") {
                    Link(destination: u) { Label(repo, systemImage: "arrow.up.right") }.buttonStyle(.pill(.quiet, small: true)).padding(.leading, -10)
                }
                Spacer()
                if let mine, mine.source.hasPrefix("plugin:") { Text("From the \(mine.source.dropFirst(7)) plugin").text(.caption, DS.ink3) }
                else if mine?.source == "claude" { Text("From ~/.claude/skills").text(.caption, DS.ink3) }
                else if item.installs > 0 { Text("\(item.installs.formatted()) installs on skills.sh").text(.caption, DS.ink3) }
            }
        }
        .task(id: item) {
            let t = await read()
            withAnimation(.easeOut(duration: 0.2)) { text = t; loaded = true }
        }
        .onDisappear { installer.notice = nil }
        .confirmationDialog("Remove \(item.title)?", isPresented: $removing) {
            Button("Move to Trash", role: .destructive) { if let mine = installed { Extensions.shared.removeSkill(mine) }; if item.repo == nil { back() } }
        } message: { Text("Agents stop using it. Its folder goes to the Trash, so you can put it back.") }
    }

    private func read() async -> String? {
        if let s = installed { return try? String(contentsOf: s.file ?? s.dir.appendingPathComponent("SKILL.md"), encoding: .utf8) }
        guard let repo = item.repo else { return nil }
        return await Catalog.shared.preview(item.name, from: repo, path: item.path)
    }

    /// The text without its header block.
    static func instructions(_ t: String) -> String {
        let lines = t.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return t }
        return lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Asks for a repository or folder to add.
struct SourceForm: View {
    var title: String, line: String, prompt: String
    var choosesFolder = false
    var add: (String) async -> Void
    @State private var source = ""
    @FocusState private var focused: Bool

    private var trimmed: String { source.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).text(.headline)
                Text(line).text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                TextField(prompt, text: $source).textFieldStyle(.tile).focused($focused).onSubmit(go)
                if choosesFolder { Button("Choose folder…", action: choose).buttonStyle(.pill) }
                Button("Add", action: go).buttonStyle(.pill(.primary)).disabled(trimmed.isEmpty)
            }
        }
        .board(padding: 20).transition(.rise).onAppear { focused = true }
    }

    private func go() { let s = trimmed; if !s.isEmpty { Task { await add(s) } } }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        if p.runModal() == .OK, let u = p.url { source = u.path }
    }
}

// MARK: - Plugins

/// Plugins bundle skills, connectors and agents. Installed ones first, then the marketplaces.
struct PluginList: View {
    var query: String
    @Binding var adding: Bool
    @ObservedObject private var ext = Extensions.shared
    @ObservedObject private var cat = Catalog.shared
    @State private var category: String?
    @State private var busy: Set<String> = []
    @State private var notice: SkillInstaller.Message?
    @State private var removing: Extensions.Plugin?
    @State private var shown = 40

    private func matches(_ s: String) -> Bool { query.trimmingCharacters(in: .whitespaces).isEmpty || s.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        let mine = ext.plugins.filter { matches("\($0.name) \($0.description)") }
        let groups = Dictionary(grouping: cat.plugins, by: \.category).sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key).prefix(6)
        let list = cat.plugins.filter { (category == nil || $0.category == category) && $0.source["kind"] != "command" && matches("\($0.name) \($0.description) \($0.author)") }
        VStack(alignment: .leading, spacing: 26) {
            if adding {
                SourceForm(title: "Add plugins", line: "A plugin or a marketplace on GitHub as owner/repo, or a plugin's folder on this Mac. Plugins can run code, so add ones you trust.", prompt: "owner/repo", choosesFolder: true) { s in
                    adding = false
                    await add(s)
                }
            }
            if let n = notice { Notice(text: n.text, lines: n.lines, ok: n.ok) { withAnimation(Motion.soft) { notice = nil } } }
            if !mine.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader("Installed")
                    ExtensionGrid {
                        ForEach(mine) { p in
                            ExtensionRow(title: SkillPage.Item.words(p.name), line: p.description) { icon(p.name, cat.plugins.first { $0.name == p.name }) } trailing: {
                                Toggle(p.name, isOn: Binding(get: { p.enabled }, set: { ext.setPlugin(p.name, enabled: $0) })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                                Menu {
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.dir]) }
                                    Button("Remove…", role: .destructive) { removing = p }
                                } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.icon(24)).fixedSize().accessibilityLabel("More")
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                if !cat.plugins.isEmpty {
                    PillTabs(selection: $category, options: [(nil, "All")] + groups.map { ($0, SkillPage.Item.words($0)) }, small: true)
                }
                if cat.plugins.isEmpty {
                    if cat.loadingPlugins { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading plugins").text(.caption) } }
                    else { EmptyState(symbol: "wifi.slash", title: "Couldn't load the marketplace", detail: "Check your connection and try again.") { Button("Try again") { Task { await cat.refreshPlugins() } }.buttonStyle(.pill) } }
                } else if list.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "No plugins match", detail: "Try another word, or add one from GitHub.") { EmptyView() }
                } else {
                    ExtensionGrid { ForEach(list.prefix(shown)) { p in row(p) } }
                    if list.count > shown { Button("Show more") { withAnimation(Motion.soft) { shown += 40 } }.buttonStyle(.pill).frame(maxWidth: .infinity) }
                }
            }
        }
        .onAppear { if cat.plugins.isEmpty, !cat.loadingPlugins { Task { await cat.refreshPlugins() } } }
        .onChange(of: category) { _, _ in shown = 40 }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Move to Trash", role: .destructive) { if let p = removing { ext.uninstallPlugin(p) } }
        } message: { Text("Its skills, connectors and agents go with it. The folder goes to the Trash, so you can put it back.") }
    }

    private func row(_ p: Catalog.MarketPlugin) -> some View {
        let there = ext.plugins.contains { $0.name == p.name }
        return ExtensionRow(title: SkillPage.Item.words(p.name), line: p.description, open: { if let u = URL(string: p.homepage), u.scheme == "https" { NSWorkspace.shared.open(u) } }) { icon(p.name, p) } trailing: {
            RowAction(state: busy.contains(p.id) ? .busy : there ? .done : .add, help: "Install \(p.name)") { install(p) }
        }
    }

    /// The service's logo when the plugin is for one, else its maker's picture.
    private func icon(_ name: String, _ p: Catalog.MarketPlugin?) -> Logo {
        let id = Connector.named(name)?.id ?? (Logos.named(name) != nil ? name : nil)
        let urls = [p?.source["url"], p?.homepage].compactMap { $0 }
        let owner = urls.lazy.compactMap { $0.contains("github.com/") ? Catalog.owner(of: $0.replacingOccurrences(of: ".git", with: "")) : nil }.first { $0 != "anthropics" }
        return Logo(name: name, id: id ?? (p?.author == "Anthropic" ? "anthropic" : nil), url: owner.flatMap(Catalog.picture), size: 34)
    }

    private func install(_ p: Catalog.MarketPlugin) {
        guard busy.insert(p.id).inserted else { return }
        withAnimation(Motion.soft) { notice = nil }
        Task {
            let (failure, warnings) = await cat.install(p)
            busy.remove(p.id)
            tell(failure, warnings, p.name)
        }
    }

    private func add(_ s: String) async {
        withAnimation(Motion.soft) { notice = .init(text: "Getting \(s)…") }
        let repo = s.replacingOccurrences(of: "https://github.com/", with: "").replacingOccurrences(of: ".git", with: "")
        if repo.split(separator: "/").count == 2, !repo.hasPrefix("/"), !repo.hasPrefix("~"),
           let u = URL(string: "https://raw.githubusercontent.com/\(repo)/HEAD/.claude-plugin/marketplace.json"),
           let (_, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 {
            if !cat.marketplaces.contains(repo) { cat.marketplaces.append(repo) }
            await cat.refreshPlugins()
            withAnimation(Motion.soft) { notice = .init(text: "Added the plugins from \(repo).") }
            return
        }
        let local = FileManager.default.fileExists(atPath: (s as NSString).expandingTildeInPath)
        let (failure, warnings) = await ext.installPlugin(from: local || s.contains("://") ? s : "https://github.com/\(repo).git")
        tell(failure, warnings, (s as NSString).lastPathComponent)
    }

    private func tell(_ failure: String?, _ warnings: [String], _ name: String) {
        withAnimation(Motion.soft) {
            if let failure { notice = .init(text: "Couldn't install \(name)", lines: [failure], ok: false) }
            else if warnings.isEmpty { notice = .init(text: "Installed \(name). Agents can use it from their next message.") }
            else { notice = .init(text: "Installed \(name). Have a look at these first.", lines: warnings, ok: false) }
        }
    }
}
