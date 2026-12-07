import AppKit
import Foundation

/// A node in the shared knowledge graph: a person, project, file, app, place, topic, preference or fact.
struct KGNode: Codable, Identifiable, Equatable {
    var id: String { key }
    var key: String                 // lowercased name, unique per owner scope
    var name: String
    var type: String
    var summary: String
    var attrs: [String: String] = [:]
    var owner: String? = nil        // agent id when written by an agent with private memory
    var updated = Date()
    var sources: [String] = []      // agent names that contributed
}

struct KGEdge: Codable, Equatable, Hashable {
    var from: String                // node key
    var relation: String
    var to: String
    var owner: String? = nil
}

/// Memory for the crew:
/// - Episodic: each agent's dated log in ~/.friday/agents/<id>/memory/YYYY-MM-DD.md (every run, timestamped).
/// - Durable: MEMORY.md per agent (`remember`).
/// - Shared: a knowledge graph in ~/.friday/knowledge/graph.json and a compact core memory every agent starts with.
/// - Dreaming: periodic consolidation of recent logs into the graph and core memory.
/// Agents with private memory keep their logs and graph writes to themselves.
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published private(set) var nodes: [KGNode] = []
    @Published private(set) var edges: [KGEdge] = []
    @Published private(set) var coreMemory = ""
    @Published private(set) var lastDream: Date?
    @Published var dreaming = false
    @Published var lastDreamSummary = ""

    var knowledgeDir: URL { Brand.dataDir.appendingPathComponent("knowledge", isDirectory: true) }
    private var graphFile: URL { knowledgeDir.appendingPathComponent("graph.json") }
    private var coreFile: URL { knowledgeDir.appendingPathComponent("core.md") }
    private var stateFile: URL { knowledgeDir.appendingPathComponent("dream-state.json") }
    private var timer: Timer?
    private var entriesSinceDream = 0

    func memoryDir(_ agentID: String) -> URL { Brand.dataDir.appendingPathComponent("agents/\(agentID)/memory", isDirectory: true) }

    func start() {
        try? FileManager.default.createDirectory(at: knowledgeDir.appendingPathComponent("dreams"), withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: graphFile), let g = try? dec.decode(Graph.self, from: d) { nodes = g.nodes; edges = g.edges }
        coreMemory = (try? String(contentsOf: coreFile, encoding: .utf8)) ?? ""
        if let d = try? Data(contentsOf: stateFile), let s = try? dec.decode(DreamState.self, from: d) { lastDream = s.last; entriesSinceDream = s.pending; lastDreamSummary = s.summary }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in Task { @MainActor in MemoryStore.shared.maybeDream() } }
    }

    private struct Graph: Codable { var nodes: [KGNode]; var edges: [KGEdge] }
    private struct DreamState: Codable { var last: Date?; var pending: Int; var summary: String }

    private func saveGraph() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(Graph(nodes: nodes, edges: edges)).write(to: graphFile, options: .atomic)
    }

    private func saveState() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(DreamState(last: lastDream, pending: entriesSinceDream, summary: lastDreamSummary)).write(to: stateFile, options: .atomic)
    }

    // MARK: Episodic memory (dated logs)

    static let dayFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    func logTurn(agent: AgentProfile, channel: String, request: String, outcome: String, ok: Bool) {
        let dir = memoryDir(agent.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let file = dir.appendingPathComponent("\(Self.dayFormatter.string(from: now)).md")
        let time = now.formatted(date: .omitted, time: .shortened)
        var entry = ""
        if !FileManager.default.fileExists(atPath: file.path) { entry += "# \(agent.name) — \(Self.dayFormatter.string(from: now))\n\n" }
        entry += "- **\(time)** [\(channel)] \(request.replacingOccurrences(of: "\n", with: " ").prefix(240))\n  → \(ok ? "" : "(failed) ")\(outcome.replacingOccurrences(of: "\n", with: " ").prefix(400))\n"
        append(entry, to: file)
        entriesSinceDream += 1
        saveState()
    }

    func logFact(agent: AgentProfile, _ fact: String) {
        let dir = memoryDir(agent.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(Self.dayFormatter.string(from: Date())).md")
        append("- **\(Date().formatted(date: .omitted, time: .shortened))** #remember \(fact)\n", to: file)
    }

    private func append(_ text: String, to file: URL) {
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: file, atomically: true, encoding: .utf8) }
    }

    /// Agents whose memory `viewer` may read: itself, plus every agent that isn't private.
    func readable(by viewer: AgentProfile?) -> [AgentProfile] {
        Crew.shared.agents.filter { $0.id == viewer?.id || !$0.privateMemory }
    }

    /// Recent log lines from the crew (newest last), for the context block.
    func recentActivity(for viewer: AgentProfile, limit: Int = 8) -> String {
        var lines: [(Date, String)] = []
        for a in readable(by: viewer) {
            for day in [Date(), Date().addingTimeInterval(-86_400)] {
                let f = memoryDir(a.id).appendingPathComponent("\(Self.dayFormatter.string(from: day)).md")
                guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                for l in text.components(separatedBy: "\n") where l.hasPrefix("- **") {
                    lines.append((day, "\(a.name): \(l.dropFirst(2))"))
                }
            }
        }
        return lines.suffix(limit).map { $0.1.replacingOccurrences(of: "**", with: "") }.joined(separator: "\n")
    }

    /// Searches dated logs, MEMORY.md files and the graph.
    func recall(_ query: String, viewer: AgentProfile, days: Int = 60) -> String {
        let terms = query.lowercased().split(separator: " ").map(String.init).filter { $0.count > 2 }
        guard !terms.isEmpty else { return "Give a few keywords." }
        func score(_ s: String) -> Int { let l = s.lowercased(); return terms.reduce(0) { $0 + (l.contains($1) ? 1 : 0) } }
        var hits: [(Int, String)] = []
        for a in readable(by: viewer) {
            let dir = memoryDir(a.id)
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(days)
            for f in files {
                guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let day = f.deletingPathExtension().lastPathComponent
                for l in text.components(separatedBy: "\n- ") { let sc = score(l); if sc > 0 { hits.append((sc, "[\(day) · \(a.name)] \(l.prefix(300))")) } }
            }
            if !a.memory.isEmpty { for l in a.memory.components(separatedBy: "\n") { let sc = score(l); if sc > 0 { hits.append((sc + 1, "[memory · \(a.name)] \(l)")) } } }
        }
        let graph = search(query, viewer: viewer)
        let top = hits.sorted { $0.0 > $1.0 }.prefix(15).map(\.1)
        return ([graph.isEmpty ? nil : "Knowledge graph:\n" + graph] + [top.isEmpty ? nil : "Memories:\n" + top.joined(separator: "\n")])
            .compactMap { $0 }.joined(separator: "\n\n").ifEmpty("Nothing found for \"\(query)\".")
    }

    // MARK: Knowledge graph

    private func visible(_ owner: String?, to viewer: AgentProfile?) -> Bool { owner == nil || owner == viewer?.id }

    func upsert(entities: [[String: Any]], relations: [[String: Any]], by agent: AgentProfile) -> String {
        let owner = agent.privateMemory ? agent.id : nil
        var added = 0, updated = 0
        for e in entities {
            guard let name = (e["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            let key = name.lowercased()
            let attrs = (e["attrs"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
            if let i = nodes.firstIndex(where: { $0.key == key && $0.owner == owner }) {
                if let s = e["summary"] as? String, !s.isEmpty { nodes[i].summary = s }
                if let t = e["type"] as? String, !t.isEmpty { nodes[i].type = t }
                nodes[i].attrs.merge(attrs) { _, new in new }
                nodes[i].updated = Date()
                if !nodes[i].sources.contains(agent.name) { nodes[i].sources.append(agent.name) }
                updated += 1
            } else {
                nodes.append(KGNode(key: key, name: name, type: e["type"] as? String ?? "fact", summary: e["summary"] as? String ?? "",
                                    attrs: attrs, owner: owner, sources: [agent.name]))
                added += 1
            }
        }
        var links = 0
        for r in relations {
            guard let f = (r["from"] as? String)?.lowercased(), let t = (r["to"] as? String)?.lowercased(), let rel = r["relation"] as? String else { continue }
            for k in [f, t] where !nodes.contains(where: { $0.key == k && $0.owner == owner }) {
                nodes.append(KGNode(key: k, name: (k == f ? r["from"] : r["to"]) as? String ?? k, type: "entity", summary: "", owner: owner, sources: [agent.name]))
            }
            let edge = KGEdge(from: f, relation: rel, to: t, owner: owner)
            if !edges.contains(edge) { edges.append(edge); links += 1 }
        }
        saveGraph()
        return "Knowledge graph: \(added) new, \(updated) updated, \(links) new links\(owner != nil ? " (private to \(agent.name))" : "")."
    }

    func search(_ query: String, viewer: AgentProfile?, limit: Int = 12) -> String {
        let q = query.lowercased()
        let terms = q.split(separator: " ").map(String.init).filter { $0.count > 2 }
        let matches = nodes.filter { n in
            visible(n.owner, to: viewer) && (n.key.contains(q) || terms.contains { n.key.contains($0) || n.summary.lowercased().contains($0) })
        }.prefix(limit)
        return matches.map { n in
            let rels = edges.filter { visible($0.owner, to: viewer) && ($0.from == n.key || $0.to == n.key) }.prefix(6)
                .map { $0.from == n.key ? "\($0.relation) → \($0.to)" : "← \($0.relation) \($0.from)" }
            return "• \(n.name) (\(n.type)): \(n.summary)\(n.attrs.isEmpty ? "" : " " + n.attrs.map { "\($0)=\($1)" }.joined(separator: ", "))\(rels.isEmpty ? "" : " | " + rels.joined(separator: "; "))"
        }.joined(separator: "\n")
    }

    // MARK: Dreaming

    /// Dream when it's been a while and there's material, preferably at night or while nobody is working.
    func maybeDream() {
        guard !dreaming, entriesSinceDream > 0, Crew.shared.busySessions.isEmpty else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let since = lastDream.map { Date().timeIntervalSince($0) } ?? .infinity
        let nightly = (2...5).contains(hour) && since > 12 * 3600
        let backlog = entriesSinceDream >= 25 && since > 2 * 3600
        if nightly || backlog { Task { _ = await dream() } }
    }

    /// Consolidates recent shared logs into the knowledge graph and the core memory. Returns a summary.
    func dream() async -> String {
        guard !dreaming else { return "Already dreaming." }
        guard let key = Settings.shared.apiKey else { return "No API key." }
        dreaming = true
        defer { dreaming = false }
        // Material: up to the last 3 days of non-private logs.
        var logs = ""
        for a in Crew.shared.agents where !a.privateMemory {
            for d in 0..<3 {
                let f = memoryDir(a.id).appendingPathComponent("\(Self.dayFormatter.string(from: Date().addingTimeInterval(Double(-d) * 86_400))).md")
                if let t = try? String(contentsOf: f, encoding: .utf8) { logs += "\n## \(a.name) \(f.deletingPathExtension().lastPathComponent)\n\(t.suffix(6000))" }
            }
            if !a.memory.isEmpty { logs += "\n## \(a.name) MEMORY.md\n\(a.memory.suffix(2000))" }
        }
        guard !logs.isEmpty else { return "Nothing new to dream about." }
        let existing = nodes.filter { $0.owner == nil }.prefix(200).map { "\($0.name) [\($0.type)]: \($0.summary)" }.joined(separator: "\n")
        let prompt = """
        You are the crew's memory consolidation process ("dreaming"). Read the recent activity logs of a team of AI agents \
        working for one user on their Mac, plus the existing shared knowledge graph and core memory. Produce:
        - core_memory: a compact Markdown brief (max ~1200 characters) of what every agent should know about the user: \
        identity, preferences, recurring routines, active projects and important people/files. Keep stable facts; drop stale ones.
        - entities: people, projects, files/folders, apps, places, topics, preferences and facts worth remembering (new or updated), \
        each with a one-sentence summary and optional attributes.
        - relations: links between entities (from, relation, to), using entity names.
        - dream_notes: 3–8 bullet points of what you learned or noticed (patterns, things to follow up, contradictions).
        Only include things grounded in the logs. Never include secrets, passwords or keys.

        <core_memory>
        \(coreMemory.isEmpty ? "(empty)" : coreMemory)
        </core_memory>
        <knowledge_graph>
        \(existing.isEmpty ? "(empty)" : existing)
        </knowledge_graph>
        <logs>
        \(logs)
        </logs>
        """
        let entity: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["name", "type", "summary"],
                                     "properties": ["name": ["type": "string"], "type": ["type": "string"], "summary": ["type": "string"]]]
        let relation: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["from", "relation", "to"],
                                       "properties": ["from": ["type": "string"], "relation": ["type": "string"], "to": ["type": "string"]]]
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["core_memory", "entities", "relations", "dream_notes"],
            "properties": ["core_memory": ["type": "string"], "entities": ["type": "array", "items": entity],
                           "relations": ["type": "array", "items": relation], "dream_notes": ["type": "string"]],
        ]
        let body: [String: Any] = [
            "model": Settings.shared.model, "max_tokens": 16000,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": prompt]],
        ]
        do {
            let resp = try await AnthropicClient().stream(body, apiKey: key) { _ in }
            Spend.shared.record(resp, model: Settings.shared.model, agentID: "dreaming", kind: "dream")
            let text = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            guard let data = text.data(using: .utf8), let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return "Dream output wasn't valid JSON."
            }
            let dreamer = AgentProfile(id: "dream", name: "Dreaming", color: "#FFFFFF", icon: "moon", role: "")
            let r = upsert(entities: out["entities"] as? [[String: Any]] ?? [], relations: out["relations"] as? [[String: Any]] ?? [], by: dreamer)
            if let core = out["core_memory"] as? String, !core.isEmpty {
                coreMemory = core
                try? core.write(to: coreFile, atomically: true, encoding: .utf8)
            }
            let notes = out["dream_notes"] as? String ?? ""
            let journal = knowledgeDir.appendingPathComponent("dreams/\(Self.dayFormatter.string(from: Date())).md")
            append("## \(Date().formatted(date: .omitted, time: .shortened))\n\(notes)\n\n_\(r)_\n\n", to: journal)
            lastDream = Date(); entriesSinceDream = 0
            lastDreamSummary = "\(r) \(notes.split(separator: "\n").first.map(String.init) ?? "")"
            saveState()
            return "Dreamt over recent activity. \(r)"
        } catch {
            return "Dreaming failed: \(error.localizedDescription)"
        }
    }
}

extension String { func ifEmpty(_ alt: String) -> String { isEmpty ? alt : self } }
