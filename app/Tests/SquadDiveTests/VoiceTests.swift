import AVFoundation
import Testing
@testable import SquadDive

@MainActor
@Suite("Voice")
struct VoiceTests {
    // MARK: A microphone that delivers nothing

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func silenceIsTooEarlyToCallAtFirst() {
        var w = MicrophoneWatch()
        w.restart(at: t0)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 1) == .waiting)
        w.heard(rms: 0, at: t0 + 2)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 2.5) == .waiting)
        w.heard(rms: 0, at: t0 + 4)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 4) == .silence)
    }

    @Test func noBuffersAreToldApartFromSilence() {
        var w = MicrophoneWatch()
        w.restart(at: t0)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 4) == .nothing)
        w.heard(rms: 0.002, at: t0 + 5)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 6) == .hearing)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 9) == .nothing)     // it stopped delivering
    }

    @Test func aGatedMicrophoneMayGoSilentBetweenWords() {
        var w = MicrophoneWatch()
        w.restart(at: t0)
        w.heard(rms: 0.05, at: t0 + 1)
        w.heard(rms: 0, at: t0 + 12)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 12) == .hearing)
        w.heard(rms: 0, at: t0 + 25)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 25) == .silence)
        w.heard(rms: 0.01, at: t0 + 26)
        #expect(w.reading(patience: 3, gap: 20, at: t0 + 26) == .hearing)
    }

    @Test func theProblemNamesTheMicrophoneAndWhatToDo() throws {
        for r in [MicrophoneWatch.Reading.nothing, .silence] {
            let p = try #require(MicrophoneWatch.problem(r, device: "AirPods", justAllowed: false))
            #expect(p.contains("AirPods") && p.contains("System Settings"))
            #expect(MicrophoneWatch.problem(r, device: "AirPods", justAllowed: true)?.contains("reopen") == true)
        }
        #expect(MicrophoneWatch.problem(.hearing, device: "AirPods") == nil)
        #expect(MicrophoneWatch.problem(.waiting, device: "AirPods") == nil)
    }

    private func buffer(_ value: Float) throws -> AVAudioPCMBuffer {
        let f = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1024))
        b.frameLength = 1024
        for i in 0..<1024 { b.floatChannelData![0][i] = i % 2 == 0 ? value : -value }
        return b
    }

    @Test func theWakeListenerNoticesSoundEvenWhilePaused() throws {
        let tap = WakeTap()
        tap.process(try buffer(0))
        #expect(tap.microphone == .waiting)
        tap.process(try buffer(0.001))
        #expect(tap.microphone == .hearing)
        tap.rewatch()
        #expect(tap.microphone == .waiting)
    }

    @Test func liveListenerReadsAFedRecordingLikeAMicrophone() async throws {
        func reading(_ value: Float, seconds: Double) async throws -> MicrophoneWatch.Reading {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: url) }
            let b = try buffer(value)
            do {
                let file = try AVAudioFile(forWriting: url, settings: b.format.settings)
                for _ in 0..<Int(seconds * 48_000 / 1024) { try file.write(from: b) }
            }
            let l = LiveListener()
            try l.start(withoutMicrophone: true)
            defer { l.stop() }
            await l.inject(url)
            return l.microphone
        }
        // Each recording is followed by 1.5 s of zeros.
        var quiet = try await reading(0, seconds: 1.8)
        // It plays in real time. On a Mac that stalls for seconds nothing arrives in between, which reads as no audio at all.
        for _ in 0..<2 where quiet == .nothing { quiet = try await reading(0, seconds: 1.8) }
        #expect(quiet == .silence)
        #expect(try await reading(0.01, seconds: 0.3) == .hearing)
    }
}

@MainActor
@Suite("Speech language")
struct SpeechLanguageTests {
    @Test("English replies keep the English voice", arguments: [
        "Done.", "OK.", "Opened Safari.", "All set!", "Sorted 14 receipts and flagged a duplicate charge of $212.40.", "It's 5:20 PM.", "No new mail.",
        "Moved report-final.pdf to ~/Documents/Invoices.", "Playing Édith Piaf.", "Your flight to São Paulo leaves at 9.", "Sent to José.", "Berlin is 14 °C.",
        "Two meetings today: Sprint planning, then 1:1 with Jürgen.", "See https://www.lemonde.fr/politique for more.", "Café Müller, 19:30.",
    ])
    func english(_ reply: String) {
        for expecting in [nil, "en"] as [String?] { #expect((SpeechLanguage.detect(reply, expecting: expecting) ?? "en") == "en") }
    }

    @Test("Other languages are recognised", arguments: [
        ("Votre rendez-vous est à quinze heures demain.", "fr"), ("Ich habe drei neue Nachrichten gefunden.", "de"), ("Tu reunión empieza a las tres de la tarde.", "es"),
        ("La riunione è stata spostata a domani mattina.", "it"), ("Встреча перенесена на завтра.", "ru"), ("Η συνάντηση είναι αύριο.", "el"), ("Spotkanie jest jutro o dziesiątej.", "pl"),
        ("会議は明日の三時です。", "ja"),
    ])
    func others(_ reply: String, _ code: String) { #expect(SpeechLanguage.detect(reply) == code) }

    @Test("A short reply follows the language the user spoke", arguments: [("C'est fait.", "fr"), ("Ist erledigt.", "de"), ("Ya está hecho.", "es")])
    func short(_ reply: String, _ code: String) { #expect(SpeechLanguage.detect(reply, expecting: code) == code) }

    @Test func everyChoiceIsNamedOnce() {
        #expect(SpeechLanguage.supported.count == 25)
        #expect(Set(SpeechLanguage.supported.map { SpeechLanguage.name($0.rawValue) }).count == 25)
        #expect(SpeechLanguage.name("fr") == "French")
    }

    @Test func voicesMatchTheirLanguage() {
        for code in ["fr", "de", "es"] {
            guard let v = SpeechLanguage.voice(for: code) else { continue }    // none installed
            #expect(v.language.hasPrefix(code + "-"))
            #expect(!v.voiceTraits.contains(.isNoveltyVoice))
        }
        #expect(SpeechLanguage.voice(for: "xx") == nil)
    }
}
