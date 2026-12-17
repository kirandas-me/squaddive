import AppKit
import Foundation

/// One visible entry in a conversation's transcript.
struct ChatItem: Identifiable, Codable, Equatable {
    enum Role: String, Codable { case user, assistant, notice }
    struct StepRecord: Codable, Equatable {
        var icon: String; var title: String; var ok: Bool; var ms: Int?
        // Newer transcripts also keep what each step did (older ones decode with these nil).
        var kind: String? = nil; var tool: String? = nil; var input: String? = nil; var output: String? = nil
        var detail: String? = nil; var blocked: Bool? = nil
    }

    var id = UUID().uuidString
    var role: Role
    var text: String
    var at = Date()
    var steps: [StepRecord] = []
    var attachments: [String] = []
    var costUSD: Double = 0
    var seconds: Double = 0
    var undoGroup: String? = nil
    var failed = false
    /// Buttons offered under this reply (sign in, allow access, add widget, …).
    var offers: [Offer]? = nil
}

/// Saved conversations live under each agent: ~/.squaddive/agents/<id>/sessions/<sid>.json (+ .messages.json).
@MainActor
final class ConversationStore: ObservableObject {
    static let shared = ConversationStore()

    struct Meta: Identifiable, Codable, Equatable, Hashable {
        var id: String
        var agentID: String
        var title: String
        var created: Date
        var updated: Date
        var preview: String = ""
        var turns: Int = 0
        var origin: String = ""
    }

    private struct File: Codable { var meta: Meta; var transcript: [ChatItem] }

    @Published private(set) var index: [String: [Meta]] = [:]     // agentID → newest first

    private func dir(_ agentID: String) -> URL {
        Brand.dataDir.appendingPathComponent("agents/\(agentID)/sessions", isDirectory: true)
    }

    private var enc: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    private var dec: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    private var loaded = false

    func reloadIndex() {
        loaded = true
        var out: [String: [Meta]] = [:]
        for a in Crew.shared.agents {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir(a.id), includingPropertiesForKeys: nil)) ?? []
            out[a.id] = files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".messages.json") }
                .compactMap { (try? Data(contentsOf: $0)).flatMap { try? dec.decode(File.self, from: $0).meta } }
                .sorted { $0.updated > $1.updated }
        }
        index = out
    }

    func list(_ agentID: String) -> [Meta] { index[agentID] ?? [] }

    func save(id: String, agentID: String, title: String, created: Date, origin: String,
              transcript: [ChatItem], messages: [[String: Any]]) {
        guard !transcript.isEmpty else { return }
        let d = dir(agentID)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let last = transcript.last { $0.role == .assistant }?.text ?? transcript.last?.text ?? ""
        let meta = Meta(id: id, agentID: agentID, title: title.isEmpty ? "New chat" : title, created: created, updated: Date(),
                        preview: String(last.prefix(140)), turns: transcript.filter { $0.role == .user }.count, origin: origin)
        if let data = try? enc.encode(File(meta: meta, transcript: transcript)) { try? data.write(to: d.appendingPathComponent("\(id).json"), options: .atomic) }
        if let data = try? JSONSerialization.data(withJSONObject: messages) { try? data.write(to: d.appendingPathComponent("\(id).messages.json"), options: .atomic) }
        var list = index[agentID] ?? []
        list.removeAll { $0.id == id }
        list.insert(meta, at: 0)
        index[agentID] = list
    }

    func load(_ id: String, agentID: String) -> (meta: Meta, transcript: [ChatItem], messages: [[String: Any]])? {
        let d = dir(agentID)
        guard let data = try? Data(contentsOf: d.appendingPathComponent("\(id).json")), let f = try? dec.decode(File.self, from: data) else { return nil }
        let msgs = (try? Data(contentsOf: d.appendingPathComponent("\(id).messages.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [[String: Any]] } ?? []
        return (f.meta, f.transcript, msgs)
    }

    func rename(_ id: String, agentID: String, to title: String) {
        guard var f = load(id, agentID: agentID) else { return }
        f.meta.title = title
        save(id: id, agentID: agentID, title: title, created: f.meta.created, origin: f.meta.origin, transcript: f.transcript, messages: f.messages)
    }

    func delete(_ id: String, agentID: String) {
        let d = dir(agentID)
        for name in ["\(id).json", "\(id).messages.json"] { try? FileManager.default.trashItem(at: d.appendingPathComponent(name), resultingItemURL: nil) }
        index[agentID]?.removeAll { $0.id == id }
    }

    /// Finds a conversation by id in any agent's history.
    func find(_ id: String) -> Meta? { if !loaded { reloadIndex() }; return index.values.flatMap { $0 }.first { $0.id == id } }

    /// Search hits with short snippets around each match, newest first (for agents' `search_chats`).
    func searchWithSnippets(_ q: String, agentID: String? = nil, since: Date? = nil, limit: Int = 12) -> [(Meta, [String])] {
        let terms = q.lowercased().split(separator: " ").map(String.init).filter { $0.count > 1 }
        guard !terms.isEmpty else { return [] }
        if !loaded { reloadIndex() }
        var out: [(Meta, [String], Int)] = []
        for (aid, metas) in index where agentID == nil || aid == agentID {
            for m in metas where since == nil || m.updated >= since! {
                guard let f = load(m.id, agentID: aid) else { continue }
                var snippets: [String] = []
                var score = terms.filter { m.title.lowercased().contains($0) }.count * 3
                for item in f.transcript {
                    let t = item.text, lower = t.lowercased()
                    let hits = terms.filter { lower.contains($0) }
                    guard !hits.isEmpty else { continue }
                    score += hits.count
                    if snippets.count < 3, let r = lower.range(of: hits[0]) {
                        let start = t.index(r.lowerBound, offsetBy: -min(90, t.distance(from: t.startIndex, to: r.lowerBound)))
                        let end = t.index(r.upperBound, offsetBy: min(160, t.distance(from: r.upperBound, to: t.endIndex)))
                        snippets.append("\(item.role == .user ? "user" : "agent"): …\(t[start..<end].replacingOccurrences(of: "\n", with: " "))…")
                    }
                }
                if score > 0 { out.append((m, snippets, score)) }
            }
        }
        return out.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0.updated > $1.0.updated }.prefix(limit).map { ($0.0, $0.1) }
    }

    /// Full-text search across every agent's saved conversations.
    func search(_ q: String) -> [Meta] {
        guard !q.isEmpty else { return [] }
        var hits: [Meta] = []
        for (agentID, metas) in index {
            for m in metas {
                if m.title.localizedCaseInsensitiveContains(q) || m.preview.localizedCaseInsensitiveContains(q) { hits.append(m); continue }
                if let f = load(m.id, agentID: agentID), f.transcript.contains(where: { $0.text.localizedCaseInsensitiveContains(q) }) { hits.append(m) }
            }
        }
        return hits.sorted { $0.updated > $1.updated }
    }

    static func title(from text: String) -> String {
        let words = text.replacingOccurrences(of: "\n", with: " ").split(separator: " ").prefix(8).joined(separator: " ")
        return words.count > 60 ? String(words.prefix(60)) + "…" : words
    }
}
