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
    var hits: Int? = nil            // times recalled (ranking)
    var lastUsed: Date? = nil       // last time it was recalled
    var confidence: Double? = nil   // 0…1, how sure the crew is (nil = stated, treated as 0.8)
    var created: Date? = nil
    var aliases: [String]? = nil
    var archived: Bool? = nil       // faded out by decay; hidden from recall but kept

    /// Ranking weight: recently touched and often used knowledge comes first.
    var weight: Double {
        let age = Date().timeIntervalSince(max(updated, lastUsed ?? updated)) / 86_400
        return max(0.2, exp(-age / 45)) * (1 + 0.35 * log(1 + Double(hits ?? 0)))
    }
}

struct KGEdge: Codable, Equatable, Hashable {
    var from: String                // node key
    var relation: String
    var to: String
    var owner: String? = nil
    var since: Date? = nil          // when it became true (or was learned)
    var until: Date? = nil          // when it stopped being true (superseded or ended); nil = current
    var confidence: Double? = nil
    var source: String? = nil       // who said so

    var isCurrent: Bool { until == nil }
    func same(_ o: KGEdge) -> Bool { from == o.from && relation.lowercased() == o.relation.lowercased() && to == o.to && owner == o.owner }
}

extension KGNode: Kept {
    static var blank: Self { .init(key: "", name: "", type: "topic", summary: "") }
    static var needs: [String] { ["key", "name"] }
}

extension KGEdge: Kept {
    static var blank: Self { .init(from: "", relation: "", to: "") }
    static var needs: [String] { ["from", "relation", "to"] }
}

/// One change to the graph, for the history timeline.
struct KGChange: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var op: String                  // added, updated, linked, superseded, ended, merged, removed, faded
    var subject: String
    var detail: String = ""
    var by: String = ""
}

/// Memory for the crew:
/// - Episodic: each agent's dated log in ~/.squaddive/agents/<id>/memory/YYYY-MM-DD.md (every run, timestamped).
/// - Durable: MEMORY.md per agent (`remember`).
/// - Shared: a knowledge graph in ~/.squaddive/knowledge/graph.json and a compact core memory every agent starts with.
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
    @Published private(set) var history: [KGChange] = []
    @Published var extracting = false

    var knowledgeDir: URL { Brand.dataDir.appendingPathComponent("knowledge", isDirectory: true) }
    private var graphFile: URL { knowledgeDir.appendingPathComponent("graph.json") }
    private var coreFile: URL { knowledgeDir.appendingPathComponent("core.md") }
    private var stateFile: URL { knowledgeDir.appendingPathComponent("dream-state.json") }
    private var historyFile: URL { knowledgeDir.appendingPathComponent("history.jsonl") }
    /// `tries`: how often an answer about this turn couldn't be read.
    private(set) var pendingTurns: [(agent: AgentProfile, text: String, tries: Int)] = []
    private var extractFailures = 0, dreamFailures = 0
    /// After a dream that failed, not before this.
    private(set) var dreamAgain = Date.distantPast

    /// How long to leave paid work alone that failed this many times in a row: 10 minutes at first, 6 hours at most.
    nonisolated static func pause(after failures: Int) -> TimeInterval { min(6 * 3600, 600 * pow(2, Double(min(max(failures, 1), 10) - 1))) }
    private var extractTask: Task<Void, Never>?
    private var timer: Timer?
    private var entriesSinceDream = 0

    func memoryDir(_ agentID: String) -> URL { Brand.dataDir.appendingPathComponent("agents/\(agentID)/memory", isDirectory: true) }

    func start() {
        try? FileManager.default.createDirectory(at: knowledgeDir.appendingPathComponent("dreams"), withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let g: Graph = SafeStore.load(graphFile, salvage: { r in
            r.list("nodes").flatMap { nodes in r.list("edges").map { Graph(nodes: nodes, edges: $0) } }
        }) { nodes = g.nodes; edges = g.edges }
        coreMemory = (try? String(contentsOf: coreFile, encoding: .utf8)) ?? ""
        history = ((try? String(contentsOf: historyFile, encoding: .utf8)) ?? "").split(separator: "\n").suffix(400)
            .compactMap { try? dec.decode(KGChange.self, from: Data($0.utf8)) }
        if let s: DreamState = SafeStore.load(stateFile, salvage: { DreamState(last: $0.value("last"), pending: $0.value("pending") ?? 0, summary: $0.value("summary") ?? "") }) { lastDream = s.last; entriesSinceDream = s.pending; lastDreamSummary = s.summary }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in Task { @MainActor in MemoryStore.shared.maybeDream() } }
    }

    private struct Graph: Codable { var nodes: [KGNode]; var edges: [KGEdge] }
    private struct DreamState: Codable { var last: Date?; var pending: Int; var summary: String }

    private func saveGraph() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        SafeStore.write(try? enc.encode(Graph(nodes: nodes, edges: edges)), to: graphFile)
    }

    private func saveState() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        SafeStore.write(try? enc.encode(DreamState(last: lastDream, pending: entriesSinceDream, summary: lastDreamSummary)), to: stateFile)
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
        if ok { queueExtraction(agent: agent, text: "[\(channel)] User: \(request.prefix(1500))\nAgent: \(outcome.prefix(2500))") }
    }

    func logFact(agent: AgentProfile, _ fact: String) {
        let dir = memoryDir(agent.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(Self.dayFormatter.string(from: Date())).md")
        append("- **\(Date().formatted(date: .omitted, time: .shortened))** #remember \(fact)\n", to: file)
    }

    private func append(_ text: String, to file: URL) {
        if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(text.utf8)); try? h.close() }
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
        func score(_ s: String) -> Double { let l = s.lowercased(); return Double(terms.reduce(0) { $0 + (l.contains($1) ? 1 : 0) }) }
        var hits: [(Double, String)] = []
        for a in readable(by: viewer) {
            let dir = memoryDir(a.id)
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(days)
            for (age, f) in files.enumerated() {
                guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let day = f.deletingPathExtension().lastPathComponent
                let recency = max(0.25, exp(-Double(age) / 20))   // newer days rank higher
                for l in text.components(separatedBy: "\n- ") { let sc = score(l); if sc > 0 { hits.append((sc * recency, "[\(day) · \(a.name)] \(l.prefix(300))")) } }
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

    /// Adds or updates entities and relations. Relations can be `exclusive` (a new value replaces the old one, which is kept
    /// as history with an end date — e.g. "lives in", "works at") or `ended` (stopped being true).
    func upsert(entities: [[String: Any]], relations: [[String: Any]], by agent: AgentProfile) -> String {
        let owner = agent.privateMemory ? agent.id : nil
        var added = 0, updated = 0
        let now = Date()
        func resolve(_ name: String) -> String {
            let k = name.lowercased().trimmingCharacters(in: .whitespaces)
            if nodes.contains(where: { $0.key == k && $0.owner == owner }) { return k }
            if let n = nodes.first(where: { $0.owner == owner && ($0.aliases ?? []).contains { $0.lowercased() == k } }) { return n.key }
            return k
        }
        for e in entities {
            guard let name = (e["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            let key = resolve(name)
            var attrs: [String: String] = [:]
            if let a = e["attrs"] as? [String: Any] { attrs = a.mapValues { "\($0)" } }
            else if let a = e["attrs"] as? [[String: Any]] { for kv in a { if let k = kv["key"] as? String { attrs[k] = "\(kv["value"] ?? "")" } } }
            let conf = (e["confidence"] as? Double) ?? (e["confidence"] as? NSNumber)?.doubleValue
            let aliases = (e["aliases"] as? [String] ?? []).filter { !$0.isEmpty && $0.lowercased() != key }
            if let i = nodes.firstIndex(where: { $0.key == key && $0.owner == owner }) {
                var changed: [String] = []
                if let s = e["summary"] as? String, !s.isEmpty, s != nodes[i].summary { nodes[i].summary = s; changed.append("summary") }
                if let t = e["type"] as? String, !t.isEmpty, t != "entity", t != nodes[i].type { nodes[i].type = t; changed.append("type") }
                for (k, v) in attrs where nodes[i].attrs[k] != v { changed.append("\(k)=\(v)") }
                nodes[i].attrs.merge(attrs) { _, new in new }
                if let c = conf { nodes[i].confidence = max(nodes[i].confidence ?? 0, c) }
                if !aliases.isEmpty { nodes[i].aliases = Array(Set((nodes[i].aliases ?? []) + aliases)) }
                if nodes[i].archived == true { nodes[i].archived = nil; changed.append("revived") }
                nodes[i].updated = now
                if !nodes[i].sources.contains(agent.name) { nodes[i].sources.append(agent.name) }
                if !changed.isEmpty { updated += 1; log("updated", nodes[i].name, changed.joined(separator: ", ").prefix(200).description, by: agent.name) }
            } else {
                var n = KGNode(key: key, name: name, type: e["type"] as? String ?? "fact", summary: e["summary"] as? String ?? "",
                               attrs: attrs, owner: owner, sources: [agent.name])
                n.confidence = conf; n.created = now; n.aliases = aliases.isEmpty ? nil : aliases
                nodes.append(n)
                added += 1
                log("added", name, "\(n.type)\(n.summary.isEmpty ? "" : ": \(n.summary.prefix(140))")", by: agent.name)
            }
        }
        var links = 0, superseded = 0, ended = 0
        for r in relations {
            guard let fRaw = r["from"] as? String, let tRaw = r["to"] as? String, let rel = r["relation"] as? String, !rel.isEmpty else { continue }
            let f = resolve(fRaw), t = resolve(tRaw)
            for (k, raw) in [(f, fRaw), (t, tRaw)] where !nodes.contains(where: { $0.key == k && $0.owner == owner }) {
                var n = KGNode(key: k, name: raw, type: "entity", summary: "", owner: owner, sources: [agent.name]); n.created = now
                nodes.append(n)
            }
            var edge = KGEdge(from: f, relation: rel, to: t, owner: owner)
            if r["ended"] as? Bool == true {
                for i in edges.indices where edges[i].same(edge) && edges[i].isCurrent { edges[i].until = now; ended += 1; log("ended", "\(fRaw) \(rel) \(tRaw)", by: agent.name) }
                continue
            }
            if r["exclusive"] as? Bool == true {
                for i in edges.indices where edges[i].from == f && edges[i].relation.lowercased() == rel.lowercased() && edges[i].owner == owner && edges[i].to != t && edges[i].isCurrent {
                    edges[i].until = now; superseded += 1
                    log("superseded", "\(fRaw) \(rel) \(nodes.first { $0.key == edges[i].to }?.name ?? edges[i].to)", "now \(tRaw)", by: agent.name)
                }
            }
            if let i = edges.firstIndex(where: { $0.same(edge) && $0.isCurrent }) {
                if let c = (r["confidence"] as? Double) { edges[i].confidence = max(edges[i].confidence ?? 0, c) }
                continue
            }
            edge.since = (r["since"] as? String).flatMap { Alarms.parseWhen($0) } ?? now
            edge.confidence = r["confidence"] as? Double
            edge.source = agent.name
            edges.append(edge); links += 1
            log("linked", "\(fRaw) \(rel) \(tRaw)", by: agent.name)
        }
        saveGraph()
        var out = "Knowledge graph: \(added) new, \(updated) updated, \(links) new links"
        if superseded > 0 { out += ", \(superseded) superseded" }
        if ended > 0 { out += ", \(ended) ended" }
        return out + "\(owner != nil ? " (private to \(agent.name))" : "")."
    }

    /// Someone or something the user took out themselves, with everything linked to it, whoever noted it.
    func forget(_ name: String) {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard nodes.contains(where: { $0.key == key }) else { return }
        nodes.removeAll { $0.key == key }
        edges.removeAll { $0.from == key || $0.to == key }
        log("removed", name, by: "you")
        saveGraph()
    }

    /// Another name for the same one: what is known stays with it.
    func rename(_ old: String, to new: String) {
        let from = old.lowercased().trimmingCharacters(in: .whitespaces), to = new.lowercased().trimmingCharacters(in: .whitespaces)
        guard !to.isEmpty else { return }
        if from != to, nodes.contains(where: { $0.key == to }) { forget(old); return }   // the new name has its own entry already
        for i in nodes.indices where nodes[i].key == from { nodes[i].key = to; nodes[i].name = new }
        for i in edges.indices {
            if edges[i].from == from { edges[i].from = to }
            if edges[i].to == from { edges[i].to = to }
        }
    }

    // MARK: History

    private func log(_ op: String, _ subject: String, _ detail: String = "", by: String) {
        let c = KGChange(op: op, subject: subject, detail: detail, by: by)
        history.append(c)
        if history.count > 400 { history.removeFirst(history.count - 400) }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(c) { append(String(decoding: d, as: UTF8.self) + "\n", to: historyFile) }
    }

    /// Current and past relations of a node, newest first.
    func relations(of key: String, viewer: AgentProfile?) -> (current: [KGEdge], past: [KGEdge]) {
        let all = edges.filter { visible($0.owner, to: viewer) && ($0.from == key || $0.to == key) }
        return (all.filter(\.isCurrent).sorted { ($0.since ?? .distantPast) > ($1.since ?? .distantPast) },
                all.filter { !$0.isCurrent }.sorted { ($0.until ?? .distantPast) > ($1.until ?? .distantPast) })
    }

    func name(of key: String) -> String { nodes.first { $0.key == key }?.name ?? key }

    // MARK: Automatic extraction (after turns, cheap model)

    /// Queues a finished turn; a cheap model extracts entities and relations from a batch of turns a minute later.
    func queueExtraction(agent: AgentProfile, text: String) {
        guard UserDefaults.standard.object(forKey: "autoExtract") as? Bool ?? true, !agent.id.hasPrefix("guest-"), agent.id != "dream" else { return }
        pendingTurns.append((agent, String(text.prefix(4000)), 0))
        if pendingTurns.count > 60 { pendingTurns.removeFirst(pendingTurns.count - 60) }
        scheduleExtraction(in: 60)
    }

    private func scheduleExtraction(in wait: TimeInterval) {
        guard extractTask == nil else { return }
        extractTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            await self.extractPending()
            self.extractTask = nil
            guard !self.pendingTurns.isEmpty, Settings.shared.hasAnyKey else { return }
            self.scheduleExtraction(in: self.extractFailures > 0 ? Self.pause(after: self.extractFailures) : 60)
        }
    }

    /// Turns whose knowledge wasn't saved wait for the next try, ahead of newer ones. One whose answer can't be read three times is let go.
    private func putBack(_ turns: [(agent: AgentProfile, text: String, tries: Int)], unread: Bool) {
        pendingTurns.insert(contentsOf: turns.map { ($0.agent, $0.text, $0.tries + (unread ? 1 : 0)) }.filter { $0.2 < 3 }, at: 0)
    }

    @discardableResult
    func extractPending() async -> String {
        guard !pendingTurns.isEmpty else { return "Nothing to extract." }
        guard Settings.shared.hasAnyKey else { return "No API key." }
        if let why = Spend.shared.blocked(agentID: "memory") { extractFailures += 1; return why }
        let batch = pendingTurns.prefix(12); pendingTurns.removeFirst(batch.count)
        var failed = false
        extracting = true
        defer { extracting = false }
        // Group by memory scope so private agents' facts stay private.
        var groups: [String: (AgentProfile, [(agent: AgentProfile, text: String, tries: Int)])] = [:]
        for t in batch { let k = t.agent.privateMemory ? t.agent.id : "shared"; groups[k, default: (t.agent, [])].1.append(t) }
        var results: [String] = []
        for (_, (agent, turns)) in groups {
            let known = nodes.filter { visible($0.owner, to: agent) && $0.archived != true }.sorted { $0.weight > $1.weight }.prefix(120)
                .map { "\($0.name) [\($0.type)]" }.joined(separator: ", ")
            let current = edges.filter { visible($0.owner, to: agent) && $0.isCurrent }.suffix(120)
                .map { "\(name(of: $0.from)) — \($0.relation) → \(name(of: $0.to))" }.joined(separator: "\n")
            let prompt = """
            Extract durable knowledge about the user's world from these conversation turns between the user and their AI agents. \
            Only facts likely to matter later: people (and how they relate to the user), places, organisations, projects, \
            preferences and tastes, routines, plans and trips, possessions, accounts (never secrets), commitments. Skip chit-chat, \
            one-off task details and anything already known unless it changed.
            - entities: name (reuse the known name exactly when it's the same thing), type (person, place, org, project, preference, \
            event, trip, item, topic, routine…), summary (one sentence, standalone), attrs (key/value pairs), confidence 0–1.
            - relations: from, relation, to — reading as a sentence "<from> <relation> <to>" (e.g. Priya · is sister of · user; \
            user · likes · dosa; Priya · lives in · Pune). Short verb phrases: lives in, works at, likes, is sister of, flying to. \
            exclusive=true when a subject can have only one value at a time (lives in, works at, status, current project) so the old \
            one is superseded, since (ISO date if stated), confidence.
            - ended: relations from the current list below that the turns show are no longer true.
            The user is "user". Return empty arrays when there's nothing worth keeping.

            <known_entities>\(known.isEmpty ? "(none)" : known)</known_entities>
            <current_relations>
            \(current.isEmpty ? "(none)" : current)
            </current_relations>
            <turns>
            \(turns.map(\.text).joined(separator: "\n---\n"))
            </turns>
            """
            let str: [String: Any] = ["type": "string"], num: [String: Any] = ["type": "number"]
            let kv: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["key", "value"], "properties": ["key": str, "value": str]]
            let ent: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["name", "type", "summary", "attrs", "confidence"],
                                      "properties": ["name": str, "type": str, "summary": str, "attrs": ["type": "array", "items": kv], "confidence": num]]
            let rel: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["from", "relation", "to", "exclusive", "since", "confidence"],
                                      "properties": ["from": str, "relation": str, "to": str, "exclusive": ["type": "boolean"], "since": str, "confidence": num]]
            let endRel: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["from", "relation", "to"], "properties": ["from": str, "relation": str, "to": str]]
            let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["entities", "relations", "ended"],
                                         "properties": ["entities": ["type": "array", "items": ent], "relations": ["type": "array", "items": rel], "ended": ["type": "array", "items": endRel]]]
            let model = Settings.shared.resolve(UserDefaults.standard.string(forKey: "extractModel") ?? "cheap")
            let body: [String: Any] = ["model": model, "max_tokens": 4000,
                                       "output_config": ["format": ["type": "json_schema", "schema": schema]],
                                       "messages": [["role": "user", "content": prompt]]]
            do {
                let resp = try await AnthropicClient().send(body)
                Spend.shared.record(resp, model: model, agentID: "memory", kind: "extract")
                let text = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                guard let out = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                    failed = true; putBack(turns, unread: true)
                    results.append("The answer couldn't be read."); continue
                }
                let ents = (out["entities"] as? [[String: Any]] ?? []).filter { ($0["confidence"] as? Double ?? 1) >= 0.5 && !WorldState.looksSecret("\($0)") }
                var rels = (out["relations"] as? [[String: Any]] ?? []).filter { ($0["confidence"] as? Double ?? 1) >= 0.5 }
                rels = rels.map { var r = $0; if (r["since"] as? String ?? "").isEmpty { r.removeValue(forKey: "since") }; return r }
                rels += (out["ended"] as? [[String: Any]] ?? []).map { var r = $0; r["ended"] = true; return r }
                guard !ents.isEmpty || !rels.isEmpty else { continue }
                var scribe = AgentProfile(id: "memory", name: "Memory", color: "#FFFFFF", icon: "brain", role: "")
                if agent.privateMemory { scribe = agent }
                results.append(upsert(entities: ents, relations: rels, by: scribe))
            } catch {
                failed = true; putBack(turns, unread: false)
                results.append("Extraction failed: \(error.localizedDescription)")
            }
        }
        extractFailures = failed ? extractFailures + 1 : 0
        return results.isEmpty ? "Nothing worth keeping." : results.joined(separator: " ")
    }

    // MARK: Decay

    /// Fades knowledge nobody uses: weak, unlinked, low-confidence nodes older than 60 days are archived (kept, hidden from recall).
    func decay() -> Int {
        let linked = Set(edges.filter(\.isCurrent).flatMap { [$0.from, $0.to] })
        var n = 0
        for i in nodes.indices where nodes[i].archived != true && !linked.contains(nodes[i].key) && nodes[i].type != "person" {
            let age = Date().timeIntervalSince(nodes[i].updated) / 86_400
            if age > 60 && nodes[i].weight < 0.3 && (nodes[i].confidence ?? 0.8) < 0.7 {
                nodes[i].archived = true; n += 1
                log("faded", nodes[i].name, "unused for \(Int(age)) days", by: "decay")
            }
        }
        if n > 0 { saveGraph() }
        return n
    }

    func search(_ query: String, viewer: AgentProfile?, limit: Int = 12) -> String {
        let q = query.lowercased()
        let terms = q.split(separator: " ").map(String.init).filter { $0.count > 2 }
        func textScore(_ n: KGNode) -> Double {
            var s = n.key.contains(q) ? 3.0 : 0
            for t in terms { if n.key.contains(t) { s += 2 }; if n.summary.lowercased().contains(t) { s += 1 }; if n.attrs.values.contains(where: { $0.lowercased().contains(t) }) { s += 0.5 } }
            return s
        }
        var scored: [(node: KGNode, score: Double)] = []
        for n in nodes where visible(n.owner, to: viewer) && n.archived != true {
            let s = textScore(n) + ((n.aliases ?? []).contains { $0.lowercased().contains(q) } ? 3 : 0)
            if s > 0 { scored.append((n, s * n.weight)) }
        }
        scored.sort { $0.score > $1.score }
        let ranked: [KGNode] = scored.prefix(limit).map { $0.node }
        // Using knowledge makes it rank higher next time.
        let used = Set(ranked.map { $0.key })
        for i in nodes.indices where used.contains(nodes[i].key) { nodes[i].hits = (nodes[i].hits ?? 0) + 1; nodes[i].lastUsed = Date() }
        if !used.isEmpty { saveGraph() }
        let matches = ranked
        return matches.map { n in
            let (cur, past) = relations(of: n.key, viewer: viewer)
            var rels = cur.prefix(6).map { $0.from == n.key ? "\($0.relation) → \(name(of: $0.to))" : "← \($0.relation) \(name(of: $0.from))" }
            rels += past.prefix(3).map { "(until \(($0.until ?? Date()).formatted(date: .abbreviated, time: .omitted))) \($0.from == n.key ? "\($0.relation) → \(name(of: $0.to))" : "← \($0.relation) \(name(of: $0.from))")" }
            return "• \(n.name) (\(n.type)): \(n.summary)\(n.attrs.isEmpty ? "" : " " + n.attrs.map { "\($0)=\($1)" }.joined(separator: ", "))\(rels.isEmpty ? "" : " | " + rels.joined(separator: "; "))"
        }.joined(separator: "\n")
    }

    // MARK: Dreaming

    /// Dream when it's been a while and there's material, preferably at night or while nobody is working.
    func maybeDream() {
        guard !dreaming, entriesSinceDream > 0, Date() >= dreamAgain, Crew.shared.busySessions.isEmpty else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let since = lastDream.map { Date().timeIntervalSince($0) } ?? .infinity
        let nightly = (2...5).contains(hour) && since > 12 * 3600
        let backlog = entriesSinceDream >= 25 && since > 2 * 3600
        if nightly || backlog { Task { _ = await dream() } }
    }

    /// Consolidates recent shared logs into the knowledge graph and the core memory. Returns a summary.
    func dream() async -> String {
        guard !dreaming else { return "Already dreaming." }
        guard Settings.shared.hasAnyKey else { return "No API key." }
        if let why = Spend.shared.blocked(agentID: "dreaming") { return why }
        dreaming = true
        var failed = false
        defer {
            dreaming = false
            dreamFailures = failed ? dreamFailures + 1 : 0
            dreamAgain = failed ? Date().addingTimeInterval(Self.pause(after: dreamFailures)) : .distantPast
        }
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
        let existing = nodes.filter { $0.owner == nil }.sorted { $0.weight > $1.weight }.prefix(250)
            .map { "\($0.name) [\($0.type)]: \($0.summary)" }.joined(separator: "\n")
        let prompt = """
        You are the crew's memory consolidation process ("dreaming"). Read the recent activity logs of a team of AI agents \
        working for one user on their Mac, plus the existing shared knowledge graph and core memory. Don't rewrite memory — \
        return small, precise EDITS:
        - core_edits: changes to the core memory, a compact Markdown brief (max ~1500 characters) every agent always sees: \
        identity, preferences, routines, active projects, important people/files. op=add (new line), replace (old → new, old \
        must be an exact substring), remove (old). Only stable, high-value facts belong there.
        - entity_edits: knowledge-graph changes. op=add (new entity), update (refresh summary/type of an existing one), \
        merge (name is a duplicate of `into` — fold it in), delete (wrong or obsolete). Give each a one-sentence summary.
        - relations: new links between entities (from, relation, to), using entity names.
        - dream_notes: 3–8 bullet points of what you learned or noticed (patterns, follow-ups, contradictions).
        Only include things grounded in the logs. Prefer no edit over a speculative one. Never include secrets, passwords or keys.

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
        let str: [String: Any] = ["type": "string"]
        let coreEdit: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["op", "old", "new"],
                                       "properties": ["op": ["type": "string", "enum": ["add", "replace", "remove"]], "old": str, "new": str]]
        let entityEdit: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["op", "name", "type", "summary", "into"],
                                         "properties": ["op": ["type": "string", "enum": ["add", "update", "merge", "delete"]], "name": str, "type": str, "summary": str, "into": str]]
        let relation: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["from", "relation", "to"],
                                       "properties": ["from": str, "relation": str, "to": str]]
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["core_edits", "entity_edits", "relations", "dream_notes"],
            "properties": ["core_edits": ["type": "array", "items": coreEdit], "entity_edits": ["type": "array", "items": entityEdit],
                           "relations": ["type": "array", "items": relation], "dream_notes": str],
        ]
        let body: [String: Any] = [
            "model": Settings.shared.model, "max_tokens": 16000,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": prompt]],
        ]
        do {
            let resp = try await AnthropicClient().stream(body) { _ in }
            Spend.shared.record(resp, model: Settings.shared.model, agentID: "dreaming", kind: "dream")
            let text = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            guard let data = text.data(using: .utf8), let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                failed = true
                return "Dream output wasn't valid JSON."
            }
            let backup = self.backup(label: "dream")
            var r = applyDream(out)
            let faded = decay()
            if faded > 0 { r += " \(faded) faded." }
            let notes = out["dream_notes"] as? String ?? ""
            let journal = knowledgeDir.appendingPathComponent("dreams/\(Self.dayFormatter.string(from: Date())).md")
            append("## \(Date().formatted(date: .omitted, time: .shortened))\n\(notes)\n\n_\(r)_ (backup: \(backup.lastPathComponent))\n\n", to: journal)
            lastDream = Date(); entriesSinceDream = 0
            lastDreamSummary = "\(r) \(notes.split(separator: "\n").first.map(String.init) ?? "")"
            saveState()
            return "Dreamt over recent activity. \(r)"
        } catch {
            failed = true
            return "Dreaming failed: \(error.localizedDescription)"
        }
    }

    /// Applies a dream's edits. Returns a one-line summary.
    func applyDream(_ out: [String: Any]) -> String {
        var core = coreMemory
        var coreOps = 0
        for e in out["core_edits"] as? [[String: Any]] ?? [] {
            let old = (e["old"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let new = (e["new"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch e["op"] as? String {
            case "add" where !new.isEmpty && !core.contains(new): core += (core.isEmpty || core.hasSuffix("\n") ? "" : "\n") + new + "\n"; coreOps += 1
            case "replace" where !old.isEmpty && core.contains(old): core = core.replacingOccurrences(of: old, with: new); coreOps += 1
            case "remove" where !old.isEmpty && core.contains(old): core = core.replacingOccurrences(of: old, with: ""); coreOps += 1
            default: break
            }
        }
        core = core.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        if coreOps > 0, core != coreMemory { coreMemory = core; try? core.write(to: coreFile, atomically: true, encoding: .utf8) }

        let dreamer = AgentProfile(id: "dream", name: "Dreaming", color: "#FFFFFF", icon: "moon", role: "")
        var upserts: [[String: Any]] = []
        var merged = 0, deleted = 0
        for e in out["entity_edits"] as? [[String: Any]] ?? [] {
            let name = (e["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let key = name.lowercased()
            guard !name.isEmpty else { continue }
            switch e["op"] as? String {
            case "delete":
                if nodes.contains(where: { $0.key == key && $0.owner == nil }) {
                    nodes.removeAll { $0.key == key && $0.owner == nil }
                    edges.removeAll { $0.owner == nil && ($0.from == key || $0.to == key) }
                    deleted += 1
                    log("removed", name, by: "dreaming")
                }
            case "merge":
                let into = (e["into"] as? String ?? "").lowercased()
                guard !into.isEmpty, into != key, let src = nodes.firstIndex(where: { $0.key == key && $0.owner == nil }),
                      let dst = nodes.firstIndex(where: { $0.key == into && $0.owner == nil }) else { continue }
                nodes[dst].attrs.merge(nodes[src].attrs) { old, _ in old }
                nodes[dst].hits = (nodes[dst].hits ?? 0) + (nodes[src].hits ?? 0)
                nodes[dst].sources = Array(Set(nodes[dst].sources + nodes[src].sources))
                if let s = e["summary"] as? String, !s.isEmpty { nodes[dst].summary = s }
                edges = edges.map { var x = $0; if x.owner == nil { if x.from == key { x.from = into }; if x.to == key { x.to = into } }; return x }
                var seen: [KGEdge] = []
                for e in edges where e.from != e.to && !seen.contains(where: { $0.same(e) && $0.isCurrent == e.isCurrent }) { seen.append(e) }
                edges = seen
                log("merged", name, "into \(e["into"] as? String ?? "")", by: "dreaming")
                nodes.remove(at: src)
                merged += 1
            default:
                upserts.append(["name": name, "type": e["type"] as? String ?? "fact", "summary": e["summary"] as? String ?? ""])
            }
        }
        let r = upsert(entities: upserts, relations: out["relations"] as? [[String: Any]] ?? [], by: dreamer)
        saveGraph()
        return "\(r.replacingOccurrences(of: ".", with: "")), \(merged) merged, \(deleted) removed, \(coreOps) core edits."
    }

    // MARK: Backups

    var backupsDir: URL { knowledgeDir.appendingPathComponent("backups", isDirectory: true) }

    /// Snapshots the graph and core memory before a change. Keeps the newest 30.
    @discardableResult
    func backup(label: String) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let dir = backupsDir.appendingPathComponent("\(f.string(from: Date()))-\(label)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in [graphFile, coreFile] where FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.copyItem(at: file, to: dir.appendingPathComponent(file.lastPathComponent))
        }
        let all = ((try? FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(30) { try? FileManager.default.removeItem(at: old) }
        return dir
    }

    var backups: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Restores the graph and core memory from a backup (the current state is backed up first).
    func restore(_ dir: URL) -> String {
        backup(label: "before-restore")
        for name in ["graph.json", "core.md"] {
            let src = dir.appendingPathComponent(name)
            let dst = knowledgeDir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dst)   // a file missing from the backup didn't exist then
            if FileManager.default.fileExists(atPath: src.path) { try? FileManager.default.copyItem(at: src, to: dst) }
        }
        nodes = []; edges = []   // a backup from before there was a graph has none to load
        start()
        return "Restored memory from \(dir.lastPathComponent)."
    }
}

extension String { func ifEmpty(_ alt: String) -> String { isEmpty ? alt : self } }
