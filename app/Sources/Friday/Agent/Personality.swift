import SwiftUI

/// How Friday comes across — the same for the whole crew unless an agent has its own tone. The user tunes it in
/// Settings or just says so ("be funnier", "shorter answers"); agents change it with the `personality` tool.
/// With adaptation on, each turn also carries the moment (time of day, a call in progress, the user away, voice vs text).
@MainActor
final class Personality: ObservableObject {
    static let shared = Personality()

    static let humorLevels = ["None", "Dry", "Light", "Playful"]
    static let lengthLevels = ["Brief", "Balanced", "Thorough"]
    static let formalityLevels = ["Casual", "Neutral", "Formal"]
    static let warmthLevels = ["Matter-of-fact", "Friendly", "Warm"]

    private let d = UserDefaults.standard
    private func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) == nil ? def : d.integer(forKey: k) }
    private func set(_ k: String, _ v: Any) { objectWillChange.send(); d.set(v, forKey: k) }

    var humor: Int { get { int("personality.humor", 1) } set { set("personality.humor", newValue) } }
    var length: Int { get { int("personality.length", 0) } set { set("personality.length", newValue) } }
    var formality: Int { get { int("personality.formality", 1) } set { set("personality.formality", newValue) } }
    var warmth: Int { get { int("personality.warmth", 1) } set { set("personality.warmth", newValue) } }
    var callMe: String { get { d.string(forKey: "personality.callMe") ?? "" } set { set("personality.callMe", newValue) } }
    var adapt: Bool { get { d.object(forKey: "personality.adapt") == nil ? true : d.bool(forKey: "personality.adapt") } set { set("personality.adapt", newValue) } }
    var notes: String { get { d.string(forKey: "personality.notes") ?? "" } set { set("personality.notes", newValue) } }

    /// Changes when any setting changes, so a pinned conversation prompt is rebuilt.
    var signature: String { "\(humor)\(length)\(formality)\(warmth)|\(callMe)|\(adapt)|\(notes.hashValue)" }

    private static func pick(_ a: [String], _ i: Int) -> String { a[max(0, min(a.count - 1, i))] }

    /// The system-prompt section.
    var section: String {
        let humorText = ["no jokes or quips", "occasional dry wit when it fits", "a light touch of humour", "playful and witty — humour is welcome"]
        let lengthText = ["brief — a few sentences at most unless the user asks for more or the result itself is long (a document, a list they asked for); no preamble, no recap, no headings for a short answer", "concise, with detail where it matters", "thorough — full explanations with reasoning, context and examples"]
        let formalText = ["casual, like a friend", "natural and neutral", "polished and formal"]
        let warmText = ["matter-of-fact", "friendly", "warm and encouraging"]
        var s = "\n# Personality\n"
        s += "Humour: \(humorText[max(0, min(3, humor))]). Length: \(lengthText[max(0, min(2, length))]). "
        s += "Register: \(formalText[max(0, min(2, formality))]). Manner: \(warmText[max(0, min(2, warmth))]).\n"
        let name = callMe.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { s += "Address the user as \(name).\n" }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { s += "The user's own words on how you should come across: \(n.prefix(800))\n" }
        if adapt { s += "Adapt delivery to the moment given in the world state (time of day, a call in progress, the user away, speaking vs writing) — tone and length only, never what you do.\n" }
        s += "Where these differ from the default reply style, these win. These settings change style, not substance or effort. When the user asks you to come across differently, update them with `personality`.\n"
        return s
    }

    /// A one-line version for the small on-device model.
    var compactStyle: String {
        var s = "Style: humour \(Self.pick(Self.humorLevels, humor).lowercased()); \(Self.pick(Self.lengthLevels, length).lowercased()); \(Self.pick(Self.formalityLevels, formality).lowercased()); \(Self.pick(Self.warmthLevels, warmth).lowercased())."
        if !callMe.isEmpty { s += " Address the user as \(callMe)." }
        return s
    }

    /// Per-turn facts about the moment (goes in the world state, which is not cached).
    var moment: String? {
        guard adapt else { return nil }
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "late night" : h < 9 ? "early morning" : h < 12 ? "morning" : h < 17 ? "afternoon" : h < 21 ? "evening" : "night"
        var bits = [part]
        if let call = MeetingCopilot.shared.detected { bits.append("user is in a call (\(call))") }
        let idle = Presence.idleSeconds
        if Presence.screenLocked { bits.append("screen locked — user away") }
        else if idle > 300 { bits.append("user idle \(Int(idle / 60)) min") }
        return "moment: " + bits.joined(separator: " · ")
    }

    var summary: String {
        "humor \(Self.pick(Self.humorLevels, humor)), length \(Self.pick(Self.lengthLevels, length)), formality \(Self.pick(Self.formalityLevels, formality)), warmth \(Self.pick(Self.warmthLevels, warmth))"
            + (callMe.isEmpty ? "" : ", calls the user \(callMe)") + ", adapt to moment \(adapt ? "on" : "off")" + (notes.isEmpty ? "" : ", notes: \(notes)")
    }

    // MARK: Agent tool

    static var toolDefinition: [String: Any] {
        Tools.tool("personality",
                   "How Friday comes across for the whole crew (an agent's own tone, if set, takes precedence). Actions: get, set. " +
                   "Set any of: humor (\(humorLevels.joined(separator: "/"))), length (\(lengthLevels.joined(separator: "/"))), " +
                   "formality (\(formalityLevels.joined(separator: "/"))), warmth (\(warmthLevels.joined(separator: "/"))), call_me (how to address the user; empty clears), " +
                   "adapt (follow the moment: time of day, calls, presence), notes (free-form style guidance in the user's words; replaces the current notes). " +
                   "Takes effect from the next message.",
                   ["action": ["type": "string", "enum": ["get", "set"]],
                    "humor": ["type": "string"], "length": ["type": "string"], "formality": ["type": "string"], "warmth": ["type": "string"],
                    "call_me": ["type": "string"], "adapt": ["type": "boolean"], "notes": ["type": "string"]],
                   required: ["action"])
    }

    func runTool(_ input: [String: Any]) -> Tools.Outcome {
        if (input["action"] as? String) == "set" {
            func level(_ key: String, _ options: [String]) -> Int? {
                guard let v = (input[key] as? String)?.lowercased() else { return nil }
                return options.firstIndex { $0.lowercased() == v || $0.lowercased().hasPrefix(v) }
            }
            var bad: [String] = []
            for (key, options, apply) in [("humor", Self.humorLevels, { (i: Int) in self.humor = i }),
                                          ("length", Self.lengthLevels, { self.length = $0 }),
                                          ("formality", Self.formalityLevels, { self.formality = $0 }),
                                          ("warmth", Self.warmthLevels, { self.warmth = $0 })] as [(String, [String], (Int) -> Void)] {
                if input[key] != nil { if let i = level(key, options) { apply(i) } else { bad.append("\(key) must be one of \(options.joined(separator: "/"))") } }
            }
            if let c = input["call_me"] as? String { callMe = c.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let a = input["adapt"] as? Bool { adapt = a }
            if let n = input["notes"] as? String { notes = String(n.prefix(800)) }
            if !bad.isEmpty { return .init(content: bad.joined(separator: "; ") + ". Now: \(summary)", isError: true, summary: "Personality") }
            return .init(content: "Updated. Now: \(summary)", summary: "Personality updated")
        }
        return .init(content: summary, summary: "Personality")
    }
}

/// Settings › Personality.
struct PersonalitySettings: View {
    @ObservedObject var p = Personality.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Humour", Personality.humorLevels, $p.humor)
            row("Length", Personality.lengthLevels, $p.length)
            row("Formality", Personality.formalityLevels, $p.formality)
            row("Warmth", Personality.warmthLevels, $p.warmth)
            HStack {
                Text("Call me").frame(width: 80, alignment: .leading)
                TextField("your name or a nickname (optional)", text: $p.callMe).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            }
            Toggle("Adapt to the moment (time of day, calls, when you're away)", isOn: $p.adapt)
            VStack(alignment: .leading, spacing: 4) {
                Text("In your own words").font(.system(size: 12))
                TextEditor(text: $p.notes).font(.system(size: 12)).frame(height: 54)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.2)))
            }
            Hint("Applies to the whole crew from the next message; an agent's own tone (Crew tab) wins. You can also just tell Friday — “be funnier”, “keep it short”.")
        }
    }

    private func row(_ label: String, _ options: [String], _ value: Binding<Int>) -> some View {
        HStack {
            Text(label).frame(width: 80, alignment: .leading)
            Picker("", selection: value) { ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
        }
    }
}
