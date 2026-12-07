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

    static let models: [(id: String, label: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5 — smartest"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5 — faster, cheaper"),
        ("claude-haiku-5-5", "Claude Haiku 5.5 — fastest"),
    ]

    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var effort: String { didSet { d.set(effort, forKey: "effort") } }
    @Published var trust: TrustMode { didSet { d.set(trust.rawValue, forKey: "trust") } }
    /// Seatbelt sandbox for agent shell commands (per-agent override in the agent's settings).
    @Published var sandbox: Sandbox.Level { didSet { d.set(sandbox.rawValue, forKey: "sandbox") } }
    @Published var allowScreenshots: Bool { didSet { d.set(allowScreenshots, forKey: "allowScreenshots") } }
    @Published var speakReplies: Bool { didSet { d.set(speakReplies, forKey: "speakReplies") } }
    @Published var neuralVoice: Bool { didSet { d.set(neuralVoice, forKey: "neuralVoice") } }
    @Published var webSearch: Bool { didSet { d.set(webSearch, forKey: "webSearch") } }
    /// Resume agent runs and board tasks that a crash, quit or reboot interrupted.
    @Published var resumeInterrupted: Bool { didSet { d.set(resumeInterrupted, forKey: "resumeInterrupted") } }
    @Published var ttsVoice: String { didSet { d.set(ttsVoice, forKey: "ttsVoice") } }
    /// On overload / rate limits, continue the turn on the next model down (Opus → Sonnet → Haiku).
    @Published var autoFallback: Bool { didSet { d.set(autoFallback, forKey: "autoFallback") } }
    /// Keep a long chat's prompt cache warm for this many minutes after the agent finishes (0 = off).
    @Published var keepWarmMinutes: Int { didSet { d.set(keepWarmMinutes, forKey: "keepWarmMinutes") } }

    /// Next model to try when one is overloaded or rate-limited.
    static func fallback(after model: String) -> String? {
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
        webSearch = d.object(forKey: "webSearch") as? Bool ?? true
        resumeInterrupted = d.object(forKey: "resumeInterrupted") as? Bool ?? true
        ttsVoice = d.string(forKey: "ttsVoice") ?? "en_gb_Maeve"
        autoFallback = d.object(forKey: "autoFallback") as? Bool ?? true
        keepWarmMinutes = d.object(forKey: "keepWarmMinutes") as? Int ?? 15
    }

    // MARK: API key (macOS Keychain; never written to disk in plain text)

    private var cachedKey: String?

    /// Where the API key came from (shown in Settings).
    @Published private(set) var keySource = ""

    /// .env files checked for ANTHROPIC_API_KEY / FRIDAY_ANTHROPIC_KEY, in order.
    var envFiles: [URL] {
        var out: [URL] = []
        if let project = Bundle.main.object(forInfoDictionaryKey: "FridayProjectDir") as? String, !project.isEmpty {
            out.append(URL(fileURLWithPath: project).appendingPathComponent(".env"))
            out.append(URL(fileURLWithPath: project).appendingPathComponent("app/.env"))
        }
        out.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".friday/.env"))
        return out
    }

    /// Reads the key from the environment or a .env file — no Keychain prompt.
    private func keyFromEnvironment() -> (String, String)? {
        let env = ProcessInfo.processInfo.environment
        for name in ["FRIDAY_ANTHROPIC_KEY", "ANTHROPIC_API_KEY"] {
            if let v = env[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return (v, "$\(name)") }
        }
        for f in envFiles {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) {
                var l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("export ") { l = String(l.dropFirst(7)) }
                guard let eq = l.firstIndex(of: "=") else { continue }
                let name = l[..<eq].trimmingCharacters(in: .whitespaces)
                guard name == "ANTHROPIC_API_KEY" || name == "FRIDAY_ANTHROPIC_KEY" else { continue }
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
        // Re-saving it from Friday makes Friday the owner, so later reads are silent (the signature is stable).
        if !d.bool(forKey: "keyOwnedByFriday") {
            if saveAPIKey(key) { d.set(true, forKey: "keyOwnedByFriday") }
        }
        return key
    }

    private func readKeychain() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Brand.keychainService,
            kSecAttrAccount as String: Brand.keychainAccount,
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
            || !(ProcessInfo.processInfo.environment["FRIDAY_ANTHROPIC_KEY"] ?? "").isEmpty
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
        if ok { cachedKey = trimmed; d.set(true, forKey: "keyOwnedByFriday") }
        objectWillChange.send()
        return ok
    }
}
