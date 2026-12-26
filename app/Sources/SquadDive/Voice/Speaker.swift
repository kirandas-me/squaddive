import AVFoundation
import FluidAudio

/// Spoken replies. Uses Gradium's Phonon 31m neural voice on-device (FluidAudio, Neural Engine), streamed frame by
/// frame so speech starts within ~20 ms of synthesis. It only speaks English: replies in another language, and all of
/// them until the model is ready, get the best installed system voice.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()

    @Published var speaking = false
    @Published var level: Double = 0                         // output level for the speaking ring
    @Published var levels: [Double] = Array(repeating: 0, count: 40)
    @Published var neuralReady = false
    @Published var neuralStatus = "Not loaded"
    @Published var voices: [String] = []

    private let system = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var tts: AnyObject?                              // PocketTtsSmallManager (macOS 15+)
    private var loadTask: Task<Void, Never>?
    private var speakTask: Task<Void, Never>?
    private var pending = 0                                  // buffers scheduled but not yet played
    /// Sentences waiting to be synthesized, with a system voice for those that aren't English.
    private var queue: [(text: String, voice: String, system: AVSpeechSynthesisVoice?)] = []
    private var language = "en"                              // of the sentence before
    /// What was said recently, so the wake listener can tell SquadDive's own voice (echo) from the user's.
    private(set) var recent: [(at: Date, text: String)] = []
    private(set) var lastSpoke = Date.distantPast
    var recentlySpoken: String { recent.filter { $0.at > Date().addingTimeInterval(-45) }.map(\.text).joined(separator: " ") }

    override init() {
        super.init()
        system.delegate = self
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    var voiceName: String { Settings.shared.ttsVoice }

    // MARK: Loading

    func preload() {
        guard loadTask == nil, Settings.shared.neuralVoice else { return }
        guard #available(macOS 15.0, *) else { neuralStatus = "Needs macOS 15"; return }
        neuralStatus = "Downloading neural voice (first time only, ~170 MB)…"
        loadTask = Task { [weak self] in
            do {
                let m = PocketTtsSmallManager(model: .phonon31m)
                try await m.initialize()
                let names = (try? await m.availableVoices()) ?? []
                self?.tts = m
                self?.voices = names.filter { $0.hasPrefix("en_") }.sorted()
                self?.neuralReady = true
                self?.neuralStatus = "Phonon 31m ready · \(names.count) voices"
            } catch {
                self?.neuralStatus = "Neural voice unavailable: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Speaking

    /// `voice`: an agent's own neural voice name (falls back to the default voice).
    func say(_ text: String, voice: String? = nil) {
        stop()
        enqueue(text, voice: voice)
    }

    /// Adds a sentence to what's being said; starts speaking right away if idle. Used to speak a reply while it streams.
    func enqueue(_ text: String, voice: String? = nil) {
        let t = Self.speakable(text)
        guard !t.isEmpty else { return }
        recent.append((Date(), t))
        recent.removeAll { $0.at < Date().addingTimeInterval(-90) }
        // A sentence too short to tell is in the language of the one before it.
        language = SpeechLanguage.ofReply(t) ?? (speaking || speakTask != nil ? language : "en")
        let foreign = language == "en" ? nil : SpeechLanguage.voice(for: language)
        if #available(macOS 15.0, *), Settings.shared.neuralVoice, neuralReady, let m = tts as? PocketTtsSmallManager {
            let v = voice.flatMap { voices.contains($0) ? $0 : nil } ?? voiceName
            queue.append((t, v, foreign))
            if speakTask == nil { pumpNeural(m) }
        } else {
            speakSystem(t, foreign)
        }
    }

    func stop() {
        queue.removeAll()
        speakTask?.cancel(); speakTask = nil
        if player.isPlaying { player.stop() }
        pending = 0
        if system.isSpeaking { system.stopSpeaking(at: .immediate) }
        setSpeaking(false)
    }

    /// Synthesizes queued sentences one after another into the same player, so speech flows without gaps.
    @available(macOS 15.0, *)
    private func pumpNeural(_ manager: PocketTtsSmallManager) {
        speakTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, !self.queue.isEmpty {
                let (text, voice, foreign) = self.queue.removeFirst()
                // Two voices take turns.
                while !Task.isCancelled, foreign == nil ? self.system.isSpeaking : self.pending > 0 { try? await Task.sleep(nanoseconds: 40_000_000) }
                if Task.isCancelled { break }
                if let foreign { self.speakSystem(text, foreign); continue }
                do {
                    if !self.engine.isRunning { try self.engine.start() }
                    let stream = try await manager.synthesizeStreaming(text: text, voice: voice)
                    for try await frame in stream {
                        if Task.isCancelled { break }
                        self.schedule(frame.samples)
                        if !self.player.isPlaying { self.player.play() }
                        if !self.speaking { self.setSpeaking(true) }
                    }
                } catch {
                    if !Task.isCancelled { self.speakSystem(text) }
                }
            }
            if !Task.isCancelled {
                self.speakTask = nil
                if self.pending <= 0, !self.system.isSpeaking { self.setSpeaking(false) }
            }
        }
    }

    private func schedule(_ samples: [Float]) {
        guard !samples.isEmpty, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count) }
        var sum: Float = 0
        for v in samples { sum += v * v }
        let rms = Double((sum / Float(samples.count)).squareRoot())
        pending += 1
        player.scheduleBuffer(buf) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.push(level: min(1, rms * 9))
                self.pending -= 1
                if self.pending <= 0, self.speakTask == nil, self.queue.isEmpty {
                    // Done once the last scheduled buffer has played and nothing is left to synthesize.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        if self.pending <= 0, self.speakTask == nil, self.queue.isEmpty { self.setSpeaking(false) }
                    }
                }
            }
        }
    }

    private func speakSystem(_ text: String, _ voice: AVSpeechSynthesisVoice? = nil) {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice ?? systemVoice
        u.rate = 0.53
        system.speak(u)
    }

    private func push(level l: Double) {
        level = level * 0.5 + l * 0.5
        levels.removeFirst(); levels.append(level)
    }

    private func setSpeaking(_ on: Bool) {
        if speaking || on { lastSpoke = Date() }
        speaking = on
        if !on { level = 0; levels = Array(repeating: 0, count: levels.count) }
    }

    /// Replies are written for the eye; trim markdown and paths so they sound natural.
    static func speakable(_ text: String) -> String {
        var t = text
        // Code blocks and tables don't read aloud: drop them (the chat still shows them).
        t = t.replacingOccurrences(of: #"(?s)```.*?(```|$)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*\|.*\|\s*$\n?"#, with: "", options: .regularExpression)
        for (p, r) in [(#"\[([^\]]+)\]\([^)]+\)"#, "$1"), (#"(?m)^#{1,6}\s*"#, ""), (#"(?m)^\s*(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s*)?"#, ""),
                       (#"(?m)^>\s?"#, ""), (#"\*\*|__|~~"#, ""), (#"(?<![\w*])\*(?!\s)([^*\n]+)\*"#, "$1")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        t = t.replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(/Users/[^/\s]+)"#, with: "~", options: .regularExpression)
        t = t.replacingOccurrences(of: "~/", with: "your ")
        return String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
    }

    lazy var systemVoice: AVSpeechSynthesisVoice? = {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            var r = 0
            switch v.quality { case .premium: r += 300; case .enhanced: r += 200; default: break }
            if v.language == "en-US" { r += 20 } else if v.language == "en-GB" { r += 15 }
            if v.voiceTraits.contains(.isNoveltyVoice) { r -= 1000 }
            return r
        }
        return en.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { Task { @MainActor in self.setSpeaking(true) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.system.isSpeaking, self.queue.isEmpty, self.pending <= 0 { self.setSpeaking(false) } }   // queued sentences keep it "speaking"
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in self.setSpeaking(false) } }

    /// Test/benchmark helper: synthesize to a WAV file and report timing.
    func renderToFile(_ text: String, url: URL) async -> String {
        if let l = SpeechLanguage.ofReply(Self.speakable(text)), l != "en", let v = SpeechLanguage.voice(for: l) { return await renderSystem(text, v, url: url) }
        guard #available(macOS 15.0, *) else { return "needs macOS 15" }
        if !neuralReady { preload(); await loadTask?.value }
        guard let m = tts as? PocketTtsSmallManager else { return "neural voice unavailable: \(neuralStatus)" }
        let t0 = Date()
        var first: TimeInterval = 0
        var samples: [Float] = []
        do {
            for try await f in try await m.synthesizeStreaming(text: Self.speakable(text), voice: voiceName) {
                if samples.isEmpty { first = Date().timeIntervalSince(t0) }
                samples.append(contentsOf: f.samples)
            }
            let total = Date().timeIntervalSince(t0)
            let secs = Double(samples.count) / 24_000
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            if let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) {
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                try file.write(from: buf)
            }
            return String(format: "voice=%@ first audio %.0f ms, %.1fs audio in %.0f ms (%.1fx real time)", voiceName, first * 1000, secs, total * 1000, secs / total)
        } catch { return "synthesis failed: \(error.localizedDescription)" }
    }

    private func renderSystem(_ text: String, _ voice: AVSpeechSynthesisVoice, url: URL) async -> String {
        let u = AVSpeechUtterance(string: Self.speakable(text))
        u.voice = voice; u.rate = 0.53
        let t0 = Date()
        var file: AVAudioFile?, seconds = 0.0, last = t0
        system.write(u) { b in
            guard let pcm = b as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            if file == nil { file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved) }
            try? file?.write(from: pcm)
            seconds += Double(pcm.frameLength) / pcm.format.sampleRate
            last = Date()
        }
        // Not every voice says when it's done, so it ends when nothing more comes.
        while Date().timeIntervalSince(last) < (file == nil ? 10 : 1) { try? await Task.sleep(nanoseconds: 50_000_000) }
        file = nil
        return String(format: "voice=%@ (%@) %.1fs audio in %.0f ms", voice.name, voice.language, seconds, last.timeIntervalSince(t0) * 1000)
    }
}
