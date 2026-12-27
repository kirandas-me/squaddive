import AVFoundation
import Combine
import FluidAudio
import os

/// Natural back-and-forth voice, on top of the wake listener:
/// - Follow-ups: after SquadDive answers out loud, keep listening for ~8 s so you can reply without "Hey SquadDive".
/// - Barge-in: talk while SquadDive is speaking and it stops and listens. Its own voice coming back through the
///   speakers is recognised as echo (by comparing the transcript with what it just said) and ignored.
/// - "Stop" / "never mind" stop it talking; "cancel" also stops the run.
/// - Streaming speech: a spoken request's reply is read sentence by sentence while it is still being written.
/// - Voice ID: optionally answer only to the owner's voice (CAM++ speaker embeddings, fully on-device).
@MainActor
final class VoiceConversation: ObservableObject {
    static let shared = VoiceConversation()
    static let log = Logger(subsystem: "com.agentos.shell", category: "wake")

    /// Until when an utterance without the wake phrase counts as a follow-up, and to whom.
    @Published private(set) var followUp: (agent: String?, until: Date)?
    private var lastVoiceAgent: String?
    private var bag = Set<AnyCancellable>()

    var enabled: Bool { UserDefaults.standard.object(forKey: "voice.followUps") as? Bool ?? true }
    func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: "voice.followUps"); objectWillChange.send() }

    private init() {
        // When a spoken reply finishes, open the follow-up window.
        Speaker.shared.$speaking.removeDuplicates().dropFirst().sink { [weak self] on in
            guard let self, !on, self.enabled, let agent = self.pendingReplyAgent else { return }
            self.pendingReplyAgent = nil
            self.followUp = (agent, Date().addingTimeInterval(8))
            WakeWord.shared.followUpOpened()
        }.store(in: &bag)
    }

    /// Set when a voice request's reply starts being spoken.
    private var pendingReplyAgent: String?
    func replyStarted(agent: AgentProfile) {
        pendingReplyAgent = agent.isChief ? "" : agent.name
        lastVoiceAgent = pendingReplyAgent
    }

    var isListeningForFollowUp: Bool { followUp.map { $0.until > Date() } ?? false }
    func closeFollowUp() { followUp = nil }

    // MARK: Deciding what an utterance is

    /// Whether something said now is meant for SquadDive even without its name.
    var isAttentive: Bool { Speaker.shared.speaking || Date().timeIntervalSince(Speaker.shared.lastSpoke) < 1.5 || isListeningForFollowUp }

    enum Verdict: Equatable { case echo, stop, cancel, followUp(agent: String?), none }

    /// Classifies an utterance heard while SquadDive is talking or just finished.
    func classify(_ text: String) -> Verdict {
        let speakingNow = Speaker.shared.speaking || Date().timeIntervalSince(Speaker.shared.lastSpoke) < 1.5
        if speakingNow || isListeningForFollowUp, Self.isEcho(text, of: Speaker.shared.recentlySpoken) { return .echo }
        if speakingNow || isListeningForFollowUp {
            switch Self.command(text) {
            case .stop: return .stop
            case .cancel: return .cancel
            default: break
            }
        }
        if speakingNow { return .followUp(agent: lastVoiceAgent) }        // barge-in: you talked over it
        if let f = followUp, f.until > Date() { return .followUp(agent: f.agent) }
        return .none
    }

    enum Command { case stop, cancel, other }

    nonisolated static func command(_ text: String) -> Command {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        let words = t.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        guard words.count <= 4 else { return .other }
        let s = words.joined(separator: " ")
        if ["cancel", "cancel that", "abort", "stop working", "stop everything", "forget it"].contains(s) { return .cancel }
        if ["stop", "stop it", "stop talking", "be quiet", "quiet", "shut up", "enough", "that's enough", "thats enough",
            "never mind", "nevermind", "ok stop", "okay stop", "thanks", "thank you", "got it", "ok thanks", "okay thanks"].contains(s) { return .stop }
        return .other
    }

    /// Whether a transcript is just SquadDive's own speech picked up by the microphone.
    nonisolated static func isEcho(_ heard: String, of spoken: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).flatMap { run -> [String] in
                guard run.contains(where: isUnspaced) else { return run.count > 1 ? [String(run)] : [] }
                // Chinese, Japanese and Thai don't put spaces between words, so pairs of characters are compared instead.
                let c = Array(run)
                return c.count < 2 ? [String(run)] : (1..<c.count).map { String(c[($0 - 1)...$0]) }
            }
        }
        let h = words(heard), sp = Set(words(spoken))
        guard !h.isEmpty, !sp.isEmpty else { return false }
        let overlap = Double(h.filter { sp.contains($0) }.count) / Double(h.count)
        return h.count >= 3 ? overlap >= 0.6 : overlap >= 1.0
    }

    /// A character of a script that is written without spaces between words.
    nonisolated static func isUnspaced(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(u) || (0x3400...0x9FFF).contains(u) || (0xF900...0xFAFF).contains(u) || (0x20000...0x3FFFF).contains(u)
            || (0x0E00...0x0EFF).contains(u) || (0x1000...0x109F).contains(u) || (0x1780...0x17FF).contains(u)
    }

    // MARK: Streaming a reply into speech

    /// Splits streamed reply text into speakable sentences; skips code blocks and tables.
    struct SentenceChunker {
        private var buffer = ""
        private var inFence = false
        private(set) var emitted = 0

        /// Feeds new text; returns complete sentences ready to speak.
        mutating func feed(_ text: String) -> [String] {
            buffer += text
            var out: [String] = []
            while let cut = nextBoundary() {
                let piece = String(buffer[..<cut])
                buffer = String(buffer[cut...])
                out.append(contentsOf: clean(piece))
            }
            emitted += out.count
            return out
        }

        /// Whatever is left at the end of the reply.
        mutating func flush() -> [String] {
            let rest = clean(buffer); buffer = ""
            emitted += rest.count
            return rest
        }

        private func nextBoundary() -> String.Index? {
            var i = buffer.startIndex
            var count = 0
            while i < buffer.endIndex {
                let c = buffer[i]
                let next = buffer.index(after: i)
                count += 1
                if c == "\n", next < buffer.endIndex, buffer[next] == "\n" { return buffer.index(after: next) }
                if c == "\n", buffer[next...].hasPrefix("```") || buffer[..<i].hasSuffix("```") { return next }
                // These end a sentence with no space after them.
                if "。！？｡".contains(c), count >= 6 { return next }
                if ".!?؟۔।".contains(c), count >= 12, next < buffer.endIndex, buffer[next] == " " || buffer[next] == "\n" {
                    // Not a decimal or an abbreviation like "e.g."
                    let prev = buffer[buffer.index(before: i)]
                    if c == "." && (prev.isNumber && buffer[next].isNumber) { i = next; continue }
                    return next
                }
                i = next
            }
            return nil
        }

        private mutating func clean(_ piece: String) -> [String] {
            var lines: [String] = []
            for line in piece.components(separatedBy: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("```") { inFence.toggle(); continue }
                if inFence || l.hasPrefix("|") { continue }
                if !l.isEmpty { lines.append(l) }
            }
            let s = lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? [] : [s]
        }
    }
}

// MARK: - Voice ID

/// Recognises the owner's voice from a 192-d CAM++ embedding (on-device). Enrol by speaking a few requests;
/// with "only my voice" on, the wake listener ignores everyone else.
@MainActor
final class VoiceID: ObservableObject {
    static let shared = VoiceID()

    @Published private(set) var status = "Not set up"
    @Published private(set) var enrolling = 0          // samples still needed while enrolling
    @Published private(set) var lastScore: Float?

    private var embedder: CampPlusEmbedder?
    private var loading: Task<CampPlusEmbedder?, Never>?
    private var print: [Float]?
    private var samples: [[Float]] = []
    static let needed = 4
    static let threshold: Float = 0.62

    var onlyOwner: Bool { UserDefaults.standard.bool(forKey: "voice.onlyOwner") }
    func setOnlyOwner(_ on: Bool) { UserDefaults.standard.set(on, forKey: "voice.onlyOwner"); objectWillChange.send() }
    var isEnrolled: Bool { print != nil }

    private var file: URL { Brand.dataDir.appendingPathComponent("voiceprint.json") }

    private init() {
        if let d = try? Data(contentsOf: file), let v = try? JSONDecoder().decode([Float].self, from: d), v.count == CampPlusEmbedder.embeddingDim {
            print = v; status = "Your voice is enrolled"
        }
    }

    func load() async -> CampPlusEmbedder? {
        if let embedder { return embedder }
        if loading == nil {
            loading = Task { try? await CampPlusEmbedder.load() }
        }
        embedder = await loading?.value
        if embedder == nil { status = "Voice model couldn't load (needs a network connection the first time)" }
        return embedder
    }

    /// 192-d embedding of an utterance (any sample rate).
    func embed(_ samples: [Float], rate: Double) async -> [Float]? {
        guard samples.count > Int(rate * 0.6), let e = await load() else { return nil }
        let audio = rate == 16_000 ? samples : Self.resample(samples, from: rate, to: 16_000)
        return try? await e.embed(audio: audio)
    }

    func startEnrolment() {
        samples = []; enrolling = Self.needed
        status = "Say “Hey \(Crew.chiefName), …” \(Self.needed) times in your normal voice"
        Task { _ = await load() }
    }

    func reset() {
        print = nil; samples = []; enrolling = 0; lastScore = nil
        try? FileManager.default.removeItem(at: file)
        status = "Not set up"
    }

    /// Feeds every wake utterance. Returns false if "only my voice" is on and this isn't the owner.
    func check(_ samples: [Float], rate: Double) async -> Bool {
        if enrolling > 0 {
            if let v = await embed(samples, rate: rate) {
                self.samples.append(v); enrolling -= 1
                if enrolling == 0 { finishEnrolment() }
                else { status = "Got it — \(enrolling) more" }
            }
            return true
        }
        guard onlyOwner, let p = print else { return true }
        guard let v = await embed(samples, rate: rate) else { return true }   // fail open if the model is missing
        let s = Self.cosine(v, p)
        lastScore = s
        return s >= Self.threshold
    }

    private func finishEnrolment() {
        guard !samples.isEmpty else { return }
        var mean = [Float](repeating: 0, count: samples[0].count)
        for v in samples { for i in v.indices { mean[i] += v[i] } }
        let n = max(sqrt(mean.reduce(0) { $0 + $1 * $1 }), 1e-9)
        mean = mean.map { $0 / n }
        print = mean
        try? JSONEncoder().encode(mean).write(to: file, options: .atomic)
        status = "Your voice is enrolled"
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
