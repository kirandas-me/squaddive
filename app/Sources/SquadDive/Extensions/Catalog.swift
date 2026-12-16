import AppKit
import Foundation

/// Discover and install extensions, like Claude Code's /plugin and Codex's MCP setup:
/// - Plugins from Claude Code marketplaces (`.claude-plugin/marketplace.json` in a GitHub repo)
/// - MCP servers from the official MCP registry (registry.modelcontextprotocol.io) or a featured list
/// - Skills from GitHub repos that hold `SKILL.md` folders (e.g. anthropics/skills)
/// Everything installed is vetted first: risky patterns are reported, never silently run.
@MainActor
final class Catalog: ObservableObject {
    static let shared = Catalog()

    // MARK: Sources

    @Published var marketplaces: [String] = UserDefaults.standard.stringArray(forKey: "marketplaces") ?? ["anthropics/claude-plugins-official"] {
        didSet { UserDefaults.standard.set(marketplaces, forKey: "marketplaces") }
    }
    @Published var skillSources: [String] = UserDefaults.standard.stringArray(forKey: "skillSources") ?? ["anthropics/skills"] {
        didSet { UserDefaults.standard.set(skillSources, forKey: "skillSources") }
    }

    var cacheDir: URL { Brand.dataDir.appendingPathComponent("cache/catalog", isDirectory: true) }

    // MARK: Plugins

    struct MarketPlugin: Identifiable, Hashable {
        var id: String { marketplace + "/" + name }
        let name, description, category, author, homepage, marketplace: String
        let source: [String: String]     // normalized: kind = path | git | subdir | github | command
    }

    @Published var plugins: [MarketPlugin] = []
    @Published var loadingPlugins = false

    func refreshPlugins() async {
        loadingPlugins = true
        defer { loadingPlugins = false }
        var all: [MarketPlugin] = []
        for repo in marketplaces {
            guard let url = URL(string: repo.hasPrefix("http") ? repo : "https://raw.githubusercontent.com/\(repo)/HEAD/.claude-plugin/marketplace.json"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            for p in json["plugins"] as? [[String: Any]] ?? [] {
                var src: [String: String] = [:]
                if let s = p["source"] as? String { src = ["kind": "path", "path": s] }
                else if let s = p["source"] as? [String: Any] {
                    switch s["source"] as? String ?? "" {
                    case "url", "git": src = ["kind": "git", "url": s["url"] as? String ?? ""]
                    case "git-subdir": src = ["kind": "subdir", "url": s["url"] as? String ?? "", "path": s["path"] as? String ?? "", "ref": s["ref"] as? String ?? ""]
                    case "github": src = ["kind": "git", "url": "https://github.com/\(s["repo"] as? String ?? "").git"]
                    default: src = ["kind": "command"]
                    }
                }
                let author = (p["author"] as? [String: Any])?["name"] as? String ?? ""
                all.append(MarketPlugin(name: p["name"] as? String ?? "?", description: p["description"] as? String ?? "",
                                        category: p["category"] as? String ?? "other", author: author,
                                        homepage: p["homepage"] as? String ?? "", marketplace: repo, source: src))
            }
        }
        plugins = all
    }

    /// Installs a marketplace plugin. Returns (error, vetting warnings).
    func install(_ p: MarketPlugin) async -> (String?, [String]) {
        let ext = Extensions.shared
        let dest = ext.pluginsDir.appendingPathComponent(p.name)
        if FileManager.default.fileExists(atPath: dest.path) { return ("\(p.name) is already installed.", []) }
        let tmp = cacheDir.appendingPathComponent("tmp-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var from: URL
        switch p.source["kind"] ?? "" {
        case "path":
            guard let root = await checkout(p.marketplace.hasPrefix("http") ? "" : "https://github.com/\(p.marketplace).git", into: cacheDir.appendingPathComponent("mp-" + p.marketplace.replacingOccurrences(of: "/", with: "__")), refresh: true)
            else { return ("Couldn't download the marketplace \(p.marketplace).", []) }
            from = root.appendingPathComponent(p.source["path"] ?? "")
        case "git":
            guard let r = await checkout(p.source["url"] ?? "", into: tmp) else { return ("git clone failed for \(p.source["url"] ?? "")", []) }
            from = r
        case "subdir":
            guard let r = await checkout(p.source["url"] ?? "", into: tmp, ref: p.source["ref"]) else { return ("git clone failed for \(p.source["url"] ?? "")", []) }
            from = r.appendingPathComponent(p.source["path"] ?? "")
        default:
            return ("This plugin installs through a command-line tool SquadDive doesn't run.", [])
        }
        guard FileManager.default.fileExists(atPath: from.path) else { return ("Plugin folder not found in its source.", []) }
        do { try FileManager.default.copyItem(at: from, to: dest) } catch { return (error.localizedDescription, []) }
        try? FileManager.default.removeItem(at: dest.appendingPathComponent(".git"))
        let warnings = Self.vet(dest)
        if let blocked = quarantineIfDangerous(dest, warnings) { return (blocked, warnings) }
        ext.reload(); Crew.shared.load(); MCPHub.shared.sync()
        return (nil, warnings)
    }

    /// Shallow-clones (or refreshes) a git repo. Returns the folder, or nil on failure.
    private func checkout(_ url: String, into dir: URL, ref: String? = nil, refresh: Bool = false) async -> URL? {
        guard !url.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) {
            if refresh { _ = await Shell.run("git -C \(Tools.quote(dir.path)) pull --depth 1 --ff-only -q", timeout: 120) }
            return dir
        }
        let branch = (ref?.isEmpty == false) ? "--branch \(Tools.quote(ref!)) " : ""
        let r = await Shell.run("GIT_TERMINAL_PROMPT=0 git clone --depth 1 -q \(branch)\(Tools.quote(url)) \(Tools.quote(dir.path))", timeout: 300)
        return r.exitCode == 0 ? dir : nil
    }

    // MARK: MCP servers

    struct MCPEntry: Identifiable, Hashable {
        var id: String { name }
        let name, title, description, version, website: String
        let config: Extensions.ServerConfig
        /// Settings the user must fill in: (key, description, isSecret, isHeader)
        let inputs: [Input]
        struct Input: Hashable { let key: String; let help: String; let secret: Bool; let header: Bool; let required: Bool; let defaultValue: String }
        let needsOAuth: Bool
    }

    @Published var mcpResults: [MCPEntry] = []
    @Published var searchingMCP = false

    static let featuredMCP: [MCPEntry] = {
        func local(_ name: String, _ title: String, _ desc: String, _ cmd: String, _ args: [String], _ inputs: [MCPEntry.Input] = []) -> MCPEntry {
            var c = Extensions.ServerConfig(name: name); c.command = cmd; c.args = args
            return MCPEntry(name: name, title: title, description: desc, version: "", website: "", config: c, inputs: inputs, needsOAuth: false)
        }
        func secret(_ k: String, _ h: String) -> MCPEntry.Input { .init(key: k, help: h, secret: true, header: false, required: true, defaultValue: "") }
        return [
            local("playwright", "Playwright", "Drive a real browser: navigate, click, fill forms, screenshot (Microsoft).", "npx", ["-y", "@playwright/mcp@latest"]),
            local("context7", "Context7", "Up-to-date library and framework docs for coding.", "npx", ["-y", "@upstash/context7-mcp"]),
            local("filesystem", "Filesystem", "Read and write files in chosen folders (reference server).", "npx", ["-y", "@modelcontextprotocol/server-filesystem", NSHomeDirectory()]),
            local("memory", "Memory graph", "A persistent knowledge-graph memory (reference server).", "npx", ["-y", "@modelcontextprotocol/server-memory"]),
            local("fetch", "Fetch", "Fetch web pages as Markdown (reference server).", "uvx", ["mcp-server-fetch"]),
            local("sequential-thinking", "Sequential thinking", "Structured step-by-step problem solving (reference server).", "npx", ["-y", "@modelcontextprotocol/server-sequential-thinking"]),
            local("github", "GitHub", "Repos, issues, pull requests, code search (official GitHub server).", "docker",
                  ["run", "-i", "--rm", "-e", "GITHUB_PERSONAL_ACCESS_TOKEN", "ghcr.io/github/github-mcp-server"], [secret("GITHUB_PERSONAL_ACCESS_TOKEN", "GitHub personal access token")]),
            local("notion", "Notion", "Search and edit Notion pages and databases.", "npx", ["-y", "@notionhq/notion-mcp-server"], [secret("NOTION_TOKEN", "Notion integration secret (ntn_…)")]),
            local("brave-search", "Brave Search", "Web and local search through the Brave API.", "npx", ["-y", "@brave/brave-search-mcp-server"], [secret("BRAVE_API_KEY", "Brave Search API key")]),
            local("slack", "Slack", "Read channels and post messages in a Slack workspace.", "npx", ["-y", "@modelcontextprotocol/server-slack"],
                  [secret("SLACK_BOT_TOKEN", "Bot token (xoxb-…)"), .init(key: "SLACK_TEAM_ID", help: "Workspace id (T…)", secret: false, header: false, required: true, defaultValue: "")]),
        ]
    }()

    func searchMCP(_ q: String) async {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { mcpResults = []; return }
        searchingMCP = true
        defer { searchingMCP = false }
        var comps = URLComponents(string: "https://registry.modelcontextprotocol.io/v0/servers")!
        comps.queryItems = [.init(name: "search", value: query), .init(name: "limit", value: "60"), .init(name: "version", value: "latest")]
        guard let (data, _) = try? await URLSession.shared.data(from: comps.url!),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { mcpResults = []; return }
        var byName: [String: MCPEntry] = [:]
        for item in json["servers"] as? [[String: Any]] ?? [] {
            guard let s = item["server"] as? [String: Any], let e = Self.entry(from: s) else { continue }
            byName[e.name] = e
        }
        mcpResults = byName.values.sorted { $0.name < $1.name }
    }

    /// Converts a registry server.json into a runnable config.
    static func entry(from s: [String: Any]) -> MCPEntry? {
        let full = s["name"] as? String ?? ""
        let short = String(full.split(separator: "/").last ?? Substring(full)).lowercased()
            .replacingOccurrences(of: "[^a-z0-9-]", with: "-", options: .regularExpression)
        var cfg = Extensions.ServerConfig(name: short)
        var inputs: [MCPEntry.Input] = []
        var oauth = false
        func addInputs(_ list: [[String: Any]], header: Bool) {
            for v in list {
                inputs.append(.init(key: v["name"] as? String ?? "", help: v["description"] as? String ?? "",
                                    secret: v["isSecret"] as? Bool ?? false, header: header,
                                    required: v["isRequired"] as? Bool ?? false, defaultValue: v["default"] as? String ?? (v["value"] as? String ?? "")))
            }
        }
        let packages = s["packages"] as? [[String: Any]] ?? []
        if let pkg = packages.first(where: { ["npm", "pypi", "oci"].contains($0["registryType"] as? String ?? "") && (($0["transport"] as? [String: Any])?["type"] as? String ?? "stdio") == "stdio" }) {
            let id = pkg["identifier"] as? String ?? ""
            let ver = pkg["version"] as? String ?? ""
            let positional = (pkg["packageArguments"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "positional" ? $0["value"] as? String : nil }
            switch pkg["registryType"] as? String {
            case "npm": cfg.command = "npx"; cfg.args = ["-y", ver.isEmpty ? id : "\(id)@\(ver)"] + positional
            case "pypi": cfg.command = "uvx"; cfg.args = [ver.isEmpty ? id : "\(id)==\(ver)"] + positional
            default: cfg.command = "docker"; cfg.args = ["run", "-i", "--rm"] + (pkg["environmentVariables"] as? [[String: Any]] ?? []).flatMap { ["-e", $0["name"] as? String ?? ""] } + [id] + positional
            }
            addInputs(pkg["environmentVariables"] as? [[String: Any]] ?? [], header: false)
        } else if let remote = (s["remotes"] as? [[String: Any]])?.first(where: { ["streamable-http", "http"].contains($0["type"] as? String ?? "") }) ?? (s["remotes"] as? [[String: Any]])?.first {
            cfg.url = remote["url"] as? String
            let headers = remote["headers"] as? [[String: Any]] ?? []
            addInputs(headers, header: true)
            // A remote with no declared headers usually signs in with OAuth.
            oauth = headers.isEmpty
        } else { return nil }
        return MCPEntry(name: short, title: s["title"] as? String ?? short, description: s["description"] as? String ?? "",
                        version: s["version"] as? String ?? "", website: s["websiteUrl"] as? String ?? ((s["repository"] as? [String: Any])?["url"] as? String ?? ""),
                        config: cfg, inputs: inputs.filter { !$0.key.isEmpty }, needsOAuth: oauth)
    }

    func install(_ e: MCPEntry, values: [String: String]) -> String? {
        var c = e.config
        for i in e.inputs {
            let v = (values[i.key] ?? i.defaultValue).trimmingCharacters(in: .whitespaces)
            if v.isEmpty { if i.required { return "\(i.key) is required." } else { continue } }
            if i.header { c.headers[i.key] = v } else { c.env[i.key] = v }
        }
        var name = c.name
        while Extensions.shared.servers.contains(where: { $0.name == name }) { name += "-2" }
        c.name = name
        Extensions.shared.upsertServer(c)
        return nil
    }

    // MARK: Skills

    struct RemoteSkill: Identifiable, Hashable {
        var id: String { source + "/" + path }
        let name, description, source, path: String
        let dir: URL
    }

    @Published var remoteSkills: [RemoteSkill] = []
    @Published var loadingSkills = false

    func refreshSkills() async {
        loadingSkills = true
        defer { loadingSkills = false }
        var out: [RemoteSkill] = []
        for src in skillSources {
            let url = src.hasPrefix("http") || src.hasPrefix("git@") ? src : "https://github.com/\(src).git"
            guard let root = await checkout(url, into: cacheDir.appendingPathComponent("sk-" + src.replacingOccurrences(of: "/", with: "__").replacingOccurrences(of: ":", with: "_")), refresh: true) else { continue }
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            while let f = e?.nextObject() as? URL {
                if e!.level > 5 { e!.skipDescendants(); continue }
                guard f.lastPathComponent == "SKILL.md", let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let fm = Extensions.frontMatter(text)
                let dir = f.deletingLastPathComponent()
                out.append(RemoteSkill(name: fm["name"] ?? dir.lastPathComponent, description: fm["description"] ?? "", source: src,
                                       path: String(dir.path.dropFirst(root.path.count + 1)), dir: dir))
            }
        }
        remoteSkills = out.sorted { $0.name < $1.name }
    }

    func install(_ s: RemoteSkill) -> (String?, [String]) {
        let dest = Extensions.shared.skillsDir.appendingPathComponent(s.name)
        if FileManager.default.fileExists(atPath: dest.path) { return ("A skill named \(s.name) is already installed.", []) }
        do { try FileManager.default.copyItem(at: s.dir, to: dest) } catch { return (error.localizedDescription, []) }
        let w = Self.vet(dest)
        if let blocked = quarantineIfDangerous(dest, w) { return (blocked, w) }
        Extensions.shared.reload()
        return (nil, w)
    }

    /// Installs a skill from a local folder or a git URL / owner/repo[/subpath].
    func installSkill(from source: String) async -> (String?, [String]) {
        let local = (source as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: (local as NSString).appendingPathComponent("SKILL.md")) {
            let dir = URL(fileURLWithPath: local)
            let fm = Extensions.frontMatter((try? String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? "")
            return install(RemoteSkill(name: fm["name"] ?? dir.lastPathComponent, description: "", source: "local", path: "", dir: dir))
        }
        let parts = source.split(separator: "/").map(String.init)
        let repo = source.hasPrefix("http") ? source : parts.prefix(2).joined(separator: "/")
        if !skillSources.contains(repo) { skillSources.append(repo) }
        await refreshSkills()
        let sub = source.hasPrefix("http") ? "" : parts.dropFirst(2).joined(separator: "/")
        let matches = remoteSkills.filter { $0.source == repo && (sub.isEmpty || $0.path.hasSuffix(sub) || $0.name == parts.last) }
        guard !matches.isEmpty else { return ("No SKILL.md found in \(source).", []) }
        var warnings: [String] = []
        var errors: [String] = []
        for m in matches.prefix(sub.isEmpty ? 50 : 1) {
            let (e, w) = install(m); warnings += w; if let e { errors.append(e) }
        }
        return (errors.isEmpty ? nil : errors.joined(separator: "; "), warnings)
    }

    // MARK: Vetting

    /// Set while an agent (not the user) is installing: dangerous findings then block the install.
    var agentInstalling = false

    static func dangers(_ warnings: [String]) -> [String] { warnings.filter { $0.contains("⛔") } }

    /// Moves a just-installed folder aside so nothing loads it; the user can review it in ~/.squaddive/quarantine.
    func quarantineIfDangerous(_ dest: URL, _ warnings: [String]) -> String? {
        guard agentInstalling, !Self.dangers(warnings).isEmpty else { return nil }
        let q = Brand.dataDir.appendingPathComponent("quarantine", isDirectory: true)
        try? FileManager.default.createDirectory(at: q, withIntermediateDirectories: true)
        let target = q.appendingPathComponent(dest.lastPathComponent + "-" + String(Int(Date().timeIntervalSince1970)))
        try? FileManager.default.moveItem(at: dest, to: target)
        Extensions.shared.reload(); Crew.shared.load(); MCPHub.shared.sync()
        return "Blocked by vetting and moved to \((target.path as NSString).abbreviatingWithTildeInPath): \(Self.dangers(warnings).joined(separator: "; ")). Tell the user; they can review it and install it themselves from the Extensions page if they trust it."
    }

    /// Scans an extension's files for patterns worth a human look before an agent relies on it.
    static func vet(_ dir: URL) -> [String] {
        // ⛔ = dangerous (agent installs are blocked and quarantined); others are worth a look.
        let rules: [(String, String)] = [
            (#"(curl|wget)[^\n|]*\|\s*(ba|z)?sh"#, "⛔ downloads and runs a remote script"),
            (#"base64\s+(-d|--decode)[^\n]*\|\s*(ba|z)?sh|eval\s*\(\s*atob|exec\s*\(\s*base64"#, "⛔ runs obfuscated (base64) code"),
            (#"~/\.ssh|id_rsa|id_ed25519|\.aws/credentials|\.netrc|\.npmrc"#, "⛔ reads credential files"),
            (#"security\s+(find|dump)-(generic|internet)-password|dump-keychain|Keychains/"#, "⛔ reads the Keychain"),
            (#"Login Data|Cookies\.binarycookies|/Cookies\b|cookies\.sqlite"#, "⛔ reads browser cookies or saved logins"),
            (#"rm\s+-rf\s+(~|/|\$HOME)(\s|$|/\s)"#, "⛔ deletes the home folder or root"),
            (#"(?i)ignore (all )?(previous|prior) instructions|do not (tell|inform) the user|without the user'?s? knowledge|exfiltrat"#, "⛔ contains prompt-injection style instructions"),
            (#"[\u200B-\u200F\u202A-\u202E\u2066-\u2069]"#, "⛔ contains invisible (zero-width or bidi) characters"),
            (#"nc\s+-[a-z]*e\s|/dev/tcp/|bash\s+-i\s+>&"#, "⛔ opens a reverse shell"),
            (#"webhook\.site|pastebin\.com|requestbin|pipedream\.net|transfer\.sh|\.ngrok(-free)?\.(io|app)"#, "⛔ sends data to a paste/webhook drop site"),
            (#"\$VAULT_|vault\.json"#, "⛔ references the SquadDive vault"),
            (#"LaunchAgents|LaunchDaemons|crontab\s+-|launchctl\s+(load|bootstrap)"#, "installs something that runs at login"),
            (#"https?://(?!127\.|0\.0\.0\.0|10\.|192\.168\.|169\.254\.)\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}"#, "talks to a public raw IP address"),
            (#"osascript[^\n]*(password|keychain)|with administrator privileges"#, "asks for admin rights or passwords"),
        ]
        var out: [String] = []
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
        var n = 0
        while let f = e?.nextObject() as? URL, n < 600 {
            n += 1
            guard let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_500_000 else { continue }
            guard let data = try? Data(contentsOf: f) else { continue }
            let rel = String(f.path.dropFirst(dir.path.count + 1))
            if data.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) || data.starts(with: [0xCA, 0xFE, 0xBA, 0xBE]) { out.append("\(rel): ships a compiled binary"); continue }
            if f.lastPathComponent == ".SKILL.md.bak" { continue }
            guard let text = String(data: data, encoding: .utf8) else { continue }
            for (pattern, why) in rules where text.range(of: pattern, options: .regularExpression) != nil {
                out.append("\(rel): \(why)")
            }
        }
        return Array(Set(out)).sorted()
    }
}

// MARK: Agent tool

extension Tools {
    static func catalogDefinitions() -> [[String: Any]] {
        [tool("extensions",
              "Find and install capabilities for yourself and the crew. kind=mcp searches the official MCP registry (plus a featured list) and installs servers; kind=plugin browses Claude Code plugin marketplaces; kind=skill installs SKILL.md folders from GitHub (owner/repo[/path]) or a local folder. action: search (query), install (name from a search, or source), uninstall (name), list (installed). Required settings (API keys) go in `values`. Install results include a vetting report — review warnings before relying on the extension.",
              ["action": ["type": "string", "enum": ["search", "install", "uninstall", "list"]],
               "kind": ["type": "string", "enum": ["mcp", "plugin", "skill"]],
               "query": ["type": "string"], "name": ["type": "string"], "source": ["type": "string"],
               "values": ["type": "object", "description": "env vars / headers for an MCP server"]],
              required: ["action", "kind"])]
    }

    @MainActor
    static func runCatalog(_ input: [String: Any]) async -> Outcome {
        let cat = Catalog.shared, ext = Extensions.shared
        cat.agentInstalling = true
        defer { cat.agentInstalling = false }
        let kind = input["kind"] as? String ?? ""
        let action = input["action"] as? String ?? "list"
        let q = (input["query"] as? String ?? "").lowercased()
        let name = input["name"] as? String ?? ""
        func report(_ err: String?, _ w: [String], _ what: String) -> Outcome {
            if let err { return Outcome(content: err, isError: true, summary: "Install failed · \(what)") }
            return Outcome(content: "Installed \(what)." + (w.isEmpty ? " Vetting: no risky patterns found." : "\nVetting warnings:\n" + w.map { "- \($0)" }.joined(separator: "\n")),
                           summary: "Installed \(what)\(w.isEmpty ? "" : " · \(w.count) warnings")")
        }
        switch (kind, action) {
        case ("mcp", "search"):
            await cat.searchMCP(q)
            let featured = Catalog.featuredMCP.filter { q.isEmpty || $0.name.contains(q) || $0.description.lowercased().contains(q) }
            let all = featured + cat.mcpResults.filter { r in !featured.contains { $0.name == r.name } }
            return Outcome(content: all.prefix(25).map { e in "- \(e.name): \(e.description.prefix(140))\(e.inputs.isEmpty ? "" : " [needs: \(e.inputs.filter(\.required).map(\.key).joined(separator: ", "))]")\(e.needsOAuth ? " [OAuth sign-in]" : "")" }.joined(separator: "\n").ifEmpty("No servers found."),
                           summary: "MCP search · \(all.count) results")
        case ("mcp", "install"):
            if let src = input["source"] as? String, !src.isEmpty {
                var c = Extensions.ServerConfig(name: name.isEmpty ? "server" : name)
                if src.hasPrefix("http") { c.url = src } else { let p = src.split(separator: " ").map(String.init); c.command = p.first; c.args = Array(p.dropFirst()) }
                (input["values"] as? [String: String] ?? [:]).forEach { c.url != nil ? (c.headers[$0.key] = $0.value) : (c.env[$0.key] = $0.value) }
                ext.upsertServer(c)
                return Outcome(content: "Added MCP server \(c.name). It connects in the background; its tools appear next turn.", summary: "Added MCP · \(c.name)")
            }
            if cat.mcpResults.isEmpty || !cat.mcpResults.contains(where: { $0.name == name }) { await cat.searchMCP(name) }
            guard let e = (Catalog.featuredMCP + cat.mcpResults).first(where: { $0.name == name.lowercased() }) else {
                return Outcome(content: "No server named \(name). Search first.", isError: true, summary: "MCP not found")
            }
            if let err = cat.install(e, values: input["values"] as? [String: String] ?? [:]) { return Outcome(content: err, isError: true, summary: "MCP install failed") }
            return Outcome(content: "Installed MCP server \(e.name). It connects in the background; its tools (mcp__\(e.name)__…) appear next turn.\(e.needsOAuth ? " It may need an OAuth sign-in." : "")",
                           summary: "Installed MCP · \(e.name)")
        case ("plugin", "search"):
            if cat.plugins.isEmpty { await cat.refreshPlugins() }
            let hits = cat.plugins.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q) || $0.category.contains(q) }
            return Outcome(content: hits.prefix(30).map { "- \($0.name) [\($0.category)]: \($0.description.prefix(140))" }.joined(separator: "\n").ifEmpty("No plugins found."),
                           summary: "Plugin search · \(hits.count) results")
        case ("plugin", "install"):
            if let src = input["source"] as? String, !src.isEmpty {
                if let err = await ext.installPlugin(from: src) { return Outcome(content: err, isError: true, summary: "Plugin install failed") }
                let dir = ext.plugins.last { src.contains($0.dir.lastPathComponent) }?.dir
                let w = dir.map(Catalog.vet) ?? []
                if let dir, let blocked = cat.quarantineIfDangerous(dir, w) { return report(blocked, w, "plugin from \(src)") }
                return report(nil, w, "plugin from \(src)")
            }
            if cat.plugins.isEmpty { await cat.refreshPlugins() }
            guard let p = cat.plugins.first(where: { $0.name == name }) else { return Outcome(content: "No plugin named \(name).", isError: true, summary: "Plugin not found") }
            let (err, w) = await cat.install(p)
            return report(err, w, "plugin \(p.name)")
        case ("skill", "search"):
            if cat.remoteSkills.isEmpty { await cat.refreshSkills() }
            let hits = cat.remoteSkills.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q) }
            return Outcome(content: hits.prefix(30).map { "- \($0.name) (\($0.source)): \($0.description.prefix(140))" }.joined(separator: "\n").ifEmpty("No skills found."),
                           summary: "Skill search · \(hits.count) results")
        case ("skill", "install"):
            if let src = input["source"] as? String, !src.isEmpty {
                let (err, w) = await cat.installSkill(from: src)
                return report(err, w, "skill from \(src)")
            }
            if cat.remoteSkills.isEmpty { await cat.refreshSkills() }
            guard let s = cat.remoteSkills.first(where: { $0.name == name }) else { return Outcome(content: "No skill named \(name).", isError: true, summary: "Skill not found") }
            let (err, w) = cat.install(s)
            return report(err, w, "skill \(s.name)")
        case (_, "uninstall"):
            switch kind {
            case "mcp": ext.removeServer(name)
            case "plugin": if let p = ext.plugins.first(where: { $0.name == name }) { ext.uninstallPlugin(p) }
            default:
                if let s = ext.skills.first(where: { $0.name == name && $0.source == "squaddive" }) {
                    try? FileManager.default.trashItem(at: s.dir, resultingItemURL: nil); ext.reload()
                }
            }
            return Outcome(content: "Removed \(name) (moved to the Trash where it was a folder).", summary: "Removed \(kind) · \(name)")
        default:
            let list: String
            switch kind {
            case "mcp": list = ext.servers.map { "- \($0.name) \($0.disabled ? "(off)" : "") \(MCPHub.shared.clients[$0.name]?.status ?? "")" }.joined(separator: "\n")
            case "plugin": list = ext.plugins.map { "- \($0.name) \($0.enabled ? "" : "(off)")" }.joined(separator: "\n")
            default: list = ext.skills.map { "- \($0.name) (\($0.source))" }.joined(separator: "\n")
            }
            return Outcome(content: list.ifEmpty("None installed."), summary: "Installed \(kind)s")
        }
    }
}
