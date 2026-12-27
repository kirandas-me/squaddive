import Foundation

/// Google's speech models, with the same key as the Gemini models. The only engines here that send sound (or the text to say) off
/// the Mac, so they are never picked by themselves. Requests ask Google not to store them.
enum GeminiVoice {
    static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!
    static let hearingModel = "gemini-transcribe-1", speakingModel = "gemini-3.8-flash-tts"
    /// The voices in Google's speech guide.
    static let voices = ["Achernar", "Achird", "Algenib", "Algieba", "Alnilam", "Aoede", "Autonoe", "Callirrhoe", "Charon", "Despina", "Enceladus", "Erinome",
                         "Fenrir", "Gacrux", "Iapetus", "Kore", "Laomedeia", "Leda", "Orus", "Puck", "Pulcherrima", "Rasalgethi", "Sadachbia", "Sadaltager",
                         "Schedar", "Sulafat", "Umbriel", "Vindemiatrix", "Zephyr", "Zubenelgenubi"]

    struct Failure: LocalizedError, Equatable { let message: String; var errorDescription: String? { message } }

    static func request(_ body: [String: Any], key: String) throws -> URLRequest {
        var r = URLRequest(url: endpoint, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    private static func key() throws -> String {
        guard let k = Settings.shared.key(for: .gemini), !k.isEmpty else { throw Failure(message: "Add a Gemini key under Settings › AI model first.") }
        return k
    }

    // MARK: What it costs

    /// Google's list prices for a million tokens in and out. Speaking doubles in 2027.
    static func prices(_ model: String, on day: Date = Date()) -> (input: Double, output: Double) {
        if model == hearingModel { return (1.25, 7.5) }
        return day < DateComponents(calendar: .init(identifier: .gregorian), timeZone: .gmt, year: 2027).date! ? (0.5, 9) : (1, 18)
    }

    /// What a request comes to, from the numbers in the reply. Without them (a reply that was cut off has none) it goes by the
    /// length of the sound, 25 tokens a second, and about 175 tokens for a minute of written speech.
    static func usage(_ reply: [String: Any]?, model: String, seconds: TimeInterval, text: String = "", on day: Date = Date()) -> [String: Any] {
        let hearing = model == hearingModel, sound = Int((seconds * 25).rounded(.up))
        let input = reply?["total_input_tokens"] as? Int ?? (hearing ? sound : text.count / 4 + 1)
        let output = reply?["total_output_tokens"] as? Int ?? (hearing ? Int((seconds / 60 * 175).rounded(.up)) : sound)
        let p = prices(model, on: day)
        return ["input_tokens": input, "output_tokens": output, "cost_usd": (Double(input) * p.input + Double(output) * p.output) / 1_000_000]
    }

    private static func count(_ usage: [String: Any], _ model: String) async {
        await MainActor.run { _ = Spend.shared.record(["usage": usage], model: model, agentID: "voice", kind: "voice") }
    }

    // MARK: Hearing

    static func hearingBody(_ wav: Data, language: String?, hints: [String]) -> [String: Any] {
        var how: [String: Any] = [:]
        if let language { how["language_codes"] = [tag(language)] }
        if !hints.isEmpty { how["custom_vocabulary"] = hints }
        var body: [String: Any] = ["model": hearingModel, "store": false,
                                   "input": [["type": "audio", "data": wav.base64EncodedString(), "mime_type": "audio/wav"]]]
        if !how.isEmpty { body["generation_config"] = ["transcription_config": how] }
        return body
    }

    /// "ja" → "ja-JP": Google wants the region too.
    static func tag(_ code: String) -> String {
        Locale.Language(identifier: Locale.Language(identifier: code).maximalIdentifier).region.map { "\(code)-\($0.identifier)" } ?? code
    }

    static func text(_ samples: [Float], language: String?, hints: [String]) async throws -> String {
        let r = try request(hearingBody(wav(samples, rate: 16_000), language: language, hints: hints), key: key())
        let (d, resp) = try await ModelCatalog.session.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(message: "Gemini: \(CompatibleClient.errorMessage(d, status: status).prefix(200))") }
        let reply = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        await count(usage(reply?["usage"] as? [String: Any], model: hearingModel, seconds: Double(samples.count) / 16_000), hearingModel)
        return try transcript(d)
    }

    static func transcript(_ data: Data) throws -> String {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let steps = j["steps"] as? [[String: Any]] else {
            throw Failure(message: "Gemini sent back something that isn't a transcript.")
        }
        return steps.flatMap { $0["content"] as? [[String: Any]] ?? [] }.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 16-bit mono WAV.
    static func wav(_ samples: [Float], rate: Int) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        d.append(contentsOf: "RIFF".utf8); put(UInt32(36 + bytes)); d.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: "data".utf8); put(UInt32(bytes))
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_767)) }
        return d
    }

    // MARK: Speaking

    static func speakingBody(_ text: String, voice: String) -> [String: Any] {
        ["model": speakingModel, "store": false, "stream": true,
         "input": [["type": "user_input", "content": [["type": "text", "text": text]]]],
         "response_format": ["type": "audio", "mime_type": "audio/l16", "sample_rate": 24_000],
         "generation_config": ["speech_config": [["voice": voice]]]]
    }

    enum Piece: Equatable { case samples([Float]), failed(String), other }

    /// One line of the event stream.
    static func piece(_ line: String) -> Piece {
        guard line.hasPrefix("data:"), let j = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { return .other }
        if let e = j["error"] as? [String: Any] { return .failed(e["message"] as? String ?? "Something went wrong.") }
        guard j["event_type"] as? String == "step.delta", let delta = j["delta"] as? [String: Any], delta["type"] as? String == "audio",
              let b = delta["data"] as? String, let d = Data(base64Encoded: b) else { return .other }
        return .samples(samples(d))
    }

    /// What Google counted, on the line that ends the stream.
    static func counted(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("data:"), line.contains("interaction.completed"),
              let j = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { return nil }
        return (j["interaction"] as? [String: Any])?["usage"] as? [String: Any]
    }

    /// 16-bit little-endian samples.
    static func samples(_ d: Data) -> [Float] {
        d.withUnsafeBytes { raw in (0..<raw.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32_768 } }
    }

    static func speech(_ text: String, voice: String) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { out in
            let t = Task {
                var made = 0, reported: [String: Any]?
                do {
                    let (bytes, resp) = try await ModelCatalog.session.bytes(for: try request(speakingBody(text, voice: voice), key: key()))
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var d = Data()
                        for try await b in bytes { d.append(b); if d.count > 20_000 { break } }
                        throw Failure(message: "Gemini: \(CompatibleClient.errorMessage(d, status: status).prefix(200))")
                    }
                    for try await line in bytes.lines {
                        switch piece(line) {
                        case .samples(let s): made += s.count; out.yield(s)
                        case .failed(let why): throw Failure(message: "Gemini: \(why)")
                        case .other: reported = counted(line) ?? reported
                        }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
                // Sound that arrived is paid for, also when nobody listened to the end.
                if made > 0 || reported != nil { await count(usage(reported, model: speakingModel, seconds: Double(made) / 24_000, text: text), speakingModel) }
            }
            out.onTermination = { _ in t.cancel() }
        }
    }
}
