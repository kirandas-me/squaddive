import AVFoundation
import AppKit
import CoreAudio
import FluidAudio

/// Thread-safe sample store written from the audio thread.
final class CaptureBuffer: @unchecked Sendable {
    private var samples: [Float] = []
    private var peak: Float = 0
    private var watch = MicrophoneWatch()
    private let lock = NSLock()
    func reset() { lock.lock(); samples.removeAll(keepingCapacity: true); peak = 0; watch.restart(); lock.unlock() }
    func append(_ s: UnsafeBufferPointer<Float>, rms: Float) {
        lock.lock(); samples.append(contentsOf: s); peak = max(peak, rms); watch.heard(rms: rms); lock.unlock()
    }
    /// Another microphone took over: it gets its own time to start.
    func rewatch() { lock.lock(); watch.restart(); lock.unlock() }
    func microphone(patience: TimeInterval, gap: TimeInterval) -> MicrophoneWatch.Reading {
        lock.lock(); defer { lock.unlock() }; return watch.reading(patience: patience, gap: gap)
    }
    func take() -> (samples: [Float], peak: Float) { lock.lock(); defer { samples = []; lock.unlock() }; return (samples, peak) }
}

/// Push-to-talk speech input: mic capture → text, by the engine picked in Settings (see `HearingEngine`). Parakeet is always
/// loaded: it is the default, spots the wake phrase, and steps in when another engine fails.
@MainActor
final class VoiceEngine: ObservableObject {
    static let shared = VoiceEngine()

    enum State: Equatable { case idle, listening, transcribing, failed(String) }

    @Published var state: State = .idle
    @Published var level: Double = 0                       // smoothed 0…1 input level
    @Published var levels: [Double] = Array(repeating: 0, count: 40)
    @Published var modelsReady = false
    @Published var lastTranscript = ""
    @Published var deviceName = ""
    /// Why nothing is being heard while the key is held.
    @Published private(set) var problem: String?

    var onTranscript: ((String) -> Void)?

    private var engine = AVAudioEngine()
    /// The default input `engine` was made for: an engine doesn't follow it to another device.
    private var engineInput: AudioDeviceID?
    private var configObserver: NSObjectProtocol?
    private var watchTimer: Timer?
    /// What was said before the microphone changed mid-sentence, at 16 kHz.
    private var earlier: [Float] = []
    private var switches = 0
    private let buffer = CaptureBuffer()
    private var sampleRate: Double = 48_000
    private var asr: AsrManager?
    private var loadTask: Task<Void, Never>?
    private(set) var loadProblem: String?
    /// How far the first download is.
    private(set) var loadProgress: Double?
    static var downloaded: Bool { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3) }
    private var startedAt = Date()
    /// Bumped by `cancel`, so words still being transcribed are thrown away.
    private var turn = 0
    /// Somebody still wants to talk. macOS may ask for the microphone first, and by its answer the key can be up again.
    private var wanted = false
    /// Who the words are for, when talking was started from an agent.
    private(set) var partner: AgentProfile?

    var isActive: Bool { state == .listening || state == .transcribing }

    // MARK: Models

    /// Loads (first run: downloads ~0.5 GB once) the speech model in the background so the first command is instant.
    func preload() {
        guard loadTask == nil else { return }
        loadProblem = nil
        SpeechEngines.shared.warm()
        loadTask = Task { [weak self] in
            do {
                let models = try await AsrModels.downloadAndLoad(version: .v3, progressHandler: SpeechEngines.steps { p in
                    self?.loadProgress = p; SpeechEngines.shared.refresh()
                })
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                self?.asr = manager
                self?.modelsReady = true
            } catch {
                self?.loadProblem = error.localizedDescription
                self?.state = .failed("Speech model failed to load: \(error.localizedDescription)")
                self?.loadTask = nil   // the next phrase, or Settings, tries again
            }
            SpeechEngines.shared.refresh()
        }
    }

    // MARK: Capture

    func toggle(to agent: AgentProfile? = nil) { state == .listening ? stop(submit: true) : start(to: agent) }

    private init() { _ = AVCaptureDeviceAuth.atLaunch }

    /// Live mode hears everything already, so while it is on nothing else listens.
    func start(to agent: AgentProfile? = nil) {
        guard state != .listening, state != .transcribing, !LiveMode.shared.isOn else { return }
        wanted = true; partner = agent
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                Task { @MainActor in
                    guard ok else { self.fail("Microphone access was declined."); return }
                    if self.wanted { self.start(to: agent) }
                }
            }
            return
        case .denied, .restricted:
            fail("Microphone is off for SquadDive — System Settings › Privacy & Security › Microphone.")
            return
        default: break
        }
        Speaker.shared.stop()
        preload()
        earlier = []; switches = 0; problem = nil
        buffer.reset()
        WakeWord.shared.pause()
        do { try openMicrophone() } catch { WakeWord.shared.resume(); fail(error.localizedDescription); return }
        startedAt = Date()
        state = .listening
        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            Task { @MainActor in VoiceEngine.shared.checkMicrophone() }
        }
    }

    private func openMicrophone() throws {
        func problem(_ s: String) -> NSError { NSError(domain: "SquadDive", code: 11, userInfo: [NSLocalizedDescriptionKey: s]) }
        let def = Self.defaultInputDevice()
        if engineInput != def { engine = AVAudioEngine(); engineInput = def }
        preferBuiltInMicIfBluetooth()
        // The same microphone, but an engine from before it was unplugged or switched: a new one hears it.
        if Self.tapFormat(engine.inputNode) == nil { engine = AVAudioEngine(); preferBuiltInMicIfBluetooth() }
        let input = engine.inputNode
        guard let fmt = Self.tapFormat(input) else { throw problem("No microphone found — connect or select one in System Settings › Sound › Input.") }
        sampleRate = fmt.sampleRate
        deviceName = Self.inputName(of: engine) ?? "Microphone"
        input.removeTap(onBus: 0)
        let buf = buffer
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] pcm, _ in
            guard let ch = pcm.floatChannelData?[0] else { return }
            let n = Int(pcm.frameLength)
            let ptr = UnsafeBufferPointer(start: ch, count: n)
            var sum: Float = 0
            for v in ptr { sum += v * v }
            let rms = (sum / Float(max(n, 1))).squareRoot()
            buf.append(ptr, rms: rms)
            let lvl = min(1, Double(rms) * 14)
            DispatchQueue.main.async { self?.push(level: lvl) }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw problem("Couldn't start \(deviceName): \(error.localizedDescription)")
        }
        // Headphones plugged in or a headset gone while the key is held: macOS stops the engine.
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            Task { @MainActor in if !VoiceEngine.shared.engine.isRunning { VoiceEngine.shared.reopenMicrophone() } }
        }
    }

    /// Closes whatever is showing: stops listening, drops words still being transcribed, clears an error. Nothing is sent.
    func cancel() {
        turn += 1; wanted = false; partner = nil
        if state == .listening { stop(submit: false) }
        state = .idle
    }

    private func closeMicrophone() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        watchTimer?.invalidate(); watchTimer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        WakeWord.shared.resume()
    }

    /// Carries on with the microphone that is there now, keeping what was already said.
    private func reopenMicrophone() {
        guard state == .listening, switches < 5 else { return }
        switches += 1
        let said = buffer.take().samples
        if !said.isEmpty { earlier += (try? AudioConverter(sampleRate: 16_000).resample(said, from: sampleRate)) ?? [] }
        engine.inputNode.removeTap(onBus: 0)
        engineInput = nil
        buffer.rewatch()
        do { try openMicrophone() } catch { closeMicrophone(); fail(error.localizedDescription, clearAfter: 8) }
    }

    private func checkMicrophone() {
        guard state == .listening else { return }
        let r = buffer.microphone(patience: Self.patience, gap: 6)
        let p = MicrophoneWatch.problem(r, device: deviceName) ?? (r == .waiting ? problem : nil)
        if p != problem { problem = p }
        if r == .nothing, switches == 0 { reopenMicrophone() }
    }
    /// How long a microphone may take to deliver its first sound. Bluetooth ones need about a second.
    private static let patience: TimeInterval = 1.5

    func stop(submit: Bool) {
        wanted = false
        guard state == .listening else { return }
        closeMicrophone()
        let duration = Date().timeIntervalSince(startedAt)
        var (samples, peak) = buffer.take()
        level = 0
        levels = Array(repeating: 0, count: levels.count)
        problem = nil
        guard submit, duration >= 0.35 else { state = .idle; return }
        if samples.isEmpty, earlier.isEmpty {
            fail(duration < Self.patience ? "\(deviceName) was still starting. Hold the key a little longer."
                 : MicrophoneWatch.problem(.nothing, device: deviceName)!, clearAfter: 8)
            return
        }
        guard peak > 0.004 else {
            if peak <= MicrophoneWatch.zero { fail(MicrophoneWatch.problem(.silence, device: deviceName)!, clearAfter: 8) }
            else { fail("Didn't hear anything — check the input device (\(deviceName)).", clearAfter: 2.5) }
            return
        }
        var rate = sampleRate
        if !earlier.isEmpty, let rest = samples.isEmpty ? [] : try? AudioConverter(sampleRate: 16_000).resample(samples, from: rate) {
            samples = earlier + rest; rate = 16_000
        }
        state = .transcribing
        let mine = turn
        Task { [samples, rate] in
            do {
                let text = try await self.transcribe(samples, rate: rate, language: SpeechLanguage.picked)
                guard mine == self.turn else { return }
                self.lastTranscript = text
                if text.isEmpty { self.fail("Didn't catch that.", clearAfter: 2.5); return }
                self.state = .idle
                self.onTranscript?(text)
            } catch {
                guard mine == self.turn else { return }
                self.fail("Transcription failed: \(error.localizedDescription)")
            }
        }
    }

    /// Turns a phrase into text with `engine`, or the one picked in Settings. When that one fails, Parakeet reads the phrase, unless
    /// it is known to be in a language Parakeet can't write. `language` (a code like "fr") settles the alphabet; without one the
    /// engine decides by itself.
    func transcribe(_ samples: [Float], rate: Double, language: String?, by engine: HearingEngine? = nil) async throws -> String {
        let mono16k = rate == 16_000 ? samples : try AudioConverter(sampleRate: 16_000).resample(samples, from: rate)
        let e = engine ?? SpeechEngines.shared.chosen
        if e != .parakeet {
            // Nothing was said, so there is nothing to read (or to send).
            guard mono16k.contains(where: { abs($0) > 0.003 }) else { return "" }
            do {
                let text = try await SpeechEngines.shared.read(mono16k, with: e, language: language)
                SpeechEngines.shared.fell(back: nil)
                // Apple's recogniser hears a "No" in knocks and rustling. Parakeet doesn't, so a word or two needs its agreement.
                if e == .apple, text.split(separator: " ").count <= 2, SpeechLanguage.parakeet(language ?? SpeechLanguage.expected) != nil,
                   let second = try? await parakeet(mono16k, language: language), second.isEmpty { return "" }
                return text
            } catch {
                if error is CancellationError { throw error }
                SpeechEngines.log.error("hear: \(e.rawValue, privacy: .public) \(error.localizedDescription, privacy: .public)")
                SpeechEngines.shared.fell(back: error.localizedDescription)
                if engine != nil || (language != nil && SpeechLanguage.parakeet(language) == nil) { throw error }
            }
        }
        return try await parakeet(mono16k, language: language)
    }

    private func parakeet(_ mono16k: [Float], language: String?) async throws -> String {
        if asr == nil { preload(); await loadTask?.value }
        guard let asr else { throw NSError(domain: "SquadDive", code: 10, userInfo: [NSLocalizedDescriptionKey: "speech model unavailable"]) }
        var st = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(mono16k, decoderState: &st, language: SpeechLanguage.parakeet(language))
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Debug/test path: transcribe an audio file (any format AVAudioFile reads).
    func transcribeFile(_ url: URL, language: String?, by engine: HearingEngine? = nil) async throws -> (text: String, ms: Int) {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        guard let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else { return ("", 0) }
        try file.read(into: pcm)
        let n = Int(pcm.frameLength)
        let samples = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: n))
        let t0 = Date()
        let text = try await transcribe(samples, rate: fmt.sampleRate, language: language, by: engine)
        return (text, Int(Date().timeIntervalSince(t0) * 1000))
    }

    private func push(level l: Double) {
        guard state == .listening else { return }
        level = level * 0.55 + l * 0.45
        levels.removeFirst()
        levels.append(level)
    }

    private func fail(_ msg: String, clearAfter: TimeInterval? = nil) {
        state = .failed(msg)
        if let clearAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) { [weak self] in
                if self?.state == .failed(msg) { self?.state = .idle }
            }
        }
    }

    /// Shows a microphone problem the wake word ran into, unless you're talking.
    func show(problem: String) { if !isActive { fail(problem, clearAfter: 8) } }

    // MARK: Device choice

    /// Opening a Bluetooth headset's mic drops its audio to call quality, so prefer a built-in mic when one exists.
    private func preferBuiltInMicIfBluetooth() {
        guard let def = Self.defaultInputDevice() else { return }
        let t = Self.transport(def)
        guard t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE else { return }
        guard var builtIn = Self.allDevices().first(where: { Self.transport($0) == kAudioDeviceTransportTypeBuiltIn && Self.hasInput($0) }),
              let unit = engine.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &builtIn, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr && id != 0 ? id : nil
    }

    /// True when the default input device exists and actually has input channels. AVAudioEngine raises an
    /// Objective-C exception (which crashes the app) if a tap is installed with no usable microphone.
    static func hasUsableInput() -> Bool {
        guard let id = defaultInputDevice() else { return false }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    /// A tap format that matches the live hardware, or nil when there's no usable microphone.
    static func tapFormat(_ input: AVAudioInputNode) -> AVAudioFormat? {
        guard hasUsableInput() else { return nil }
        let hw = input.inputFormat(forBus: 0), out = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0, out.sampleRate > 0, out.channelCount > 0 else { return nil }
        return out.sampleRate == hw.sampleRate ? out : nil
    }

    /// For the checks: something that only plays, and an engine tied to it.
    static func deviceWithoutInput() -> AudioDeviceID? {
        allDevices().first { id in
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size == 0
        }
    }
    static func bind(_ engine: AVAudioEngine, to device: AudioDeviceID) {
        var id = device
        guard let unit = engine.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    static func defaultInputName() -> String? { defaultInputDevice().flatMap(name) }

    /// The microphone an engine really listens to, which isn't always the default one.
    private static func inputName(of engine: AVAudioEngine) -> String? {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard let unit = engine.inputNode.audioUnit,
              AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size) == noErr, id != 0 else { return defaultInputName() }
        return name(id) ?? defaultInputName()
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var name: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name?.takeRetainedValue() else { return nil }
        return n as String
    }

    private static func allDevices() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        var t: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &t)
        return t
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }
}
