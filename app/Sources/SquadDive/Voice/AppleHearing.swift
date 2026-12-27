import AVFoundation
import Speech

/// macOS's own on-device recogniser (macOS 26 and later). It listens for one language at a time and takes a list of names to
/// expect, which the others mishear. It loses words when it is used twice, so every phrase gets a fresh one.
enum AppleHearing {
    static var supported: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    /// The languages it can learn, by code. Filled by `refresh`.
    nonisolated(unsafe) private static var known: Set<String> = []
    private static let lock = NSLock()
    static var languages: Set<String> { lock.withLock { known } }

    static func refresh() async {
        guard #available(macOS 26.0, *) else { return }
        let codes = Set(await DictationTranscriber.supportedLocales.compactMap { $0.language.languageCode?.identifier })
        lock.withLock { known = codes }
    }

    /// The best of `offered` for a language: the user's own region, then the language's main one, then any.
    static func locale(for code: String?, offered: [Locale], preferred: [String] = Locale.preferredLanguages) -> Locale? {
        func base(_ l: Locale) -> String? { l.language.languageCode?.identifier }
        let code = code ?? preferred.lazy.compactMap { p in base(Locale(identifier: p)) }.first { c in offered.contains { base($0) == c } } ?? "en"
        let same = offered.filter { base($0) == code }
        let regions = preferred.map { Locale(identifier: $0) }.filter { base($0) == code }.compactMap { $0.language.region?.identifier }
            + [Locale.Language(identifier: Locale.Language(identifier: code).maximalIdentifier).region?.identifier].compactMap { $0 }
        for r in regions { if let l = same.first(where: { $0.language.region?.identifier == r }) { return l } }
        return same.sorted { $0.identifier < $1.identifier }.first
    }

    @available(macOS 26.0, *)
    private static func module(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [])
    }

    /// The language it would listen for now ("English (United States)"), and whether macOS already has the files for it.
    static func status(_ code: String?) async -> (name: String, installed: Bool)? {
        guard #available(macOS 26.0, *), let l = locale(for: code, offered: await DictationTranscriber.supportedLocales) else { return nil }
        let installed = await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == l.identifier(.bcp47) }
        return (Locale(identifier: "en").localizedString(forIdentifier: l.identifier) ?? l.identifier, installed)
    }

    /// Has macOS fetch the files for a language. macOS keeps them, shares them with other apps and updates them.
    static func install(_ code: String?, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26.0, *) else { throw problem("Apple's recogniser needs macOS 26.") }
        guard let l = locale(for: code, offered: await DictationTranscriber.supportedLocales) else { throw problem("Apple's recogniser doesn't know this language.") }
        guard let r = try await AssetInventory.assetInstallationRequest(supporting: [module(l)]) else { return }
        let watch = Task { while !Task.isCancelled { progress(r.progress.fractionCompleted); try? await Task.sleep(nanoseconds: 300_000_000) } }
        defer { watch.cancel() }
        try await withTaskCancellationHandler { try await r.downloadAndInstall() } onCancel: { r.progress.cancel() }
    }

    static func text(_ samples: [Float], language: String?, hints: [String]) async throws -> String {
        guard #available(macOS 26.0, *) else { throw problem("Apple's recogniser needs macOS 26.") }
        guard let l = locale(for: language, offered: await DictationTranscriber.supportedLocales) else { throw problem("Apple's recogniser doesn't know this language.") }
        guard await DictationTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == l.identifier(.bcp47) }) else {
            throw problem("macOS hasn't downloaded this language yet. Settings › Advanced › Speech engines has it.")
        }
        let m = module(l), analyzer = SpeechAnalyzer(modules: [m])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [m]) else { throw problem("Apple's recogniser isn't ready.") }
        if !hints.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = Array(hints.prefix(100))
            try await analyzer.setContext(c)
        }
        let audio = try buffer(samples, as: format)
        let words = Task { var t = ""; for try await r in m.results { t += String(r.text.characters) }; return t }
        do {
            let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
            feed.yield(AnalyzerInput(buffer: audio)); feed.finish()
            _ = try await analyzer.analyzeSequence(stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await words.value.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            words.cancel(); await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func problem(_ s: String) -> NSError { NSError(domain: "SquadDive", code: 12, userInfo: [NSLocalizedDescriptionKey: s]) }

    /// 16 kHz mono samples in the format the recogniser asks for.
    static func buffer(_ samples: [Float], as format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let from = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(max(1, samples.count))) else { throw problem("No audio buffer.") }
        from.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { if let b = $0.baseAddress { from.floatChannelData![0].update(from: b, count: samples.count) } }
        if mono == format { return from }
        guard let c = AVAudioConverter(from: mono, to: format),
              let to = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000) + 1024) else { throw problem("Can't convert the audio.") }
        var given = false, error: NSError?
        c.convert(to: to, error: &error) { _, state in
            if given { state.pointee = .endOfStream; return nil }
            given = true; state.pointee = .haveData; return from
        }
        if let error { throw error }
        return to
    }
}
