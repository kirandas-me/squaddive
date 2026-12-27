import AVFoundation
import FluidAudio
import NaturalLanguage

/// The languages SquadDive hears and answers in.
@MainActor
enum SpeechLanguage {
    /// What Parakeet v3 was trained on. Other languages (Chinese, Japanese, Arabic, Hindi, …) come out as nonsense; other engines know those.
    nonisolated static let supported: [Language] = [.bulgarian, .croatian, .czech, .danish, .dutch, .english, .estonian, .finnish, .french, .german, .greek, .hungarian,
                                                    .italian, .latvian, .lithuanian, .maltese, .polish, .portuguese, .romanian, .russian, .slovak, .slovenian,
                                                    .spanish, .swedish, .ukrainian]
    nonisolated static let automatic = "auto"

    nonisolated static func name(_ code: String) -> String { Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code }

    /// Every language some engine understands, by name.
    static var all: [String] {
        Set(HearingEngine.allCases.flatMap { $0.languages ?? [] }).sorted { name($0) < name($1) }
    }

    /// The language picked in Settings, or nil for automatic.
    static var picked: String? { Settings.shared.speechLanguage == automatic ? nil : Settings.shared.speechLanguage }

    /// Parakeet's own name for a language it knows.
    nonisolated static func parakeet(_ code: String?) -> Language? { code.flatMap { Language(rawValue: $0) }.flatMap { supported.contains($0) ? $0 : nil } }

    /// What the user last spoke: a short reply is most likely in the same language.
    private(set) static var heard: String?
    static func heard(_ text: String) { if let l = detect(text) { heard = l } }

    /// The language of a sentence to say out loud, or nil when it's too short to tell.
    static func ofReply(_ text: String) -> String? { detect(text, expecting: expected) }

    /// The language the user most likely speaks next.
    static var expected: String { picked ?? heard ?? "en" }

    /// A language code ("fr"), or nil when unsure. Leans to English, which short texts full of names and commands are
    /// easily mistaken for something else in.
    nonisolated static func detect(_ text: String, expecting: String? = nil) -> String? {
        let t = text.replacingOccurrences(of: #"https?://\S+|\S+@\S+|~?/\S+"#, with: " ", options: .regularExpression)
        let letters = t.unicodeScalars.filter(\.properties.isAlphabetic)
        guard letters.count >= 2 else { return nil }
        let r = NLLanguageRecognizer()
        if let e = expecting, e != "en" { r.languageHints = [NLLanguage(e): 0.6, .english: 0.4] }
        r.processString(t)
        guard let best = r.languageHypotheses(withMaximum: 1).first else { return nil }
        let code = String(best.key.rawValue.prefix { $0 != "-" })
        // Another alphabet settles that it isn't English.
        if letters.filter({ $0.value > 0x24F }).count * 2 > letters.count { return code }
        let words = t.split(whereSeparator: { !$0.isLetter }).count
        if code == "en" { return best.value > 0.5 || words >= 4 ? code : nil }
        return best.value >= (code == expecting ? 0.6 : words >= 4 ? 0.8 : 0.97) && (code == expecting || words >= 3) ? code : nil
    }

    /// The best installed voice for a language, in the user's own region when there is one. Nil when none is installed.
    static func voice(for code: String) -> AVSpeechSynthesisVoice? { ranked(code).first }

    /// The installed voices that can stand next to each other in a language, best first: each speaker once, and the robotic ones
    /// only when there is nothing else.
    static func voices(for code: String) -> [AVSpeechSynthesisVoice] {
        let all = ranked(code)
        guard let best = all.first else { return [] }
        let proper = all.filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis") }
        // Hong Kong's voice speaks Cantonese, which is not what the others read.
        let same = (proper.isEmpty ? [best] : proper).filter { code != "zh" || ($0.language == "zh-HK") == (best.language == "zh-HK") }
        var seen: Set<String> = []
        return same.filter { seen.insert($0.language + ($0.name.components(separatedBy: " (").first ?? $0.name)).inserted }
    }

    private static func ranked(_ code: String) -> [AVSpeechSynthesisVoice] {
        let regions = Locale.preferredLanguages.filter { $0.hasPrefix(code) }
        let standard = AVSpeechSynthesisVoice(language: regions.first ?? code)
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            var r = 0
            switch v.quality { case .premium: r += 300; case .enhanced: r += 200; default: break }
            if regions.contains(v.language) { r += 20 }
            if v.identifier == standard?.identifier { r += 10 }
            if v.language.lowercased() == "\(code)-\(code)" { r += 15 }               // fr-FR before fr-CA
            if v.voiceTraits.contains(.isNoveltyVoice) { r -= 1000 }
            if v.identifier.contains("eloquence") { r -= 100 }                         // the robotic ones
            return r
        }
        return Installed.voices.filter { $0.language.split(separator: "-").first.map(String.init) == code }
            .map { (voice: $0, rank: rank($0)) }
            .sorted { ($1.rank, $0.voice.identifier) < ($0.rank, $1.voice.identifier) }.map(\.voice)
    }

    /// macOS takes some 45 ms to list its voices, so the list is kept until it changes.
    enum Installed {
        private static let lock = NSLock()
        private static var kept: [AVSpeechSynthesisVoice]?
        private static let watch: NSObjectProtocol = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil) { _ in
            lock.withLock { kept = nil }
        }
        static var voices: [AVSpeechSynthesisVoice] {
            _ = watch
            return lock.withLock {
                if let kept { return kept }
                let now = AVSpeechSynthesisVoice.speechVoices()
                kept = now
                return now
            }
        }
    }
}
