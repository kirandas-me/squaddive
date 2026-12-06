import AVFoundation

/// Spoken replies with the best installed system voice (Premium > Enhanced > default). Runs fully on-device.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()
    @Published var speaking = false

    override init() {
        super.init()
        synth.delegate = self
    }

    lazy var voice: AVSpeechSynthesisVoice? = {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            var r = 0
            switch v.quality { case .premium: r += 300; case .enhanced: r += 200; default: r += 0 }
            if v.language == "en-US" { r += 20 } else if v.language == "en-GB" { r += 15 }
            if ["Zoe", "Ava", "Evan", "Nathan", "Serena", "Jamie"].contains(where: { v.name.contains($0) }) { r += 10 }
            if v.voiceTraits.contains(.isNoveltyVoice) { r -= 1000 }
            return r
        }
        return en.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    func say(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        stop()
        let u = AVSpeechUtterance(string: String(t.prefix(400)))
        u.voice = voice
        u.rate = 0.53
        u.pitchMultiplier = 1.0
        u.preUtteranceDelay = 0.05
        synth.speak(u)
    }

    func stop() { if synth.isSpeaking { synth.stopSpeaking(at: .immediate) } }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { Task { @MainActor in self.speaking = true } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in self.speaking = false } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in self.speaking = false } }
}
