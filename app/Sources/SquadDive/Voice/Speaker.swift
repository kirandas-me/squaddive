import AVFoundation
import FluidAudio

/// Spoken replies, by the engine whose voice was picked (see `Voice`): Phonon, streamed frame by frame so speech starts within
/// ~20 ms; Kokoro, a sentence at a time; the voices macOS comes with; or Google's. Phonon and Kokoro speak English here, so a
/// reply in another language gets the best installed macOS voice for it, and so does anything whose engine isn't ready or fails.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()

    @Published var speaking = false
    @Published var level: Double = 0                         // output level for the speaking ring
    @Published var levels: [Double] = Array(repeating: 0, count: 40)
    /// Phonon's English voices, once it is on this Mac.
    @Published private(set) var phononVoices: [String] = Speaker.phononOnDisk
    /// Why the last sentence was said by another voice than the one picked.
    @Published private(set) var fellBack: String?

    private let system = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var phonon: AnyObject?                           // PocketTtsSmallManager (macOS 15+)
    private var kokoro: KokoroAneManager?
    private var loading: [SpeakingEngine: Task<Void, Error>] = [:]
    private var loadProblem: [SpeakingEngine: String] = [:]
    private var loadProgress: Double?
    private var speakTask: Task<Void, Never>?
    private var pending = 0                                  // buffers scheduled but not yet played
    private var unheard: [AVAudioPCMBuffer] = []             // those buffers, in case the output changes under them
    private var take = 0                                     // goes up when the player is stopped, so its old buffers don't count
    private var systemStarts = Date.distantPast              // macOS takes a moment to say that it is speaking
    private var queue = SpeechQueue()
    /// Whose voice is being tried out, for the button that started it.
    @Published private(set) var trying: String?
    /// The sentence being said, and whose it is (nobody's while a voice is tried out).
    @Published private(set) var saying: (agent: String, text: String)?
    /// What was said recently, so the wake listener can tell SquadDive's own voice (echo) from the user's.
    private(set) var recent: [(at: Date, text: String)] = []
    private(set) var lastSpoke = Date.distantPast
    var recentlySpoken: String { recent.filter { $0.at > Date().addingTimeInterval(-45) }.map(\.text).joined(separator: " ") }

    override init() {
        super.init()
        system.delegate = self
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        // Headphones plugged in or gone: macOS stops the engine, and what was scheduled is never reported as played.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            Task { @MainActor in Speaker.shared.outputChanged() }
        }
    }

    /// Goes on, on the output that is there now, with what hadn't been heard yet.
    private func outputChanged() {
        let rest = unheard
        take += 1; pending = 0; unheard = []
        player.stop()
        engine.connect(player, to: engine.mainMixerNode, format: format)
        guard !rest.isEmpty else { return }
        do { if !engine.isRunning { try engine.start() } } catch {
            SpeechEngines.log.error("speak: \(error.localizedDescription, privacy: .public)")
            settle(); return
        }
        for b in rest { schedule(b) }
        player.play()
    }

    // MARK: Engines

    static let kokoroFolder = Brand.dataDir.appendingPathComponent("speech/kokoro", isDirectory: true)
    /// Written once everything Kokoro needs has arrived and has spoken a word.
    private static let kokoroDone = kokoroFolder.appendingPathComponent("complete")
    /// What the download comes to, measured; FluidAudio checks each file's hash as it arrives.
    nonisolated static let kokoroBytes: Int64 = 206_000_000

    static var kokoroVoices: [String] { KokoroAneConstants.englishVoices.filter { $0.hasPrefix("a") || $0.hasPrefix("b") } }

    func state(of e: SpeakingEngine) -> EngineState {
        guard #available(macOS 15.0, *) else { return e == .system ? .ready : .unavailable("Needs macOS 15") }
        switch e {
        case .phonon: return phonon != nil || loadProblem[e] == nil && !phononVoices.isEmpty ? .ready
            : loadProblem[e].map(EngineState.failed) ?? (loading[e] != nil ? .fetching(loadProgress) : .absent(partly: false))
        case .kokoro:
            let fm = FileManager.default
            return fm.fileExists(atPath: Self.kokoroDone.path) ? .ready : .absent(partly: fm.fileExists(atPath: Self.kokoroFolder.path))
        case .system, .gemini: return .ready
        }
    }

    /// The voices in FluidAudio's cache, when all of Phonon is there.
    private nonisolated static var phononOnDisk: [String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/fluidaudio/Models/pocket-tts/phonon/phonon-31m-en")
        guard ["arch.json", "pocket_state.mlmodelc", "mimi_decoder.mlmodelc"].allSatisfy({ FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }) else { return [] }
        let files = ["constants_bin", "voices"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent($0).path)) ?? [] }
        return Set(files.filter { $0.hasPrefix("en_") && $0.hasSuffix(".safetensors") }.map { String($0.dropLast(12)) }).sorted()
    }

    /// Gets the engine of the default voice ready. Phonon is fetched the first time (~170 MB); the others only from Settings.
    func preload() {
        let e = Voice(Settings.shared.ttsVoice).engine
        guard e == .phonon || e == .kokoro && state(of: e) == .ready else { return }
        Task { try? await load(e) }
    }

    func load(_ e: SpeakingEngine) async throws {
        guard #available(macOS 15.0, *) else { throw GeminiVoice.Failure(message: "\(e.name) needs macOS 15.") }
        if e == .phonon ? phonon != nil : e == .kokoro ? kokoro != nil : true { return }
        if loading[e] == nil {
            loadProblem[e] = nil
            loading[e] = Task { [weak self] in
                if e == .phonon {
                    let m = PocketTtsSmallManager(model: .phonon31m)
                    try await m.initialize(progressHandler: SpeechEngines.steps { p in self?.loadProgress = p; SpeechEngines.shared.refresh() })
                    let names = (try? await m.availableVoices()) ?? []
                    self?.phonon = m
                    self?.phononVoices = names.filter { $0.hasPrefix("en_") }.sorted()
                } else {
                    guard self?.state(of: .kokoro) == .ready else { throw GeminiVoice.Failure(message: "Kokoro isn't downloaded yet.") }
                    let m = KokoroAneManager(variant: .english, directory: Self.kokoroFolder, version: .v3)
                    try await m.initialize()
                    _ = try await m.synthesizeDetailed(text: "Ready.", voice: "af_heart")   // the first run is the slow one
                    self?.kokoro = m
                }
            }
            SpeechEngines.shared.refresh()
        }
        do { try await loading[e]?.value } catch {
            loadProblem[e] = "\(e.name) couldn't load: \(error.localizedDescription)"
            loading[e] = nil
            SpeechEngines.shared.refresh()
            throw error
        }
        loading[e] = nil
        SpeechEngines.shared.refresh()
    }

    /// Downloads Kokoro with all its English voices, and has it say a word: that also compiles it for this Mac.
    func installKokoro(progress: @escaping @MainActor (Double) -> Void) async throws {
        guard #available(macOS 15.0, *) else { throw GeminiVoice.Failure(message: "Kokoro needs macOS 15.") }
        let folder = Self.kokoroFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // FluidAudio doesn't say how far it is, so the folder's size does.
        let watch = Task.detached {
            while !Task.isCancelled {
                let p = min(0.98, Double(Self.size(of: folder)) / Double(Self.kokoroBytes))
                await progress(p)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        defer { watch.cancel() }
        let m = KokoroAneManager(variant: .english, directory: folder, version: .v3)
        try await m.initialize(preloadVoices: Set(Self.kokoroVoices))
        try Task.checkCancellation()
        _ = try await m.synthesizeDetailed(text: "Ready.", voice: "af_heart")
        try Task.checkCancellation()
        try Data().write(to: Self.kokoroDone)
        kokoro = m
    }

    func removeKokoro() {
        stop()
        let m = kokoro
        kokoro = nil; loading[.kokoro] = nil
        Task { await m?.cleanup() }
        try? FileManager.default.removeItem(at: Self.kokoroFolder)
    }

    nonisolated static func size(of folder: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var n: Int64 = 0
        for case let u as URL in e { n += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return n
    }

    /// The voices of an engine, as they are saved, for a picker.
    func voices(of e: SpeakingEngine) -> [Voice] {
        switch e {
        case .phonon: return phononVoices.map { Voice($0) }
        case .kokoro: return state(of: .kokoro) == .ready ? Self.kokoroVoices.map { Voice(e, $0) } : []
        case .system: return [Voice(e, "")] + Self.systemVoices.map { Voice(e, $0.identifier) }
        case .gemini: return Settings.shared.hasKey(for: .gemini) ? GeminiVoice.voices.map { Voice(e, $0) } : []
        }
    }

    /// The macOS voices worth offering: not the novelty ones, the user's languages first.
    static var systemVoices: [AVSpeechSynthesisVoice] {
        let mine = Set(Locale.preferredLanguages.map { String($0.prefix(2)) } + ["en"])
        return SpeechLanguage.Installed.voices
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { a, b in
                let x = mine.contains(String(a.language.prefix(2))), y = mine.contains(String(b.language.prefix(2)))
                return x != y ? x : (a.language, a.name) < (b.language, b.name)
            }
    }
    nonisolated static func systemVoice(_ identifier: String) -> AVSpeechSynthesisVoice? { identifier.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: identifier) }

    // MARK: Speaking

    /// A whole reply of an agent's, in its voice. It replaces what that agent was saying; anyone else finishes first.
    func say(_ text: String, as agent: AgentProfile) {
        guard let line = line(text, voice: voice(of: agent), agent) else { return }
        if speakTask == nil, isQuiet { queue.dropSpoken() }
        if queue.replace(with: line, by: agent.id) { hush() }
        start()
    }

    /// Adds a sentence to what an agent is saying, and starts speaking if nobody is. Used to speak a reply while it is written;
    /// `finished` has to follow, or the others wait for the rest of it.
    func enqueue(_ text: String, as agent: AgentProfile) {
        guard !queue.isHushed(agent.id), let line = line(text, voice: voice(of: agent), agent) else { return }
        if speakTask == nil, isQuiet { queue.dropSpoken() }
        queue.add(line, by: agent.id)
        start()
    }

    func finished(_ agent: AgentProfile) { queue.finish(agent.id) }

    /// Something an agent has to tell besides its reply: said after what it is saying, not instead of it.
    func tell(_ text: String, as agent: AgentProfile) { enqueue(text, as: agent); finished(agent) }

    /// Plays a voice for the user to judge, at once. `id` says which button it was (see `trying`).
    func tryOut(_ voice: Voice, _ text: String, id: String) {
        stop()
        guard let line = line(text, voice: usable(voice.id) ?? standard, nil) else { return }
        _ = queue.replace(with: line, by: "")
        trying = id
        start()
    }

    /// Everyone falls silent, and nothing that was waiting is said.
    func stop() {
        queue.clear()
        hush()
        setSpeaking(false)
    }

    /// Cuts off the sound; what is queued stays.
    private func hush() {
        speakTask?.cancel(); speakTask = nil
        take += 1; pending = 0; unheard = []; systemStarts = .distantPast
        if player.isPlaying { player.stop() }
        if system.isSpeaking { system.stopSpeaking(at: .immediate) }
    }

    private func start() { if speakTask == nil { pump() } }

    // MARK: Whose voice

    /// The voice of a saved name, unless its engine or the voice itself isn't there.
    private func usable(_ id: String?) -> Voice? {
        guard let id, !id.isEmpty else { return nil }
        let v = Voice(id)
        switch v.engine {
        case .phonon: return phononVoices.isEmpty || phononVoices.contains(v.name) ? v : nil
        case .kokoro: return state(of: .kokoro) == .ready && Self.kokoroVoices.contains(v.name) ? v : nil
        case .system: return v.name.isEmpty || Self.systemVoice(v.name) != nil ? v : nil
        case .gemini: return Settings.shared.hasKey(for: .gemini) && GeminiVoice.voices.contains(v.name) ? v : nil
        }
    }

    /// The default voice, which is also the lead agent's.
    var standard: Voice { usable(Settings.shared.ttsVoice) ?? Voice(.phonon, Voice.standard) }

    /// The voice an agent speaks in: everyone's, the one the user picked for it, or one of its own.
    func voice(of agent: AgentProfile) -> Voice {
        if Settings.shared.oneVoice { return standard }
        // A helper speaks for the agent that sent it.
        let a = agent.parentID.flatMap { id in Crew.shared.agents.first { $0.id == id } } ?? agent
        return usable(a.voice) ?? automatic(for: a)
    }

    /// The voice an agent has without a pick, from the default voice's engine.
    func automatic(for agent: AgentProfile) -> Voice {
        let d = standard, (set, pool, best) = choices
        return AgentVoices.shared.lineup(set, of: members(), pool: pool, standard: best)[agent.id].flatMap { $0 == best ? d : Voice($0) } ?? d
    }

    /// The one an agent would get if it were created now under this id.
    func automatic(forNew id: String) -> Voice {
        let d = standard, (set, pool, best) = choices
        return AgentVoices.shared.preview(set, for: .init(id: id), joining: members(), pool: pool, standard: best).flatMap { $0 == best ? d : Voice($0) } ?? d
    }

    /// The voices to hand out, what to file them under, and the default among them. macOS speaks many languages, so there it is
    /// the voices for the default voice's own.
    private var choices: (set: String, pool: [String], standard: String) {
        let d = standard
        guard d.engine == .system else { return (d.engine.rawValue, voices(of: d.engine).map(\.id), d.id) }
        let v = Self.systemVoice(d.name) ?? systemVoice, l = String((v?.language ?? "en").prefix(2))
        return ("system-" + l, SpeechLanguage.voices(for: l).map { Voice(.system, $0.identifier).id }, Voice(.system, v?.identifier ?? "").id)
    }

    /// The squad, with what the user picked. For a language's macOS voices, only a pick that speaks it counts: everyone else
    /// needs a voice there.
    private func members(speaking language: String? = nil) -> [AgentVoices.Member] {
        Crew.shared.agents.map { a in
            var pick = usable(a.voice)
            if pick?.engine == .system {
                let mac = pick.flatMap { Self.systemVoice($0.name) } ?? systemVoice
                pick = language.map { mac?.language.hasPrefix($0) == true } ?? true ? mac.map { Voice(.system, $0.identifier) } : nil
            } else if language != nil { pick = nil }
            return .init(id: a.id, picked: pick?.id, leads: a.isChief)
        }
    }

    /// The macOS voice an agent has in a language: its own where there are several, else the one there is.
    private func macVoice(_ language: String, for agent: AgentProfile?) -> AVSpeechSynthesisVoice? {
        let best = language == "en" ? systemVoice : SpeechLanguage.voice(for: language)
        guard let agent, let best, !Settings.shared.oneVoice else { return best }
        let pool = SpeechLanguage.voices(for: language).map { Voice(.system, $0.identifier).id }, set = "also-" + language
        let mine = AgentVoices.shared.lineup(set, of: members(speaking: language), pool: pool, standard: Voice(.system, best.identifier).id)[agent.parentID ?? agent.id]
        return mine.flatMap { Self.systemVoice(Voice($0).name) } ?? best
    }

    /// The macOS voice for a sentence, when one has to say it: nil when the picked engine can.
    private func stand(in v: Voice, for language: String, _ agent: AgentProfile?) -> AVSpeechSynthesisVoice? {
        if v.engine == .gemini { return nil }
        if v.engine == .system {
            if let own = Self.systemVoice(v.name), own.language.hasPrefix(language) { return own }
            return (language == "en" ? nil : macVoice(language, for: agent)) ?? Self.systemVoice(v.name) ?? systemVoice
        }
        return language == "en" ? nil : macVoice(language, for: agent)
    }

    private func line(_ text: String, voice v: Voice, _ agent: AgentProfile?) -> SpeechQueue.Line? {
        let t = Self.speakable(text)
        guard !t.isEmpty else { return nil }
        // A sentence too short to tell is in the language of the one before it.
        let language = SpeechLanguage.ofReply(t) ?? queue.language(of: agent?.id ?? "") ?? "en"
        var stand = stand(in: v, for: language, agent)
        // The first launch downloads Phonon; until then a macOS voice speaks.
        if stand == nil, v.engine == .phonon, phonon == nil { stand = macVoice("en", for: agent); if loading[.phonon] == nil { Task { try? await load(.phonon) } } }
        return .init(text: t, voice: v, system: stand, language: language)
    }

    // MARK: Sound

    /// Synthesizes the sentences of a turn one after another into the same player, so speech flows without gaps.
    private func pump() {
        speakTask = Task { [weak self] in
            guard let self else { return }
            var waited = 0.0
            talk: while !Task.isCancelled {
                let line: SpeechQueue.Line, owner: String
                switch self.queue.next(quiet: self.isQuiet) {
                case .nothing: break talk
                case .wait:
                    // A reply that stopped arriving without an end doesn't silence the others for good.
                    waited = self.isQuiet ? waited + 0.04 : 0
                    if waited > 20 { self.queue.skipStalled() }
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    continue
                case .say(let l, let by): line = l; owner = by; waited = 0
                }
                let text = line.text, voice = line.voice, stand = line.system
                // Two kinds of voices take turns.
                while !Task.isCancelled, stand == nil ? self.macIsSpeaking : self.pending > 0 { try? await Task.sleep(nanoseconds: 40_000_000) }
                if Task.isCancelled { break }
                self.recent.append((Date(), text))
                self.saying = (owner, text)
                self.recent.removeAll { $0.at < Date().addingTimeInterval(-90) }
                if let stand { self.speakSystem(text, stand); continue }
                var said = false
                do {
                    for try await samples in try await self.sound(text, voice) {
                        if Task.isCancelled { break }
                        if !self.engine.isRunning { try self.engine.start() }
                        self.schedule(samples)
                        said = true
                        if !self.player.isPlaying { self.player.play() }
                        if !self.speaking { self.setSpeaking(true) }
                    }
                    if !Task.isCancelled, self.fellBack != nil { self.fellBack = nil }
                } catch {
                    if !Task.isCancelled {
                        SpeechEngines.log.error("speak: \(voice.engine.rawValue, privacy: .public) \(error.localizedDescription, privacy: .public)")
                        self.fellBack = error.localizedDescription
                        if !said { self.speakSystem(text, self.macVoice(line.language, for: Crew.shared.agents.first { $0.id == owner }) ?? self.systemVoice) }
                    }
                }
            }
            if !Task.isCancelled {
                self.speakTask = nil
                self.settle()
            }
        }
    }

    private var macIsSpeaking: Bool { system.isSpeaking || Date() < systemStarts.addingTimeInterval(0.4) }
    /// Everything synthesized so far has been heard.
    private var isQuiet: Bool { pending <= 0 && !macIsSpeaking }
    /// Nothing is being said or about to be.
    var isSilent: Bool { !speaking && speakTask == nil && isQuiet && !queue.hasMore }
    /// Not speaking any more, once nothing is playing, being made or waiting.
    private func settle() {
        if pending <= 0, speakTask == nil, !system.isSpeaking, !queue.hasMore { setSpeaking(false) }
    }

    /// A sentence as 24 kHz sound, in as many pieces as the engine makes of it.
    private func sound(_ text: String, _ voice: Voice) async throws -> AsyncThrowingStream<[Float], Error> {
        guard #available(macOS 15.0, *) else { throw GeminiVoice.Failure(message: "\(voice.engine.name) needs macOS 15.") }
        if voice.engine == .gemini { return GeminiVoice.speech(text, voice: voice.name) }
        try await load(voice.engine)
        if voice.engine == .kokoro {
            guard let kokoro else { throw GeminiVoice.Failure(message: "Kokoro isn't ready.") }
            return AsyncThrowingStream { out in
                let t = Task {
                    do {
                        for part in Self.breaths(text) {
                            try Task.checkCancellation()
                            out.yield(try await kokoro.synthesizeDetailed(text: part, voice: voice.name).samples)
                        }
                        out.finish()
                    } catch { out.finish(throwing: error) }
                }
                out.onTermination = { _ in t.cancel() }
            }
        }
        guard let m = phonon as? PocketTtsSmallManager else { throw GeminiVoice.Failure(message: "Phonon isn't ready.") }
        let name = phononVoices.contains(voice.name) || phononVoices.isEmpty ? voice.name : Voice.standard
        let frames = try await m.synthesizeStreaming(text: text, voice: name)
        return AsyncThrowingStream { out in
            let t = Task {
                do { for try await f in frames { out.yield(f.samples) }; out.finish() } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in t.cancel() }
        }
    }

    /// Kokoro makes a whole piece before any of it can be heard, so a long text goes to it sentence by sentence, and a long first
    /// sentence is split at a comma.
    nonisolated static func breaths(_ text: String) -> [String] {
        var c = VoiceConversation.SentenceChunker()
        let sentences = c.feed(text) + c.flush()
        guard let first = sentences.first, first.count > 90 else { return sentences }
        let head = first.prefix(90), stops: Set<Character> = [",", ";", ":"]
        guard let cut = head.indices.last(where: { stops.contains(head[$0]) && first.distance(from: first.startIndex, to: $0) >= 25
                                                    && first[first.index(after: $0)] == " " }) else { return sentences }
        let next = first.index(after: cut)
        return [String(first[..<next]), first[next...].trimmingCharacters(in: .whitespaces)] + sentences.dropFirst()
    }

    private func schedule(_ samples: [Float]) {
        guard !samples.isEmpty, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count) }
        schedule(buf)
    }

    private func schedule(_ buf: AVAudioPCMBuffer) {
        var sum: Float = 0
        for v in UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)) { sum += v * v }
        let rms = Double((sum / Float(buf.frameLength)).squareRoot())
        pending += 1; unheard.append(buf)
        let mine = take
        player.scheduleBuffer(buf) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.take == mine else { return }
                self.push(level: min(1, rms * 9))
                self.pending -= 1
                if !self.unheard.isEmpty { self.unheard.removeFirst() }
                // Done once the last scheduled buffer has played and nothing is left to synthesize.
                if self.pending <= 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.settle() } }
            }
        }
    }

    /// Test helper: plays to a file at zero volume instead of to the user, with everything else as it is.
    func record(to url: URL?) throws {
        player.removeTap(onBus: 0)
        silent = url != nil
        engine.mainMixerNode.outputVolume = silent ? 0 : 1
        guard let url else { return }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        player.installTap(onBus: 0, bufferSize: 4096, format: format) { b, _ in try? file.write(from: b) }
    }
    private var silent = false

    private func speakSystem(_ text: String, _ voice: AVSpeechSynthesisVoice?) {
        guard !silent else { print("(a macOS voice would say this)", text); return }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = 0.53
        systemStarts = Date()
        system.speak(u)
    }

    private func push(level l: Double) {
        level = level * 0.5 + l * 0.5
        levels.removeFirst(); levels.append(level)
    }

    private func setSpeaking(_ on: Bool) {
        if speaking || on { lastSpoke = Date() }
        speaking = on
        if !on { trying = nil }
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
        return cut(t.trimmingCharacters(in: .whitespacesAndNewlines), to: 600)
    }

    /// The start of a long text, up to the end of a sentence, or of a word when there is no such place.
    nonisolated static func cut(_ t: String, to limit: Int) -> String {
        guard t.count > limit else { return t }
        let head = t.prefix(limit + 1), least = head.index(head.startIndex, offsetBy: limit / 3)
        let end = head.indices.dropLast().last { i in
            let next = head[head.index(after: i)]
            return "。！？｡\n".contains(head[i]) || ".!?؟۔।".contains(head[i]) && next.isWhitespace
        }
        if let end, end >= least { return head[...end].trimmingCharacters(in: .whitespacesAndNewlines) }
        if let gap = head.lastIndex(where: \.isWhitespace), gap >= least { return head[..<gap].trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(head.dropLast())
    }

    lazy var systemVoice: AVSpeechSynthesisVoice? = {
        let en = SpeechLanguage.Installed.voices.filter { $0.language.hasPrefix("en") }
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
        Task { @MainActor in self.settle() }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in self.settle() } }

    /// Test/benchmark helper: synthesize to a WAV file and report timing.
    func renderToFile(_ text: String, url: URL, voice: String? = nil, as agent: AgentProfile? = nil) async -> String {
        let text = Self.speakable(text), v = agent.map { self.voice(of: $0) } ?? usable(voice) ?? standard
        if let s = stand(in: v, for: SpeechLanguage.ofReply(text) ?? "en", agent) { return await renderSystem(text, s, url: url) }
        do { try await load(v.engine) } catch { return "\(v.engine.name): \(error.localizedDescription)" }
        let t0 = Date()
        var first: TimeInterval = 0
        var samples: [Float] = []
        do {
            for try await f in try await sound(text, v) {
                if samples.isEmpty { first = Date().timeIntervalSince(t0) }
                samples.append(contentsOf: f)
            }
            let total = Date().timeIntervalSince(t0)
            let secs = Double(samples.count) / 24_000
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            if let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) {
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                try file.write(from: buf)
            }
            return String(format: "voice=%@ first audio %.0f ms, %.1fs audio in %.0f ms (%.1fx real time)", v.id, first * 1000, secs, total * 1000, secs / total)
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
