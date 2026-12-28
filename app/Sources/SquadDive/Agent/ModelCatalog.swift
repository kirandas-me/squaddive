import Foundation

/// Providers whose models are named `provider/model` and listed by the provider itself: the user's ChatGPT plan (through
/// `CodexPlanClient`), and those reached through a chat-completions API (`CompatibleClient`): Gemini, OpenRouter, and servers
/// the user runs (Ollama, LM Studio, or any OpenAI-compatible address).
extension Settings.Provider {
    static let others: [Settings.Provider] = [.chatgpt, .gemini, .openrouter, .ollama, .lmstudio, .custom]
    var isOther: Bool { Self.others.contains(self) }
    /// Runs on hardware the user owns, so it needs no key and costs nothing.
    var isLocal: Bool { self == .ollama || self == .lmstudio }

    var label: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .chatgpt: return "ChatGPT plan"
        case .gemini: return "Gemini"
        case .openrouter: return "OpenRouter"
        case .ollama: return "Ollama"
        case .lmstudio: return "LM Studio"
        case .custom: return "Your server"
        }
    }

    /// Where requests go. Ollama's is the server's root (its own API sets the context size, the compatible one can't);
    /// the rest are the address `/chat/completions` hangs off.
    var defaultBase: String? {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .ollama: return "http://127.0.0.1:11434"
        case .lmstudio: return "http://127.0.0.1:1234"
        default: return nil
        }
    }
    var hasOwnAddress: Bool { isLocal || self == .custom }

    var keyNames: [String] {
        switch self {
        case .anthropic: return ["SQUADDIVE_ANTHROPIC_KEY", "ANTHROPIC_API_KEY"]
        case .openai: return ["SQUADDIVE_OPENAI_KEY", "OPENAI_API_KEY"]
        case .gemini: return ["SQUADDIVE_GEMINI_KEY", "GEMINI_API_KEY"]
        case .openrouter: return ["SQUADDIVE_OPENROUTER_KEY", "OPENROUTER_API_KEY"]
        case .lmstudio: return ["LM_API_TOKEN"]
        case .custom: return ["SQUADDIVE_CUSTOM_KEY"]
        default: return []
        }
    }
    var keyLink: String? {
        switch self {
        case .chatgpt: return "https://learn.chatgpt.com/docs/codex/cli"
        case .gemini: return "https://aistudio.google.com/apikey"
        case .openrouter: return "https://openrouter.ai/settings/keys"
        default: return nil
        }
    }
}

/// The models of the providers above, as their servers list them. Kept in ~/.squaddive/models.json so pickers can show
/// them without a network call; refreshed at launch, from Settings, and when a chat names a model it doesn't know yet.
final class ModelCatalog: ObservableObject, @unchecked Sendable {
    static let shared = ModelCatalog(file: Brand.dataDir.appendingPathComponent("models.json"))
    typealias Provider = Settings.Provider

    struct Model: Codable, Equatable, Identifiable {
        /// The id the server knows it by, without the provider prefix.
        var id: String
        var name: String?
        /// Tokens it can hold. For LM Studio, the context it is loaded with when it is loaded.
        var context: Int?
        var maxOutput: Int?
        /// nil = the server doesn't say.
        var tools: Bool?
        var vision: Bool?
        var thinks: Bool?
        var efforts: [String]?
        /// USD per million tokens: input, output, cached input. nil = unknown.
        var price: [Double]?
        /// An Ollama model that runs on Ollama's servers, not here.
        var hosted: Bool?
        var size: Int64?
        var created: Int?
        /// Typed in by the user because the server doesn't list its models.
        var manual: Bool?
        /// Offered in the pickers.
        var shown = true
    }

    struct Entry: Codable, Equatable { var base: String?; var models: [Model] = [] }
    struct Failure: Error, Equatable { let message: String }

    private let file: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    init(file: URL) {
        self.file = file
        entries = SafeStore.load(file) { $0.map() } ?? [:]
    }

    private func entry(_ p: Provider) -> Entry? { lock.withLock { entries[p.rawValue] } }

    /// Changes one provider's entry (nil removes it), saves, and tells the pickers.
    func update(_ p: Provider, _ change: (inout Entry?) -> Void) {
        let saved: (Data?, Bool) = lock.withLock {
            let old = entries[p.rawValue]
            change(&entries[p.rawValue])
            return (try? JSONEncoder().encode(entries), old != entries[p.rawValue])
        }
        guard saved.1 else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        SafeStore.write(saved.0, to: file)
        DispatchQueue.main.async { self.objectWillChange.send(); Settings.shared.objectWillChange.send() }
    }

    // MARK: Reading

    /// "ollama/qwen2.5" → "qwen2.5".
    static func bare(_ id: String) -> String {
        guard let slash = id.firstIndex(of: "/"), Settings.provider(of: id).isOther else { return id }
        return String(id[id.index(after: slash)...])
    }

    /// The user set this server up here (Check in Settings, or Use it in setup).
    func isConnected(_ p: Provider) -> Bool { entry(p).map { !$0.models.isEmpty } ?? false }
    func models(_ p: Provider) -> [Model] { entry(p)?.models ?? [] }
    func base(_ p: Provider) -> String? { entry(p)?.base ?? p.defaultBase }

    /// What is known about a model. A name without a tag finds the installed tag ("qwen2.5" → "qwen2.5:7b"), as people write it.
    func model(_ id: String) -> Model? {
        let list = models(Settings.provider(of: id)), name = Self.bare(id)
        return list.first { $0.id == name } ?? list.first { $0.id == name + ":latest" }
            ?? (name.contains(":") ? nil : list.first { $0.id.hasPrefix(name + ":") })
    }

    /// Picker rows for one provider: "qwen2.5:7b — on this Mac".
    func rows(_ p: Provider) -> [(id: String, label: String)] {
        models(p).filter(\.shown).map { m in
            var facts = [p == .chatgpt ? "your ChatGPT plan" : m.hosted == true ? "runs on Ollama's servers" : p.isLocal && Self.isThisMac(base(p)) ? "on this Mac" : ""]
            if m.tools == false { facts.append("chat only, can't use tools") }
            else if let c = m.context, c < Self.smallContext { facts.append("small context") }
            let detail = facts.filter { !$0.isEmpty }.joined(separator: ", ")
            return ("\(p.rawValue)/\(m.id)", Self.name(m) + (detail.isEmpty ? "" : " — \(detail)"))
        }
    }

    static func name(_ m: Model) -> String { m.name ?? (m.id.hasSuffix(":latest") ? String(m.id.dropLast(7)) : m.id) }
    func name(_ id: String) -> String { model(id).map(Self.name) ?? Self.bare(id) }

    /// An agent's instructions and tools alone take about 15,000 tokens.
    static let smallContext = 24_000

    /// USD per million tokens; nil when nobody told us, which is shown as unknown.
    func price(_ id: String) -> (Double, Double, Double)? {
        let p = Settings.provider(of: id), m = model(id)
        if p == .chatgpt { return (0, 0, 0) }   // paid for by the plan
        if p.isLocal { return m?.hosted == true || Self.bare(id).hasSuffix("cloud") ? nil : (0, 0, 0) }
        if p == .gemini { return Self.geminiPrice(Self.bare(id)) }
        guard let x = m?.price, x.count == 3 else { return nil }
        return (x[0], x[1], x[2])
    }

    /// Google's list prices (Gemini's model list carries none). Only models on the price page; any other is unknown.
    static func geminiPrice(_ id: String) -> (Double, Double, Double)? {
        switch id {
        case "gemini-4-carbon": return (4, 20, 0.20)
        case "gemini-4-neon": return (3, 15, 0.15)
        case "gemini-helium", "gemini-4-hydrogen": return (1.5, 7.5, 0.075)
        case "gemini-3.8-flash", "gemini-3.6-flash": return (1.5, 7.5, 0.15)   // the price from January 2027; half that before
        case "gemini-3.5-flash-lite": return (0.30, 2.5, 0.03)
        case "gemini-3.1-flash-lite": return (0.25, 1.5, 0.025)
        case "gemini-3.1-pro-preview": return (2, 12, 0.20)   // up to 200,000 tokens; double above
        case "gemini-3-flash-preview": return (0.50, 3, 0.05)
        case "gemini-2.5-flash-lite": return (0.10, 0.40, 0.01)
        default: return nil
        }
    }

    // MARK: Tiers

    /// Words in a maker's model names, from smartest to cheapest tier. The newest model with the word wins.
    private static let families: [String: [[String]]] = [
        "anthropic": [["opus"], ["sonnet"], ["haiku"]],
        "openai": [["astra"], ["sol", "terra"], ["luna", "terra"]],
        "google": [["carbon", "pro"], ["neon", "flash", "hydrogen"], ["flash-lite", "helium"]],
    ]

    private static func newest(_ words: [String], in models: [Model]) -> Model? {
        for w in words {
            let hits = models.filter { m in
                let parts = m.id.lowercased().split(whereSeparator: { "-/".contains($0) }).map(String.init)
                // Variants (":batch", "-pro", "-preview") only count when they were asked for by name.
                let extra = Set(["lite", "pro", "preview", "image", "cyber"]).subtracting(w.split(separator: "-").map(String.init))
                return !m.id.contains(":") && m.tools != false && Set(w.split(separator: "-").map(String.init)).isSubset(of: Set(parts)) && extra.isDisjoint(with: parts)
            }
            if let m = hits.max(by: { ($0.created ?? 0, $0.id) < ($1.created ?? 0, $1.id) }) { return m }
        }
        return nil
    }

    /// The model for a tier (0 smart, 1 balanced, 2 cheap), as a full id. `preferred` is the user's default model.
    /// A local server gets one model for every tier: swapping models in and out of memory costs more than it saves.
    func pick(_ tier: Int, _ p: Provider, preferred: String) -> String {
        let list = models(p)
        let mine = Settings.provider(of: preferred) == p ? preferred : nil
        func full(_ m: Model) -> String { "\(p.rawValue)/\(m.id)" }
        func family(_ maker: String, _ from: [Model]) -> Model? { Self.families[maker].flatMap { Self.newest($0[tier], in: from) } }
        switch p {
        case .gemini:
            // Before the list has loaded, the tier itself stands in; `info` swaps it for a real model.
            return family("google", list).map(full) ?? mine ?? list.first.map(full) ?? "gemini/\(["smart", "balanced", "cheap"][tier])"
        case .chatgpt:
            // The plan's own default stands in for a tier it doesn't offer.
            return family("openai", list).map(full) ?? mine ?? list.first.map(full) ?? "chatgpt/default"
        case .openrouter:
            // Stay with the maker the user picked; a maker without known tiers keeps the user's model.
            let maker = mine.map { Self.bare($0).components(separatedBy: "/")[0] } ?? "anthropic"
            return family(maker, list.filter { $0.id.hasPrefix(maker + "/") }).map(full) ?? mine
                ?? list.first { $0.shown && $0.tools != false }.map(full) ?? "openrouter/\(["smart", "balanced", "cheap"][tier])"
        default:
            let usable = list.filter { $0.shown && $0.tools != false && $0.hosted != true }
            return mine ?? (usable.max { ($0.size ?? 0) < ($1.size ?? 0) } ?? list.first { $0.shown } ?? list.first).map(full) ?? "\(p.rawValue)/"
        }
    }

    /// The same model from another provider, for one picked while its own had a key: "gpt-6-luna" on the ChatGPT plan, or
    /// "claude-opus-5-5" → "anthropic/claude-opus-5.5" on OpenRouter.
    func same(_ id: String, on p: Provider) -> String? {
        if p == .chatgpt { return models(p).contains { $0.id == Self.bare(id) } ? "chatgpt/\(Self.bare(id))" : nil }
        guard p == .openrouter else { return nil }
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return models(.openrouter).first { $0.id.contains("/") && plain($0.id.components(separatedBy: "/")[1]) == plain(id) && !$0.id.contains(":") }
            .map { "openrouter/\($0.id)" }
    }

    /// Next model down from the same maker when one is overloaded or rate-limited. A local server has nowhere to go.
    func fallback(after id: String) -> String? {
        let p = Settings.provider(of: id)
        guard [.chatgpt, .gemini, .openrouter].contains(p) else { return nil }
        let maker = p == .chatgpt ? "openai" : p == .gemini ? "google" : Self.bare(id).components(separatedBy: "/")[0]
        guard let words = Self.families[maker] else { return nil }
        let list = models(p).filter { p != .openrouter || $0.id.hasPrefix(maker + "/") }
        let tier = Settings.tier(of: id)
        return ((tier + 1)..<max(words.count, tier + 1)).compactMap { Self.newest(words[$0], in: list) }
            .map { "\(p.rawValue)/\($0.id)" }.first { $0 != id }
    }

    // MARK: Addresses

    /// Checks an address the user typed: https, or plain http only where the traffic stays on this Mac or the local network.
    static func address(_ typed: String) -> Result<URL, Failure> {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") { s.removeLast("/chat/completions".count) }
        if !s.contains("://") {
            let host = URLComponents(string: "http://" + s)?.host ?? ""
            s = (isPrivate(host) ? "http://" : "https://") + s
        }
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, let url = c.url else {
            return .failure(.init(message: "That isn't a web address. It looks like https://example.com/v1."))
        }
        guard c.user == nil, c.password == nil, c.query == nil else {
            return .failure(.init(message: "Leave keys and passwords out of the address. The key has its own field."))
        }
        guard scheme == "https" || isPrivate(host) else {
            return .failure(.init(message: "Use https for a server outside your own network, so your key and chats can't be read on the way."))
        }
        return .success(url)
    }

    /// This Mac, a private address (RFC 1918, link-local, IPv6 unique local) or a Bonjour name.
    static func isPrivate(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, h, &v4) == 1 {
            let a = UInt32(bigEndian: v4.s_addr)
            return a >> 24 == 127 || a >> 24 == 10 || a >> 20 == 0xAC1 || a >> 16 == 0xC0A8 || a >> 16 == 0xA9FE
        }
        if inet_pton(AF_INET6, h, &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            return b == Array(repeating: 0, count: 15) + [1] || b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80)
        }
        return false
    }

    static func isThisMac(_ base: String?) -> Bool {
        guard let h = base.flatMap({ URLComponents(string: $0)?.host })?.lowercased() else { return false }
        return h == "localhost" || h == "[::1]" || h == "::1" || (h.hasPrefix("127.") && isPrivate(h))
    }

    // MARK: Fetching

    /// Never follows a redirect: a key goes only to the address it was entered for.
    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private static func get(_ url: String, headers: [String: String] = [:], json: [String: Any]? = nil, timeout: TimeInterval = 15) async throws -> (Int, Data) {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let json { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: json) }
        let (d, resp) = try await session.data(for: r)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    /// Asks a server for its models. Returns the address that answered (a custom one may need "/v1" added).
    static func fetch(_ p: Provider, base: String, key: String?, timeout: TimeInterval = 15) async throws -> (models: [Model], base: String) {
        let bearer = key.map { ["Authorization": "Bearer \($0)"] } ?? [:]
        func ok(_ r: (Int, Data)) throws -> Data {
            if (200..<300).contains(r.0) { return r.1 }
            let why = CompatibleClient.errorMessage(r.1, status: r.0)
            // Gemini answers a bad key with 400, in different words for its older keys and its newer ones.
            if [401, 403].contains(r.0) || ["api key", "auth key"].contains(where: why.localizedCaseInsensitiveContains) {
                throw Failure(message: key == nil ? "\(p.label) wants a key." : "\(p.label) didn't accept this key. Copy it again, or make a new one.\(p == .gemini ? " A key made just now can take a minute to work." : "")")
            }
            throw Failure(message: "\(p.label) answered with error \(r.0): \(why.prefix(200))")
        }
        do {
            switch p {
            case .gemini:
                let native = base.replacingOccurrences(of: "/openai", with: "")
                return (parse(p, try ok(await get("\(native)/models?pageSize=1000", headers: ["x-goog-api-key": key ?? ""], timeout: timeout))), base)
            case .openrouter:
                // The model list is public, so the key gets its own check.
                if key != nil { _ = try ok(await get("\(base)/key", headers: bearer, timeout: timeout)) }
                return (parse(p, try ok(await get("\(base)/models", timeout: timeout))), base)
            case .ollama:
                var models: [Model] = []
                for m in parse(p, try ok(await get("\(base)/api/tags", timeout: timeout))) {
                    // Older servers leave abilities out of the list; each model's own page has them.
                    if m.tools == nil, let (s, d) = try? await get("\(base)/api/show", json: ["model": m.id], timeout: timeout), s == 200 {
                        if let x = withOllamaDetails(m, d) { models.append(x) }
                    } else { models.append(m) }
                }
                return (models, base)
            case .lmstudio:
                // Its own list says what each model can do and how it is loaded; versions before 0.4 have only the older one.
                for path in ["/api/v1/models", "/api/v0/models"] {
                    let r = try await get(base + path, headers: bearer, timeout: timeout)
                    if r.0 == 404 { continue }
                    let found = parse(p, try ok(r))
                    if !found.isEmpty || path.contains("v0") { return (found, base) }
                }
                return ([], base)
            default:
                let r = try await get("\(base)/models", headers: bearer, timeout: timeout)
                if r.0 == 404 || (200..<300).contains(r.0) && parse(p, r.1).isEmpty, !base.hasSuffix("/v1") {
                    let v1 = try await get("\(base)/v1/models", headers: bearer, timeout: timeout)
                    if (200..<300).contains(v1.0) { return (parse(p, v1.1), base + "/v1") }
                }
                if r.0 == 404 || r.0 == 405 { return ([], base) }   // works without a list; the user types the model's name
                return (parse(p, try ok(r)), base)
            }
        } catch let e as URLError {
            throw Failure(message: unreachable(p, base: base, e))
        }
    }

    /// What to tell the user when a server can't be reached.
    static func unreachable(_ p: Provider, base: String, _ e: URLError) -> String {
        guard p.hasOwnAddress else { return "Couldn't reach \(p.label): \(e.localizedDescription)" }
        let at = URLComponents(string: base).map { ($0.host ?? "") + ($0.port.map { ":\($0)" } ?? "") } ?? base
        if e.code == .timedOut { return "\(p.label) at \(at) took too long to answer." }
        return p.isLocal && isThisMac(base) ? "\(p.label) isn't running. Open it\(p == .lmstudio ? " and start its server" : "") and try again." : "Nothing answers at \(at)."
    }

    /// A server's model list → models that can chat.
    static func parse(_ p: Provider, _ data: Data) -> [Model] {
        let any = try? JSONSerialization.jsonObject(with: data)
        let json = any as? [String: Any] ?? [:]
        let list = (json["data"] ?? json["models"] ?? any) as? [[String: Any]] ?? []
        func perMillion(_ v: Any?) -> Double? { (v as? String).flatMap(Double.init).flatMap { $0 < 0 ? nil : $0 * 1_000_000 } }
        var out: [Model] = list.compactMap { m in
            switch p {
            case .gemini:
                guard let name = m["name"] as? String, (m["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true else { return nil }
                let id = name.replacingOccurrences(of: "models/", with: "")
                // The list says which models generate, not what: pictures, speech and robots aren't chat.
                let other = ["image", "banana", "tts", "audio", "live", "embedding", "robotics", "omni", "lyria", "veo", "aqa", "computer-use", "deep-research", "transcribe", "decision", "antigravity", "genie"]
                guard !other.contains(where: id.contains) else { return nil }
                var x = Model(id: id, name: m["displayName"] as? String, context: m["inputTokenLimit"] as? Int, maxOutput: m["outputTokenLimit"] as? Int)
                if id.hasPrefix("gemini") { x.tools = true; x.vision = true }
                x.thinks = m["thinking"] as? Bool
                x.shown = id.hasPrefix("gemini") && id.range(of: #"preview|exp|latest|-\d{3}$"#, options: .regularExpression) == nil
                return x
            case .openrouter:
                guard let id = m["id"] as? String, !id.hasSuffix(":batch") else { return nil }
                let arch = m["architecture"] as? [String: Any] ?? [:], params = m["supported_parameters"] as? [String] ?? []
                guard (arch["output_modalities"] as? [String])?.contains("text") != false else { return nil }
                var x = Model(id: id, name: (m["name"] as? String)?.replacingOccurrences(of: #"^[^:]+: "#, with: "", options: .regularExpression),
                              context: m["context_length"] as? Int, maxOutput: (m["top_provider"] as? [String: Any])?["max_completion_tokens"] as? Int)
                x.tools = params.contains("tools")
                x.vision = (arch["input_modalities"] as? [String])?.contains("image")
                x.thinks = params.contains("reasoning") || params.contains("reasoning_effort")
                x.efforts = (m["reasoning"] as? [String: Any])?["supported_efforts"] as? [String]
                let price = m["pricing"] as? [String: Any] ?? [:]
                if let i = perMillion(price["prompt"]), let o = perMillion(price["completion"]) { x.price = [i, o, perMillion(price["input_cache_read"]) ?? i] }
                x.created = m["created"] as? Int
                return x
            case .ollama:
                guard let id = (m["model"] ?? m["name"]) as? String else { return nil }
                var x = Model(id: id, size: (m["size"] as? NSNumber)?.int64Value)
                x.hosted = m["remote_host"] != nil || m["remote_model"] != nil || id.hasSuffix("cloud") ? true : nil
                x.context = (m["details"] as? [String: Any])?["context_length"] as? Int
                return abilities(x, m["capabilities"] as? [String])
            case .lmstudio:
                guard let id = (m["key"] ?? m["id"]) as? String, !["embedding", "embeddings", "decision"].contains(m["type"] as? String ?? "") else { return nil }
                var x = Model(id: id, name: m["display_name"] as? String, size: (m["size_bytes"] as? NSNumber)?.int64Value)
                let loaded = (m["loaded_instances"] as? [[String: Any]])?.first?["config"] as? [String: Any]
                x.context = loaded?["context_length"] as? Int ?? m["loaded_context_length"] as? Int ?? m["max_context_length"] as? Int
                if let c = m["capabilities"] as? [String: Any] {
                    // Not trained for tools still means it can try: LM Studio gives every model a way to call them.
                    x.vision = c["vision"] as? Bool; x.thinks = c["reasoning"] is [String: Any]
                } else { x.vision = m["type"] as? String == "vlm" }
                return x
            default:
                guard let id = (m["id"] ?? m["name"]) as? String, id.range(of: "embed|whisper|tts|rerank", options: .regularExpression) == nil else { return nil }
                return Model(id: id, context: (m["max_model_len"] ?? m["context_length"] ?? m["context_window"] ?? m["max_context_length"]) as? Int)
            }
        }
        if p == .openrouter { showAFew(&out) }
        return out
    }

    /// nil for a model that can't chat (embeddings).
    private static func abilities(_ m: Model, _ caps: [String]?) -> Model? {
        guard let caps else { return m }
        guard caps.contains("completion") else { return nil }
        var m = m
        m.tools = caps.contains("tools"); m.vision = caps.contains("vision"); m.thinks = caps.contains("thinking")
        return m
    }

    static func withOllamaDetails(_ m: Model, _ data: Data) -> Model? {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return m }
        guard var m = abilities(m, d["capabilities"] as? [String]) else { return nil }
        m.context = (d["model_info"] as? [String: Any])?.first { $0.key.hasSuffix(".context_length") }?.value as? Int ?? m.context
        return m
    }

    /// Hundreds of models don't fit a menu: start with the default tiers and the newest one of each of the latest makers.
    private static func showAFew(_ models: inout [Model]) {
        var makers = Set<String>(), pick = Set<String>()
        for t in families["anthropic"]! { if let m = newest(t, in: models.filter { $0.id.hasPrefix("anthropic/") }) { pick.insert(m.id) } }
        makers.insert("anthropic")
        for m in models.sorted(by: { ($0.created ?? 0) > ($1.created ?? 0) }) where makers.count < 12 && m.tools == true && !m.id.contains(":") {
            if makers.insert(m.id.components(separatedBy: "/")[0]).inserted { pick.insert(m.id) }
        }
        for i in models.indices { models[i].shown = pick.contains(models[i].id) }
    }

    /// Takes in a fresh list, keeping which models the user shows and the ones they typed in.
    func store(_ p: Provider, _ found: [Model], base: String) {
        update(p) { e in
            let old = Dictionary((e?.models ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var models = found
            for i in models.indices { if let o = old[models[i].id] { models[i].shown = o.shown } }
            models += old.values.filter { o in o.manual == true && !found.contains { $0.id == o.id } }.sorted { $0.id < $1.id }
            e = Entry(base: base == p.defaultBase ? nil : base, models: models)
        }
    }

    func show(_ id: String, _ p: Provider, _ on: Bool) {
        update(p) { e in if let i = e?.models.firstIndex(where: { $0.id == id }) { e?.models[i].shown = on } }
    }

    /// Forgets a provider here, key included.
    func remove(_ p: Provider) {
        update(p) { $0 = nil }
        if p == .chatgpt { Task { await CodexPlanClient.shared.shutdown() } } else { Settings.shared.removeKey(for: p) }
    }

    /// The Check button: asks the server, and only when it answers keeps the key, the address and the list.
    /// `typedKey` and `typedBase` are empty to use what is stored.
    func connect(_ p: Provider, typedKey: String = "", typedBase: String = "", modelID: String = "") async -> Result<String, Failure> {
        if p == .chatgpt { return await connectPlan() }
        let s = Settings.shared
        var base = self.base(p) ?? ""
        if p.hasOwnAddress, !typedBase.trimmingCharacters(in: .whitespaces).isEmpty || base.isEmpty {
            switch Self.address(typedBase) {
            case .success(let u):
                base = u.absoluteString
                if p.isLocal, base.hasSuffix("/v1") { base.removeLast(3) }
            case .failure(let f): return .failure(f)
            }
        }
        let typed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return .failure(.init(message: "That doesn't look like a key.")) }
        // A stored key belongs to the address it was saved with; it never goes to a new one.
        let sameHost = !p.hasOwnAddress || URLComponents(string: base)?.host == self.base(p).flatMap { URLComponents(string: $0)?.host }
        let key = typed.isEmpty ? (sameHost ? s.key(for: p).flatMap { $0.isEmpty ? nil : $0 } : nil) : typed
        if !p.hasOwnAddress, key == nil { return .failure(.init(message: "Paste your \(p.label) key first.")) }
        do {
            var (found, at) = try await Self.fetch(p, base: base, key: key)
            let name = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !found.contains(where: { $0.id == name }) { found.append(Model(id: name, manual: true)) }
            guard !found.isEmpty else {
                return .failure(.init(message: p == .custom ? "The server answers but doesn't list its models. Type the model's name too."
                                      : "\(p.label) is running, but it has no chat model yet. Add one there first."))
            }
            if !typed.isEmpty, !s.saveKey(typed, for: p) {
                return .failure(.init(message: "The key works, but the Keychain wouldn't store it. Unlock the login keychain and try again."))
            }
            if !sameHost, typed.isEmpty { s.removeKey(for: p) }
            store(p, found, base: at)
            return .success("It works. \(found.count) model\(found.count == 1 ? "" : "s") found.")
        } catch { return .failure(error as? Failure ?? .init(message: error.localizedDescription)) }
    }

    /// Asks the user's Codex whether it is signed in with a ChatGPT plan, and which models that offers. This starts Codex, so it
    /// runs only when the user presses the button.
    private func connectPlan() async -> Result<String, Failure> {
        typealias Client = CodexPlanClient
        switch await Client.shared.status() {
        case .notInstalled: return .failure(.init(message: Client.PlanError.notInstalled.localizedDescription + " Choose ChatGPT, then check again."))
        case .signedOut: return .failure(.init(message: Client.PlanError.signedOut.localizedDescription + " Then check again."))
        case .unavailable(let why): return .failure(.init(message: why))
        case .ready(let plan):
            do {
                let found = Self.plan(try await Client.shared.models())
                guard !found.isEmpty else { return .failure(.init(message: "Codex is signed in, but your plan lists no models.")) }
                store(.chatgpt, found, base: "")
                let name = plan.replacingOccurrences(of: "^pro(?=.)", with: "pro ", options: .regularExpression).capitalized   // "promax"
                return .success("It works. \(name.isEmpty ? "" : "\(name) plan, ")\(found.count) model\(found.count == 1 ? "" : "s") found.")
            } catch { return .failure(.init(message: error.localizedDescription)) }
        }
    }

    /// The plan's models, in its own order (its default first).
    static func plan(_ models: [CodexPlanClient.Model]) -> [Model] {
        models.map { Model(id: $0.id, name: $0.name.ifEmpty($0.id), tools: true, vision: $0.seesPictures, thinks: true, efforts: $0.efforts) }
    }

    /// Reads the list again for every provider in use, except the plan's: that would start Codex. A server that doesn't answer keeps its last known list.
    func refreshAll() async {
        await withTaskGroup(of: Void.self) { g in
            for p in Provider.others where p != .chatgpt && Settings.shared.hasKey(for: p) { g.addTask { await self.refresh(p) } }
        }
    }

    func refresh(_ p: Provider) async {
        guard let base = base(p), !base.isEmpty else { return }
        let key = Settings.shared.key(for: p).flatMap { $0.isEmpty ? nil : $0 }
        guard let (found, at) = try? await Self.fetch(p, base: base, key: key), !found.isEmpty else { return }
        store(p, found, base: at)
    }

    /// A model about to be used: its full id (a tier name becomes a real model) and what is known about it, asking the server if need be.
    func info(_ id: String) async -> (id: String, model: Model?) {
        let p = Settings.provider(of: id)
        // LM Studio's context changes with every load, so it is read again.
        if model(id) == nil || p == .lmstudio { await refresh(p) }
        var id = id
        if let tier = ["smart", "balanced", "cheap"].firstIndex(of: Self.bare(id)), model(id) == nil { id = pick(tier, p, preferred: Settings.shared.model) }
        let m = model(id)
        return (m.map { "\(p.rawValue)/\($0.id)" } ?? id, m)
    }

    /// A local server that answers right now with a chat model, for setup to offer. Looks at this Mac only and keeps nothing.
    static func findLocal() async -> (provider: Provider, model: Model)? {
        for p in [Provider.ollama, .lmstudio] {
            guard let (found, _) = try? await fetch(p, base: p.defaultBase!, key: nil, timeout: 2) else { continue }
            let here = found.filter { $0.hosted != true }
            if let m = here.filter({ $0.tools != false }).max(by: { ($0.size ?? 0) < ($1.size ?? 0) }) ?? here.first { return (p, m) }
        }
        return nil
    }
}

extension ModelCatalog.Entry: Kept {
    static var blank: Self { .init() }
    static var needs: [String] { [] }
}
