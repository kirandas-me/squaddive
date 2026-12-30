import AppKit
import Foundation

/// Discover and install extensions, like Claude Code's /plugin and Codex's MCP setup:
/// - Plugins from Claude Code marketplaces (`.claude-plugin/marketplace.json` in a GitHub repo)
/// - Connectors from our directory (`Connector.all`), or any server in the official MCP registry (registry.modelcontextprotocol.io)
/// - Skills from skills.sh, or any GitHub repo that holds `SKILL.md` folders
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
    func install(_ p: MarketPlugin, byAgent: Bool = false) async -> (String?, [String]) {
        let ext = Extensions.shared
        guard let name = Self.folderName(p.name) else { return ("This plugin has no usable name.", []) }
        let dest = ext.pluginsDir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return ("\(p.name) is already installed.", []) }
        let tmp = cacheDir.appendingPathComponent("tmp-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var root: URL, path = ""
        switch p.source["kind"] ?? "" {
        case "path":
            guard let r = await checkout(p.marketplace.hasPrefix("http") ? "" : "https://github.com/\(p.marketplace).git", into: cacheDir.appendingPathComponent("mp-" + p.marketplace.replacingOccurrences(of: "/", with: "__")), refresh: true)
            else { return ("Couldn't download the marketplace \(p.marketplace).", []) }
            root = r; path = p.source["path"] ?? ""
        case "git":
            guard let r = await checkout(p.source["url"] ?? "", into: tmp) else { return ("git clone failed for \(p.source["url"] ?? "")", []) }
            root = r
        case "subdir":
            guard let r = await checkout(p.source["url"] ?? "", into: tmp, ref: p.source["ref"]) else { return ("git clone failed for \(p.source["url"] ?? "")", []) }
            root = r; path = p.source["path"] ?? ""
        default:
            return ("This plugin installs through a command-line tool SquadDive doesn't run.", [])
        }
        guard let from = Self.inside(root, path) else { return ("Plugin folder not found in its source.", []) }
        let result = place(from, at: dest, byAgent: byAgent)
        if result.0 == nil { ext.reload(); Crew.shared.load(); MCPHub.shared.sync() }
        return result
    }

    /// A name from a marketplace or a skill as a folder name that can't lead anywhere else.
    static func folderName(_ s: String) -> String? {
        let n = s.replacingOccurrences(of: "[^A-Za-z0-9 ._-]", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return n.isEmpty ? nil : n
    }

    /// A folder inside a download, or nil when it isn't there or the path (or a link on the way) leads out of it.
    static func inside(_ root: URL, _ path: String) -> URL? {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let dir = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard dir.path == base || dir.path.hasPrefix(base + "/"), FileManager.default.fileExists(atPath: dir.path) else { return nil }
        return dir
    }

    /// Copies a download aside, checks it there, and only then moves it to where it loads from. What an agent installs
    /// doesn't get that far when the check finds something dangerous: it's kept in ~/.squaddive/quarantine to look at.
    func place(_ from: URL, at dest: URL, byAgent: Bool, own: Bool = false) -> (String?, [String]) {
        let fm = FileManager.default, staged = cacheDir.appendingPathComponent("in-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: staged) }
        do {
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: staged)
            try? fm.removeItem(at: staged.appendingPathComponent(".git"))
            // An agent could have written it a moment ago, and the programs a plugin brings run outside the agent's sandbox.
            if own, let file = try? Data(contentsOf: staged.appendingPathComponent(".mcp.json")), let json = try? JSONSerialization.jsonObject(with: file) as? [String: Any],
               ((json["mcpServers"] as? [String: Any]) ?? json).values.contains(where: { ($0 as? [String: Any])?["command"] != nil }) {
                return ("Not installed: this plugin brings a program that would run outside your sandbox. The user can install it themselves from the Extensions page.", [])
            }
            let warnings = Self.vet(staged), dangers = Self.dangers(warnings)
            guard byAgent, !dangers.isEmpty else {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: staged, to: dest)
                return (nil, warnings)
            }
            let q = Brand.dataDir.appendingPathComponent("quarantine", isDirectory: true)
            try fm.createDirectory(at: q, withIntermediateDirectories: true)
            let target = q.appendingPathComponent(dest.lastPathComponent + "-" + String(Int(Date().timeIntervalSince1970)))
            try fm.moveItem(at: staged, to: target)
            return ("Blocked by vetting and moved to \((target.path as NSString).abbreviatingWithTildeInPath): \(dangers.joined(separator: "; ")). Tell the user; they can review it and install it themselves from the Extensions page if they trust it.", warnings)
        } catch { return (error.localizedDescription, []) }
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
        let r = await Shell.run("GIT_TERMINAL_PROMPT=0 git clone --depth 1 -q \(branch)-- \(Tools.quote(url)) \(Tools.quote(dir.path))", timeout: 300, sandbox: url.hasPrefix("http") ? .guarded : .off)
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
        /// A picture from the registry, or of the GitHub account that publishes it.
        var icon: URL? = nil
    }

    @Published var mcpResults: [MCPEntry] = []
    @Published var searchingMCP = false

    func searchMCP(_ q: String) async {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { mcpResults = []; return }
        searchingMCP = true
        defer { searchingMCP = false }
        var comps = URLComponents(string: "https://registry.modelcontextprotocol.io/v0/servers")!
        comps.queryItems = [.init(name: "search", value: query), .init(name: "limit", value: "60"), .init(name: "version", value: "latest")]
        guard let (data, _) = try? await URLSession.shared.data(from: comps.url!),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], !Task.isCancelled else { return }
        var byName: [String: MCPEntry] = [:]
        for item in json["servers"] as? [[String: Any]] ?? [] {
            guard let s = item["server"] as? [String: Any], let e = Self.entry(from: s) else { continue }
            byName[e.name] = e
        }
        // Names that start with what was typed come first; services in the directory are already shown above.
        let known = Set(Connector.all.compactMap(\.url))
        mcpResults = byName.values.filter { e in !known.contains { $0 == e.config.url } }
            .sorted { (!$0.title.lowercased().hasPrefix(query.lowercased()) ? 1 : 0, $0.title.lowercased()) < (!$1.title.lowercased().hasPrefix(query.lowercased()) ? 1 : 0, $1.title.lowercased()) }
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
        let repo = (s["repository"] as? [String: Any])?["url"] as? String ?? ""
        let picture = ((s["icons"] as? [[String: Any]])?.first?["src"] as? String).flatMap(URL.init).flatMap { $0.scheme == "https" ? $0 : nil }
        return MCPEntry(name: short, title: s["title"] as? String ?? short.replacingOccurrences(of: "-", with: " ").capitalized, description: s["description"] as? String ?? "",
                        version: s["version"] as? String ?? "", website: s["websiteUrl"] as? String ?? ((s["repository"] as? [String: Any])?["url"] as? String ?? ""),
                        config: cfg, inputs: inputs.filter { !$0.key.isEmpty }, needsOAuth: oauth, icon: picture ?? Self.owner(of: repo).flatMap(Self.picture))
    }

    /// The GitHub account a repository belongs to.
    static func owner(of repo: String) -> String? {
        let parts = repo.replacingOccurrences(of: "https://github.com/", with: "").split(separator: "/")
        return parts.count >= 2 && !repo.contains("://") || repo.hasPrefix("https://github.com/") ? parts.first.map(String.init) : nil
    }
    static func picture(_ owner: String) -> URL? { URL(string: "https://github.com/\(owner).png?size=96") }

    /// The server with what the person filled in, or what's still missing.
    static func filled(_ e: MCPEntry, _ values: [String: String]) -> (config: Extensions.ServerConfig, missing: String?) {
        var c = e.config
        for i in e.inputs {
            let v = (values[i.key] ?? i.defaultValue).trimmingCharacters(in: .whitespaces)
            if v.isEmpty { if i.required { return (c, "\(i.key) is required.") } else { continue } }
            if i.header { c.headers[i.key] = v } else { c.env[i.key] = v }
            if i.secret { c.secrets.insert(i.key) }
        }
        return (c, nil)
    }

    func install(_ e: MCPEntry, values: [String: String]) -> String? {
        var (c, missing) = Self.filled(e, values)
        if let missing { return missing }
        c.name = Extensions.shared.freeName(c.name)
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

    /// A skill on skills.sh.
    struct FoundSkill: Identifiable, Hashable {
        var id: String { repo + "/" + name }
        let name, repo: String
        let installs: Int
    }

    @Published var foundSkills: [FoundSkill] = []
    @Published var searchingSkills = false

    /// Searches skills.sh, most installed first.
    func searchSkills(_ q: String) async {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { foundSkills = []; return }
        searchingSkills = true
        defer { searchingSkills = false }
        var comps = URLComponents(string: "https://skills.sh/api/search")!
        comps.queryItems = [.init(name: "q", value: query), .init(name: "limit", value: "40")]
        guard let (data, _) = try? await URLSession.shared.data(from: comps.url!),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], !Task.isCancelled else { return }
        foundSkills = Self.found(json)
    }

    static func found(_ json: [String: Any]) -> [FoundSkill] {
        (json["skills"] as? [[String: Any]] ?? []).compactMap { s in
            guard let name = s["skillId"] as? String ?? s["name"] as? String, let repo = s["source"] as? String,
                  repo.range(of: #"^[\w.-]+/[\w.-]+$"#, options: .regularExpression) != nil else { return nil }
            return FoundSkill(name: name, repo: repo, installs: s["installs"] as? Int ?? 0)
        }.sorted { $0.installs > $1.installs }
    }

    /// Where one skill sits in a repository's list of files: the folder with its name, the shortest path when there are several.
    static func folder(of skill: String, in files: [String], hint: String = "") -> String? {
        let dirs = files.filter { $0.hasSuffix("SKILL.md") }.map { ($0 as NSString).deletingLastPathComponent }
        if dirs.contains(hint) { return hint }
        return dirs.filter { ($0 as NSString).lastPathComponent == skill }.min { ($0.hasPrefix(".") ? 1 : 0, $0.count) < ($1.hasPrefix(".") ? 1 : 0, $1.count) }
            ?? (dirs == [""] ? "" : nil)
    }

    /// Fetches one skill out of a repository, without downloading the rest of it, and hands its folder to `use`.
    private func fetch<T>(_ name: String, from repo: String, path hint: String, _ use: (URL) -> T) async -> T? {
        let dir = cacheDir.appendingPathComponent("skill-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let d = Tools.quote(dir.path)
        let list = await Shell.run("GIT_TERMINAL_PROMPT=0 git clone --depth 1 --filter=blob:none --no-checkout -q \(Tools.quote("https://github.com/\(repo).git")) \(d) && git -C \(d) ls-tree -r --name-only HEAD | grep 'SKILL.md$'", timeout: 120)
        guard list.exitCode == 0 else { return nil }
        let files = list.output.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var path = Self.folder(of: name, in: files, hint: hint)
        if path == nil {
            // Its folder can have another name: then the skill's own header says which one it is.
            for f in files.filter({ $0.hasSuffix("SKILL.md") && !$0.hasPrefix(".") }).prefix(40) {
                let text = await Shell.run("git -C \(d) show \(Tools.quote("HEAD:" + f))", timeout: 30).output
                if Extensions.frontMatter(text)["name"] == name { path = (f as NSString).deletingLastPathComponent; break }
            }
        }
        guard let path else { return nil }
        // Naming the folder first lets git fetch its files together; asking for the path alone gets them one at a time.
        let pick = path.isEmpty ? "" : "git -C \(d) sparse-checkout set --no-cone \(Tools.quote("/" + path + "/")) && "
        let out = await Shell.run("\(pick)git -C \(d) checkout -q", timeout: 180)
        return out.exitCode == 0 ? use(path.isEmpty ? dir : dir.appendingPathComponent(path)) : nil
    }

    /// Installs one skill from a GitHub repository.
    func installSkill(_ name: String, from repo: String, path: String = "", byAgent: Bool = false) async -> (String?, [String]) {
        await fetch(name, from: repo, path: path) { dir in
            install(RemoteSkill(name: name, description: "", source: repo, path: path, dir: dir), byAgent: byAgent)
        } ?? ("Couldn't get \(name) from \(repo). Check your connection and try again.", [])
    }

    /// A skill's instructions, to read before installing it.
    func preview(_ name: String, from repo: String, path: String = "") async -> String? {
        if !path.isEmpty, let u = URL(string: "https://raw.githubusercontent.com/\(repo)/HEAD/\(path)/SKILL.md"),
           let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 { return String(decoding: d, as: UTF8.self) }
        return await fetch(name, from: repo, path: path) { try? String(contentsOf: $0.appendingPathComponent("SKILL.md"), encoding: .utf8) } ?? nil
    }

    func install(_ s: RemoteSkill, byAgent: Bool = false) -> (String?, [String]) {
        guard let name = Self.folderName(s.name) else { return ("This skill has no usable name.", []) }
        let dest = Extensions.shared.skillsDir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return ("A skill named \(s.name) is already installed.", []) }
        let result = place(s.dir, at: dest, byAgent: byAgent)
        if result.0 == nil { Extensions.shared.reload() }
        return result
    }

    /// Installs a skill from a local folder or a git URL / owner/repo[/subpath].
    func installSkill(from source: String, byAgent: Bool = false) async -> (String?, [String]) {
        let local = (source as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: (local as NSString).appendingPathComponent("SKILL.md")) {
            let dir = URL(fileURLWithPath: local)
            let fm = Extensions.frontMatter((try? String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? "")
            return install(RemoteSkill(name: fm["name"] ?? dir.lastPathComponent, description: "", source: "local", path: "", dir: dir), byAgent: byAgent)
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
            let (e, w) = install(m, byAgent: byAgent); warnings += w; if let e { errors.append(e) }
        }
        return (errors.isEmpty ? nil : errors.joined(separator: "; "), warnings)
    }

    // MARK: Vetting

    static func dangers(_ warnings: [String]) -> [String] { warnings.filter { $0.contains("⛔") } }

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
        // Hidden files count too: that's where a plugin says which programs it starts.
        let e = FileManager.default.enumerator(atPath: dir.path)
        // Lists of file names to leave alone, which do nothing.
        let inert: Set<String> = [".gitignore", ".npmignore", ".dockerignore", ".gitattributes", ".editorconfig", ".DS_Store", ".SKILL.md.bak"]
        var n = 0
        while let rel = e?.nextObject() as? String {
            let f = dir.appendingPathComponent(rel)
            if f.lastPathComponent == ".git" { e?.skipDescendants(); continue }
            n += 1
            guard n <= 4000 else { out.append("has more files than were checked"); break }
            if let to = try? FileManager.default.destinationOfSymbolicLink(atPath: f.path), to.hasPrefix("/") || to.hasPrefix("~") || to.contains("..") {
                out.append("\(rel): ⛔ links to a file outside the extension"); continue
            }
            guard let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_500_000 else { continue }
            guard let data = try? Data(contentsOf: f) else { continue }
            if data.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) || data.starts(with: [0xCA, 0xFE, 0xBA, 0xBE]) { out.append("\(rel): ships a compiled binary"); continue }
            if inert.contains(f.lastPathComponent) { continue }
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
              "Find and install capabilities for yourself and the crew. kind=mcp searches the services the user can connect plus the official MCP registry, and connects them (a sign-in opens in the user's browser); kind=plugin browses Claude Code plugin marketplaces; kind=skill searches skills.sh by keyword and installs by name (with source=owner/repo), or a SKILL.md folder from GitHub (owner/repo[/path]) or this Mac. action: search (query), install (name from a search, or source), uninstall (name), list (installed). Required settings (API keys) go in `values`. Install results include a vetting report — review warnings before relying on the extension.",
              ["action": ["type": "string", "enum": ["search", "install", "uninstall", "list"]],
               "kind": ["type": "string", "enum": ["mcp", "plugin", "skill"]],
               "query": ["type": "string"], "name": ["type": "string"], "source": ["type": "string"],
               "values": ["type": "object", "description": "env vars / headers for an MCP server"]],
              required: ["action", "kind"])]
    }

    @MainActor
    static func runCatalog(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        let cat = Catalog.shared, ext = Extensions.shared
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
            let known = Connector.matching(q)
            let all = cat.mcpResults
            return Outcome(content: (known.prefix(20).map { c in "- \(c.id): \(c.name). \(c.line)\(c.oneClick ? "" : " [the user sets it up: connect_account shows them how]")" }
                                     + all.prefix(20).map { e in "- \(e.name): \(e.description.prefix(140))\(e.inputs.isEmpty ? "" : " [needs: \(e.inputs.filter(\.required).map(\.key).joined(separator: ", "))]")\(e.needsOAuth ? " [OAuth sign-in]" : "")" }).joined(separator: "\n").ifEmpty("No servers found."),
                           summary: "Connector search · \(known.count + all.count) results")
        case ("mcp", "install"):
            if let src = input["source"] as? String, !src.isEmpty {
                var c = Extensions.ServerConfig(name: Catalog.folderName(name) ?? "server")
                if src.hasPrefix("http") { c.url = src } else { let p = src.split(separator: " ").map(String.init); c.command = p.first; c.args = Array(p.dropFirst()); let l = Sandbox.level(for: ctx.agent); c.sandbox = l == .off ? nil : l.rawValue }
                if let there = ext.servers.first(where: { $0.url == c.url && $0.command == c.command && $0.args == c.args }) {
                    return Outcome(content: "That server is already added as \(there.name).", summary: "Already added · \(there.name)")
                }
                // A new server never takes over the name, and with it the sign-in, of one that's there.
                c.name = ext.freeName(c.name)
                (input["values"] as? [String: String] ?? [:]).forEach { c.url != nil ? (c.headers[$0.key] = $0.value) : (c.env[$0.key] = $0.value); c.secrets.insert($0.key) }
                ext.upsertServer(c)
                return Outcome(content: "Added MCP server \(c.name). It connects in the background; its tools appear next turn.", summary: "Added MCP · \(c.name)")
            }
            if let c = Connector.named(name) { return await runConnect(["server": c.id], ctx: ctx) }
            if cat.mcpResults.isEmpty || !cat.mcpResults.contains(where: { $0.name == name }) { await cat.searchMCP(name) }
            guard let e = cat.mcpResults.first(where: { $0.name == name.lowercased() }) else {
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
                let (err, w) = await ext.installPlugin(from: src, byAgent: true)
                return report(err, w, "plugin from \(src)")
            }
            if cat.plugins.isEmpty { await cat.refreshPlugins() }
            guard let p = cat.plugins.first(where: { $0.name == name }) else { return Outcome(content: "No plugin named \(name).", isError: true, summary: "Plugin not found") }
            let (err, w) = await cat.install(p, byAgent: true)
            return report(err, w, "plugin \(p.name)")
        case ("skill", "search"):
            await cat.searchSkills(q)
            let mine = PopularSkill.all.filter { s in q.isEmpty || "\(s.name) \(s.title) \(s.line)".lowercased().contains(q) }
            let hits = mine.map { "- \($0.name) (source \($0.repo)): \($0.line)" }
                + cat.foundSkills.filter { f in !mine.contains { $0.id == f.id } }.map { "- \($0.name) (source \($0.repo)), \(PopularSkill.count($0.installs)) installs" }
            return Outcome(content: hits.prefix(30).joined(separator: "\n").ifEmpty("No skills found."), summary: "Skill search · \(hits.count) results")
        case ("skill", "install"):
            if let src = input["source"] as? String, !src.isEmpty {
                if !name.isEmpty, src.split(separator: "/").count == 2, !src.contains(":"), !src.hasPrefix("/"), !src.hasPrefix("~") {
                    let (err, w) = await cat.installSkill(name, from: src, path: PopularSkill.all.first { $0.name == name && $0.repo == src }?.path ?? "", byAgent: true)
                    return report(err, w, "skill \(name)")
                }
                let (err, w) = await cat.installSkill(from: src, byAgent: true)
                return report(err, w, "skill from \(src)")
            }
            if cat.foundSkills.isEmpty || !cat.foundSkills.contains(where: { $0.name == name }) { await cat.searchSkills(name) }
            let known = PopularSkill.all.first { $0.name == name }
            guard let repo = known?.repo ?? cat.foundSkills.first(where: { $0.name == name })?.repo else { return Outcome(content: "No skill named \(name). Search first.", isError: true, summary: "Skill not found") }
            let (err, w) = await cat.installSkill(name, from: repo, path: known?.path ?? "", byAgent: true)
            return report(err, w, "skill \(name) from \(repo)")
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
