import Foundation

/// `SquadDive --speech-get qwen|kokoro [--cancel-at 0.2]` and `--speech-remove`: the downloads behind Settings › General ›
/// Listening and Speaking, from a terminal, for testing. Only with a scratch SQUADDIVE_DATA_DIR.
@MainActor
enum SpeechProbe {
    static func run(_ name: String, remove: Bool, cancelAt: Double?) async {
        guard ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("needs a scratch SQUADDIVE_DATA_DIR"); return }
        let e = SpeechEngines.shared
        let hear = HearingEngine(rawValue: name), say = SpeakingEngine(rawValue: name)
        func state() -> EngineState? { hear.map { e.hearing[$0] } ?? say.map { e.speaking[$0] } ?? nil }
        guard hear != nil || say != nil else { print("no engine called \(name)"); return }
        e.refresh()
        try? await Task.sleep(nanoseconds: 300_000_000)
        print("before: \(state().map { "\($0)" } ?? "?")")
        if remove {
            if let hear { e.remove(hear) } else if let say { e.remove(say) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            print("after: \(state().map { "\($0)" } ?? "?")")
            return
        }
        let t0 = Date()
        if let hear { e.get(hear) } else if let say { e.get(say) }
        var tenth = -1, cancelled = false
        while let now = state(), now.busy {
            var p: Double?
            if case .fetching(let f) = now { p = f }
            if let p, Int(p * 10) > tenth { tenth = Int(p * 10); print(String(format: "%5.1fs  %3.0f%%", Date().timeIntervalSince(t0), p * 100)); fflush(stdout) }
            if let c = cancelAt, let p, p >= c, !cancelled {
                cancelled = true; print("cancelling at \(Int(p * 100))%")
                if let hear { e.cancel(hear) } else if let say { e.cancel(say) }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        print(String(format: "%.1fs  %@", Date().timeIntervalSince(t0), state().map { "\($0)" } ?? "?"))
    }

    /// `SquadDive --gemma-get <ollama tag> [--cancel-at 0.2]`: the download behind the Gemma row, from the Ollama at OLLAMA_HOST.
    static func gemma(_ tag: String, cancelAt: Double?) async {
        guard ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("needs a scratch SQUADDIVE_DATA_DIR"); return }
        let host = ProcessInfo.processInfo.environment["OLLAMA_HOST"] ?? "127.0.0.1:11434"
        let t0 = Date()
        var tenth = -1
        var job: Task<Void, Error>?
        job = Task {
            try await Gemma.pull(tag, bytes: 0, base: "http://" + host) { f in
                guard let f else { return }
                if Int(f * 10) > tenth { tenth = Int(f * 10); print(String(format: "%5.1fs  %3.0f%%", Date().timeIntervalSince(t0), f * 100)); fflush(stdout) }
                if let c = cancelAt, f >= c { job?.cancel() }
            }
        }
        do { try await job?.value; print(String(format: "%.1fs  downloaded", Date().timeIntervalSince(t0))) }
        catch { print(String(format: "%.1fs  %@", Date().timeIntervalSince(t0), error is CancellationError || (error as? URLError)?.code == .cancelled ? "cancelled" : error.localizedDescription)) }
    }
}
