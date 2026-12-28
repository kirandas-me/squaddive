import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device language model (Apple Intelligence, macOS 26+): free, private, offline, ~0.3 s.
/// Used three ways: (1) a fast path that answers simple messages itself and hands everything else to Claude,
/// (2) an offline fallback when Claude can't be reached, (3) a tool agents can use to process private data locally.
/// It is much weaker than Claude — it never gets anything that needs tools, facts it could get wrong, or arithmetic.
enum LocalModel {
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var status: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Apple on-device model ready"
            case .unavailable(let why): return "On-device model unavailable: \(why)"
            }
        }
        #endif
        return "On-device model needs macOS 26 with Apple Intelligence"
    }

    static var fastPathEnabled: Bool { UserDefaults.standard.object(forKey: "localModel.fast") as? Bool ?? true }

    struct Failure: Error, LocalizedError { let message: String; var errorDescription: String? { message } }

    static func respond(_ prompt: String, instructions: String? = nil, temperature: Double? = nil) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), available {
            let session = instructions.map { LanguageModelSession(instructions: $0) } ?? LanguageModelSession()
            let r = try await session.respond(to: prompt, options: GenerationOptions(temperature: temperature))
            return r.content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        throw Failure(message: status)
    }

    static let classifier = """
    Decide who should handle a message sent to an assistant that can act on a Mac. Reply TEXT only if the complete and correct \
    response is a piece of text you write right now from general knowledge — chit-chat, thanks, greetings, writing, rewriting, \
    translating, or explaining a timeless concept. Reply ACT if the message asks for anything to be done, sent, opened, found, \
    checked, scheduled, played, changed or looked up, mentions the user's own things, people they know, or needs current \
    information, facts about specific people or companies, dates, times or numbers. One word: TEXT or ACT.
    """

    /// Words that mean the message is about the user's world, the present, or a lookup — always Claude's.
    static let needsClaude = try! NSRegularExpression(pattern: #"\b(my|mine|me|our|us|we|i'm|i am|i've|today|tonight|tomorrow|yesterday|now|current|currently|latest|recent|news|weather|price|stock|time|date|when|who|where|how many|how much|which|open|send|email|mail|message|text|call|remind|schedule|book|buy|play|find|search|check|show|turn|set|install|delete|move|file|folder|app|calendar|meeting|screen|this|that|it|these|those|here|there|last|next)\b"#, options: [.caseInsensitive])

    /// The fast path: an answer, or nil to hand the message to Claude. Three gates — no numbers, no words about the
    /// user's world or the present, and the on-device classifier says plain text is the whole answer. `always` is for when
    /// there is no other model to ask, whatever the setting says.
    static func fastReply(_ command: String, name: String, style: String = "", always: Bool = false) async -> String? {
        guard available, always || fastPathEnabled else { return nil }
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard c.count >= 2, c.count <= 400 else { return nil }
        if c.range(of: #"\d"#, options: .regularExpression) != nil { return nil }
        // Quoted text to translate/rewrite may contain anything; only the instruction outside the quotes is checked.
        let outside = c.replacingOccurrences(of: #"(['"“‘«]).*?(['"”’»])|:.*$"#, with: " ", options: .regularExpression)
        if needsClaude.firstMatch(in: outside, range: NSRange(outside.startIndex..., in: outside)) != nil { return nil }
        guard let verdict = try? await respond("Message: \(c)", instructions: classifier, temperature: 0),
              verdict.uppercased().contains("TEXT"), !verdict.uppercased().contains("ACT") else { return nil }
        guard let out = try? await respond(c, instructions: "You are \(name), a personal assistant. Reply in plain text." + (style.isEmpty ? " Be warm and brief." : " " + style), temperature: 0.3) else { return nil }
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let hedges = ["i can't", "i cannot", "i don't have access", "i do not have access", "as an ai", "i'm unable", "i am unable",
                      "real-time", "i don't know", "not able to", "browse", "check your"]
        if t.isEmpty || hedges.contains(where: lower.contains) { return nil }
        return t
    }

    // MARK: Tool

    static let toolDefinition: [String: Any] = [
        "name": "on_device_model",
        "description": "Run a prompt on Apple's on-device language model: free, private (nothing leaves the Mac), works offline, fast, but much less capable than you — use it for simple, high-volume text work over private data (classifying, extracting, short summaries), not for anything that needs judgement or accuracy you can't check.",
        "input_schema": ["type": "object", "properties": [
            "prompt": ["type": "string"], "instructions": ["type": "string"],
            "items": ["type": "array", "items": ["type": "string"], "description": "optional: run the same prompt once per item (the item is appended), up to 200"],
        ], "required": ["prompt"]],
    ]

    static func runTool(_ input: [String: Any]) async -> Tools.Outcome {
        guard available else { return Tools.Outcome(content: "Error: \(status)", isError: true, summary: "On-device model unavailable") }
        let prompt = input["prompt"] as? String ?? ""
        let instr = input["instructions"] as? String
        let items = (input["items"] as? [String] ?? []).prefix(200)
        let t0 = Date()
        do {
            if items.isEmpty {
                let r = try await respond(prompt, instructions: instr)
                return Tools.Outcome(content: r, summary: "On-device model · \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            }
            var out: [String] = []
            for (i, it) in items.enumerated() {
                let r = (try? await respond("\(prompt)\n\n\(it)", instructions: instr)) ?? "(failed)"
                out.append("\(i + 1). \(r.replacingOccurrences(of: "\n", with: " "))")
            }
            return Tools.Outcome(content: out.joined(separator: "\n"), summary: "On-device model · \(items.count) items · \(Int(Date().timeIntervalSince(t0))) s")
        } catch {
            return Tools.Outcome(content: "Error: \(error.localizedDescription)", isError: true, summary: "On-device model failed")
        }
    }
}
