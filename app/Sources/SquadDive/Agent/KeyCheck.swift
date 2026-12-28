import Foundation
import SwiftUI

/// Asks a provider whether a key works, with its free "list models" call.
enum KeyCheck {
    enum Result: Equatable {
        case ok, rejected
        case failed(String)
    }

    /// Anthropic keys start with "sk-ant-", OpenRouter's with "sk-or-", OpenAI's with "sk-", and Google's with "AIza" or, since
    /// 2026, "AQ.".
    static func provider(of key: String) -> Settings.Provider? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.hasPrefix("sk-ant-") { return .anthropic }
        if k.hasPrefix("sk-or-") { return .openrouter }
        if k.hasPrefix("AIza") || k.hasPrefix("AQ.") { return .gemini }
        return k.hasPrefix("sk-") ? .openai : nil
    }

    static func run(_ key: String, for p: Settings.Provider) async -> Result {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A header with a line break or a non-ASCII character in it can't be a key.
        guard !k.isEmpty, k.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return .rejected }
        var r = URLRequest(url: URL(string: p == .anthropic ? "https://api.anthropic.com/v1/models" : "https://api.openai.com/v1/models")!, timeoutInterval: 15)
        if p == .anthropic {
            r.setValue(k, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            r.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: r)
            switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300: return .ok
            case 401, 403: return .rejected
            case let c: return .failed("\(p.label) answered with error \(c). Try again in a minute.")
            }
        } catch { return .failed("Couldn't reach \(p.label): \(error.localizedDescription)") }
    }
}

/// Connects what the agents think with: a pasted key, the ChatGPT plan, or a model on this Mac.
@MainActor
final class BrainSetup: ObservableObject {
    @Published var key = ""
    @Published private(set) var checking: Settings.Provider?
    @Published private(set) var note: (text: String, good: Bool)?
    private var settings: Settings { .shared }

    func clear() { key = ""; note = nil }

    /// Saves a pasted key once its provider has accepted it.
    func save() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard checking == nil, !k.isEmpty else { return }
        guard let p = KeyCheck.provider(of: k) else {
            note = ("That isn’t a key. Claude keys start with sk-ant-, OpenAI’s with sk-, Google’s with AIza or AQ.", false); return
        }
        note = nil
        if p.isOther { connect(p, key: k); return }
        checking = p
        Task {
            let r = await KeyCheck.run(k, for: p)
            checking = nil
            switch r {
            case .ok:
                guard p == .anthropic ? settings.saveAPIKey(k) : settings.saveOpenAIKey(k) else {
                    note = ("The key works, but the Keychain wouldn’t store it. Unlock the login keychain and try again.", false); return
                }
                settings.model = settings.resolve(settings.model)   // an OpenAI-only setup starts on an OpenAI model
                let used = settings.keySource(for: p)
                key = ""
                note = used == "Keychain" ? ("\(p.label) is connected.", true)
                    : ("Saved, but the \(p.label) key in \((used as NSString).abbreviatingWithTildeInPath) goes first. Take that one out to use this one.", false)
            case .rejected: note = ("\(p.label) didn’t accept this key. Copy it again, or make a new one.", false)
            case .failed(let why): note = (why, false)
            }
        }
    }

    /// Forgets the key in the Keychain. The default model moves to a provider that is left.
    func remove(_ p: Settings.Provider) {
        settings.removeKey(for: p)
        settings.model = settings.resolve(settings.model)
        note = ("Removed.", true)
    }

    /// The ChatGPT plan, Gemini, OpenRouter or a local server: checked and listed by the catalog. A button makes it the default
    /// model; a pasted key only does when nothing else is set up.
    func connect(_ p: Settings.Provider, key k: String = "") {
        guard checking == nil else { return }
        checking = p; note = nil
        Task {
            let first = k.isEmpty || !settings.hasAnyKey
            switch await ModelCatalog.shared.connect(p, typedKey: k) {
            case .success:
                if first { settings.model = ModelCatalog.shared.pick(0, p, preferred: settings.model) }
                key = ""; note = ("\(p.label) is connected.", true)
            case .failure(let f): note = (f.message, false)
            }
            checking = nil
        }
    }
}
