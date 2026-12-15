import AppKit
import SwiftUI

/// Browse and install MCP servers, plugins and skills, in one place (like Claude Code's /plugin and Codex's MCP list).
struct ExtensionsPage: View {
    enum Mode: String, CaseIterable { case discover = "Discover", installed = "Installed" }
    enum Kind: String, CaseIterable { case mcp = "MCP servers", plugins = "Plugins", skills = "Skills" }

    @ObservedObject var ext = Extensions.shared
    @ObservedObject var cat = Catalog.shared
    @State private var mode: Mode = .discover
    @State private var kind: Kind = .mcp
    @State private var query = ""
    @State private var category = "all"
    @State private var configuring: Catalog.MCPEntry?
    @State private var notice: Notice?
    @State private var busy: Set<String> = []
    @State private var newSource = ""

    struct Notice: Identifiable { let id = UUID(); let title: String; let lines: [String]; let ok: Bool }

    var body: some View {
        PageScaffold(title: "Extensions",
                     subtitle: "\(ext.servers.count) MCP servers · \(ext.skills.count) skills · \(ext.plugins.count) plugins — every agent can use them, and can install more itself",
                     actions: {
                         Picker("", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                             .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                     }) {
            if mode == .installed {
                ExtensionsTab()
            } else {
                discover
            }
        }
        .sheet(item: $configuring) { e in MCPSetupSheet(entry: e) { values in
            configuring = nil
            if let values { finish(Catalog.shared.install(e, values: values), [], what: e.title) }
        } }
        .alert(item: $notice) { n in
            Alert(title: Text(n.title), message: Text(n.lines.isEmpty ? "" : n.lines.prefix(12).joined(separator: "\n")), dismissButton: .default(Text("OK")))
        }
    }

    // MARK: Discover

    private var discover: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Picker("", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 320)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(kind == .mcp ? "Search the MCP registry (e.g. notion, postgres, figma)" : "Filter", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { if kind == .mcp { Task { await cat.searchMCP(query) } } }
                    if cat.searchingMCP || cat.loadingPlugins || cat.loadingSkills { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            }
            switch kind {
            case .mcp: mcpGrid
            case .plugins: pluginGrid
            case .skills: skillGrid
            }
        }
        .onChange(of: kind) { _, k in load(k) }
        .onAppear { load(kind) }
    }

    private func load(_ k: Kind) {
        query = ""; category = "all"
        if k == .plugins, cat.plugins.isEmpty { Task { await cat.refreshPlugins() } }
        if k == .skills, cat.remoteSkills.isEmpty { Task { await cat.refreshSkills() } }
    }

    private let columns = [GridItem(.adaptive(minimum: 250), spacing: 12)]

    private var mcpGrid: some View {
        let featured = Catalog.featuredMCP.filter { query.isEmpty || "\($0.name) \($0.description)".localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 14) {
            if !featured.isEmpty {
                SectionLabel("Featured")
                LazyVGrid(columns: columns, spacing: 12) { ForEach(featured) { mcpCard($0) } }
            }
            if !cat.mcpResults.isEmpty {
                SectionLabel("MCP registry · \(cat.mcpResults.count)")
                LazyVGrid(columns: columns, spacing: 12) { ForEach(cat.mcpResults) { mcpCard($0) } }
            } else if !query.isEmpty, !cat.searchingMCP {
                Hint("Press Return to search the official MCP registry for “\(query)”.")
            }
            customServer
        }
    }

    private func mcpCard(_ e: Catalog.MCPEntry) -> some View {
        let installed = ext.servers.contains { $0.name == e.name }
        var badges: [String] = [e.config.isRemote ? "REMOTE" : "LOCAL"]
        if !e.inputs.filter(\.required).isEmpty { badges.append("NEEDS KEY") }
        if e.needsOAuth { badges.append("OAUTH") }
        return ExtensionCard(icon: e.config.isRemote ? "cloud" : "server.rack", title: e.title, subtitle: e.name,
                             text: e.description, badges: badges, installed: installed, working: false, link: e.website) {
            if e.inputs.isEmpty { finish(cat.install(e, values: [:]), [], what: e.title) } else { configuring = e }
        }
    }

    private var customServer: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Add your own")
            Hint("Paste a command (npx -y @scope/server …) or an https:// URL in Installed › MCP servers, or import the servers you already use in Claude Desktop and Claude Code.")
            HStack {
                Button("Import from Claude") {
                    let n = ext.importFromClaude()
                    notice = Notice(title: n == 0 ? "Nothing new to import" : "Imported \(n) server\(n == 1 ? "" : "s")", lines: [], ok: true)
                }
                Button("Add manually…") { mode = .installed }
            }
        }
    }

    private var pluginGrid: some View {
        let cats = ["all"] + Array(Set(cat.plugins.map(\.category))).sorted()
        let list = cat.plugins.filter { (category == "all" || $0.category == category) &&
            (query.isEmpty || "\($0.name) \($0.description) \($0.author)".localizedCaseInsensitiveContains(query)) }
        return VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(cats, id: \.self) { c in
                        Button { category = c } label: {
                            Text(c.capitalized).font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(category == c ? Palette.accent.opacity(0.25) : Color.primary.opacity(0.06)))
                        }.buttonStyle(.plain)
                    }
                }
            }
            SectionLabel("\(list.count) plugins · \(cat.marketplaces.joined(separator: ", "))")
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(list) { p in
                    let installed = ext.plugins.contains { $0.name == p.name }
                    ExtensionCard(icon: "puzzlepiece.extension", title: p.name, subtitle: p.author.isEmpty ? p.category : "\(p.author) · \(p.category)",
                                  text: p.description, badges: p.source["kind"] == "command" ? ["CLI ONLY"] : [], installed: installed,
                                  working: busy.contains(p.id), link: p.homepage) {
                        busy.insert(p.id)
                        Task { let (err, w) = await cat.install(p); busy.remove(p.id); finish(err, w, what: p.name) }
                    }
                }
            }
            sourceAdder(placeholder: "Add a marketplace: owner/repo (with .claude-plugin/marketplace.json)") { s in
                if !cat.marketplaces.contains(s) { cat.marketplaces.append(s) }
                Task { await cat.refreshPlugins() }
            }
        }
    }

    private var skillGrid: some View {
        let list = cat.remoteSkills.filter { query.isEmpty || "\($0.name) \($0.description)".localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 14) {
            SectionLabel("\(list.count) skills · \(cat.skillSources.joined(separator: ", "))")
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(list) { s in
                    let installed = ext.skills.contains { $0.name == s.name }
                    ExtensionCard(icon: "book.closed", title: s.name, subtitle: s.source, text: s.description, badges: [],
                                  installed: installed, working: false, link: "") {
                        let (err, w) = cat.install(s); finish(err, w, what: s.name)
                    }
                }
            }
            sourceAdder(placeholder: "Add a skill source: owner/repo, a git URL, or a local folder with a SKILL.md") { s in
                Task {
                    busy.insert("skill-src")
                    let (err, w) = await cat.installSkill(from: s)
                    busy.remove("skill-src")
                    finish(err, w, what: s)
                }
            }
        }
    }

    private func sourceAdder(placeholder: String, _ add: @escaping (String) -> Void) -> some View {
        HStack {
            TextField(placeholder, text: $newSource).textFieldStyle(.roundedBorder)
            Button("Add") { let s = newSource.trimmingCharacters(in: .whitespaces); newSource = ""; add(s) }
                .disabled(newSource.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func finish(_ err: String?, _ warnings: [String], what: String) {
        if let err { notice = Notice(title: "Couldn't install \(what)", lines: [err], ok: false); return }
        notice = warnings.isEmpty
            ? Notice(title: "Installed \(what)", lines: ["Vetting found no risky patterns. Agents can use it from their next message."], ok: true)
            : Notice(title: "Installed \(what) — review \(warnings.count) warning\(warnings.count == 1 ? "" : "s")",
                     lines: warnings + ["", "It's installed; remove it in Installed if anything looks wrong."], ok: false)
    }
}

struct ExtensionCard: View {
    let icon: String, title: String, subtitle: String, text: String
    let badges: [String]
    let installed: Bool, working: Bool
    let link: String
    let install: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Palette.accent)
                    .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(Palette.accent.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if installed {
                    Label("Installed", systemImage: "checkmark").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.mint).labelStyle(.titleAndIcon)
                } else if working {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Install", action: install).controlSize(.small).buttonStyle(.borderedProminent).disabled(badges.contains("CLI ONLY"))
                }
            }
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                ForEach(badges, id: \.self) { Tag(text: $0, color: Color.primary.opacity(0.55)) }
                Spacer()
                if let url = URL(string: link), !link.isEmpty {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help(link)
                }
            }
        }
        .padding(12)
        .frame(minHeight: 128, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.075 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(hover ? 0.16 : 0.08), lineWidth: 0.8))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Collects the API keys / settings an MCP server needs before installing it.
struct MCPSetupSheet: View {
    let entry: Catalog.MCPEntry
    let done: ([String: String]?) -> Void
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up \(entry.title)").font(.system(size: 16, weight: .semibold))
            Text(entry.description).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(entry.inputs, id: \.key) { i in
                VStack(alignment: .leading, spacing: 4) {
                    Text(i.key + (i.required ? "" : " (optional)")).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    let b = Binding(get: { values[i.key] ?? i.defaultValue }, set: { values[i.key] = $0 })
                    if i.secret { SecureField(i.help, text: b).textFieldStyle(.roundedBorder) }
                    else { TextField(i.help, text: b).textFieldStyle(.roundedBorder) }
                }
            }
            Hint("Stored in ~/.friday/mcp.json (readable only by you) and passed to the server as \(entry.config.isRemote ? "headers" : "environment variables").")
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Install") { done(values) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(entry.inputs.contains { $0.required && (values[$0.key] ?? $0.defaultValue).trimmingCharacters(in: .whitespaces).isEmpty })
            }
        }
        .padding(22).frame(width: 460)
    }
}
