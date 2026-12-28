import FluidAudio
import Foundation

/// Whose voice this is. Everyone who uses this Mac can teach it their voice, and each agent the words they call it by: three short
/// lines, kept as a 192-number CAM++ embedding and a few spellings in ~/.squaddive/voices.json. The recordings themselves are never
/// saved, and nothing leaves this Mac.
@MainActor
final class VoiceID: ObservableObject {
    static let shared = VoiceID()

    /// How one person calls one agent.
    struct Call: Codable, Equatable {
        /// "Nova", "Hey Nova", or anything they like.
        var phrase: String
        /// What the speech model writes when this person says the phrase, where that differs.
        var heard: [String] = []
    }

    struct Person: Kept, Equatable, Identifiable {
        static let blank = Person(id: "", name: "", print: [])
        static let needs = ["id", "print"]

        var id: String
        var name: String
        var print: [Float]
        /// By agent id.
        var calls: [String: Call] = [:]
        /// How many recordings the print is the mean of.
        var count = 1
    }

    @Published private(set) var people: [Person] = []
    @Published private(set) var status = ""
    @Published private(set) var lastScore: Float?
    /// Who spoke last, when the voice is known.
    @Published private(set) var speaker: String?

    private var embedder: CampPlusEmbedder?
    private var loading: Task<CampPlusEmbedder?, Never>?
    static let threshold: Float = 0.62

    var onlyOwner: Bool { UserDefaults.standard.bool(forKey: "voice.onlyOwner") }
    func setOnlyOwner(_ on: Bool) { UserDefaults.standard.set(on, forKey: "voice.onlyOwner"); objectWillChange.send() }
    var isEnrolled: Bool { !people.isEmpty }
    /// Whether anybody at all is turned away.
    var isLimited: Bool { onlyOwner && isEnrolled }

    private var file: URL { Brand.dataDir.appendingPathComponent("voices.json") }

    private init() {
        if FileManager.default.fileExists(atPath: file.path) {
            let all: [Person] = SafeStore.list(file)
            people = all.filter { $0.print.count == CampPlusEmbedder.embeddingDim }
        } else if let d = try? Data(contentsOf: Brand.dataDir.appendingPathComponent("voiceprint.json")),
                  let v = try? JSONDecoder().decode([Float].self, from: d), v.count == CampPlusEmbedder.embeddingDim {
            // One voice was all there was before.
            people = [Person(id: Self.me, name: "", print: v)]
        }
    }

    /// The person whose Mac this is. Their name is `Personality.callMe`, so it isn't kept twice.
    static let me = "me"
    func name(of p: Person) -> String {
        p.name.isEmpty ? (Personality.shared.callMe.isEmpty ? "You" : Personality.shared.callMe) : p.name
    }

    private func save() {
        if people.isEmpty { try? FileManager.default.removeItem(at: file); return }
        SafeStore.write(try? JSONEncoder().encode(people), to: file)
        chmod(file.path, 0o600)
    }

    // MARK: Learning a voice

    func load() async -> CampPlusEmbedder? {
        if let embedder { return embedder }
        if loading == nil { loading = Task { try? await CampPlusEmbedder.load() } }
        embedder = await loading?.value
        status = embedder == nil ? "The voice model couldn't load. It needs a network connection the first time." : ""
        if embedder == nil { loading = nil }
        return embedder
    }

    /// 192-d embedding of an utterance (any sample rate).
    func embed(_ samples: [Float], rate: Double) async -> [Float]? {
        guard samples.count > Int(rate * 0.6), let e = await load() else { return nil }
        let audio = rate == 16_000 ? samples : Self.resample(samples, from: rate, to: 16_000)
        return try? await e.embed(audio: audio)
    }

    /// Keeps what somebody just taught: their voice, and how they call this agent. `person` nil is the owner.
    @discardableResult
    func learn(_ recordings: [(samples: [Float], rate: Double)], agent: String, call: Call, person: String? = nil, name: String = "") async -> Bool {
        var prints: [[Float]] = []
        // Together, too: a name alone is short, and longer speech says more about a voice.
        let whole = recordings.flatMap { $0.rate == 16_000 ? $0.samples : Self.resample($0.samples, from: $0.rate, to: 16_000) }
        for r in recordings + [(whole, 16_000)] { if let v = await embed(r.samples, rate: r.rate) { prints.append(v) } }
        guard let print = Self.mean(prints) else { return false }
        keep(print, count: prints.count, agent: agent, call: call, person: person ?? Self.me, name: name)
        return true
    }

    func keep(_ print: [Float], count: Int, agent: String, call: Call, person: String, name: String) {
        if let i = people.firstIndex(where: { $0.id == person }) {
            let old = people[i], n = min(old.count, 12)
            people[i].print = Self.mean([old.print.map { $0 * Float(n) }, print.map { $0 * Float(count) }], weighted: true) ?? print
            people[i].count = n + count
            people[i].calls[agent] = call
            if !name.isEmpty { people[i].name = name }
        } else {
            people.append(Person(id: person, name: name, print: print, calls: [agent: call], count: count))
        }
        save()
    }

    /// Changes the words without teaching the voice again.
    func setCall(_ phrase: String, agent: String, person: String) {
        guard let i = people.firstIndex(where: { $0.id == person }), people[i].calls[agent]?.phrase != phrase else { return }
        people[i].calls[agent] = Call(phrase: phrase)
        save()
    }

    func forget(_ person: String) {
        people.removeAll { $0.id == person }
        lastScore = nil
        if people.isEmpty { setOnlyOwner(false) }
        save()
    }

    /// The user picked other words to call this agent by. Their voice is known already.
    func rephrase(_ phrase: String, for agent: String) {
        guard let i = people.firstIndex(where: { $0.id == Self.me }), people[i].calls[agent] != nil else { return }
        people[i].calls[agent] = Call(phrase: phrase)
        save()
    }

    func forget(agent: String) {
        guard people.contains(where: { $0.calls[agent] != nil }) else { return }
        for i in people.indices { people[i].calls[agent] = nil }
        save()
    }

    // MARK: Hearing one

    /// Everyone who taught this agent.
    func whoTaught(_ agent: String) -> [Person] { people.filter { $0.calls[agent] != nil } }

    /// Whether to go on with what was said. Without `taught` that is up to "only voices I know"; a bare name also has to come
    /// from somebody who taught that agent, so a name in passing doesn't start it.
    func check(_ samples: [Float], rate: Double, taught agent: String? = nil) async -> Bool {
        speaker = nil
        guard !people.isEmpty, onlyOwner || agent != nil || people.count > 1 else { return true }
        guard let v = await embed(samples, rate: rate) else { return true }   // too short to tell, or no model: let it through
        let best = people.map { ($0, Self.cosine(v, $0.print)) }.max { $0.1 < $1.1 }!
        lastScore = best.1
        guard best.1 >= Self.threshold else { return !onlyOwner && agent == nil }
        speaker = name(of: best.0)
        return agent.map { best.0.calls[$0] != nil } ?? true
    }

    // MARK: Numbers

    nonisolated static func mean(_ v: [[Float]], weighted: Bool = false) -> [Float]? {
        guard let first = v.first else { return nil }
        var sum = [Float](repeating: 0, count: first.count)
        for x in v where x.count == sum.count {
            // Each recording counts the same, however loud it was.
            let n = weighted ? 1 : max(sqrt(x.reduce(0) { $0 + $1 * $1 }), 1e-9)
            for i in x.indices { sum[i] += x[i] / n }
        }
        let n = max(sqrt(sum.reduce(0) { $0 + $1 * $1 }), 1e-9)
        return sum.map { $0 / n }
    }

    nonisolated static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return d / max(sqrt(na) * sqrt(nb), 1e-9)
    }

    nonisolated static func resample(_ x: [Float], from: Double, to: Double) -> [Float] {
        guard from != to, !x.isEmpty else { return x }
        let n = Int(Double(x.count) * to / from)
        var out = [Float](repeating: 0, count: n)
        let step = from / to
        for i in 0..<n {
            let p = Double(i) * step
            let j = Int(p), f = Float(p - Double(j))
            out[i] = j + 1 < x.count ? x[j] * (1 - f) + x[j + 1] * f : x[min(j, x.count - 1)]
        }
        return out
    }
}
