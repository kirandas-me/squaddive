import AVFoundation
import FluidAudio
import os

/// The always-open microphone behind Live mode. Audio streams through Parakeet's realtime model on-device, which
/// gives partial words every ~160 ms and an end-of-turn signal. The text acted on comes from a second reading of the turn's
/// audio by the engine picked in Settings (the one push-to-talk uses). That reading starts at the first pause, so it is
/// usually done by the time the turn is known to be over; talking on throws it away.
final class LiveListener: @unchecked Sendable {
    static let log = Logger(subsystem: "com.agentos.shell", category: "live")

    struct Turn {
        let text: String
        /// What the streaming model heard, before the accurate re-read.
        let draft: String
        /// When the last new word was heard (≈ when the speaker stopped).
        let speechEnd: Date
        /// When the end of the turn was detected.
        let endDetected: Date
        /// When the final text was ready.
        let ready: Date
        let audioSeconds: Double
        /// The turn as it sounded, for telling whose voice it is.
        var audio: [Float] = []
        var rate: Double = 48_000
    }

    /// Main-actor callbacks.
    var onPartial: (@MainActor (String) -> Void)?
    var onTurn: (@MainActor (Turn) -> Void)?
    var onLevel: (@MainActor (Double) -> Void)?

    /// Silence after the model's end-of-turn signal before the turn is final. Short = snappy; long = fewer cut-offs.
    var endPauseMs: Int

    private var engine = AVAudioEngine()
    private var asr: StreamingEouAsrManager?
    private var feed: AsyncStream<[Float]>.Continuation?
    private var consumer: Task<Void, Never>?
    private var configObserver: NSObjectProtocol?

    private let lock = NSLock()
    private var rate: Double = 48_000
    /// Audio of the current turn at the hardware rate. Until speech starts, only the last 2 s are kept.
    private var turnAudio: [Float] = []
    private var inSpeech = false
    private var lastPartial = ""
    private var lastPartialAt = Date.distantPast
    private var running = false
    /// Background level of the room, tracked so "quiet" means quiet relative to this room.
    private var noiseFloor: Float = 0.003
    private var lastLoud = Date.distantPast
    /// Everything since the room was last quiet, and how much of it was loud. The realtime model only knows English and
    /// often hears no words at all in other languages, so their turns are found by sound (see `wordless`).
    private var sound: [Float] = []
    private var loud: TimeInterval = 0
    static let soundEnd: TimeInterval = 0.8
    /// The reading started at the last pause, and the pause it belongs to.
    private var pause = Pause()
    private var ahead: (pause: Int, text: Task<String?, Never>)?
    /// Where the last pause is in `turnAudio`.
    private var gap: Int?
    /// Off only to measure what it saves.
    var readsAhead = true
    private var watch = MicrophoneWatch()
    private(set) var deviceName = "the microphone"
    private var withoutMicrophone = false
    /// The last turn ended early, so a late end-of-turn signal for the same words isn't taken as a second turn.
    private var lastEnded = (text: "", at: Date.distantPast)

    init(endPauseMs: Int = 400) { self.endPauseMs = endPauseMs }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// The words heard so far in this turn, and when they last changed.
    var partial: (text: String, changed: Date) { lock.lock(); defer { lock.unlock() }; return (lastPartial, lastPartialAt) }

    /// How long the audio has been at the room's background level.
    var quietFor: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastLoud) }

    /// Whether the microphone delivers any sound.
    var microphone: MicrophoneWatch.Reading { lock.lock(); defer { lock.unlock() }; return watch.reading(patience: 3, gap: 20) }

    private func measure(_ s: [Float]) -> Float {
        var sum: Float = 0
        for v in s { sum += v * v }
        let rms = (sum / Float(max(s.count, 1))).squareRoot()
        lock.lock()
        // The floor drops at once to quieter audio and creeps up over ~10 s, so speech never becomes the floor.
        noiseFloor = rms < noiseFloor ? rms : noiseFloor + (rms - noiseFloor) * 0.002
        if rms > max(0.008, noiseFloor * 3) {
            lastLoud = Date()
            if sound.isEmpty { sound = Array(turnAudio.suffix(Int(rate / 2))) }
            loud += Double(s.count) / rate
        }
        watch.heard(rms: rms)
        if !sound.isEmpty { sound += s }
        if sound.count > Int(rate * 45) { sound.removeFirst(Int(rate * 15)) }
        let paused = pause.heard(rms, floor: noiseFloor, seconds: Double(s.count) / rate)
        if paused { gap = turnAudio.count }
        if paused, readsAhead, !lastPartial.isEmpty || loud > 0.35 {
            let turn = turnAudio, whole = sound, r = rate, n = pause.count, wordless = lastPartial.isEmpty
            ahead?.text.cancel()
            ahead = (n, Task { [weak self] in
                // Google is asked once a turn: every request costs money.
                guard await SpeechEngines.shared.chosen.staysHere, let audio = await self?.audio(of: turn, whole: whole, wordless: wordless),
                      audio.count > Int(r * 0.3), !Task.isCancelled else { return nil }
                return try? await VoiceEngine.shared.transcribe(audio, rate: r, language: SpeechLanguage.picked)
            })
        }
        var ended: [Float]?
        let read = ahead?.pause == pause.count ? ahead?.text : nil
        if !sound.isEmpty, lastPartial.isEmpty, Date().timeIntervalSince(lastLoud) > Self.soundEnd {
            if loud > 0.35 { ended = sound }
            sound = []; loud = 0
        }
        let r = rate, end = lastLoud
        lock.unlock()
        if let ended { wordless(ended, rate: r, speechEnd: end, read: read) }
        return rms
    }

    /// In another language, the first word the realtime model recognises can come long after the first one said.
    private func audio(of turn: [Float], whole: [Float], wordless: Bool = false) async -> [Float] {
        if wordless { return whole }
        return await SpeechLanguage.expected != "en" && whole.count > turn.count ? whole : turn
    }

    /// Finds the pauses in speech: a fifth of a second that is quiet next to both the room and the voice before it. Softer than
    /// the level that counts as speech, so the end of a word that trails off isn't taken for a pause.
    struct Pause: Equatable {
        /// Goes up with every sound, so it says whether anything was heard since a given pause.
        private(set) var count = 0
        private var quiet: TimeInterval = 0
        private var voice: Float = 0
        static let length: TimeInterval = 0.2

        /// True once for each pause, when it is long enough.
        mutating func heard(_ rms: Float, floor: Float, seconds: TimeInterval) -> Bool {
            if rms > max(0.004, floor * 1.8, voice * 0.08) {
                if quiet > 0 || count == 0 { count += 1 }
                quiet = 0; voice = max(rms, voice * 0.995)
                return false
            }
            guard voice > max(0.008, floor * 3) else { return false }
            let before = quiet
            quiet += seconds
            if quiet > 3 { voice = 0 }   // that voice is over; the next one may be softer
            return before < Self.length && quiet >= Self.length
        }
    }

    // MARK: Models

    /// Loads the realtime model (first run downloads it once) and the accurate model used for the final read.
    func loadModels() async throws {
        if asr != nil { return }
        let m = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: endPauseMs)
        try await m.loadModels()
        await m.setPartialCallback { [weak self] t in self?.heardPartial(t) }
        await m.setEouCallback { [weak self] t in self?.endOfTurn(draft: t) }
        asr = m
        await MainActor.run { VoiceEngine.shared.preload() }
    }

    // MARK: Microphone

    /// `withoutMicrophone` (tests only): no audio device is opened; audio arrives through `inject`.
    @MainActor
    func start(withoutMicrophone: Bool = false) throws {
        guard !isRunning else { return }
        self.withoutMicrophone = withoutMicrophone
        engine = AVAudioEngine()
        let fmt = withoutMicrophone ? nil : VoiceEngine.tapFormat(engine.inputNode)
        guard withoutMicrophone || fmt != nil else {
            throw NSError(domain: "SquadDive", code: 20, userInfo: [NSLocalizedDescriptionKey: "No microphone found — connect or select one in System Settings › Sound › Input."])
        }
        let r = fmt?.sampleRate ?? 48_000
        lock.lock(); rate = r; turnAudio = []; gap = nil; inSpeech = false; lastPartial = ""; sound = []; loud = 0; running = true; watch.restart(); lock.unlock()
        deviceName = VoiceEngine.defaultInputName() ?? deviceName

        let (stream, cont) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(600))
        feed = cont
        consumer = Task.detached(priority: .userInitiated) { [weak self] in
            guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: r, channels: 1, interleaved: false) else { return }
            for await chunk in stream {
                guard let self, let asr = self.asr else { continue }
                guard let buf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(chunk.count)) else { continue }
                buf.frameLength = AVAudioFrameCount(chunk.count)
                chunk.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: chunk.count) }
                do { _ = try await asr.process(audioBuffer: buf) } catch { Self.log.error("live: asr \(error.localizedDescription, privacy: .public)") }
            }
        }

        guard let fmt else { return }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] pcm, _ in
            guard let self, let ch = pcm.floatChannelData?[0] else { return }
            let n = Int(pcm.frameLength)
            let samples = Array(UnsafeBufferPointer(start: ch, count: n))
            let rms = self.measure(samples)
            self.store(samples)
            self.feed?.yield(samples)
            let lvl = min(1, Double(rms) * 14)
            if let cb = self.onLevel { Task { @MainActor in cb(lvl) } }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            stop()
            throw error
        }
        // The input device changed (headphones plugged in, AirPods connected): rebuild on the new device.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                Self.log.info("live: audio device changed, restarting")
                // When that fails, Live mode's own check says so and tries again.
                do { try self.restart() } catch { Self.log.error("live: \(error.localizedDescription, privacy: .public)") }
            }
        }
        Self.log.info("live: listening on \(self.deviceName, privacy: .public)")
    }

    @MainActor
    func restart() throws { stop(); try start() }

    @MainActor
    func stop() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        if !withoutMicrophone { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        feed?.finish(); feed = nil
        consumer?.cancel(); consumer = nil
        lock.lock(); running = false; turnAudio = []; inSpeech = false; lastPartial = ""; sound = []; loud = 0; lock.unlock()
        if let asr { Task { await asr.reset() } }
    }

    private func store(_ s: [Float]) {
        lock.lock(); defer { lock.unlock() }
        turnAudio.append(contentsOf: s)
        let keep = Int(rate * (inSpeech ? 45 : 2))
        if turnAudio.count > keep {
            let old = turnAudio.count - keep
            turnAudio.removeFirst(old)
            gap = gap.flatMap { $0 > old ? $0 - old : nil }
        }
    }

    // MARK: Streaming results

    private func heardPartial(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        guard running, t != lastPartial else { lock.unlock(); return }
        if !t.isEmpty { inSpeech = true }
        lastPartial = t; lastPartialAt = Date()
        lock.unlock()
        if let cb = onPartial { Task { @MainActor in cb(t) } }
    }

    /// Sound without English words in it: a turn when it was speech in another language, nothing when it was noise.
    private func wordless(_ audio: [Float], rate r: Double, speechEnd: Date, read: Task<String?, Never>?) {
        let detected = Date()
        Task { [weak self] in
            var text = await read?.value
            if text == nil { text = try? await VoiceEngine.shared.transcribe(audio, rate: r, language: SpeechLanguage.picked) }
            guard let text,
                  let l = await SpeechLanguage.ofReply(text), l != "en", let self, self.isRunning else { return }
            let turn = Turn(text: text, draft: "", speechEnd: speechEnd, endDetected: detected, ready: Date(), audioSeconds: Double(audio.count) / r, audio: audio, rate: r)
            if let cb = self.onTurn { await MainActor.run { cb(turn) } }
        }
    }

    /// The end of a turn is noticed a little late. When the user is already talking again by then, the next turn starts at the
    /// pause between the two, or its first word would be torn in half. Nil: nothing has been said since.
    static func nextStart(of count: Int, gap: Int?, quiet: TimeInterval, rate: Double) -> Int? {
        guard let gap, quiet < 0.15, gap < count, Double(gap) > rate * 0.3, Double(count - gap) < rate * 1.2 else { return nil }
        return gap
    }

    /// Ends the current turn now (used when the end-of-turn signal never comes, e.g. in a noisy room).
    func forceEnd() { endOfTurn(draft: partial.text) }

    private func endOfTurn(draft: String) {
        let detected = Date()
        lock.lock()
        let whole = sound, r = rate, speechEnd = lastPartialAt
        let next = Self.nextStart(of: turnAudio.count, gap: gap, quiet: detected.timeIntervalSince(lastLoud), rate: r)
        let audio = next.map { Array(turnAudio[..<$0]) } ?? turnAudio
        let read = next != nil || ahead?.pause == pause.count ? ahead?.text : nil
        ahead = nil; gap = nil
        let heard = lastPartial.isEmpty ? draft : lastPartial
        let draftText = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = draftText.lowercased().filter { $0.isLetter || $0.isNumber }
        if lastPartial.isEmpty, !key.isEmpty, key == lastEnded.text, detected.timeIntervalSince(lastEnded.at) < 4 {
            lock.unlock(); return
        }
        lastEnded = (key, detected)
        turnAudio = next.map { Array(turnAudio[$0...]) } ?? []; inSpeech = false; lastPartial = ""
        if !draftText.isEmpty { sound = []; loud = 0 }
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            let audio = await self.audio(of: audio, whole: whole)
            try? await self.asr?.rearm(keepTranscript: false)
            guard !draftText.isEmpty else { return }
            var text = draftText
            if let early = await read?.value, !early.isEmpty {
                text = early
            } else if audio.count > Int(r * 0.3),
               let precise = try? await VoiceEngine.shared.transcribe(audio, rate: r, language: SpeechLanguage.picked),
               !precise.trimmingCharacters(in: .whitespaces).isEmpty {
                text = precise
            }
            let turn = Turn(text: text, draft: draftText, speechEnd: speechEnd, endDetected: detected, ready: Date(),
                            audioSeconds: Double(audio.count) / r, audio: audio, rate: r)
            if let cb = self.onTurn { await MainActor.run { cb(turn) } }
            if let cb = self.onPartial { await MainActor.run { cb("") } }
        }
    }

    /// Test hook: plays an audio file into the running listener at real-time pace, exactly as if the microphone heard it.
    func inject(_ url: URL) async {
        guard isRunning, let file = try? AVAudioFile(forReading: url),
              let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: pcm)) != nil else { return }
        let src = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
        let r = lock.withLock { rate }
        let samples = VoiceID.resample(src, from: file.processingFormat.sampleRate, to: r) + Array(repeating: 0, count: Int(r * 1.5))
        let block = 1024, start = Date()
        var i = 0
        while i < samples.count, isRunning {
            let chunk = Array(samples[i..<min(i + block, samples.count)])
            _ = measure(chunk); store(chunk); feed?.yield(chunk)
            i += chunk.count
            let wait = start.addingTimeInterval(Double(i) / r).timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
    }

    // MARK: Benchmark

    /// Streams an audio file through the live pipeline at real-time pace and reports how fast each turn came back.
    @MainActor static func benchmark(_ url: URL) async -> String {
        do {
            let file = try AVAudioFile(forReading: url)
            let fmt = file.processingFormat
            guard let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else { return "can't read file" }
            try file.read(into: pcm)
            let rate = fmt.sampleRate
            let samples = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
            let l = LiveListener()
            l.readsAhead = !CommandLine.arguments.contains("--no-read-ahead")
            let tLoad = Date()
            try await l.loadModels()
            _ = try await VoiceEngine.shared.transcribe(Array(repeating: 0, count: Int(rate)), rate: rate, language: nil)  // warm the accurate model
            let loadMs = Int(Date().timeIntervalSince(tLoad) * 1000)
            var turns: [Turn] = []
            var firstPartial: Date?
            l.onTurn = { turns.append($0) }
            l.onPartial = { if !$0.isEmpty, firstPartial == nil { firstPartial = Date() } }
            l.lock.withLock { l.rate = rate; l.running = true }
            guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false), let asr = l.asr else { return "no model" }
            let block = 1024
            let start = Date()
            var audioEnd = Date()
            // The file, then 2.5 s of silence, fed at the speed a microphone would deliver it.
            let total = samples + Array(repeating: 0, count: Int(rate * 2.5))
            // Live mode's own rule for when a turn is over (see `LiveMode.startStallWatch`).
            let stall = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                let p = l.partial, still = Date().timeIntervalSince(p.changed)
                if !p.text.isEmpty, still > 1.4 || (still > LiveMode.wordsSettled && l.quietFor > LiveMode.quietEnd) { l.forceEnd() }
            }
            defer { stall.invalidate() }
            var i = 0
            while i < total.count {
                let chunk = Array(total[i..<min(i + block, total.count)])
                _ = l.measure(chunk); l.store(chunk)
                let buf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(chunk.count))!
                buf.frameLength = AVAudioFrameCount(chunk.count)
                chunk.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: chunk.count) }
                _ = try await asr.process(audioBuffer: buf)
                i += chunk.count
                if i >= samples.count, i - chunk.count < samples.count { audioEnd = Date() }
                let due = start.addingTimeInterval(Double(i) / rate)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            var out = "models loaded in \(loadMs) ms\n"
            if let f = firstPartial { out += String(format: "first words on screen %.0f ms after audio started\n", f.timeIntervalSince(start) * 1000) }
            for (n, t) in turns.enumerated() {
                out += String(format: "turn %d: \"%@\"\n  draft \"%@\"\n  end detected %.0f ms after the last word · final text %.0f ms later · %.1fs of audio\n",
                              n + 1, t.text, t.draft, t.endDetected.timeIntervalSince(t.speechEnd) * 1000, t.ready.timeIntervalSince(t.endDetected) * 1000, t.audioSeconds)
            }
            if let last = turns.last { out += String(format: "audio ended → last turn ready: %.0f ms\n", last.ready.timeIntervalSince(audioEnd) * 1000) }
            if turns.isEmpty { out += "no turn detected\n" }
            return out
        } catch {
            return "benchmark failed: \(error.localizedDescription)"
        }
    }
}
