import AppKit
import FluidAudio
import Foundation
import os

/// What can turn speech into text.
enum HearingEngine: String, CaseIterable, Identifiable {
    case parakeet, apple, qwen, gemini
    var id: String { rawValue }

    var name: String {
        switch self {
        case .parakeet: return "Parakeet"
        case .apple: return "Apple"
        case .qwen: return "Qwen3"
        case .gemini: return "Gemini"
        }
    }

    var about: String {
        switch self {
        case .parakeet: return "25 European languages, recognized automatically. The fastest."
        case .apple: return "One language at a time. Knows the names of your agents and apps."
        case .qwen: return "30 languages, with Chinese, Japanese, Korean, Arabic and Hindi. Slower, and uses about 1.5 GB of memory."
        case .gemini: return "What you say is sent to Google, on your Gemini key. About $0.003 a minute."
        }
    }

    /// Codes of the languages it understands. nil: more than are worth listing.
    var languages: Set<String>? {
        switch self {
        case .parakeet: return Set(SpeechLanguage.supported.map(\.rawValue))
        case .apple: return AppleHearing.languages
        case .qwen: return Set(QwenHearing.languages.keys)
        case .gemini: return nil
        }
    }
    func knows(_ code: String) -> Bool { languages?.contains(code) ?? true }
    var staysHere: Bool { self != .gemini }
}

/// What can say a reply out loud.
enum SpeakingEngine: String, CaseIterable, Identifiable {
    case phonon, kokoro, system, gemini
    var id: String { rawValue }

    var name: String {
        switch self {
        case .phonon: return "Phonon"
        case .kokoro: return "Kokoro"
        case .system: return "macOS voices"
        case .gemini: return "Gemini"
        }
    }

    var about: String {
        switch self {
        case .phonon: return "English. Starts speaking almost at once."
        case .kokoro: return "English, 28 voices. Smoother, and starts a little later."
        case .system: return "Every language macOS has a voice for."
        case .gemini: return "Many languages, 30 voices. The text of each reply is sent to Google, on your Gemini key."
        }
    }
}

/// Whether an engine can be used, and what it is doing about it.
enum EngineState: Equatable {
    case ready
    /// Not here yet; `partly` when some of it is.
    case absent(partly: Bool)
    /// 0…1, or nil when there is nothing to count.
    case fetching(Double?)
    /// Cancelled, and finishing the file it was on.
    case stopping
    case failed(String)
    /// Can't be used on this Mac or without something else.
    case unavailable(String)

    var busy: Bool { switch self { case .fetching, .stopping: true; default: false } }
}

/// Every speech engine, whether it is ready, and its download. Nothing is downloaded until somebody asks for it here.
@MainActor
final class SpeechEngines: ObservableObject {
    static let shared = SpeechEngines()
    nonisolated static let log = Logger(subsystem: "com.agentos.shell", category: "speech")

    @Published private(set) var hearing: [HearingEngine: EngineState] = [:]
    @Published private(set) var speaking: [SpeakingEngine: EngineState] = [:]
    /// Which language Apple's recogniser listens for ("English (United States)").
    @Published private(set) var appleLanguage = ""
    /// Why the last phrase was read by Parakeet instead of the chosen engine.
    @Published private(set) var fellBack: String?

    private var jobs: [String: Task<Void, Never>] = [:]

    private init() { refresh() }

    // MARK: State

    /// What this returns ends when Apple's state is known too: macOS has to be asked for it.
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        let voice = VoiceEngine.shared
        func keep(_ now: EngineState?, _ found: EngineState) -> EngineState {
            switch now { case .fetching?, .stopping?, .failed?: return found == .ready ? .ready : now!; default: return found }
        }
        hearing[.parakeet] = voice.modelsReady ? .ready : voice.loadProblem.map(EngineState.failed) ?? (VoiceEngine.downloaded ? .ready : .fetching(voice.loadProgress))
        hearing[.qwen] = keep(hearing[.qwen], !QwenHearing.supported ? .unavailable("Needs a Mac with Apple silicon")
                              : QwenHearing.installed() ? .ready : .absent(partly: QwenHearing.have() > 0))
        let google: EngineState = Settings.shared.hasKey(for: .gemini) ? .ready : .unavailable("Add a Gemini key in Settings › AI model")
        hearing[.gemini] = google
        speaking[.gemini] = google
        speaking[.system] = .ready
        let s = Speaker.shared
        speaking[.phonon] = s.state(of: .phonon)
        speaking[.kokoro] = keep(speaking[.kokoro], s.state(of: .kokoro))
        guard AppleHearing.supported else { hearing[.apple] = .unavailable("Needs macOS 26"); return nil }
        return Task {
            await AppleHearing.refresh()
            let st = await AppleHearing.status(SpeechLanguage.picked)
            appleLanguage = st?.name ?? ""
            hearing[.apple] = st.map { keep(hearing[.apple], $0.installed ? .ready : .absent(partly: false)) }
                ?? .unavailable("Doesn't know \(SpeechLanguage.picked.map(SpeechLanguage.name) ?? "this language")")
        }
    }

    // MARK: Downloads

    /// Passes on FluidAudio's progress, a hundredth at a time.
    nonisolated static func steps(_ show: @escaping @MainActor (Double) -> Void) -> ProgressHandler {
        let last = OSAllocatedUnfairLock(initialState: -1.0)
        return { p in
            let f = p.fractionCompleted
            guard last.withLock({ old in if f - old >= 0.01 { old = f; return true } else { return false } }) else { return }
            Task { @MainActor in show(f) }
        }
    }

    /// `thenUse`: switches to the engine once it is here.
    func get(_ e: HearingEngine, thenUse: Bool = false) {
        guard jobs[e.rawValue] == nil else { return }
        hearing[e] = .fetching(nil)
        run(e.rawValue) { [weak self] in
            let show: @Sendable (Double) -> Void = { p in
                Task { @MainActor in if case .fetching? = self?.hearing[e] { self?.hearing[e] = .fetching(p) } }
            }
            switch e {
            case .qwen: try await QwenHearing.install(progress: show)
            case .apple: try await AppleHearing.install(SpeechLanguage.picked, progress: show)
            case .parakeet: await MainActor.run { VoiceEngine.shared.preload() }
            case .gemini: break
            }
        } done: { [weak self] problem in
            self?.hearing[e] = problem.map(EngineState.failed) ?? .absent(partly: true)
            let known = self?.refresh()
            guard thenUse, problem == nil else { return }
            Task {
                await known?.value
                if self?.hearing[e] == .ready { Settings.shared.hearingEngine = e; self?.warm() }
            }
        }
    }

    func get(_ e: SpeakingEngine) {
        guard e == .kokoro, jobs["say." + e.rawValue] == nil else { Speaker.shared.preload(); return }
        speaking[e] = .fetching(nil)
        run("say." + e.rawValue) { [weak self] in
            try await Speaker.shared.installKokoro { p in
                if case .fetching? = self?.speaking[e] { self?.speaking[e] = .fetching(p) }
            }
        } done: { [weak self] problem in
            self?.speaking[e] = problem.map(EngineState.failed) ?? .absent(partly: true)
            self?.refresh()
        }
    }

    /// `done` gets the problem, or nil when it worked or was cancelled.
    private func run(_ id: String, _ work: @escaping @MainActor () async throws -> Void, done: @escaping @MainActor (String?) -> Void) {
        jobs[id] = Task { [weak self] in
            var problem: String?
            do { try await work() } catch is CancellationError {} catch {
                if !Task.isCancelled { problem = error.localizedDescription; Self.log.error("\(id, privacy: .public): \(error.localizedDescription, privacy: .public)") }
            }
            self?.jobs[id] = nil
            done(problem)
        }
    }

    /// Stops a download. What has arrived stays, so it can carry on later.
    func cancel(_ e: HearingEngine) { if let j = jobs[e.rawValue] { hearing[e] = .stopping; j.cancel() } }
    func cancel(_ e: SpeakingEngine) { if let j = jobs["say." + e.rawValue] { speaking[e] = .stopping; j.cancel() } }

    /// Deletes an engine's files; whatever used it goes back to the default.
    func remove(_ e: HearingEngine) {
        guard e == .qwen else { return }
        if Settings.shared.hearingEngine == e { Settings.shared.hearingEngine = .parakeet }
        hearing[e] = .fetching(nil)
        Task {
            await QwenHearing.shared.stop()
            try? FileManager.default.removeItem(at: QwenHearing.folder)
            hearing[e] = .absent(partly: false)
        }
    }

    func remove(_ e: SpeakingEngine) {
        guard e == .kokoro else { return }
        if Voice(Settings.shared.ttsVoice).engine == e { Settings.shared.ttsVoice = Voice.standard }
        Speaker.shared.removeKokoro()
        speaking[e] = .absent(partly: false)
    }

    // MARK: Hearing

    /// The engine picked in Settings, when it can be used.
    var chosen: HearingEngine {
        let e = Settings.shared.hearingEngine
        switch e {
        case .parakeet: return e
        case .qwen: return QwenHearing.supported && QwenHearing.installed() ? e : .parakeet
        case .apple: return AppleHearing.supported ? e : .parakeet
        case .gemini: return Settings.shared.hasKey(for: .gemini) ? e : .parakeet
        }
    }

    /// Gets the chosen engine ready, so the first phrase doesn't wait for it.
    func warm() {
        if chosen == .qwen { Task { try? await QwenHearing.shared.warm() } }
    }

    /// Reads a phrase with an engine other than Parakeet.
    func read(_ samples: [Float], with e: HearingEngine, language: String?) async throws -> String {
        let l = language.flatMap { e.knows($0) ? $0 : nil }
        switch e {
        case .qwen: return try await QwenHearing.shared.text(samples, language: l, hints: Self.hints())
        case .apple: return try await AppleHearing.text(samples, language: l, hints: Self.hints())
        case .gemini: return try await GeminiVoice.text(samples, language: l, hints: Self.names())
        case .parakeet: return ""
        }
    }

    func fell(back why: String?) { if fellBack != why { fellBack = why } }

    /// Names worth expecting: the agents', and the apps that are open. The app names stay on this Mac.
    static func hints() -> [String] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return Array((names() + apps).reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }.prefix(40))
    }
    static func names() -> [String] {
        [Brand.appName] + Crew.shared.agents.filter { !$0.id.hasPrefix("plugin-") }.map(\.name)
    }
}

/// A voice by the name it is saved under. Phonon's are bare ("en_gb_Maeve"), as they were when it was the only engine; the
/// others say whose they are ("kokoro:af_heart"). "system:" alone means the best macOS voice there is.
struct Voice: Equatable {
    let engine: SpeakingEngine, name: String
    static let standard = "en_gb_Maeve"

    init(_ id: String) {
        if let colon = id.firstIndex(of: ":"), let e = SpeakingEngine(rawValue: String(id[..<colon])) {
            engine = e; name = String(id[id.index(after: colon)...])
        } else { engine = .phonon; name = id }
    }
    init(_ e: SpeakingEngine, _ n: String) { engine = e; name = n }

    var id: String { engine == .phonon ? name : "\(engine.rawValue):\(name)" }

    /// "Maeve, British": how a picker shows it.
    var label: String {
        let parts = name.split(separator: "_").map(String.init)
        switch engine {
        case .phonon:
            guard parts.count >= 3 else { return name }
            return parts[2...].joined(separator: " ").capitalized + (parts[1] == "gb" ? ", British" : parts[1] == "us" ? ", American" : "")
        case .kokoro:
            guard parts.count == 2, parts[0].count == 2 else { return name }
            return parts[1].capitalized + (parts[0].hasPrefix("b") ? ", British" : ", American")
        case .system: return name.isEmpty ? "Best installed" : Speaker.systemVoice(name)?.name ?? "A voice that is gone"
        case .gemini: return name
        }
    }

    /// The one an engine starts with.
    static func first(of e: SpeakingEngine) -> Voice {
        switch e {
        case .phonon: return Voice(standard)
        case .kokoro: return Voice(e, "af_heart")
        case .system: return Voice(e, "")
        case .gemini: return Voice(e, "Kore")
        }
    }
}
