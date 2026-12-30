import AppKit
import Foundation
import Security

enum TrustMode: String, CaseIterable, Identifiable {
    /// Irreversible or outward actions (send, delete, purchase-like clicks, risky shell) wait for one keystroke.
    case askFirst
    /// Everything runs immediately except a small hard-deny list (passwords, keychain, system security).
    case autonomous
    /// Looks, reads and plans, and shows on screen what it would touch, but changes nothing (see `DryRun`).
    case dryRun

    var id: String { rawValue }
    var label: String {
        switch self {
        case .askFirst: return "Ask before irreversible actions"
        case .autonomous: return "Full autonomy"
        case .dryRun: return "Dry run"
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    /// Details of the ones after OpenAI are in `ModelCatalog`.
    enum Provider: String, CaseIterable { case anthropic, openai, chatgpt, gemini, openrouter, ollama, lmstudio, custom }

    /// Claude and OpenAI models. The other providers' models come from their servers (`ModelCatalog`).
    static let allModels: [(id: String, label: String)] = [
        ("claude-opus-5-6", "Claude Opus 5.6 — smartest"),
        ("claude-sonnet-5-6", "Claude Sonnet 5.6 — faster, cheaper"),
        ("claude-haiku-5-5", "Claude Haiku 5.5 — fastest"),
        // The 5.6 models need 30-day data retention, which some organizations have turned off.
        ("claude-opus-5-5", "Claude Opus 5.5 — previous"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5 — previous"),
        ("gpt-6.3-astra", "GPT-6.3 Astra — OpenAI's smartest"),
        ("gpt-6.2-sol", "GPT-6.2 Sol — balanced"),
        ("gpt-6.1-terra", "GPT-6.1 Terra — fast"),
        ("gpt-6-luna", "GPT-6 Luna — cheapest"),
    ]

    /// The maker's model, in a word: "Claude".
    static func family(_ model: String) -> String {
        switch provider(of: model) {
        case .anthropic: "Claude"
        case .openai: "OpenAI"
        case .chatgpt: "ChatGPT"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        case .ollama, .lmstudio, .custom: "On this Mac"
        }
    }

    static func provider(of model: String) -> Provider {
        let m = model.lowercased()
        // "ollama/qwen2.5": the provider is written in front.
        if let slash = m.firstIndex(of: "/"), let p = Provider(rawValue: String(m[..<slash])), p.isOther { return p }
        if m.hasPrefix("gpt") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") || m.hasPrefix("chatgpt") || m.hasPrefix("openai/") { return .openai }
        return .anthropic
    }

    /// Models whose provider is ready (Claude's and OpenAI's when none is, so the picker is never empty).
    static var models: [(id: String, label: String)] {
        let s = Settings.shared, catalog = ModelCatalog.shared
        var list = allModels.filter { s.hasKey(for: provider(of: $0.id)) }
        for p in Provider.others where s.hasKey(for: p) {
            var rows = catalog.rows(p)
            // The model in use stays in the list even if it was hidden or its server hasn't been read yet.
            if provider(of: s.model) == p, !rows.contains(where: { $0.id == s.model }) { rows.insert((s.model, catalog.name(s.model)), at: 0) }
            list += rows
        }
        return list.isEmpty ? allModels : list
    }

    /// Picker label without the tagline.
    static func shortLabel(_ id: String) -> String {
        if provider(of: id).isOther { return ModelCatalog.shared.name(id) }
        return allModels.first { $0.id == id }?.label.components(separatedBy: " —").first ?? id
    }

    /// The provider to use when a call doesn't name one: the default model's, if it is ready.
    var preferredProvider: Provider { Self.preferred(model, ready: hasKey) }

    static func preferred(_ model: String, ready: (Provider) -> Bool) -> Provider {
        let p = provider(of: model)
        return ready(p) ? p : Provider.allCases.first(where: ready) ?? p
    }

    /// 0 = smart, 1 = balanced, 2 = cheap.
    static func tier(of id: String) -> Int {
        let m = ModelCatalog.bare(id).lowercased().replacingOccurrences(of: "gemini", with: "")
        if ["cheap", "haiku", "luna", "nano", "mini", "lite", "helium"].contains(where: m.contains) { return 2 }
        return ["balanced", "sonnet", "sol", "terra", "neon", "flash", "hydrogen"].contains(where: m.contains) ? 1 : 0
    }

    /// Maps a model id (or the aliases "cheap" / "balanced" / "smart") to one that can run with the providers that are ready.
    /// A model whose provider isn't becomes the same tier on the user's own provider.
    func resolve(_ id: String) -> String { Self.resolve(id, preferred: model, ready: hasKey, catalog: .shared) }

    static func resolve(_ id: String, preferred: String, ready: (Provider) -> Bool, catalog: ModelCatalog) -> String {
        let alias = ["cheap", "balanced", "smart"].contains(id)
        if !alias, ready(provider(of: id)) { return id }
        let p = Self.preferred(preferred, ready: ready)
        guard alias || ready(p) else { return id }
        switch p {
        case .anthropic: return ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"][tier(of: id)]
        case .openai: return ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna"][tier(of: id)]
        default: return (alias ? nil : catalog.same(id, on: p)) ?? catalog.pick(tier(of: id), p, preferred: preferred)
        }
    }

    /// Whether a provider can be used: it has a key, or it was set up here (the ChatGPT plan and the user's own servers; Ollama and LM Studio also when the default model names them).
    func hasKey(for p: Provider) -> Bool {
        switch p {
        case .anthropic: return hasAPIKey
        case .openai: return hasOpenAIKey
        case .gemini, .openrouter: return hasOtherKey(p)
        case .ollama, .lmstudio: return ModelCatalog.shared.isConnected(p) || Self.provider(of: model) == p
        case .chatgpt, .custom: return ModelCatalog.shared.isConnected(p)
        }
    }
    /// nil when the provider can't be used; empty for the user's own server when it needs none.
    func key(for p: Provider) -> String? {
        switch p {
        case .anthropic: return apiKey
        case .openai: return openAIKey
        case .gemini, .openrouter: return otherKey(p)
        case .chatgpt: return hasKey(for: p) ? "" : nil   // Codex signs in by itself
        case .ollama, .lmstudio, .custom: return hasKey(for: p) ? otherKey(p) ?? "" : nil
        }
    }
    /// The key for whatever provider `model` resolves to.
    func key(forModel model: String) -> String? { key(for: Self.provider(of: resolve(model))) }
    /// True when at least one provider can be used.
    var hasAnyKey: Bool { Provider.allCases.contains(where: hasKey) }

    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var effort: String { didSet { d.set(effort, forKey: "effort") } }
    @Published var trust: TrustMode { didSet { d.set(trust.rawValue, forKey: "trust") } }
    /// Seatbelt sandbox for agents' commands and scripts (per-agent override in the agent's settings).
    @Published var sandbox: Sandbox.Level { didSet { d.set(sandbox.rawValue, forKey: "sandbox") } }
    @Published var allowScreenshots: Bool { didSet { d.set(allowScreenshots, forKey: "allowScreenshots") } }
    @Published var speakReplies: Bool { didSet { d.set(speakReplies, forKey: "speakReplies") } }
    /// Which engine turns speech into text (see `HearingEngine`).
    @Published var hearingEngine: HearingEngine { didSet { d.set(hearingEngine.rawValue, forKey: "hearingEngine") } }
    /// "auto" or the code of the language the user speaks (see `SpeechLanguage`).
    @Published var speechLanguage: String { didSet { d.set(speechLanguage, forKey: "speechLanguage") } }
    @Published var webSearch: Bool { didSet { d.set(webSearch, forKey: "webSearch") } }
    /// Resume agent runs and board tasks that a crash, quit or reboot interrupted.
    @Published var resumeInterrupted: Bool { didSet { d.set(resumeInterrupted, forKey: "resumeInterrupted") } }
    /// The voice for replies, by any engine's name for it (see `Voice`).
    @Published var ttsVoice: String { didSet { d.set(ttsVoice, forKey: "ttsVoice") } }
    /// Every agent speaks in `ttsVoice`. Off, each has a voice of its own (see `AgentVoices`).
    @Published var oneVoice: Bool { didSet { d.set(oneVoice, forKey: "oneVoice") } }
    /// On overload / rate limits, continue the turn on the next model down (Opus → Sonnet → Haiku).
    @Published var autoFallback: Bool { didSet { d.set(autoFallback, forKey: "autoFallback") } }
    /// Keep a long chat's prompt cache warm for this many minutes after the agent finishes (0 = off).
    @Published var keepWarmMinutes: Int { didSet { d.set(keepWarmMinutes, forKey: "keepWarmMinutes") } }
    /// "system", "light" or "dark". Applied app-wide, so every window and panel follows it at once.
    @Published var appearance: String { didSet { d.set(appearance, forKey: "appearance"); Self.applyAppearance(appearance) } }

    static func applyAppearance(_ mode: String) {
        DispatchQueue.main.async {
            NSApp.appearance = mode == "light" ? NSAppearance(named: .aqua) : mode == "dark" ? NSAppearance(named: .darkAqua) : nil
        }
    }

    /// Next model to try when one is overloaded or rate-limited.
    static func fallback(after model: String) -> String? {
        if provider(of: model).isOther { return ModelCatalog.shared.fallback(after: model) }
        if provider(of: model) == .openai {
            if model.contains("astra") { return "gpt-6.2-sol" }
            if model.contains("sol") { return "gpt-6.1-terra" }
            if model.contains("terra") { return "gpt-6-luna" }
            return nil
        }
        if model.contains("fable") || model.contains("mythos") { return "claude-opus-5-6" }
        if model.contains("opus") { return "claude-sonnet-5-6" }
        if model.contains("sonnet") { return "claude-haiku-5-5" }
        return nil
    }

    /// Before there were several engines, a switch turned the neural voice off; that meant the best macOS voice.
    static func savedVoice(_ voice: String?, neural: Bool?) -> String {
        if neural == false, voice.map({ Voice($0).engine == .phonon }) ?? true { return Voice(.system, "").id }
        return voice ?? Voice.standard
    }

    /// A setting as it was made in SquadDive (or when it was started). macOS would also look among the settings all apps share,
    /// which any command can write.
    private static func own(_ key: String) -> String? {
        let d = UserDefaults.standard
        return (d.volatileDomain(forName: UserDefaults.argumentDomain)[key] ?? Bundle.main.bundleIdentifier.flatMap { d.persistentDomain(forName: $0) }?[key]) as? String
    }

    private init() {
        model = d.string(forKey: "model") ?? "claude-opus-5-6"
        effort = d.string(forKey: "effort") ?? "low"
        // Full autonomy by default; the hard-deny list, the sandbox and the vault still apply.
        trust = TrustMode(rawValue: Self.own("trust") ?? "") ?? .autonomous
        sandbox = Sandbox.Level(rawValue: Self.own("sandbox") ?? "") ?? .guarded
        allowScreenshots = d.object(forKey: "allowScreenshots") as? Bool ?? true
        speakReplies = d.object(forKey: "speakReplies") as? Bool ?? true
        hearingEngine = HearingEngine(rawValue: d.string(forKey: "hearingEngine") ?? "") ?? .parakeet
        speechLanguage = d.string(forKey: "speechLanguage") ?? SpeechLanguage.automatic
        webSearch = d.object(forKey: "webSearch") as? Bool ?? true
        resumeInterrupted = d.object(forKey: "resumeInterrupted") as? Bool ?? true
        ttsVoice = Self.savedVoice(d.string(forKey: "ttsVoice"), neural: d.object(forKey: "neuralVoice") as? Bool)
        oneVoice = d.bool(forKey: "oneVoice")
        autoFallback = d.object(forKey: "autoFallback") as? Bool ?? true
        keepWarmMinutes = d.object(forKey: "keepWarmMinutes") as? Int ?? 15
        appearance = d.string(forKey: "appearance") ?? "system"
    }

    // MARK: API key (macOS Keychain; never written to disk in plain text)

    private var cachedKey: String?

    /// .env files checked for ANTHROPIC_API_KEY / SQUADDIVE_ANTHROPIC_KEY, in order.
    var envFiles: [URL] {
        var out: [URL] = []
        if let project = Bundle.main.object(forInfoDictionaryKey: "SquadDiveProjectDir") as? String, !project.isEmpty {
            out.append(URL(fileURLWithPath: project).appendingPathComponent(".env"))
            out.append(URL(fileURLWithPath: project).appendingPathComponent("app/.env"))
        }
        out.append(Brand.dataDir.appendingPathComponent(".env"))
        return out
    }

    /// Reads the key from the environment or a .env file — no Keychain prompt.
    private func keyFromEnvironment(_ names: [String] = Provider.anthropic.keyNames) -> (String, String)? {
        let env = ProcessInfo.processInfo.environment
        for name in names {
            if let v = env[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return (v, "$\(name)") }
        }
        for f in envFiles {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) {
                var l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("export ") { l = String(l.dropFirst(7)) }
                guard let eq = l.firstIndex(of: "=") else { continue }
                let name = l[..<eq].trimmingCharacters(in: .whitespaces)
                guard names.contains(name) else { continue }
                let v = l[l.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if !v.isEmpty { return (v, f.path) }
            }
        }
        return nil
    }

    /// The key from the environment or a .env file only — never touches the Keychain (no prompt).
    var envAPIKey: String? { keyFromEnvironment()?.0 }

    var apiKey: String? {
        if let (k, _) = keyFromEnvironment() { return k }
        if let cachedKey { return cachedKey }
        guard let key = readKeychain() else { return nil }
        cachedKey = key
        // An item created by another tool (e.g. `security add-generic-password`) makes macOS ask on every read.
        // Re-saving it from SquadDive makes SquadDive the owner, so later reads are silent (the signature is stable).
        if !d.bool(forKey: "keyOwnedBySquadDive") {
            if saveAPIKey(key) { d.set(true, forKey: "keyOwnedBySquadDive") }
        }
        return key
    }

    private func readKeychain(account: String = Brand.keychainAccount) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    var hasAPIKey: Bool {
        if cachedKey != nil || keyFromEnvironment() != nil { return true }
        // Check existence without reading the secret (no Keychain prompt).
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: Brand.keychainAccount,
            kSecReturnAttributes as String: true,
        ]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    @discardableResult
    func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: Brand.keychainAccount,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrLabel as String] = "\(Brand.appName) — Anthropic API key"
        let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        if ok { cachedKey = trimmed; d.set(true, forKey: "keyOwnedBySquadDive") }
        objectWillChange.send()
        return ok
    }

    // MARK: OpenAI key (same rules: environment / .env first, then the Keychain)

    private var cachedOpenAIKey: String?

    var openAIKey: String? {
        if let (k, _) = keyFromEnvironment(Provider.openai.keyNames) { return k }
        if let cachedOpenAIKey { return cachedOpenAIKey }
        guard let key = readKeychain(account: Brand.openAIKeychainAccount) else { return nil }
        cachedOpenAIKey = key
        return key
    }

    var hasOpenAIKey: Bool {
        if cachedOpenAIKey != nil || keyFromEnvironment(Provider.openai.keyNames) != nil { return true }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: Brand.openAIKeychainAccount,
            kSecReturnAttributes as String: true,
        ]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    @discardableResult
    func saveOpenAIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: Brand.openAIKeychainAccount,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrLabel as String] = "\(Brand.appName) — OpenAI API key"
        let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        if ok { cachedOpenAIKey = trimmed }
        objectWillChange.send()
        return ok
    }

    // MARK: Other providers' keys (same rules)

    /// Keychain lookups already made: the key, "" for one that exists but wasn't read, nil for none.
    private var otherKeys: [Provider: String?] = [:]
    private let otherLock = NSLock()

    private func item(_ p: Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Brand.keychainService,
         kSecAttrAccount as String: p == .anthropic ? Brand.keychainAccount : p == .openai ? Brand.openAIKeychainAccount : "\(p.rawValue)-api-key"]
    }

    /// Where the key in use came from, for Settings ("" = there is none).
    func keySource(for p: Provider) -> String {
        if let (_, src) = keyFromEnvironment(p.keyNames) { return src }
        return isStored(p) ? "Keychain" : ""
    }

    /// Whether the Keychain holds a key for it, in use or not: one in the environment or a .env file goes first.
    func isStored(_ p: Provider) -> Bool {
        if p.isOther { return keyFromEnvironment(p.keyNames) == nil && hasOtherKey(p) }
        var q = item(p); q[kSecReturnAttributes as String] = true
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    private func hasOtherKey(_ p: Provider) -> Bool {
        if keyFromEnvironment(p.keyNames) != nil { return true }
        return otherLock.withLock {
            if let known = otherKeys[p] { return known != nil }
            var q = item(p); q[kSecReturnAttributes as String] = true
            var out: AnyObject?
            let there = SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
            otherKeys[p] = .some(there ? "" : nil)
            return there
        }
    }

    private func otherKey(_ p: Provider) -> String? {
        if let (k, _) = keyFromEnvironment(p.keyNames) { return k }
        guard hasOtherKey(p) else { return nil }
        return otherLock.withLock {
            if let k = otherKeys[p] ?? nil, !k.isEmpty { return k }
            let k = readKeychain(account: "\(p.rawValue)-api-key")
            if let k { otherKeys[p] = .some(k) }
            return k
        }
    }

    @discardableResult
    func saveKey(_ key: String, for p: Provider) -> Bool {
        if p == .anthropic { return saveAPIKey(key) }
        if p == .openai { return saveOpenAIKey(key) }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        SecItemDelete(item(p) as CFDictionary)
        var add = item(p)
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrLabel as String] = "\(Brand.appName) — \(p.label) API key"
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        otherLock.withLock { otherKeys[p] = .some(trimmed) }
        DispatchQueue.main.async { self.objectWillChange.send() }
        return true
    }

    /// A key in the environment or a .env file is the user's to remove.
    func removeKey(for p: Provider) {
        SecItemDelete(item(p) as CFDictionary)
        switch p {
        case .anthropic: cachedKey = nil
        case .openai: cachedOpenAIKey = nil
        default: otherLock.withLock { otherKeys[p] = .some(nil) }
        }
        DispatchQueue.main.async { self.objectWillChange.send() }
    }
}
