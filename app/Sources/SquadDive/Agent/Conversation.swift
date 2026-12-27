import AppKit
import Foundation
import os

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
    /// Who said something the agent was told: "you", or the id of another agent. Older talks don't have it.
    var from: String? = nil
    /// An answer that said nothing and did nothing.
    var isEmpty: Bool { role == .assistant && text.isEmpty && steps.isEmpty && (offers ?? []).isEmpty && undoGroup == nil && !failed }
}

extension ChatItem: Kept {
    static var blank: Self { .init(role: .notice, text: "") }
    static var needs: [String] { ["role", "text"] }
}

extension ConversationStore.Meta: Kept {
    static var blank: Self { .init(id: "", agentID: "", title: "", created: Date(), updated: .distantPast) }
    static var needs: [String] { ["id", "agentID"] }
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

    nonisolated private static func read(_ url: URL) -> File? {
        SafeStore.load(url) { r in
            guard let meta: Meta = r.record("meta"), let transcript: [ChatItem] = r.list("transcript") else { return nil }
            return File(meta: meta, transcript: transcript)
        }
    }

    /// What the model was sent and said. One that can't be read is kept aside; `transcript` still says what was said.
    nonisolated private static func messages(_ url: URL) -> [[String: Any]] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        if let m = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] { return m }
        SafeStore.putAside(url)
        return []
    }

    /// Every saved chat is in the index.
    private(set) var loaded = false
    private var reading: Task<Void, Never>?

    /// Reads every saved chat right here. Only for what can't wait: at the start `readIndex` does it beside the main thread.
    func reloadIndex() {
        flush()
        index = Self.metas(Crew.shared.agents.map { ($0.id, dir($0.id)) })
        loaded = true
    }

    /// Reads every saved chat away from the main thread. What is saved meanwhile is newer than what is read.
    func readIndex() {
        guard !loaded, reading == nil else { return }
        let dirs = Crew.shared.agents.map { ($0.id, dir($0.id)) }
        reading = Task {
            let found = await Task.detached(priority: .userInitiated) { Self.metas(dirs) }.value
            reading = nil
            guard !loaded else { return }
            index = Self.merged(found, with: index)
            loaded = true
        }
    }

    /// Waits until every saved chat is known.
    func known() async {
        while !loaded { readIndex(); await reading?.value }
    }

    nonisolated static func merged(_ found: [String: [Meta]], with now: [String: [Meta]]) -> [String: [Meta]] {
        found.merging(now) { old, new in
            let ids = Set(new.map(\.id))
            return (new + old.filter { !ids.contains($0.id) }).sorted { $0.updated > $1.updated }
        }
    }

    nonisolated private static func metas(_ dirs: [(String, URL)]) -> [String: [Meta]] {
        var out: [String: [Meta]] = [:]
        for (id, dir) in dirs {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            out[id] = files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".messages.json") }
                .compactMap { Self.read($0)?.meta }
                .sorted { $0.updated > $1.updated }
        }
        return out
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
        write(id, to: d, File(meta: meta, transcript: transcript), messages)
        var list = index[agentID] ?? []
        list.removeAll { $0.id == id }
        list.insert(meta, at: 0)
        index[agentID] = list
    }

    /// What a save hands over. The arrays are values: nothing changes them once they are in here.
    private struct Pending: @unchecked Sendable { let dir: URL; let file: File; let messages: [[String: Any]] }
    private let waiting = OSAllocatedUnfairLock<[String: Pending]>(initialState: [:])
    private let writer = DispatchQueue(label: "squaddive.conversations", qos: .utility)

    /// Turning a long chat (with its pictures) into JSON takes a while, and every agent works on the main thread, so that
    /// happens on a queue of its own. When a chat is saved again before its turn comes, only the newer one is written.
    private func write(_ id: String, to dir: URL, _ file: File, _ messages: [[String: Any]]) {
        let key = dir.path + "/" + id
        waiting.withLock { $0[key] = Pending(dir: dir, file: file, messages: messages) }
        writer.async { [waiting] in
            guard let p = waiting.withLock({ $0.removeValue(forKey: key) }) else { return }
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            SafeStore.write(try? enc.encode(p.file), to: p.dir.appendingPathComponent("\(id).json"))
            SafeStore.write(try? JSONSerialization.data(withJSONObject: p.messages), to: p.dir.appendingPathComponent("\(id).messages.json"))
        }
    }

    /// Waits until everything saved so far is on disk: before reading a chat back, and before quitting.
    func flush() { writer.sync {} }

    /// Calls `done` once everything saved so far is on disk.
    func afterSaving(_ done: (() -> Void)?) {
        guard let done else { return }
        let call = OnMain(run: done)
        writer.async { DispatchQueue.main.async { MainActor.assumeIsolated { call.run() } } }
    }

    private struct OnMain: @unchecked Sendable { let run: () -> Void }

    /// Where a conversation in an agent's own chat with the user came from. Work for others, on a clock or in a group has its own place.
    nonisolated static let chatOrigins: Set<String> = ["", "Wake", "Crew", "Dashboard"]

    /// The agent's latest conversation in its own chat.
    func lastChat(_ agentID: String) -> Meta? {
        if !loaded { reloadIndex() }
        return list(agentID).first { Self.chatOrigins.contains($0.origin) }
    }

    func load(_ id: String, agentID: String) -> (meta: Meta, transcript: [ChatItem], messages: [[String: Any]])? {
        flush()
        let d = dir(agentID)
        guard let f = Self.read(d.appendingPathComponent("\(id).json")) else { return nil }
        return (f.meta, f.transcript, Self.messages(d.appendingPathComponent("\(id).messages.json")))
    }

    /// Only what was said, read away from the main thread.
    func transcript(_ id: String, agentID: String) async -> [ChatItem] {
        let file = dir(agentID).appendingPathComponent("\(id).json")
        return await withCheckedContinuation { c in
            // After anything still being written.
            writer.async { c.resume(returning: Self.read(file)?.transcript ?? []) }
        }
    }

    func rename(_ id: String, agentID: String, to title: String) {
        guard var f = load(id, agentID: agentID) else { return }
        f.meta.title = title
        save(id: id, agentID: agentID, title: title, created: f.meta.created, origin: f.meta.origin, transcript: f.transcript, messages: f.messages)
    }

    func delete(_ id: String, agentID: String) {
        if !loaded { reloadIndex() }
        flush()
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
