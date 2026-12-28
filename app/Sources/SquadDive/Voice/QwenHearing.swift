import Foundation

/// Qwen3-ASR 0.6B (Apache-2.0) for the languages Parakeet doesn't know. It runs on sherpa-onnx, which is downloaded together with
/// the model and loaded only by `squaddive-speech`, a small sandboxed process (Sources/SpeechHelper) that this talks to through
/// pipes. The process starts with the first phrase, stays warm, and ends after a few quiet minutes to give its memory back.
actor QwenHearing {
    static let shared = QwenHearing(folder: folder)
    static let folder = Brand.dataDir.appendingPathComponent("speech/qwen3-asr-0.6b", isDirectory: true)

    // MARK: Files

    private static let model = "https://huggingface.co/csukuangfj2/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/resolve/68818b2313fe77bd06f6a7c5068ff3ef59d02b8a/"
    private static func file(_ path: String, _ bytes: Int64, _ sha: String) -> PinnedFile {
        PinnedFile(path: path, url: URL(string: model + path)!, bytes: bytes, sha256: sha)
    }
    static let archive = PinnedFile(path: "runtime.tar.bz2",
        url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2")!,
        bytes: 9_360_453, sha256: "2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5")
    static let models = [
        file("tokenizer/merges.txt", 1_671_853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
        file("tokenizer/vocab.json", 2_776_833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        file("tokenizer/tokenizer_config.json", 12_487, "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
        file("conv_frontend.onnx", 44_148_281, "d22dc4423e0940e49884e903d2ea2f7e5567c14fc1aed97e4e26d6b8f208ef9e"),
        file("encoder.int8.onnx", 182_491_662, "60748d3e6744a57c9c91e1b17424a6c2990567e8adceb0783940c03ed98fa9d9"),
        file("decoder.int8.onnx", 755_914_231, "4f6885be5959ae26af3089d38ee7972c5fafbeeb1cf8d5e76eab6d8b61ca5771"),
    ]
    /// What comes out of the archive. Checked again, because this is code that gets run.
    static let libraries: [(name: String, bytes: Int64, sha256: String)] = [
        ("libsherpa-onnx-c-api.dylib", 6_306_464, "5c25bff7285fecacdbbb0a6b7be4e9eb3240b9e234adf9f00c34823992f88505"),
        ("libonnxruntime.dylib", 28_775_120, "3567d114f7299d559993e536d605a6f46d7bc9d2542004accc80ee9bf5457f0b"),
    ]
    static let downloadBytes = models.reduce(archive.bytes) { $0 + $1.bytes }

    /// The library is built for Apple silicon.
    static var supported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    static func hasLibraries(_ folder: URL) -> Bool {
        libraries.allSatisfy { PinnedDownload.size(folder.appendingPathComponent("lib/\($0.name)")) == $0.bytes }
    }
    static func installed(in folder: URL = folder) -> Bool { hasLibraries(folder) && PinnedDownload.complete(models, in: folder) }

    static func have(in folder: URL = folder) -> Int64 {
        PinnedDownload.have(models, in: folder) + (hasLibraries(folder) ? archive.bytes : PinnedDownload.have([archive], in: folder))
    }

    static func install(in folder: URL = folder, progress: @escaping @Sendable (Double) -> Void) async throws {
        let total = Double(downloadBytes)
        if !hasLibraries(folder) {
            try await PinnedDownload.fetch([archive], into: folder) { progress(Double($0) / total) }
            try unpack(in: folder)
        }
        try await PinnedDownload.fetch(models, into: folder) { progress(Double($0 + archive.bytes) / total) }
        var f = folder, v = URLResourceValues()
        v.isExcludedFromBackup = true   // a gigabyte that can be downloaded again
        try? f.setResourceValues(v)
    }

    /// Takes the two libraries out of the archive, and nothing else.
    static func unpack(in folder: URL) throws {
        let fm = FileManager.default, tar = folder.appendingPathComponent(archive.path)
        let temp = folder.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xjf", tar.path, "-C", temp.path, "--strip-components", "2"] + libraries.map { "*/lib/\($0.name)" }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let ended = p.ended()
        try p.run(); ended.wait()
        for l in libraries {
            guard p.terminationStatus == 0, try PinnedDownload.sha256(temp.appendingPathComponent(l.name)) == l.sha256 else {
                try? fm.removeItem(at: tar)
                throw PinnedDownload.Failure(message: "The speech library didn't unpack intact, so it was deleted. Try again.")
            }
        }
        let lib = folder.appendingPathComponent("lib", isDirectory: true)
        try? fm.removeItem(at: lib)
        try fm.createDirectory(at: lib, withIntermediateDirectories: true)
        for l in libraries { try fm.moveItem(at: temp.appendingPathComponent(l.name), to: lib.appendingPathComponent(l.name)) }
        try? fm.removeItem(at: tar)
    }

    // MARK: Languages

    /// What the model was trained on, by the names it knows them under.
    static let languages: [String: String] = [
        "zh": "Chinese", "yue": "Cantonese", "en": "English", "ar": "Arabic", "de": "German", "fr": "French", "es": "Spanish", "pt": "Portuguese",
        "id": "Indonesian", "it": "Italian", "ko": "Korean", "ru": "Russian", "th": "Thai", "vi": "Vietnamese", "ja": "Japanese", "tr": "Turkish",
        "hi": "Hindi", "ms": "Malay", "nl": "Dutch", "sv": "Swedish", "da": "Danish", "fi": "Finnish", "pl": "Polish", "cs": "Czech",
        "fil": "Filipino", "fa": "Persian", "el": "Greek", "ro": "Romanian", "hu": "Hungarian", "mk": "Macedonian",
    ]

    // MARK: The process

    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    private let folder: URL
    private var process: Process?
    private var input: FileHandle?, output: FileHandle?
    private var idle: Task<Void, Never>?
    private var turn: Task<Void, Never>?
    static let quietMinutes = 5.0

    init(folder: URL) { self.folder = folder }

    static var helper: URL? {
        let dir = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
        let u = dir.appendingPathComponent("squaddive-speech")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    /// The bytes of one request (see Sources/SpeechHelper/main.c).
    static func request(_ samples: [Float], language: String, hints: String) -> Data {
        var d = Data()
        func word(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { d.append(contentsOf: $0) } }
        let l = Data(language.utf8), h = Data(hints.utf8)
        word(0x3150_4453); word(l.count); word(h.count); word(samples.count)
        d.append(l); d.append(h)
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// Starts the process and waits until its model is loaded.
    func warm() async throws { try await inTurn { try await self.start() } }

    func stop() {
        idle?.cancel(); idle = nil
        try? input?.close(); input = nil; output = nil   // it ends when its input closes
        process = nil
    }

    func text(_ samples: [Float], language: String?, hints: [String]) async throws -> String {
        let l = language.flatMap { Self.languages[$0] } ?? "", h = hints.map { $0.replacingOccurrences(of: ",", with: " ") }.joined(separator: ",")
        var out: [String] = []
        // The model holds about 50 s at once; longer speech is cut where it is quietest.
        for piece in Self.pieces(Self.framed(samples)) {
            out.append(try await inTurn {
                try await self.start()
                do { return try await self.ask(Self.request(piece, language: l, hints: h)) }
                catch {
                    // It may have been killed since the last phrase, so it gets one more chance.
                    await self.stop(); try await self.start()
                    return try await self.ask(Self.request(piece, language: l, hints: h))
                }
            })
        }
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.quietMinutes * 60e9))
            if !Task.isCancelled { await self?.stop() }
        }
        return out.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A word or two cut close ("No.", "Next tab.") comes back empty; with a little quiet around it, it doesn't.
    static func framed(_ s: [Float], rate: Int = 16_000) -> [Float] {
        guard s.count < 3 * rate else { return s }
        let quiet = [Float](repeating: 0, count: rate * 3 / 10)
        return quiet + s + quiet
    }

    static func pieces(_ s: [Float], rate: Int = 16_000, longest: Int = 40) -> [[Float]] {
        var out: [[Float]] = [], from = 0
        while s.count - from > longest * rate {
            // The quietest 0.2 s of the last ten seconds that fit.
            let step = rate / 5, end = from + longest * rate
            var best = end, quietest = Float.infinity
            for at in stride(from: end - 10 * rate, to: end - step, by: step) {
                let e = s[at..<at + step].reduce(Float(0)) { $0 + $1 * $1 }
                if e < quietest { quietest = e; best = at + step / 2 }
            }
            out.append(Array(s[from..<best])); from = best
        }
        out.append(Array(s[from...]))
        return out
    }

    /// One phrase at a time: replies come back in the order of the requests. One nobody waits for any more is skipped.
    private func inTurn<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = turn
        let mine = Task { () async throws -> T in await before?.value; try Task.checkCancellation(); return try await work() }
        turn = Task { _ = try? await mine.value }
        return try await withTaskCancellationHandler { try await mine.value } onCancel: { mine.cancel() }
    }

    private func start() async throws {
        if process?.isRunning == true { return }
        stop()
        guard Self.supported else { throw Failure(message: "Qwen3 needs a Mac with Apple silicon.") }
        guard Self.installed(in: folder) else { throw Failure(message: "Qwen3 isn't downloaded yet. Settings › Advanced › Speech engines has it.") }
        guard let helper = Self.helper else { throw Failure(message: "The speech helper is missing from this copy of \(Brand.appName).") }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = helper
        p.arguments = [folder.path, "\(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))"]
        // Nothing of ours is passed on: the environment can hold keys.
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        p.qualityOfService = .userInitiated
        // Writing to a process that has just died must fail, not end the app.
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try p.run()
        try? i.fileHandleForReading.close(); try? o.fileHandleForWriting.close()
        process = p; input = i.fileHandleForWriting; output = o.fileHandleForReading
        _ = try await ask(nil, within: 60)
    }

    /// Sends a request (nil: only waits for "ready") and reads the reply.
    private func ask(_ request: Data?, within seconds: Double = 45) async throws -> String {
        guard let input, let output, let p = process else { throw Failure(message: "The speech helper isn't running.") }
        // A process that hangs is ended, which also ends the read below.
        let limit = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); if !Task.isCancelled { p.terminate() } }
        defer { limit.cancel() }
        let (status, text): (UInt32, String) = try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    if let request { try input.write(contentsOf: request) }
                    guard let head = try Self.read(8, from: output) else { throw Failure(message: "The speech helper stopped.") }
                    let n = head.withUnsafeBytes { ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
                    guard n.1 < 1 << 20, let body = try Self.read(Int(n.1), from: output) else { throw Failure(message: "The speech helper stopped.") }
                    c.resume(returning: (n.0, String(decoding: body, as: UTF8.self)))
                } catch { c.resume(throwing: error) }
            }
        }
        guard status == 0 else { throw Failure(message: text) }
        return text
    }

    private static func read(_ n: Int, from h: FileHandle) throws -> Data? {
        var d = Data()
        while d.count < n {
            guard let more = try h.read(upToCount: n - d.count), !more.isEmpty else { return nil }
            d.append(more)
        }
        return d
    }
}
