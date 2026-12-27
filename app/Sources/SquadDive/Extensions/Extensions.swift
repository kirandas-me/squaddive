import AppKit
import Foundation

/// Skills, plugins and MCP server configuration. File formats match Claude Code's so existing ones work as-is:
/// - Skills: `<dir>/SKILL.md` with YAML front matter (`name`, `description`)
/// - Plugins: a folder with `.claude-plugin/plugin.json`, `skills/`, `agents/*.md`, `.mcp.json`
/// - MCP: `{"mcpServers": {"name": {"command","args","env"} | {"type":"http","url","headers"}}}`
@MainActor
final class Extensions: ObservableObject {
    static let shared = Extensions()

    struct Skill: Identifiable, Hashable {
        var id: String { "\(source)/\(name)" }
        let name: String
        let description: String
        let dir: URL
        let source: String   // "squaddive", "claude", or "plugin:<name>"
        var file: URL? = nil  // a plugin command (commands/<name>.md) instead of <dir>/SKILL.md
    }

    struct Plugin: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let description: String
        let version: String
        let dir: URL
        var enabled: Bool
    }

    struct ServerConfig: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var command: String?
        var args: [String] = []
        var env: [String: String] = [:]
        var url: String?
        var headers: [String: String] = [:]
        var disabled = false
        var source: String = "squaddive"   // or "plugin:<name>"
        /// The service it was added for (`Connector.id`), and which of the person's accounts it signs in to.
        var connector: String? = nil
        var account: String? = nil
        /// What agents may do with single tools: "allow", "ask" or "off". Tools not listed follow the trust setting.
        var rules: [String: String] = [:]
        var isRemote: Bool { url != nil }

        /// Whether a running connection still fits (labels and rules can change without connecting again).
        func connectsLike(_ o: ServerConfig) -> Bool {
            var a = self, b = o
            a.account = nil; b.account = nil; a.rules = [:]; b.rules = [:]; a.connector = nil; b.connector = nil
            return a == b
        }
    }

    @Published private(set) var skills: [Skill] = []
    @Published private(set) var plugins: [Plugin] = []
    @Published private(set) var servers: [ServerConfig] = []
    @Published var useClaudeSkills: Bool = UserDefaults.standard.object(forKey: "useClaudeSkills") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useClaudeSkills, forKey: "useClaudeSkills"); reload() }
    }

    /// Screenshot runs turn this off so the user's own Claude skills never show up in docs images.
    static var importsClaudeSkills = true

    var skillsDir: URL { Brand.dataDir.appendingPathComponent("skills", isDirectory: true) }
    var pluginsDir: URL { Brand.dataDir.appendingPathComponent("plugins", isDirectory: true) }
    var mcpFile: URL { Brand.dataDir.appendingPathComponent("mcp.json") }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        plugins = loadPlugins()

        var found: [Skill] = scanSkills(in: skillsDir, source: "squaddive")
        for p in plugins where p.enabled {
            found += scanSkills(in: p.dir.appendingPathComponent("skills"), source: "plugin:\(p.name)")
            found += scanCommands(in: p.dir.appendingPathComponent("commands"), source: "plugin:\(p.name)")
        }
        if useClaudeSkills && Self.importsClaudeSkills {
            found += scanSkills(in: fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills"), source: "claude")
        }
        var seen = Set<String>()
        skills = found.filter { seen.insert($0.name.lowercased()).inserted }

        var cfgs = readServers(from: mcpFile, source: "squaddive", root: nil)
        for p in plugins where p.enabled {
            cfgs += readServers(from: p.dir.appendingPathComponent(".mcp.json"), source: "plugin:\(p.name)", root: p.dir)
        }
        servers = cfgs
    }

    // MARK: Skills

    private func scanSkills(in dir: URL, source: String) -> [Skill] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { folder in
            let md = folder.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: md, encoding: .utf8) else { return nil }
            let fmatter = Self.frontMatter(text)
            let name = fmatter["name"] ?? folder.lastPathComponent
            return Skill(name: name, description: fmatter["description"] ?? "", dir: folder, source: source)
        }
    }

    /// Claude Code plugin commands (`commands/*.md`) work as skills: the file is the instructions.
    private func scanCommands(in dir: URL, source: String) -> [Skill] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).compactMap { f in
            guard f.pathExtension == "md", let text = try? String(contentsOf: f, encoding: .utf8) else { return nil }
            let fm = Self.frontMatter(text)
            return Skill(name: f.deletingPathExtension().lastPathComponent, description: fm["description"] ?? "", dir: dir, source: source, file: f)
        }
    }

    func loadSkill(_ name: String) -> String? {
        guard let s = skills.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        if let f = s.file { return "<skill name=\"\(s.name)\" dir=\"\(s.dir.path)\">\n\((try? String(contentsOf: f, encoding: .utf8)) ?? "")\n</skill>" }
        let body = (try? String(contentsOf: s.dir.appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? ""
        let files = (FileManager.default.enumerator(atPath: s.dir.path)?.allObjects as? [String] ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "SKILL.md" }.prefix(60)
        return """
        <skill name="\(s.name)" dir="\(s.dir.path)">
        \(body)
        </skill>
        Files in this skill (paths relative to \(s.dir.path)): \(files.isEmpty ? "none" : files.joined(separator: ", "))
        """
    }

    /// Moves a skill the person installed to the Trash.
    func removeSkill(_ s: Skill) {
        guard s.source == "squaddive", s.file == nil else { return }
        try? FileManager.default.trashItem(at: s.dir, resultingItemURL: nil)
        reload()
    }

    static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var out: [String: String] = [:]
        var key: String?
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let r = line.range(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") {
                let k = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                var v = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 { v = String(v.dropFirst().dropLast()) }
                if v == ">" || v == "|" { v = "" }
                out[k] = v; key = k
            } else if let k = key {
                out[k, default: ""] += (out[k]!.isEmpty ? "" : " ") + line.trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }

    // MARK: Plugins

    private func loadPlugins() -> [Plugin] {
        let disabled = Set(UserDefaults.standard.stringArray(forKey: "disabledPlugins") ?? [])
        let entries = (try? FileManager.default.contentsOfDirectory(at: pluginsDir, includingPropertiesForKeys: nil)) ?? []
        return entries.filter(\.hasDirectoryPath).map { dir in
            let manifest = [dir.appendingPathComponent(".claude-plugin/plugin.json"), dir.appendingPathComponent("plugin.json")]
                .lazy.compactMap { try? Data(contentsOf: $0) }.first
            let json = manifest.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            let name = json["name"] as? String ?? dir.lastPathComponent
            return Plugin(name: name, description: json["description"] as? String ?? "", version: json["version"] as? String ?? "",
                          dir: dir, enabled: !disabled.contains(name))
        }.sorted { $0.name < $1.name }
    }

    func setPlugin(_ name: String, enabled: Bool) {
        var d = Set(UserDefaults.standard.stringArray(forKey: "disabledPlugins") ?? [])
        if enabled { d.remove(name) } else { d.insert(name) }
        UserDefaults.standard.set(Array(d), forKey: "disabledPlugins")
        reload(); Crew.shared.load(); MCPHub.shared.sync()
    }

    /// Installs a plugin from a git URL (shallow clone) or a local folder (copied). Returns an error message on failure.
    func installPlugin(from source: String) async -> String? {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return "Enter a git URL or a folder path." }
        let local = (src as NSString).expandingTildeInPath
        var name = URL(fileURLWithPath: local).lastPathComponent.replacingOccurrences(of: ".git", with: "")
        if src.contains("://") || src.hasPrefix("git@") {
            name = (src.split(separator: "/").last.map(String.init) ?? "plugin").replacingOccurrences(of: ".git", with: "")
        }
        let dest = pluginsDir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return "A plugin named \(name) is already installed." }
        if FileManager.default.fileExists(atPath: local) {
            do { try FileManager.default.copyItem(at: URL(fileURLWithPath: local), to: dest) } catch { return error.localizedDescription }
        } else {
            let quoted = "'" + src.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let r = await Shell.run("git clone --depth 1 \(quoted) '\(dest.path)'", timeout: 120)
            if r.exitCode != 0 { return "git clone failed: \(r.output.suffix(300))" }
        }
        reload(); Crew.shared.load(); MCPHub.shared.sync()
        return nil
    }

    func uninstallPlugin(_ p: Plugin) {
        try? FileManager.default.trashItem(at: p.dir, resultingItemURL: nil)
        reload(); Crew.shared.load(); MCPHub.shared.sync()
    }

    /// Agents shipped by plugins (`agents/*.md` with front matter, Claude Code format).
    func pluginAgents() -> [AgentProfile] {
        let palette = ["#FF6B9A", "#FFD166", "#6BCBFF", "#9BE36B", "#C38BFF", "#FF8E5E"]
        var out: [AgentProfile] = []
        for (pi, p) in plugins.enumerated() where p.enabled {
            let dir = p.dir.appendingPathComponent("agents")
            for f in ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []) where f.pathExtension == "md" {
                guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let fm = Self.frontMatter(text)
                let raw = fm["name"] ?? f.deletingPathExtension().lastPathComponent
                let display = raw.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
                var body = text
                if let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: min(3, text.count))..<text.endIndex) {
                    body = String(text[end.upperBound...])
                }
                out.append(AgentProfile(id: "plugin-\(raw)", name: display, color: palette[(pi + out.count) % palette.count],
                                        icon: "puzzlepiece.extension.fill", role: fm["description"] ?? "Plugin agent from \(p.name)",
                                        model: fm["model"].flatMap { $0.hasPrefix("claude-") || Settings.provider(of: $0) != .anthropic ? $0 : nil }, soul: body))
            }
        }
        return out
    }

    // MARK: MCP configuration

    private func readServers(from file: URL, source: String, root: URL?) -> [ServerConfig] {
        guard let data = try? Data(contentsOf: file),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let dict = (json["mcpServers"] as? [String: Any]) ?? json
        func sub(_ s: String) -> String {
            guard let root else { return s }
            return s.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: root.path)
        }
        return dict.compactMap { name, v in
            guard let c = v as? [String: Any] else { return nil }
            var cfg = ServerConfig(name: name)
            cfg.command = (c["command"] as? String).map(sub)
            cfg.args = (c["args"] as? [String] ?? []).map(sub)
            cfg.env = (c["env"] as? [String: String] ?? [:]).mapValues(sub)
            cfg.url = c["url"] as? String
            cfg.headers = c["headers"] as? [String: String] ?? [:]
            cfg.disabled = c["disabled"] as? Bool ?? false
            cfg.source = source
            cfg.connector = c["connector"] as? String
            cfg.account = c["account"] as? String
            cfg.rules = c["tools"] as? [String: String] ?? [:]
            return (cfg.command != nil || cfg.url != nil) ? cfg : nil
        }.sorted { $0.name < $1.name }
    }

    private func writeServers(_ list: [ServerConfig]) {
        var dict: [String: Any] = [:]
        for s in list where s.source == "squaddive" {
            var c: [String: Any] = [:]
            if let url = s.url { c["type"] = "http"; c["url"] = url; if !s.headers.isEmpty { c["headers"] = s.headers } }
            else { c["command"] = s.command ?? ""; c["args"] = s.args; if !s.env.isEmpty { c["env"] = s.env } }
            if s.disabled { c["disabled"] = true }
            c["connector"] = s.connector
            c["account"] = s.account
            if !s.rules.isEmpty { c["tools"] = s.rules }
            dict[s.name] = c
        }
        let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": dict], options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: mcpFile)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mcpFile.path)
    }

    func upsertServer(_ s: ServerConfig) {
        var list = servers.filter { $0.source == "squaddive" && $0.name != s.name }
        var n = s; n.source = "squaddive"
        list.append(n)
        writeServers(list); reload(); MCPHub.shared.sync()
    }

    func removeServer(_ name: String) { removeServers([name]) }

    /// Removes servers together with their sign-ins and keys.
    func removeServers(_ names: Set<String>) {
        writeServers(servers.filter { $0.source == "squaddive" && !names.contains($0.name) })
        names.forEach(MCPAuth.signOut)
        reload(); MCPHub.shared.sync()
    }

    /// Changes several servers with one write.
    func update(_ names: Set<String>, _ change: (inout ServerConfig) -> Void) {
        writeServers(servers.map { s in var s = s; if names.contains(s.name) { change(&s) }; return s })
        reload(); MCPHub.shared.sync()
    }

    /// A name no other server has: the wanted one, else with a number behind it.
    func freeName(_ base: String) -> String {
        var name = base, n = 2
        while servers.contains(where: { $0.name == name }) { name = "\(base)-\(n)"; n += 1 }
        return name
    }

    func setServer(_ name: String, disabled: Bool) {
        guard var s = servers.first(where: { $0.name == name && $0.source == "squaddive" }) else { return }
        s.disabled = disabled; upsertServer(s)
    }

    /// Imports MCP servers from Claude Desktop and Claude Code configs (only names not already present). Returns count.
    @discardableResult
    func importFromClaude() -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let sources = [home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"),
                       home.appendingPathComponent(".claude.json")]
        var list = servers.filter { $0.source == "squaddive" }
        var added = 0
        for f in sources {
            for var s in readServers(from: f, source: "squaddive", root: nil) where !list.contains(where: { $0.name == s.name }) {
                s.source = "squaddive"; list.append(s); added += 1
            }
        }
        if added > 0 { writeServers(list); reload(); MCPHub.shared.sync() }
        return added
    }
}
