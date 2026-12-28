import AVFoundation
import AppKit
import os

/// Hands-free voice: always listening for "Hey SquadDive" (or "Hey <agent name>"), then runs the request that follows,
/// exactly like push-to-talk.
///
/// How it works: a voice-activity detector on the microphone cuts speech into utterances; each utterance is
/// transcribed on-device by Parakeet (Neural Engine), and the transcript is checked for the wake phrase. Only what is meant
/// for an agent is then read by the engine picked in Settings, so nothing else ever reaches one that isn't on this Mac.
/// It does NOT depend on Siri/Dictation or Apple's speech service —
/// those are often switched off, which made the previous implementation fail silently.
///
/// "Hey SquadDive, what's on my calendar" runs in one go; "Hey SquadDive" … (pause) … "what's on my calendar" also works:
/// after a bare wake phrase whatever is started within 8 s is the request, however long it gets.
@MainActor
final class WakeWord: ObservableObject {
    static let shared = WakeWord()
    static let log = Logger(subsystem: "com.agentos.shell", category: "wake")

    enum State: Equatable { case off, listening, heard(String), unavailable(String) }
    @Published private(set) var state: State = .off
    /// Last thing heard (shown in Settings so you can see it's really listening).
    @Published private(set) var lastHeard = ""
    @Published private(set) var detail = ""
    /// Why nothing is being heard although it's listening.
    @Published private(set) var problem: String?
    private var device = ""
    private var badChecks = 0
    /// Problems already shown, by microphone: once is enough for something that listens all day.
    private var told: Set<String> = []

    private(set) var engine = AVAudioEngine()
    private var watchdog: Timer?
    private var configObserver: NSObjectProtocol?
    private var paused = false
    private var statTicks = 0
    private var busy = false
    private var queue: [WakeTap.Utterance] = []
    /// A long request as far as it has been said: it is for an agent, and it isn't over yet.
    private var held: WakeTap.Utterance?
    /// No request goes on longer than this; what was said by then is sent.
    nonisolated static let longest: TimeInterval = 90
    /// After a bare "Hey SquadDive": the agent waiting for the request, and until when.
    private var awaiting: (agent: String?, until: Date)?

    /// The agent called by name, while it waits for the request.
    var called: String? { awaiting?.agent }
    var isHeard: Bool { if case .heard = state { return true }; return false }
    var isListening: Bool { if case .listening = state { return true }; return isHeard }

    /// On by default: "always listening" is the expected behaviour. Turn off in Settings › Voices.
    var enabled: Bool { UserDefaults.standard.object(forKey: "wakeWord") as? Bool ?? true }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "wakeWord")
        on ? start() : stop()
    }

    /// Wake names: "squaddive" plus whatever every crew agent is called (lower-case → display name).
    private var names: [String: String] {
        var out: [String: String] = ["squaddive": Crew.shared.chief.name]
        for a in Crew.shared.agents where !a.id.hasPrefix("plugin-") {
            for call in a.calls { out[Self.norm(Substring(call))] = a.name }
            out[Self.byWords(a.id)] = a.name
        }
        return out
    }
    private static func byWords(_ agentID: String) -> String { "call:" + agentID }

    /// The words people chose to call each agent by, and what the speech model writes for them.
    private var phrases: [(words: [String], key: String)] {
        Crew.shared.agents.flatMap { a -> [(words: [String], key: String)] in
            let taught = VoiceID.shared.whoTaught(a.id).compactMap { $0.calls[a.id] }.flatMap { [$0.phrase] + $0.heard }
            return ([a.call].compactMap { $0 } + taught).map { (Self.words(in: $0).map(\.1), Self.byWords(a.id)) }.filter { !$0.words.isEmpty }
        }
    }

    func start() {
        guard enabled, VoiceTeacher.feed == nil else { return }
        // One listener at a time: Live mode hands over when it ends.
        if LiveMode.shared.isListening { LiveMode.shared.wakeAfter = true; return }
        if isListening { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in ok ? self.start() : self.unavailable("Microphone access was declined — allow it in System Settings › Privacy & Security › Microphone.") }
            }
            return
        case .denied, .restricted:
            unavailable("Allow the Microphone for SquadDive in System Settings › Privacy & Security › Microphone.")
            return
        default: break
        }
        VoiceEngine.shared.preload()   // the speech model (downloads once, ~0.5 GB)
        WakeTap.shared.onUtterance = { u in
            Task { @MainActor in WakeWord.shared.enqueue(u) }
        }
        // The watchdog runs even when there's no mic yet, so listening starts by itself once one is connected.
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            Task { @MainActor in WakeWord.shared.checkHealth() }
        }
        WakeTap.shared.rewatch()
        freshEngine()
        guard startEngine() else { return }
        state = .listening
        Self.log.info("wake: listening on \(VoiceEngine.defaultInputName() ?? "default input", privacy: .public)")
    }

    func stop() {
        watchdog?.invalidate(); watchdog = nil
        teardownEngine()
        queue.removeAll(); awaiting = nil; held = nil
        state = .off
        detail = ""; problem = nil; badChecks = 0
    }

    /// Push-to-talk takes the mic over while it records.
    func pause() { guard state != .off, !paused else { return }; paused = true; held = nil; WakeTap.shared.enabled = false; WakeTap.shared.reset() }
    func resume() {
        guard paused else { return }
        paused = false
        guard state != .off else { return }
        if !engine.isRunning { restartEngine() } else { WakeTap.shared.reset(); WakeTap.shared.enabled = true }
    }

    /// ✕ on the "I'm listening" pill: forget the wake phrase.
    func cancelHeard() { awaiting = nil; held = nil; VoiceConversation.shared.closeFollowUp(); if isHeard { state = .listening } }

    /// After a spoken reply: show the listening pill while a follow-up needs no wake phrase.
    func followUpOpened() { if state == .listening { state = .heard("") } }

    private func unavailable(_ why: String) {
        if state != .unavailable(why) { Self.log.error("wake: unavailable — \(why, privacy: .public)") }
        state = .unavailable(why)
    }

    // MARK: Audio

    @discardableResult
    private func startEngine() -> Bool {
        let input = engine.inputNode
        guard let fmt = VoiceEngine.tapFormat(input) else {
            // No usable mic right now (unplugged, or the device is switching). Keep waiting: the watchdog and the
            // device-change observer start listening again as soon as one appears.
            unavailable("No microphone found — connect one or pick it in System Settings › Sound › Input.")
            return false
        }
        WakeTap.shared.configure(rate: fmt.sampleRate)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt, block: WakeTap.tapBlock)
        engine.prepare()
        do { try engine.start() } catch {
            unavailable("Couldn't open the microphone: \(error.localizedDescription)")
            return false
        }
        WakeTap.shared.enabled = !paused
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            Task { @MainActor in
                WakeWord.log.info("wake: audio device changed — restarting the microphone")
                WakeWord.shared.restartEngine()
            }
        }
        let name = VoiceEngine.defaultInputName() ?? "the microphone"
        if name != device { device = name; badChecks = 0; problem = nil; WakeTap.shared.rewatch() }
        detail = "Mic: \(name)"
        return true
    }

    private func teardownEngine() {
        WakeTap.shared.enabled = false
        WakeTap.shared.reset()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
    }

    /// An engine keeps the microphone it was made with, also one that was unplugged or was just being switched. Asked again it
    /// still says there is none, so every start gets a new one.
    private func freshEngine() {
        teardownEngine()
        engine = AVAudioEngine()
    }

    private func restartEngine() {
        guard state != .off else { return }
        let listened = isListening
        freshEngine()
        if startEngine() { if !isHeard { state = .listening } }
        else if listened, case .unavailable(let why) = state { tell(why) }
    }

    private func checkHealth() {
        guard state != .off, !paused else { return }
        if case .unavailable = state {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, VoiceEngine.hasUsableInput() {
                let was = state
                state = .off; start()
                if isListening { Self.log.notice("wake: listening again") } else if case .off = state { state = was }
            }
            return
        }
        statTicks += 1
        if statTicks % 4 == 0 {
            let st = WakeTap.shared.stats()
            Self.log.debug("wake: level peak \(String(format: "%.4f", st.peak), privacy: .public) noise \(String(format: "%.4f", st.noise), privacy: .public) utterances \(st.utterances)")
        }
        checkMicrophone()
        if !engine.isRunning || Date().timeIntervalSince(WakeTap.shared.lastAudio) > 6 {
            Self.log.info("wake: microphone stalled — restarting")
            restartEngine()
        }
        // Somebody who started in time may still be talking.
        guard held == nil, !busy, queue.isEmpty, WakeTap.shared.soFar() == nil else { return }
        if let a = awaiting, a.until < Date() { awaiting = nil; if isHeard { state = .listening } }
        if awaiting == nil, isHeard, !VoiceConversation.shared.isListeningForFollowUp,
           case .heard(let c) = state, c.isEmpty { state = .listening }
    }

    private func checkMicrophone() {
        let r = WakeTap.shared.microphone
        if r == .hearing || r == .waiting { badChecks = 0; if r == .hearing, problem != nil { problem = nil }; return }
        // Twice in a row, so waking the Mac or a device switch isn't reported.
        badChecks += 1
        guard badChecks >= 2, let p = MicrophoneWatch.problem(r, device: device) else { return }
        if p != problem { problem = p; Self.log.error("wake: \(p, privacy: .public)") }
        tell(p)
    }

    private func tell(_ p: String) {
        guard !VoiceEngine.shared.isActive, told.insert(device).inserted else { return }
        VoiceEngine.shared.show(problem: p)
    }

    // MARK: Utterances

    private func enqueue(_ u: WakeTap.Utterance) {
        guard state != .off, !paused, !VoiceEngine.shared.isActive else { return }
        queue.append(u)
        // Too far behind: the oldest goes, but never a piece out of a long request.
        if queue.count > 3, held == nil, let i = queue.firstIndex(where: { !$0.goesOn && !$0.continues }) { queue.remove(at: i) }
        if queue.count > 10 { queue.removeFirst() }
        pump()
    }

    private func pump() {
        guard !busy, !queue.isEmpty else { return }
        busy = true
        var u = queue.removeFirst()
        if u.continues, let h = held {
            u = h.joined(u)
            if u.goesOn, u.seconds < Self.longest { held = u; busy = false; pump(); return }
        }
        held = nil
        Task { @MainActor [u] in
            defer { busy = false; pump() }
            do {
                // "Hey SquadDive" is in Latin letters, whatever the language of the request.
                let l = SpeechLanguage.parakeet(SpeechLanguage.picked)
                let text = try await VoiceEngine.shared.transcribe(u.samples, rate: u.rate, language: l?.script == .latin ? l?.rawValue : nil, by: .parakeet)
                if text.isEmpty { return }
                // Still talking: when it is for an agent, the rest belongs to it. Otherwise it is somebody else's conversation.
                if u.goesOn, u.seconds < Self.longest { if isMeant(text, at: u.started) { held = u; state = .heard("") } }
                else { await handle(text, u) }
            } catch {
                Self.log.error("wake: transcription failed — \(error.localizedDescription, privacy: .public)")
                detail = "Speech model: \(error.localizedDescription)"
            }
        }
    }

    private func isMeant(_ text: String, at started: Date) -> Bool {
        if awaiting.map({ $0.until > started }) ?? false { return true }
        if case .followUp = VoiceConversation.shared.classify(text, at: started) { return true }
        return Self.findWake(in: text, names: names.keys.filter { !$0.hasPrefix("call:") }) != nil || Self.findCall(in: text, phrases: phrases) != nil
    }

    private func handle(_ heard: String, _ u: WakeTap.Utterance) async {
        let samples = u.samples, rate = u.rate, started = u.started
        var text = heard
        lastHeard = String(text.suffix(100))
        Self.log.info("wake: heard \(text.count) chars")
        let table = names
        let names = table.keys.filter { !$0.hasPrefix("call:") }, phrases = phrases
        func find(_ s: String) -> (end: String.Index, key: String)? { Self.findWake(in: s, names: names) ?? Self.findCall(in: s, phrases: phrases) }
        var hit = find(text)
        let convo = VoiceConversation.shared

        // It is for an agent, so the engine picked in Settings reads it properly.
        let engine = SpeechEngines.shared.chosen
        if engine != .parakeet, hit != nil || awaiting.map({ $0.until > started }) ?? false || convo.isAttentive(at: started), convo.classify(text, at: started) != .echo {
            do {
                let better = try await VoiceEngine.shared.transcribe(samples, rate: rate, language: SpeechLanguage.picked, by: engine)
                let again = find(better)
                if hit == nil || again != nil { if !better.isEmpty { text = better; hit = again } }
                else if let h = hit, text[h.end...].filter(\.isLetter).count >= 3, let rest = Self.after(name: table[h.key] ?? h.key, in: better) {
                    // It wrote "hey" its own way, but the name is there.
                    text = better; hit = (rest, h.key)
                }
                lastHeard = String(text.suffix(100))
            } catch {
                // Parakeet's reading will do, unless it can't be a reading of that language.
                if let l = SpeechLanguage.picked, SpeechLanguage.parakeet(l) == nil {
                    VoiceEngine.shared.show(problem: "\(engine.name): \(error.localizedDescription)"); return
                }
            }
        }

        // While SquadDive is talking (or just finished): its own echo, "stop", "cancel", or you talking over it.
        let verdict = convo.classify(text, at: started)
        switch verdict {
        case .echo:
            Self.log.info("wake: ignored own voice (echo)")
            return
        case .stop, .cancel:
            let whole = VoiceConversation.ending(text, talking: convo.talking(at: started)), partner = convo.followUp?.agent.flatMap { Crew.shared.agent(named: $0) }
            Speaker.shared.stop(); convo.closeFollowUp(); awaiting = nil
            switch whole {
            case .everything: Crew.shared.busySessions.forEach { $0.cancel() }
            case .work: CommandRouter.working(.one, for: partner ?? Crew.shared.chief).forEach { $0.cancel() }
            case .speech, nil: break
            }
            return
        case .followUp where hit != nil:
            break   // called by name all the same: the request may still be coming
        case .followUp(let agent):
            guard await VoiceID.shared.check(samples, rate: rate) else { Self.log.info("wake: not the owner's voice"); return }
            Speaker.shared.stop(); convo.closeFollowUp()
            NSSound(named: "Tink")?.play()
            // "Maya, stop" is for Maya, whoever was talking.
            submit(text, agent: agent?.isEmpty == false && LiveInstant.stop(in: text) == nil ? agent : nil)
            return
        case .none:
            break
        }

        if let a = awaiting, a.until > started {
            awaiting = nil
            guard await VoiceID.shared.check(samples, rate: rate) else { return }
            submit(text, agent: a.agent)
            return
        }
        guard let hit else { return }
        // Called without a "hey", which is how people talk about somebody too: it has to be a voice that taught this agent, unless
        // the user is in a conversation anyway.
        let by = verdict == .none && hit.key.hasPrefix("call:") ? String(hit.key.dropFirst(5)) : nil
        guard await VoiceID.shared.check(samples, rate: rate, taught: by.flatMap { VoiceID.shared.whoTaught($0).isEmpty ? nil : $0 }) else {
            Self.log.notice("wake: called, but not by a voice that may (\(VoiceID.shared.lastScore ?? 0), needs \(VoiceID.threshold))")
            return
        }
        let agent = table[hit.key]
        Self.log.info("wake: wake phrase for \(hit.key, privacy: .public)")
        NSSound(named: "Tink")?.play()
        Speaker.shared.stop()
        convo.closeFollowUp()
        let command = String(text[hit.end...]).trimmingCharacters(in: Self.punctuation)
        if command.count >= (command.contains(where: VoiceConversation.isUnspaced) ? 2 : 3) {
            submit(command, agent: agent)
        } else {
            awaiting = (agent, Date().addingTimeInterval(8))
            state = .heard("")
        }
    }

    private func submit(_ command: String, agent: String?) {
        state = .heard(command)
        let cmd = command.trimmingCharacters(in: Self.punctuation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if self?.isHeard == true { self?.state = .listening }
        }
        guard !cmd.isEmpty else { return }
        Self.log.info("wake: request → \(agent ?? "chief", privacy: .public)")
        let explicit = agent.flatMap { n in Crew.shared.agents.first { $0.name == n } }
        CommandRouter.handle(cmd, explicitAgent: explicit?.isChief == true ? nil : explicit, viaVoice: true)
    }

    nonisolated static let punctuation = CharacterSet(charactersIn: " ,.!?;:，。！？；：、،؟।")

    // MARK: Matching (pure, tested in --selftest)

    /// Where the request starts when a name is one of the first words ("嘿 Friday，…").
    nonisolated static func after(name: String, in text: String) -> String.Index? {
        guard let r = text.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]),
              text.distance(from: text.startIndex, to: r.lowerBound) <= 12 else { return nil }
        return r.upperBound
    }

    /// Lower-case letters only.
    nonisolated static func norm(_ s: Substring) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.letters.contains($0) }.map(Character.init))
    }

    nonisolated static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[b.count]
    }

    /// A heard word matches a wake name exactly, or within one edit for names of 4+ letters ("maia" → "maya").
    nonisolated static func matches(_ heard: String, _ name: String) -> Bool {
        if heard == name { return true }
        guard name.count >= 4, abs(heard.count - name.count) <= 1 else { return false }
        return distance(heard, name) <= 1
    }

    /// The words of a transcript in lower-case letters, and where each one is.
    nonisolated static func words(in text: String) -> [(Range<String.Index>, String)] {
        var words: [(Range<String.Index>, String)] = []
        var i = text.startIndex
        // Chinese or Japanese can follow a name without a space, so a word also ends at its punctuation and where the script changes.
        func gap(_ c: Character) -> Bool { c.isWhitespace || "，。！？；：、".contains(c) }
        while i < text.endIndex {
            while i < text.endIndex, gap(text[i]) { i = text.index(after: i) }
            let s = i
            while i < text.endIndex, !gap(text[i]), i == s || VoiceConversation.isUnspaced(text[i]) == VoiceConversation.isUnspaced(text[s]) { i = text.index(after: i) }
            if s < i { let w = norm(text[s..<i]); if !w.isEmpty { words.append((s..<i, w)) } }
        }
        return words
    }

    /// Finds the words somebody chose at the start of a transcript, after no more than an "um" or an "okay".
    nonisolated static func findCall(in text: String, phrases: [(words: [String], key: String)]) -> (end: String.Index, key: String)? {
        let said = words(in: text), fillers: Set<String> = ["um", "uh", "ah", "oh", "so", "ok", "okay", "and", "well"]
        // What follows a name in a sentence about somebody ("Nova is late", "Friday works for me") unless there is a pause.
        let about: Set<String> = ["is", "isnt", "was", "wasnt", "has", "had", "and", "or", "works", "said", "says", "would", "will", "wont", "might", "s",
                                  "morning", "afternoon", "evening", "night", "at", "the", "sounds", "seems", "looks", "then", "to", "through", "before", "after", "by", "it", "if"]
        for start in said.indices.prefix(2) {
            if start == 1, !fillers.contains(said[0].1) { break }
            // The longest one that fits: "Nova two" before "Nova".
            for p in phrases.sorted(by: { $0.words.count > $1.words.count }) {
                let end = start + p.words.count
                guard end <= said.count, zip(said[start..<end], p.words).allSatisfy({ matches($0.0.1, $0.1) }) else { continue }
                let stop = said[end - 1].0.upperBound, paused = text[..<stop].last.map { ",.!?，。！？、:;—".contains($0) } ?? false
                if end < said.count, !paused, about.contains(said[end].1) { continue }
                return (stop, p.key)
            }
        }
        return nil
    }

    /// Finds "hey/hi/ok/okay <name>" (punctuation ignored) in a transcript; returns where the request starts.
    nonisolated static func findWake(in text: String, names: [String]) -> (end: String.Index, key: String)? {
        let words = words(in: text)
        let leads: Set<String> = ["hey", "hi", "hello", "ok", "okay", "hay", "heyy", "yo"]
        // "Okay, Friday works for me" is about the day, so a name like that takes a clear "hey" and no guessing.
        let days: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"], calling: Set<String> = ["hey", "heyy", "hay", "hi", "hello"]
        var best: (String.Index, String)?
        for k in words.indices where leads.contains(words[k].1) && k + 1 < words.count {
            let one = words[k + 1].1
            // A name of two words, before a name that is only the first of them.
            if k + 2 < words.count, names.contains(one + words[k + 2].1) { best = (words[k + 2].0.upperBound, one + words[k + 2].1); continue }
            for key in names {
                if days.contains(key) {
                    if one == key, calling.contains(words[k].1) { best = (words[k + 1].0.upperBound, key); break }
                    continue
                }
                if matches(one, key) { best = (words[k + 1].0.upperBound, key); break }
                // Speech recognition often writes a compound name as two words.
                if k + 2 < words.count, matches(one + words[k + 2].1, key) { best = (words[k + 2].0.upperBound, key); break }
            }
        }
        // "SquadDive, …" said on its own at the very start also counts for the chief.
        let chief = Brand.appName.lowercased()
        if best == nil, names.contains(chief), words.count >= 3 {
            if matches(words[0].1, chief) {
                best = (words[0].0.upperBound, chief)
            } else if words.count >= 4, matches(words[0].1 + words[1].1, chief) {
                best = (words[1].0.upperBound, chief)
            }
        }
        return best.map { (end: $0.0, key: $0.1) }
    }
}

/// Realtime side of the wake word: energy-based voice-activity detection that cuts the mic stream into utterances.
/// Runs on the audio thread; hands finished utterances to `onUtterance`.
final class WakeTap: @unchecked Sendable {
    static let shared = WakeTap()
    private let lock = NSLock()
    private var rate: Double = 48_000
    private var preroll: [Float] = []
    private var current: [Float] = []
    private var inSpeech = false
    private var loudRun = 0
    private var quiet: Double = 0
    private var noise: Float = 0.004
    private var _last = Date.distantPast
    private var _enabled = false
    private var started = Date.distantPast
    /// Pieces of this utterance have been handed over already.
    private var continuing = false
    private var peak: Float = 0
    private var utterances = 0
    private var watch = MicrophoneWatch()
    private var _level = 0.0
    /// How loud it is now, 0…1.
    var level: Double { lock.lock(); defer { lock.unlock() }; return _level }
    /// What has been said of the utterance that isn't over yet.
    func soFar() -> (samples: [Float], rate: Double)? { lock.lock(); defer { lock.unlock() }; return inSpeech ? (current, rate) : nil }
    /// Whether the microphone delivers any sound. One that does may go silent for minutes in a quiet room.
    var microphone: MicrophoneWatch.Reading { lock.lock(); defer { lock.unlock() }; return watch.reading(patience: 12, gap: 300) }
    func rewatch() { lock.lock(); watch.restart(); lock.unlock() }
    /// (peak level, noise floor, utterances) since the last call — for diagnostics.
    func stats() -> (peak: Float, noise: Float, utterances: Int) {
        lock.lock(); defer { peak = 0; utterances = 0; lock.unlock() }
        return (peak, noise, utterances)
    }
    var onUtterance: ((Utterance) -> Void)?

    /// Something somebody said, or a piece of it: speech without a pause arrives in pieces, so whoever is called in it is
    /// noticed on the way.
    struct Utterance {
        var samples: [Float]
        let rate: Double
        /// When they started talking.
        let started: Date
        /// They are still talking, and the next piece is on its way.
        var goesOn = false
        /// It isn't the first piece.
        var continues = false

        var seconds: TimeInterval { Double(samples.count) / rate }
        func joined(_ next: Utterance) -> Utterance {
            Utterance(samples: samples + next.samples, rate: rate, started: started, goesOn: next.goesOn, continues: continues)
        }
    }
    static let piece: TimeInterval = 12

    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _enabled }
        set { lock.lock(); _enabled = newValue; lock.unlock() }
    }
    var lastAudio: Date { lock.lock(); defer { lock.unlock() }; return _last }

    func configure(rate r: Double) { lock.lock(); rate = r; lock.unlock(); reset() }
    func reset() { lock.lock(); preroll = []; current = []; inSpeech = false; continuing = false; loudRun = 0; quiet = 0; lock.unlock() }

    static let tapBlock: AVAudioNodeTapBlock = shared.block
    /// Hands what an engine's microphone delivers to this tap.
    var block: AVAudioNodeTapBlock { { [self] buf, _ in process(buf) } }

    func process(_ buf: AVAudioPCMBuffer) {
        guard let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength)
        let frame = Array(UnsafeBufferPointer(start: ch, count: n))
        var sum: Float = 0
        for v in frame { sum += v * v }
        let rms = (sum / Float(max(n, 1))).squareRoot()
        var emit: Utterance?
        lock.lock()
        _last = Date()
        watch.heard(rms: rms)
        _level = _level * 0.55 + min(1, Double(rms) * 14) * 0.45
        guard _enabled else { lock.unlock(); return }
        peak = max(peak, rms)
        let dur = Double(n) / rate
        let threshold = max(noise * 3.2, 0.006)
        if !inSpeech {
            // Track the room's noise floor while nobody is talking.
            noise = noise * 0.97 + min(rms, 0.05) * 0.03
            preroll.append(contentsOf: frame)
            let keep = Int(rate * 0.45)
            if preroll.count > keep { preroll.removeFirst(preroll.count - keep) }
            loudRun = rms > threshold ? loudRun + 1 : 0
            if loudRun >= 2 { inSpeech = true; current = preroll; quiet = 0; started = Date().addingTimeInterval(-Double(preroll.count) / rate) }
        } else {
            current.append(contentsOf: frame)
            quiet = rms < threshold * 0.75 ? quiet + dur : 0
            let length = Double(current.count) / rate
            if quiet >= 0.8 {
                if length >= 0.45 || continuing { emit = Utterance(samples: current, rate: rate, started: started, continues: continuing); utterances += 1 }
                current = []; preroll = []; inSpeech = false; continuing = false; loudRun = 0; quiet = 0
            } else if length >= Self.piece {
                emit = Utterance(samples: current, rate: rate, started: started, goesOn: true, continues: continuing)
                current = []; continuing = true
            }
        }
        lock.unlock()
        if let emit { onUtterance?(emit) }
    }
}
