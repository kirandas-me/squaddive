import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import SquadDive

@Suite("Speech engines")
struct SpeechEngineTests {
    @Test("Old voice names still mean the same voice", arguments: [("en_gb_Maeve", SpeakingEngine.phonon, "en_gb_Maeve"), ("en_us_Zoey", .phonon, "en_us_Zoey"),
        ("kokoro:af_heart", .kokoro, "af_heart"), ("system:", .system, ""), ("system:com.apple.voice.premium.en-GB.Serena", .system, "com.apple.voice.premium.en-GB.Serena"),
        ("gemini:Kore", .gemini, "Kore"), ("unknown:x", .phonon, "unknown:x")])
    func voiceNames(_ id: String, _ engine: SpeakingEngine, _ name: String) {
        let v = Voice(id)
        #expect(v.engine == engine && v.name == name && v.id == id && !v.label.isEmpty)
    }

    @MainActor @Test("The old switch for the neural voice becomes a macOS voice, and nothing else changes")
    func oldSwitch() {
        #expect(Settings.savedVoice(nil, neural: nil) == "en_gb_Maeve")
        #expect(Settings.savedVoice("en_us_Zoey", neural: true) == "en_us_Zoey")
        #expect(Settings.savedVoice("en_us_Zoey", neural: false) == "system:")
        #expect(Settings.savedVoice("kokoro:af_heart", neural: false) == "kokoro:af_heart")
    }

    @Test("Kokoro offers its English voices only")
    @MainActor func kokoroVoices() {
        #expect(Speaker.kokoroVoices.contains("af_heart") && Speaker.kokoroVoices.contains("bm_george"))
        #expect(Speaker.kokoroVoices.allSatisfy { ["af_", "am_", "bf_", "bm_"].contains(String($0.prefix(3))) })
    }

    @Test("Each engine says which languages it knows")
    func languages() {
        for l in ["zh", "ja", "ko", "ar", "hi"] { #expect(!HearingEngine.parakeet.knows(l) && HearingEngine.qwen.knows(l)) }
        #expect(HearingEngine.parakeet.knows("fr") && SpeechLanguage.parakeet("fr") == .french)
        #expect(SpeechLanguage.parakeet("ja") == nil && SpeechLanguage.parakeet(nil) == nil)
        #expect(HearingEngine.allCases.filter { !$0.staysHere } == [.gemini])
        #expect(HearingEngine.allCases.allSatisfy { !$0.about.isEmpty })
    }

    @Test("Apple's engine takes the user's region first")
    func appleLocale() {
        let offered = ["en-AU", "en-GB", "en-US", "de-AT", "de-DE", "pt-BR", "pt-PT"].map { Locale(identifier: $0) }
        func pick(_ code: String?, _ mine: [String]) -> String? { AppleHearing.locale(for: code, offered: offered, preferred: mine)?.identifier }
        #expect(pick("en", ["en-GB"]) == "en-GB" && pick("en", ["de-DE"]) == "en-US")
        #expect(pick(nil, ["xx", "de-AT"]) == "de-AT" && pick(nil, ["en-IN"]) == "en-US")
        #expect(pick("ja", ["en-GB"]) == nil)
    }

    @Test("Speech longer than the model holds is cut where it is quiet, and none of it is lost")
    func longSpeech() {
        #expect(QwenHearing.pieces([Float](repeating: 0.5, count: 16_000 * 10)).count == 1)
        var s = [Float](repeating: 0.5, count: 16_000 * 90)
        for i in 16_000 * 35..<16_000 * 36 { s[i] = 0 }
        let p = QwenHearing.pieces(s)
        #expect(p.count == 3 && p.reduce(0) { $0 + $1.count } == s.count)
        #expect((16_000 * 35...16_000 * 36).contains(p[0].count) && p.allSatisfy { $0.count <= 16_000 * 40 })
    }

    @Test("A request to the speech process has the layout it reads")
    func helperRequest() {
        let d = QwenHearing.request([1, -1], language: "Hindi", hints: "Friday")
        let head = d.prefix(16).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        #expect(head == [0x3150_4453, 5, 6, 2] && d.count == 16 + 5 + 6 + 8)
        #expect(String(decoding: d[16..<27], as: UTF8.self) == "HindiFriday")
    }

    @Test("Everything that gets downloaded is pinned to a version and a hash")
    func pins() {
        for f in QwenHearing.models + [QwenHearing.archive] {
            #expect(f.sha256.count == 64 && f.bytes > 0 && f.url.scheme == "https" && !f.path.contains(".."))
            #expect(!f.url.absoluteString.contains("/main/") && !f.url.absoluteString.contains("latest"))
        }
    }

    @Test("Long text for Kokoro starts with a short piece, and every word stays")
    func breaths() {
        #expect(Speaker.breaths("Done.") == ["Done."])
        let long = "I looked through all of last month's messages from the accounting team, and the invoice you asked about was sent on the third. It is unpaid."
        let p = Speaker.breaths(long)
        #expect(p.count == 3 && p[0].hasSuffix("team,"))
        #expect(p.joined(separator: " ") == long)
        #expect(Speaker.breaths("The total comes to 1,250,000 dollars and that is far more than anybody in the whole team had expected it to be").count == 1)
    }
}

@Suite("Languages without spaces")
struct UnspacedLanguageTests {
    @Test("A request in Chinese or Japanese can follow the name directly", arguments: [("Hey Friday，明天提醒我", "明天提醒我"), ("Hey Friday明天提醒我", "明天提醒我"),
        ("Hey Friday、明日の予定を教えて", "明日の予定を教えて"), ("Hey, Friday. What's next?", "What's next?")])
    func wake(_ text: String, _ rest: String) throws {
        let h = try #require(WakeWord.findWake(in: text, names: ["friday"]))
        #expect(h.key == "friday" && String(text[h.end...]).trimmingCharacters(in: WakeWord.punctuation.subtracting(CharacterSet(charactersIn: "?"))) == rest)
    }

    @Test("The name is found when only the greeting was written another way")
    func after() throws {
        let t = "嘿 Friday，明天提醒我"
        let i = try #require(WakeWord.after(name: "Friday", in: t))
        #expect(String(t[i...]) == "，明天提醒我")
        #expect(WakeWord.after(name: "Friday", in: "The meeting was moved to Friday") == nil)
    }

    @Test("A streamed reply is cut at full-width stops")
    func sentences() {
        var c = VoiceConversation.SentenceChunker()
        let out = c.feed("我找到了三张收据。已经按日期排好了！要发给玛丽亚吗？") + c.flush()
        #expect(out == ["我找到了三张收据。", "已经按日期排好了！", "要发给玛丽亚吗？"])
    }
}

@Suite("Pauses in speech")
struct PauseTests {
    @Test("A new sentence that has already begun isn't cut in half")
    func nextTurn() {
        let r = 16_000.0
        // Two seconds of speech, a pause, and 0.3 s of the next word.
        #expect(LiveListener.nextStart(of: 36_800, gap: 32_000, quiet: 0.02, rate: r) == 32_000)
        // Nothing said since the pause, no pause at all, or far too much for a late signal: the turn is all there is.
        #expect(LiveListener.nextStart(of: 36_800, gap: 32_000, quiet: 0.4, rate: r) == nil)
        #expect(LiveListener.nextStart(of: 36_800, gap: nil, quiet: 0.02, rate: r) == nil)
        #expect(LiveListener.nextStart(of: 64_000, gap: 32_000, quiet: 0.02, rate: r) == nil)
        // A pause before anything was said isn't one between two turns.
        #expect(LiveListener.nextStart(of: 6_000, gap: 3_000, quiet: 0.02, rate: r) == nil)
    }

    /// Feeds loudness values, 50 ms each, and returns the positions where a pause was found.
    func pauses(_ levels: [Float], floor: Float = 0.002) -> (at: [Int], count: Int) {
        var p = LiveListener.Pause(), at: [Int] = []
        for (i, l) in levels.enumerated() where p.heard(l, floor: floor, seconds: 0.05) { at.append(i) }
        return (at, p.count)
    }

    @Test("A pause is found once, a fifth of a second in")
    func once() {
        let r = pauses(Array(repeating: 0.1, count: 10) + Array(repeating: 0.001, count: 20))
        #expect(r.at.count == 1 && (13...14).contains(r.at[0]))
    }

    @Test("Talking on makes it another pause")
    func again() {
        let word = [Float](repeating: 0.1, count: 10), quiet = [Float](repeating: 0.001, count: 6)
        let one = pauses(word + quiet), two = pauses(word + quiet + word + quiet)
        #expect(one.at.count == 1 && two.at.count == 2 && two.count == one.count + 1)
    }

    @Test("A gap between two words, a word that trails off and an empty room are not pauses")
    func notPauses() {
        #expect(pauses(Array(repeating: 0.1, count: 10) + [0.001, 0.001, 0.001] + Array(repeating: 0.1, count: 10)).at.isEmpty)
        #expect(pauses(Array(repeating: 0.1, count: 10) + Array(repeating: 0.012, count: 10)).at.isEmpty)
        #expect(pauses(Array(repeating: 0.002, count: 100)).at.isEmpty)
    }
}

/// A server that answers from memory.
private final class FakeServer: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    nonisolated(unsafe) static var ranges: [String?] = []
    nonisolated(unsafe) static var ignoresRange = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range")
        Self.ranges.append(range)
        guard let d = Self.files[request.url!.lastPathComponent] else { return answer(404, Data()) }
        if let range, !Self.ignoresRange, let from = Int(range.dropFirst(6).dropLast()) { answer(206, d.dropFirst(from)) } else { answer(200, d) }
    }
    private func answer(_ code: Int, _ d: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: d); client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Pinned downloads", .serialized)
struct PinnedDownloadTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pinned-\(UUID().uuidString)")
    let good = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    var file: PinnedFile {
        PinnedFile(path: "a/model.bin", url: URL(string: "https://example.test/model.bin")!, bytes: Int64(good.count),
                   sha256: SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined())
    }
    func fetch() async throws {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeServer.self]
        try await PinnedDownload.fetch([file], into: folder, session: c) { _ in }
    }
    func start(_ served: Data?, part: Data? = nil, ignoresRange: Bool = false) throws {
        FakeServer.files = served.map { ["model.bin": $0] } ?? [:]; FakeServer.ranges = []; FakeServer.ignoresRange = ignoresRange
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("a"), withIntermediateDirectories: true)
        if let part { try part.write(to: PinnedDownload.part(file, in: folder)) }
    }
    var arrived: Data? { try? Data(contentsOf: folder.appendingPathComponent("a/model.bin")) }

    @Test("A whole file arrives, and is not asked for twice")
    func whole() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try start(good)
        try await fetch(); try await fetch()
        #expect(arrived == good && FakeServer.ranges == [nil] && PinnedDownload.complete([file], in: folder))
    }

    @Test("A stopped download carries on where it was", arguments: [false, true])
    func resume(_ ignoresRange: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try start(good, part: good.prefix(20_000), ignoresRange: ignoresRange)
        #expect(PinnedDownload.have([file], in: folder) == 20_000)
        try await fetch()
        #expect(arrived == good && FakeServer.ranges == ["bytes=20000-"])
    }

    @Test("Other contents never get the file's name")
    func tampered() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var bad = good; bad[7] ^= 1
        for served in [bad, good + Data([0]), good.dropLast()] {
            try start(served)
            await #expect(throws: PinnedDownload.Failure.self) { try await fetch() }
            #expect(arrived == nil)
            try? FileManager.default.removeItem(at: PinnedDownload.part(file, in: folder))
        }
        try start(nil)
        await #expect(throws: PinnedDownload.Failure.self) { try await fetch() }
    }
}

@Suite("Google's speech")
struct GeminiVoiceTests {
    @Test("A phrase is sent as WAV, with the key in a header and storage off")
    func hearing() throws {
        let wav = GeminiVoice.wav([0, 1, -1], rate: 16_000)
        #expect(wav.count == 44 + 6 && String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        let r = try GeminiVoice.request(GeminiVoice.hearingBody(wav, language: "ja", hints: ["Friday"]), key: "k")
        #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "k" && !r.url!.absoluteString.contains("key="))
        let sent = try #require(r.httpBody)
        let j = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(j["store"] as? Bool == false && j["model"] as? String == GeminiVoice.hearingModel)
        let how = (j["generation_config"] as? [String: Any])?["transcription_config"] as? [String: Any]
        #expect(how?["language_codes"] as? [String] == ["ja-JP"] && how?["custom_vocabulary"] as? [String] == ["Friday"])
    }

    @Test("The transcript is read out of the steps")
    func transcript() throws {
        let d = Data(#"{"id":"x","status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":" Open Safari. "}]}]}"#.utf8)
        #expect(try GeminiVoice.transcript(d) == "Open Safari.")
        #expect(throws: GeminiVoice.Failure.self) { try GeminiVoice.transcript(Data("{}".utf8)) }
    }

    @Test("Sound is read out of the event stream")
    func stream() {
        let pcm = Data([0x00, 0x40, 0x00, 0xC0]).base64EncodedString()
        #expect(GeminiVoice.piece(#"data: {"event_type":"step.delta","index":0,"delta":{"type":"audio","mime_type":"audio/l16","data":"\#(pcm)"}}"#) == .samples([0.5, -0.5]))
        #expect(GeminiVoice.piece("event: step.delta") == .other && GeminiVoice.piece(#"data: {"event_type":"interaction.completed"}"#) == .other)
        #expect(GeminiVoice.piece(#"data: {"error":{"code":429,"message":"Slow down"},"event_type":"error"}"#) == .failed("Slow down"))
        #expect(GeminiVoice.speakingBody("Hi", voice: "Kore")["store"] as? Bool == false)
    }
}

@Suite("Gemini and Gemma")
struct GoogleModelTests {
    @Test("Both kinds of Google key are recognized")
    func keys() {
        #expect(KeyCheck.provider(of: "AIzaSyExample") == .gemini && KeyCheck.provider(of: " AQ.Ab8Example ") == .gemini)
    }

    @Test("Thinking levels stay within what each model has", arguments: [("gemini-4-carbon", "xhigh", "high"), ("gemini-4-neon", "max", "xhigh"), ("gemini-4-hydrogen", "xhigh", "xhigh"),
        ("gemini-3.8-flash", "minimal", "low"), ("gemini-3.5-flash-lite", "minimal", "minimal"), ("gemini-helium", "none", "minimal"), ("gemini-4-carbon", "medium", "medium")])
    func effort(_ model: String, _ asked: String, _ sent: String) { #expect(CompatibleClient.geminiEffort(asked, model) == sent) }

    @MainActor @Test("Tiers use Google's current names")
    func tiers() {
        #expect(Settings.tier(of: "gemini/gemini-4-carbon") == 0 && Settings.tier(of: "gemini/gemini-4-neon") == 1)
        #expect(Settings.tier(of: "gemini/gemini-4-hydrogen") == 1 && Settings.tier(of: "gemini/gemini-helium") == 2 && Settings.tier(of: "gemini/gemini-3.5-flash-lite") == 2)
    }

    @Test("The Gemma that is offered fits the Mac", arguments: [(8, "gemma4:e2b-it-qat"), (16, "gemma4:e4b-it-qat"), (18, "gemma4:e4b-it-qat"), (24, "gemma4:12b-it-qat"), (64, "gemma4:26b-a4b-it-qat"), (4, "gemma4:e2b-it-qat")])
    func gemma(_ gb: Int, _ tag: String) { #expect(Gemma.fitting(memoryGB: gb).tag == tag) }

    @MainActor @Test("Ollama's progress adds up over the layers")
    func pull() {
        var p = Gemma.Pull()
        p.read(#"{"status":"pulling manifest"}"#)
        #expect(p.fraction == nil)
        p.read(#"{"status":"pulling a","digest":"sha256:a","total":300}"#)
        p.read(#"{"status":"pulling a","digest":"sha256:a","total":300,"completed":150}"#)
        p.read(#"{"status":"pulling b","digest":"sha256:b","total":100,"completed":50}"#)
        #expect(p.fraction == 0.5 && !p.finished)
        p.read(#"{"status":"success"}"#)
        #expect(p.finished && p.problem == nil)
        p.read(#"{"error":"pull model manifest: file does not exist"}"#)
        #expect(p.problem == "pull model manifest: file does not exist")
    }
}
