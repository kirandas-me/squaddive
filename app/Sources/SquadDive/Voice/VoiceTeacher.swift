import AVFoundation
import AppKit

/// The three lines somebody says to teach an agent their voice, and what counts as having said them.
enum VoiceLesson {
    static func lines(_ call: String) -> [String] { [call, "\(call), what’s on my screen?", "\(call), remind me at five"] }

    private static func same(_ a: String, _ b: String) -> Bool { WakeWord.matches(a, b) }

    /// How many words of a line have been said, given what was understood so far.
    static func follow(_ text: String, line: Int, call: String) -> Int {
        let said = WakeWord.words(in: text).map(\.1), name = WakeWord.words(in: call).count, rest = tail(line, call)
        let reached = rest.indices.last { i in said.contains { same($0, rest[i]) } }
        return reached.map { name + $0 + 1 } ?? min(said.count, name)
    }

    private static func tail(_ line: Int, _ call: String) -> [String] {
        Array(WakeWord.words(in: lines(call)[line]).map(\.1).dropFirst(WakeWord.words(in: call).count))
    }

    /// Whether this was the line, and what was understood for the words that call the agent. A made-up name is written in all sorts of
    /// ways, so everything before the rest of the line counts as the name.
    static func hear(_ text: String, line: Int, call: String) -> (ok: Bool, name: String) {
        let said = WakeWord.words(in: text).map(\.1), name = WakeWord.words(in: call).map(\.1), rest = tail(line, call)
        guard !said.isEmpty else { return (false, "") }
        if rest.isEmpty { return (said.count <= name.count + 2, said.joined(separator: " ")) }
        guard let start = said.firstIndex(where: { same($0, rest[0]) }) ?? said.firstIndex(where: { w in rest.contains { same(w, $0) } }) else { return (false, "") }
        let kept = rest.filter { w in said[start...].contains { same($0, w) } }.count
        let before = said[..<start]
        return (!before.isEmpty && before.count <= name.count + 2 && kept * 2 >= rest.count, before.joined(separator: " "))
    }

    /// The spellings worth listening for besides the words themselves.
    static func spellings(_ heard: [String], call: String) -> [String] {
        let name = WakeWord.words(in: call).map(\.1), wrote = heard.filter { !$0.isEmpty }
        func isName(_ s: String) -> Bool { let w = s.split(separator: " ").map(String.init); return w.count == name.count && zip(w, name).allSatisfy(same) }
        let counts = Dictionary(grouping: wrote.filter { !isName($0) }, by: { $0 }).mapValues(\.count), known = wrote.contains(where: isName)
        let everyday: Set<String> = ["the", "and", "you", "yes", "what", "now", "not", "but", "all", "are", "this", "that", "okay", "well", "her", "his"]
        // When it was understood right at least once, a single slip is just that.
        return counts.filter { $0.key.filter(\.isLetter).count >= 3 && !everyday.contains($0.key) && ($0.value > 1 || !known) }.map(\.key).sorted()
    }
}

/// Listens while somebody says the three lines, and gives the agent what it learned. The recordings stay in memory.
@MainActor
final class VoiceTeacher: ObservableObject {
    /// 0, 1, 2, and 3 when it has heard them all.
    @Published private(set) var line = 0
    /// How many words of this line have been said.
    @Published private(set) var said = 0
    @Published private(set) var level = 0.0
    @Published private(set) var listening = false
    /// What went wrong, in words for the user.
    @Published private(set) var problem: String?
    private(set) var call = ""

    private let tap = WakeTap()
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var ticker: Timer?
    private var recordings: [(samples: [Float], rate: Double)] = []
    private var heard: [String] = []
    private var reading = false, judging = false
    private var tick = 0
    private var micWasOpen = false

    var words: [String] { line < 3 && !call.isEmpty ? VoiceLesson.lines(call)[line].split(separator: " ").map(String.init) : [] }
    /// 0…3, for the ring.
    var progress: Double { line >= 3 ? 3 : Double(line) + (words.isEmpty ? 0 : 0.94 * Double(min(said, words.count)) / Double(words.count)) }
    var isDone: Bool { line >= 3 }

    func start(call: String) {
        self.call = call
        line = 0; said = 0; problem = nil; recordings = []; heard = []
        if let f = Self.feed { play(f); return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in Task { @MainActor in ok ? self.open() : self.fail(Self.off) } }
        case .denied, .restricted: fail(Self.off)
        default: open()
        }
    }
    static let off = "The microphone is off for \(Brand.appName) in System Settings."

    /// Test hook: SQUADDIVE_LESSON_FEED is a folder with 0.aiff, 1.aiff and 2.aiff to hear instead of the microphone, which stays closed.
    static let feed = ProcessInfo.processInfo.environment["SQUADDIVE_LESSON_FEED"].map { URL(fileURLWithPath: $0) }
    private func play(_ folder: URL) {
        Task {
            for n in 0..<3 {
                guard let f = try? AVAudioFile(forReading: folder.appendingPathComponent("\(n).aiff")), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                      (try? f.read(into: b)) != nil, let c = b.floatChannelData?[0] else { fail("No recording \(n)"); return }
                for i in 0...words.count { said = i; level = 0.6; try? await Task.sleep(for: .milliseconds(220)) }
                level = 0; heard(Array(UnsafeBufferPointer(start: c, count: Int(b.frameLength))), rate: f.processingFormat.sampleRate)
                for _ in 0..<100 where line == n { try? await Task.sleep(for: .milliseconds(100)) }
                guard line == n + 1 else { return }
            }
        }
    }

    private func fail(_ why: String) { problem = why; stop() }

    private func open() {
        VoiceEngine.shared.preload()
        Task { _ = await VoiceID.shared.load() }
        Speaker.shared.stop()
        if LiveMode.shared.isOn { LiveMode.shared.stop() }   // one listener at a time
        WakeWord.shared.pause(); micWasOpen = true
        tap.onUtterance = { u in Task { @MainActor [weak self] in self?.heard(u.samples, rate: u.rate) } }
        engine = AVAudioEngine()   // the last one may have been made before the microphone was plugged in
        guard openMicrophone() else { return }
        listening = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in Task { @MainActor in self?.beat() } }
    }

    private func openMicrophone() -> Bool {
        let input = engine.inputNode
        guard let format = VoiceEngine.tapFormat(input) else { fail("No microphone found. Connect one, or choose it in System Settings."); return false }
        tap.configure(rate: format.sampleRate)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap.block)
        engine.prepare()
        do { try engine.start() } catch { fail("Couldn’t open the microphone: \(error.localizedDescription)"); return false }
        tap.enabled = true
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.listening else { return }
                self.closeMicrophone(); self.engine = AVAudioEngine(); _ = self.openMicrophone()
            }
        }
        return true
    }

    private func closeMicrophone() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        tap.enabled = false; tap.reset()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func stop() {
        ticker?.invalidate(); ticker = nil
        if listening { closeMicrophone() }
        listening = false; level = 0
        if micWasOpen { micWasOpen = false; WakeWord.shared.resume() }
    }

    /// The words light up as they are understood, or at the pace of the voice while the speech model is still on its way.
    private func beat() {
        tick += 1
        level = tap.level
        guard !judging, let now = tap.soFar() else { return }
        if VoiceEngine.shared.modelsReady {
            guard tick % 4 == 0, !reading else { return }
            reading = true
            let at = line
            Task {
                let text = (try? await VoiceEngine.shared.transcribe(now.samples, rate: now.rate, language: "en", by: .parakeet)) ?? ""
                reading = false
                if at == line, !judging { said = max(said, min(words.count, VoiceLesson.follow(text, line: line, call: call))) }
            }
        } else { said = max(said, min(words.count, Int((Double(now.samples.count) / now.rate - 0.45) / 0.3) + 1)) }
    }

    func heard(_ samples: [Float], rate: Double) {
        guard line < 3, !judging else { return }
        judging = true
        Task {
            defer { judging = false }
            var ok = true, name = ""
            if VoiceEngine.shared.modelsReady {
                let text = (try? await VoiceEngine.shared.transcribe(samples, rate: rate, language: "en", by: .parakeet)) ?? ""
                (ok, name) = VoiceLesson.hear(text, line: line, call: call)
            } else { ok = Double(samples.count) / rate >= (line == 0 ? 0.7 : 1.3) }
            guard ok else { said = 0; problem = "Didn’t catch that. Say it once more."; return }
            problem = nil
            recordings.append((samples, rate)); heard.append(name)
            said = words.count
            try? await Task.sleep(for: .milliseconds(420))
            line += 1; said = 0
            if line == 3 { stop() }
        }
    }

    /// Gives the agent what it learned. This can wait for the voice model, so it runs on after the lesson has closed.
    /// `person` is somebody else than the user, by name.
    func give(to agent: String, person: String? = nil) {
        guard isDone, !recordings.isEmpty else { return }
        let r = recordings, c = VoiceID.Call(phrase: call, heard: VoiceLesson.spellings(heard, call: call))
        recordings = []
        Task {
            if await VoiceID.shared.learn(r, agent: agent, call: c, person: person.map { $0.lowercased() }, name: person ?? "") { return }
            VoiceEngine.shared.show(problem: Self.unsaved(person, why: VoiceID.shared.status))
        }
    }

    static func unsaved(_ person: String?, why: String) -> String {
        "\(person.map { $0.isEmpty ? "The" : $0 + "’s" } ?? "Your") voice wasn’t saved. \(why.isEmpty ? "The recordings were too short." : why) Teach it again from the agent’s details."
    }

    /// For pictures of the lesson.
    func pose(line: Int, said: Int, call: String, level: Double = 0.7) { self.call = call; self.line = line; self.said = said; self.level = level }
}
