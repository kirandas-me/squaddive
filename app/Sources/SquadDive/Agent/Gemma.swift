import AppKit
import Foundation

/// Google's open models, run on this Mac by Ollama: which size fits, whether Ollama is there, and the download through its API.
@MainActor
final class Gemma: ObservableObject {
    static let shared = Gemma()

    struct Size: Identifiable, Hashable {
        /// Ollama's name for it.
        let tag: String, name: String, bytes: Int64, needsGB: Int
        var id: String { tag }
        var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    }

    /// The instruction-tuned, quantization-aware builds on ollama.com/library/gemma4.
    nonisolated static let sizes = [
        Size(tag: "gemma4:e2b-it-qat", name: "Gemma 4 E2B", bytes: 4_300_000_000, needsGB: 8),
        Size(tag: "gemma4:e4b-it-qat", name: "Gemma 4 E4B", bytes: 6_100_000_000, needsGB: 16),
        Size(tag: "gemma4:12b-it-qat", name: "Gemma 4 12B", bytes: 7_200_000_000, needsGB: 24),
        Size(tag: "gemma4:26b-a4b-it-qat", name: "Gemma 4 26B", bytes: 16_000_000_000, needsGB: 48),
    ]
    /// The largest that leaves the rest of the Mac room to work.
    nonisolated static func fitting(memoryGB: Int) -> Size { sizes.last { $0.needsGB <= memoryGB } ?? sizes[0] }
    nonisolated static var memoryGB: Int { Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()) }

    enum State: Equatable {
        case looking, missing, stopped, ready
        /// 0…1, or nil before Ollama has said how much there is.
        case fetching(String, Double?)
        case failed(String)
    }
    @Published private(set) var state: State = .looking
    /// Names of the Gemma models Ollama has.
    @Published private(set) var installed: [String] = []
    private var job: Task<Void, Never>?

    private var base: String { ModelCatalog.shared.base(.ollama) ?? "http://127.0.0.1:11434" }

    /// Where the program is, when there is no app.
    nonisolated static var program: String? {
        ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") }

    func look() async {
        if case .fetching = state { return }
        if let tags = await Self.tags(base) {
            installed = tags.filter { $0.hasPrefix("gemma") }
            if case .failed = state { return }
            state = .ready
        } else { state = Self.app == nil && Self.program == nil ? .missing : .stopped }
    }

    private static func tags(_ base: String) async -> [String]? {
        guard let u = URL(string: base + "/api/tags"),
              let (d, r) = try? await ModelCatalog.session.data(for: URLRequest(url: u, timeoutInterval: 2)), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ModelCatalog.parse(.ollama, d).map(\.id)
    }

    /// Opens the Ollama app, or starts its server when only the command-line program is installed.
    func start() {
        state = .looking
        Task {
            if let app = Self.app {
                let c = NSWorkspace.OpenConfiguration(); c.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: c)
            } else if let program = Self.program {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: program); p.arguments = ["serve"]
                p.environment = ProcessInfo.processInfo.environment.filter { ["HOME", "PATH", "USER", "TMPDIR"].contains($0.key) || $0.key.hasPrefix("OLLAMA_") }
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                try? p.run()
            }
            for _ in 0..<40 where await Self.tags(base) == nil { try? await Task.sleep(nanoseconds: 300_000_000) }
            await look()
        }
    }

    func dismiss() { state = .looking; Task { await look() } }

    // MARK: Download

    /// Sums up what Ollama reports while it pulls. Each layer of a model comes with its own numbers.
    struct Pull: Equatable {
        private var layers: [String: (done: Int64, all: Int64)] = [:]
        private(set) var finished = false
        private(set) var problem: String?
        static func == (a: Pull, b: Pull) -> Bool { a.fraction == b.fraction && a.finished == b.finished && a.problem == b.problem }

        var fraction: Double? {
            let all = layers.values.reduce(0) { $0 + $1.all }
            return all > 0 ? Double(layers.values.reduce(0) { $0 + $1.done }) / Double(all) : nil
        }

        mutating func read(_ line: String) {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return }
            if let e = j["error"] as? String { problem = e }
            if j["status"] as? String == "success" { finished = true }
            if let d = j["digest"] as? String, let all = (j["total"] as? NSNumber)?.int64Value {
                layers[d] = ((j["completed"] as? NSNumber)?.int64Value ?? layers[d]?.done ?? 0, all)
            }
        }
    }

    /// Downloads a model and makes it the default one. Cancelling keeps what has arrived; Ollama carries on from there next time.
    func get(_ tag: String, bytes: Int64) {
        guard job == nil else { return }
        let base = base
        state = .fetching(tag, nil)
        job = Task {
            var problem: String?
            do {
                try await Self.pull(tag, bytes: bytes, base: base) { f in
                    if case .fetching = self.state { self.state = .fetching(tag, f) }
                }
                switch await ModelCatalog.shared.connect(.ollama) {
                case .success: Settings.shared.model = "ollama/\(tag)"
                case .failure(let f): problem = f.message
                }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            job = nil
            state = problem.map(State.failed) ?? .looking
            await look()
        }
    }

    func cancel() { job?.cancel() }

    static func pull(_ tag: String, bytes: Int64, base: String, progress: @escaping @MainActor (Double?) -> Void) async throws {
        if let free = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < bytes + 2_000_000_000 {
            throw GeminiVoice.Failure(message: "Not enough free space: it needs \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).")
        }
        guard let u = URL(string: base + "/api/pull") else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: 300)
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: ["model": tag, "stream": true])
        let (lines, resp) = try await ModelCatalog.session.bytes(for: r)
        var pull = Pull(), shown = Date.distantPast
        for try await line in lines.lines {
            pull.read(line)
            if pull.problem != nil || pull.finished { break }
            if Date().timeIntervalSince(shown) > 0.2 { shown = Date(); progress(pull.fraction) }
        }
        try Task.checkCancellation()
        if let p = pull.problem { throw GeminiVoice.Failure(message: "Ollama: \(p)") }
        guard pull.finished else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw GeminiVoice.Failure(message: code == 200 ? "The download stopped. It carries on from here when you try again." : "Ollama answered with error \(code).")
        }
    }
}
