import Foundation

/// Which voice each agent has when the user didn't pick one: its own, and the same one every time. Which agent got which is kept
/// in `voices.json` beside the agents, by engine, so a restart or a new agent changes nothing for the others, and going back to
/// an engine brings back the voices everyone had there.
@MainActor
final class AgentVoices {
    static let shared = AgentVoices(file: Crew.shared.dir.appendingPathComponent("voices.json"))

    struct Member: Equatable {
        let id: String
        /// The voice the user chose for it, when it can be used.
        var picked: String?
        /// The lead agent speaks in the default voice.
        var leads = false
    }

    private let file: URL
    private var given: [String: [String: String]]

    init(file: URL) {
        self.file = file
        given = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [String: String]].self, from: $0) } ?? [:]
    }

    /// The voices of everyone without a pick, among `pool`. `set` names the pool: an engine, or a language's macOS voices.
    func lineup(_ set: String, of members: [Member], pool: [String], standard: String) -> [String: String] {
        // Before the crew or the engine has loaded there is nothing to hand out, and nothing to forget.
        guard !members.isEmpty, !pool.isEmpty else { return [:] }
        let now = Self.assign(members, pool: pool, standard: standard, before: given[set] ?? [:])
        if now != given[set] {
            given[set] = now
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? e.encode(given).write(to: file, options: .atomic)
        }
        return now
    }

    /// What `lineup` would give someone who isn't in the squad yet. Nothing is kept.
    func preview(_ set: String, for new: Member, joining members: [Member], pool: [String], standard: String) -> String? {
        pool.isEmpty ? nil : Self.assign(members + [new], pool: pool, standard: standard, before: given[set] ?? [:])[new.id]
    }

    /// Everyone keeps the voice they had, unless the user has since given it to someone else and another is free. The rest get
    /// one nobody has or, when there are more agents than voices, one that the fewest have, and of the kind heard least so far.
    nonisolated static func assign(_ members: [Member], pool: [String], standard: String, before: [String: String]) -> [String: String] {
        var uses: [String: Int] = [standard: 1]
        for p in members.compactMap(\.picked) { uses[p, default: 0] += 1 }
        let claimed = Set(uses.keys)
        var out: [String: String] = [:]
        var waiting: [Member] = []
        for m in members where m.picked == nil {
            if m.leads { out[m.id] = standard }
            else if let had = before[m.id], pool.contains(had), !claimed.contains(had) { out[m.id] = had; uses[had, default: 0] += 1 }
            else { waiting.append(m) }
        }
        for m in waiting {
            let fewest = pool.map { uses[$0] ?? 0 }.min() ?? 0
            if fewest > 0, let had = before[m.id], pool.contains(had) { out[m.id] = had; uses[had, default: 0] += 1; continue }
            // Starting at a place of its own, an agent usually gets the same voice even if this file is lost.
            let start = Int(hash(m.id) % UInt64(max(1, pool.count)))
            let kinds = uses.reduce(into: [Substring: Int]()) { $0[kind($1.key), default: 0] += $1.value }
            guard let v = (pool[start...] + pool[..<start]).filter({ (uses[$0] ?? 0) == fewest }).min(by: { kinds[kind($0)] ?? 0 < kinds[kind($1)] ?? 0 }) else { continue }
            out[m.id] = v; uses[v, default: 0] += 1
        }
        return out
    }

    /// The accent, and with Kokoro the gender too, as the voices' names tell it: "kokoro:bm_george" is a "kokoro:bm".
    nonisolated private static func kind(_ id: String) -> Substring { id.lastIndex { $0 == "_" || $0 == "." }.map { id[..<$0] } ?? id[...] }

    /// FNV-1a: Swift's own hash is different at every launch.
    nonisolated private static func hash(_ s: String) -> UInt64 { s.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }
}
