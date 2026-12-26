import AppKit
import Foundation
import Security

enum TrustMode: String, CaseIterable, Identifiable {
    /// Irreversible or outward actions (send, delete, purchase-like clicks, risky shell) wait for one keystroke.
    case askFirst
    /// Everything runs immediately except a small hard-deny list (passwords, keychain, system security).
    case autonomous

    var id: String { rawValue }
    var label: String {
        switch self {
        case .askFirst: return "Ask before irreversible actions"
        case .autonomous: return "Full autonomy"
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    enum Provider: String { case anthropic, openai
        var label: String { self == .anthropic ? "Anthropic" : "OpenAI" }
    }

    /// Every model SquadDive can run, both providers. Pickers show only the ones whose provider has a key (`models`).
    static let allModels: [(id: String, label: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5 — smartest"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5 — faster, cheaper"),
        ("claude-haiku-5-5", "Claude Haiku 5.5 — fastest"),
        ("gpt-6.3-astra", "GPT-6.3 Astra — OpenAI's smartest"),
        ("gpt-6.2-sol", "GPT-6.2 Sol — balanced"),
        ("gpt-6.1-terra", "GPT-6.1 Terra — fast"),
        ("gpt-6-luna", "GPT-6 Luna — cheapest"),
    ]

    static func provider(of model: String) -> Provider {
        let m = model.lowercased()
        if m.hasPrefix("gpt") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") || m.hasPrefix("chatgpt") || m.hasPrefix("openai/") { return .openai }
        return .anthropic
    }

    /// Models whose provider has a key (all of them when no key is set yet, so the picker is never empty).
    static var models: [(id: String, label: String)] {
        let s = Settings.shared
        let have = Set([s.hasAPIKey ? Provider.anthropic : nil, s.hasOpenAIKey ? Provider.openai : nil].compactMap { $0 })
        let list = allModels.filter { have.contains(provider(of: $0.id)) }
        return list.isEmpty ? allModels : list
    }

    /// Picker label without the tagline.
    static func shortLabel(_ id: String) -> String {
        allModels.first { $0.id == id }?.label.components(separatedBy: " —").first ?? id
    }

    /// The provider to use when a call doesn't name one: the default model's, if it has a key.
    var preferredProvider: Provider {
        let p = Self.provider(of: model)
        if hasKey(for: p) { return p }
        return hasKey(for: .anthropic) ? .anthropic : (hasKey(for: .openai) ? .openai : p)
    }

    /// Maps a model id (or the aliases "cheap" / "balanced" / "smart") to one that can run with the keys present.
    /// A model whose provider has no key becomes the same tier on the other provider.
    func resolve(_ id: String) -> String {
        let tierOf: (String) -> Int = { m in
            let m = m.lowercased()
            if m == "cheap" || m.contains("haiku") || m.contains("luna") || m.contains("nano") || m.contains("mini") { return 2 }
            if m == "balanced" || m.contains("sonnet") || m.contains("sol") || m.contains("terra") { return 1 }
            return 0
        }
        let table: [Provider: [String]] = [.anthropic: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"],
                                           .openai: ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna"]]
        if ["cheap", "balanced", "smart"].contains(id) { return table[preferredProvider]![tierOf(id)] }
        let p = Self.provider(of: id)
        if hasKey(for: p) { return id }
        let other: Provider = p == .anthropic ? .openai : .anthropic
        return hasKey(for: other) ? table[other]![tierOf(id)] : id
    }

    func hasKey(for p: Provider) -> Bool { p == .anthropic ? hasAPIKey : hasOpenAIKey }
    func key(for p: Provider) -> String? { p == .anthropic ? apiKey : openAIKey }
    /// The key for whatever provider `model` resolves to.
    func key(forModel model: String) -> String? { key(for: Self.provider(of: resolve(model))) }
    /// True when at least one provider has a key.
    var hasAnyKey: Bool { hasAPIKey || hasOpenAIKey }

    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var effort: String { didSet { d.set(effort, forKey: "effort") } }
    @Published var trust: TrustMode { didSet { d.set(trust.rawValue, forKey: "trust") } }
    /// Seatbelt sandbox for agent shell commands (per-agent override in the agent's settings).
    @Published var sandbox: Sandbox.Level { didSet { d.set(sandbox.rawValue, forKey: "sandbox") } }
    @Published var allowScreenshots: Bool { didSet { d.set(allowScreenshots, forKey: "allowScreenshots") } }
    @Published var speakReplies: Bool { didSet { d.set(speakReplies, forKey: "speakReplies") } }
    @Published var neuralVoice: Bool { didSet { d.set(neuralVoice, forKey: "neuralVoice") } }
    /// "auto" or the code of the language the user speaks (see `SpeechLanguage`).
    @Published var speechLanguage: String { didSet { d.set(speechLanguage, forKey: "speechLanguage") } }
    @Published var webSearch: Bool { didSet { d.set(webSearch, forKey: "webSearch") } }
    /// Resume agent runs and board tasks that a crash, quit or reboot interrupted.
    @Published var resumeInterrupted: Bool { didSet { d.set(resumeInterrupted, forKey: "resumeInterrupted") } }
    @Published var ttsVoice: String { didSet { d.set(ttsVoice, forKey: "ttsVoice") } }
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
        if provider(of: model) == .openai {
            if model.contains("astra") { return "gpt-6.2-sol" }
            if model.contains("sol") { return "gpt-6.1-terra" }
            if model.contains("terra") { return "gpt-6-luna" }
            return nil
        }
        if model.contains("fable") || model.contains("mythos") { return "claude-opus-5-5" }
        if model.contains("opus") { return "claude-sonnet-5-5" }
        if model.contains("sonnet") { return "claude-haiku-5-5" }
        return nil
    }

    private init() {
        model = d.string(forKey: "model") ?? "claude-opus-5-5"
        effort = d.string(forKey: "effort") ?? "low"
        // Full autonomy by default; the hard-deny list, the sandbox and the vault still apply.
        trust = TrustMode(rawValue: d.string(forKey: "trust") ?? "") ?? .autonomous
        sandbox = Sandbox.Level(rawValue: d.string(forKey: "sandbox") ?? "") ?? .guarded
        allowScreenshots = d.object(forKey: "allowScreenshots") as? Bool ?? true
        speakReplies = d.object(forKey: "speakReplies") as? Bool ?? true
        neuralVoice = d.object(forKey: "neuralVoice") as? Bool ?? true
        speechLanguage = d.string(forKey: "speechLanguage") ?? SpeechLanguage.automatic
        webSearch = d.object(forKey: "webSearch") as? Bool ?? true
        resumeInterrupted = d.object(forKey: "resumeInterrupted") as? Bool ?? true
        ttsVoice = d.string(forKey: "ttsVoice") ?? "en_gb_Maeve"
        autoFallback = d.object(forKey: "autoFallback") as? Bool ?? true
        keepWarmMinutes = d.object(forKey: "keepWarmMinutes") as? Int ?? 15
        appearance = d.string(forKey: "appearance") ?? "system"
    }

    // MARK: API key (macOS Keychain; never written to disk in plain text)

    private var cachedKey: String?

    /// Where the API key came from (shown in Settings).
    @Published private(set) var keySource = ""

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
    private func keyFromEnvironment(_ names: [String] = ["SQUADDIVE_ANTHROPIC_KEY", "ANTHROPIC_API_KEY"]) -> (String, String)? {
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
        if let (k, src) = keyFromEnvironment() {
            if keySource != src { DispatchQueue.main.async { self.keySource = src } }
            return k
        }
        if let cachedKey { return cachedKey }
        guard let key = readKeychain() else { return nil }
        cachedKey = key
        DispatchQueue.main.async { self.keySource = "Keychain" }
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

    private static let openAINames = ["SQUADDIVE_OPENAI_KEY", "OPENAI_API_KEY"]
    private var cachedOpenAIKey: String?
    @Published private(set) var openAIKeySource = ""

    var openAIKey: String? {
        if let (k, src) = keyFromEnvironment(Self.openAINames) {
            if openAIKeySource != src { DispatchQueue.main.async { self.openAIKeySource = src } }
            return k
        }
        if let cachedOpenAIKey { return cachedOpenAIKey }
        guard let key = readKeychain(account: Brand.openAIKeychainAccount) else { return nil }
        cachedOpenAIKey = key
        DispatchQueue.main.async { self.openAIKeySource = "Keychain" }
        return key
    }

    var hasOpenAIKey: Bool {
        if cachedOpenAIKey != nil || keyFromEnvironment(Self.openAINames) != nil { return true }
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
}
