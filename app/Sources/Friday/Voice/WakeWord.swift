import AVFoundation
import AppKit
import Speech

/// Hands-free voice: listens on-device for "Hey Friday" (or "Hey <agent name>"), then takes the command that follows
/// until you pause, and runs it like a push-to-talk command. Recognition stays on the Mac (on-device Apple speech).
@MainActor
final class WakeWord: ObservableObject {
    static let shared = WakeWord()

    enum State: Equatable { case off, listening, heard(String), unavailable(String) }
    @Published private(set) var state: State = .off

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var restartTimer: Timer?
    private var pauseTimer: Timer?
    /// Set once a wake phrase is heard: the transcript up to and including it.
    private var wakeEnd: String.Index?
    private var wakeAgent: String?
    private var lastText = ""
    private var paused = false

    var isHeard: Bool { if case .heard = state { return true }; return false }

    var enabled: Bool { UserDefaults.standard.object(forKey: "wakeWord") as? Bool ?? false }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "wakeWord")
        on ? start() : stop()
    }

    /// Wake names: "friday" plus every crew agent's name and aliases.
    private var names: [String: String] {
        var out: [String: String] = ["friday": Crew.shared.agents.first(where: \.isChief)?.name ?? "Friday"]
        for a in Crew.shared.agents where !a.id.hasPrefix("plugin-") {
            out[a.name.lowercased()] = a.name
            for al in a.aliases { out[al.lowercased()] = a.name }
        }
        return out
    }

    func start() {
        guard enabled, state == .off || { if case .unavailable = state { return true }; return false }() else { return }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { s in Task { @MainActor in s == .authorized ? self.start() : (self.state = .unavailable("Speech recognition was declined")) } }
            return
        case .denied, .restricted:
            state = .unavailable("Allow Speech Recognition for Friday in System Settings › Privacy & Security.")
            return
        default: break
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { ok in Task { @MainActor in ok ? self.start() : (self.state = .unavailable("Microphone access was declined")) } }
            return
        }
        let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let r, r.isAvailable else { state = .unavailable("Speech recognition isn't available"); return }
        recognizer = r
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { state = .unavailable("No microphone found"); return }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in
            self?.request?.append(buf)
        }
        engine.prepare()
        do { try engine.start() } catch { state = .unavailable("Couldn't open the microphone: \(error.localizedDescription)"); return }
        state = .listening
        beginTask()
        // Recognition tasks are meant to be short: start a fresh one every 50 s.
        restartTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: true) { [weak self] _ in
            Task { @MainActor in if let self, self.wakeEnd == nil { self.beginTask() } }
        }
    }

    func stop() {
        restartTimer?.invalidate(); restartTimer = nil
        pauseTimer?.invalidate(); pauseTimer = nil
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        wakeEnd = nil
        state = .off
    }

    /// Push-to-talk takes the mic over while it records.
    func pause() { guard state != .off, !paused else { return }; paused = true; task?.cancel(); request = nil }
    func resume() { guard paused else { return }; paused = false; if state != .off { beginTask() } }

    private func beginTask() {
        task?.cancel()
        request?.endAudio()
        guard let recognizer, !paused else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.taskHint = .search
        req.contextualStrings = names.keys.map { "hey \($0)" }
        request = req
        wakeEnd = nil; wakeAgent = nil; lastText = ""
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard let self else { return }
                if let text { self.handle(text) }
                if (final || error != nil), self.request === req, self.wakeEnd == nil { self.beginTask() }
            }
        }
    }

    private func handle(_ text: String) {
        lastText = text
        if wakeEnd == nil {
            let lower = text.lowercased()
            // Look for "hey <name>" / "ok <name>" near the end of what was said.
            for (key, agent) in names {
                for lead in ["hey ", "hi ", "ok ", "okay "] {
                    if let r = lower.range(of: lead + key, options: .backwards) {
                        wakeEnd = text.index(text.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
                        wakeAgent = agent
                        state = .heard("")
                        NSSound(named: "Tink")?.play()
                        Speaker.shared.stop()
                        break
                    }
                }
                if wakeEnd != nil { break }
            }
            guard wakeEnd != nil else { return }
        }
        guard let end = wakeEnd, end <= text.endIndex else { return }
        let command = String(text[end...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        state = .heard(command)
        // Submit after a pause: 1.4 s once something was said, 6 s if nothing follows the wake phrase.
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: command.isEmpty ? 6 : 1.4, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.submit() }
        }
    }

    private func submit() {
        let command: String
        if let end = wakeEnd, end <= lastText.endIndex {
            command = String(lastText[end...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        } else { command = "" }
        let agent = wakeAgent
        pauseTimer?.invalidate(); pauseTimer = nil
        wakeEnd = nil
        state = .listening
        beginTask()
        guard !command.isEmpty else { return }
        let explicit = agent.flatMap { n in Crew.shared.agents.first { $0.name == n } }
        CommandRouter.handle(command, explicitAgent: explicit?.isChief == true ? nil : explicit, viaVoice: true)
    }
}
