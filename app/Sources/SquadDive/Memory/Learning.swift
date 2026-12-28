import Foundation

// MARK: - Bounded memory + learned rules

/// Each agent's MEMORY.md is always in its prompt, so it has a hard size limit (like a working memory).
/// When it's full the agent must consolidate (replace/remove) before adding — older detail lives in
/// the searchable logs and knowledge graph (`recall`), not in the always-loaded notes.
/// Learned rules ("always…", "never…") live in a `## Learned rules` section of SOUL.md.
extension Crew {
    nonisolated static let memoryLimit = 4000
    nonisolated static let rulesHeading = "## Learned rules"

    private func agentFile(_ id: String, _ name: String) -> URL { dir.appendingPathComponent(id).appendingPathComponent(name) }

    private func backupFile(_ id: String, _ name: String) {
        let src = agentFile(id, name)
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let bdir = dir.appendingPathComponent(id).appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: bdir, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: src, to: bdir.appendingPathComponent("\(f.string(from: Date()))-\(name)"))
        let all = ((try? FileManager.default.contentsOfDirectory(at: bdir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(name) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(20) { try? FileManager.default.removeItem(at: old) }
    }

    func memoryUsage(_ id: String) -> Int { (agents.first { $0.id == id }?.memory ?? "").count }

    /// Adds a note, refusing when it would overflow the limit.
    func addMemory(_ id: String, _ note: String) -> String {
        let used = memoryUsage(id), line = "- " + note.replacingOccurrences(of: "\n", with: " ") + "\n"
        if (agents.first { $0.id == id }?.memory ?? "").contains(note) { return "Already in memory." }
        if used + line.count > Self.memoryLimit {
            return "Memory is full (\(used)/\(Self.memoryLimit) chars). Consolidate first: use `memory` with action replace (merge several notes into one shorter line) or remove (drop stale notes), then add again. Detail you drop stays findable through `recall`."
        }
        appendMemory(id, note)
        return "Saved (\(used + line.count)/\(Self.memoryLimit) chars)."
    }

    enum EditFailure: Error { case missing, several }

    /// One line changed or taken out: the line that says exactly `old`, or else the only place where `old` is part of one.
    nonisolated static func edited(_ text: String, old: String, new: String?) -> Result<String, EditFailure> {
        var lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { let l = $0.trimmingCharacters(in: .whitespaces); return l == old || l == "- " + old }) {
            guard let new, !new.isEmpty else { lines.remove(at: i); return .success(lines.joined(separator: "\n")) }
            let bullet = lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("- ") && !new.hasPrefix("- ")
            lines[i] = (bullet ? "- " : "") + new
            return .success(lines.joined(separator: "\n"))
        }
        guard let r = text.range(of: old) else { return .failure(.missing) }
        guard text.range(of: old, range: r.upperBound..<text.endIndex) == nil else { return .failure(.several) }
        let out = text.replacingCharacters(in: r, with: new ?? "")
        return .success(out.replacingOccurrences(of: "\n- \n", with: "\n").replacingOccurrences(of: "\n\n\n", with: "\n\n"))
    }

    /// Replaces or removes something in MEMORY.md (or in the learned rules in SOUL.md).
    func editMemory(_ id: String, target: String, op: String, old: String, new: String) -> String {
        let file = target == "rules" ? "SOUL.md" : "MEMORY.md"
        let url = agentFile(id, file)
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let old = old.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, text.contains(old) else {
            return "No exact match for that text in \(file). Use action view to see the current contents."
        }
        // Of the character file only the learned rules can be edited, up to the next heading.
        var part = text.startIndex..<text.endIndex
        if target == "rules" {
            guard let r = text.range(of: Self.rulesHeading) else { return "No exact match for that text in the learned rules." }
            part = r.upperBound..<(text.range(of: "\n## ", range: r.upperBound..<text.endIndex)?.lowerBound ?? text.endIndex)
        }
        switch Self.edited(String(text[part]), old: old, new: op == "remove" ? nil : new.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .failure(.missing): return target == "rules" ? "Only the learned rules section can be edited this way." : "No exact match for that text in \(file)."
        case .failure(.several): return "That text is in more than one place. Give the whole line."
        case .success(let new): text.replaceSubrange(part, with: new)
        }
        if target != "rules", text.count > Self.memoryLimit { return "That edit would leave memory over the limit (\(text.count)/\(Self.memoryLimit))." }
        backupFile(id, file)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        load()
        return "Updated \(file)\(target == "rules" ? "" : " (\(text.count)/\(Self.memoryLimit) chars)")."
    }

    func learnedRules(_ id: String) -> [String] {
        let soul = agents.first { $0.id == id }?.soul ?? ""
        guard let r = soul.range(of: Self.rulesHeading) else { return [] }
        return soul[r.upperBound...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .prefix { !$0.hasPrefix("## ") }.filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
    }

    /// Appends an always/never rule to SOUL.md (backed up first). Dedupes loosely.
    func addRule(_ id: String, _ rule: String) -> String {
        let rule = rule.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return "Empty rule." }
        let existing = learnedRules(id)
        if existing.contains(where: { $0.lowercased() == rule.lowercased() }) { return "Rule already known." }
        if existing.count >= 60 { return "Too many learned rules (60). Merge or remove some with `memory` target=rules first." }
        let url = agentFile(id, "SOUL.md")
        var soul = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        backupFile(id, "SOUL.md")
        if let r = soul.range(of: Self.rulesHeading) {
            // Insert at the end of the section (before the next heading, if any).
            let after = soul[r.upperBound...]
            let insertAt = after.range(of: "\n## ")?.lowerBound ?? soul.endIndex
            var head = String(soul[..<insertAt]); if !head.hasSuffix("\n") { head += "\n" }
            soul = head + "- \(rule)\n" + soul[insertAt...]
        } else {
            soul = soul.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n\(Self.rulesHeading)\nFollow these — they come from the user's corrections.\n- \(rule)\n"
        }
        try? soul.write(to: url, atomically: true, encoding: .utf8)
        load()
        return "Learned: \(rule)"
    }
}

// MARK: - Tool

enum MemoryTool {
    static let definition: [String: Any] = [
        "name": "memory",
        "description": """
        Manage your always-loaded memory. target=notes is your MEMORY.md (facts, preferences, setup quirks; limited to \(Crew.memoryLimit) characters — \
        when full, merge or drop notes with replace/remove). target=rules is the "Learned rules" section of your SOUL.md: \
        durable always/never instructions from the user. Add a rule the moment the user corrects you or says "always…"/"never…"/"from now on…". \
        Actions: view, add (text), replace (old → new, exact substring), remove (old).
        """,
        "input_schema": [
            "type": "object",
            "properties": [
                "target": ["type": "string", "enum": ["notes", "rules"]],
                "action": ["type": "string", "enum": ["view", "add", "replace", "remove"]],
                "text": ["type": "string", "description": "for add"],
                "old": ["type": "string", "description": "for replace/remove: exact existing text"],
                "new": ["type": "string", "description": "for replace"],
            ],
            "required": ["target", "action"],
        ],
    ]

    @MainActor
    static func run(_ input: [String: Any], agent: AgentProfile) -> (String, Bool, String) {
        let target = input["target"] as? String ?? "notes", action = input["action"] as? String ?? "view"
        let id = agent.parentID ?? agent.id
        let crew = Crew.shared
        let text = (input["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if WorldState.looksSecret(text + (input["new"] as? String ?? "")) { return ("Refused: that looks like a secret. Keep secrets out of memory.", true, "Memory refused") }
        switch (target, action) {
        case ("notes", "view"):
            let m = crew.agents.first { $0.id == id }?.memory ?? ""
            return ("MEMORY.md (\(m.count)/\(Crew.memoryLimit) chars):\n\(m.isEmpty ? "(empty)" : m)", false, "Viewed memory")
        case ("rules", "view"):
            let r = crew.learnedRules(id)
            return (r.isEmpty ? "No learned rules yet." : r.map { "- \($0)" }.joined(separator: "\n"), false, "Viewed rules")
        case ("notes", "add"):
            let r = crew.addMemory(id, text)
            if r.hasPrefix("Saved") { MemoryStore.shared.logFact(agent: agent, text) }
            return (r, r.hasPrefix("Memory is full"), "Remembered: \(text.prefix(50))")
        case ("rules", "add"):
            let r = crew.addRule(id, text)
            return (r, false, "Learned rule · \(text.prefix(50))")
        default:
            let r = crew.editMemory(id, target: target, op: action, old: input["old"] as? String ?? "", new: input["new"] as? String ?? "")
            return (r, !r.hasPrefix("Updated"), "Memory \(action) · \(target)")
        }
    }
}

// MARK: - Background learning loop

/// After a turn in which the user corrected the agent (or stated a standing preference), a cheap background
/// review turns it into durable improvements: learned rules (SOUL.md), memory notes, and notes appended to
/// the skills that were used — so the same mistake doesn't happen twice.
@MainActor
enum Learning {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "learningLoop") as? Bool ?? true }

    private static let cues = ["no,", "no ", "nope", "don't", "dont", "do not", "never", "always", "wrong", "instead", "stop ",
                               "actually", "not what", "i said", "i told you", "from now on", "next time", "prefer", "please don't",
                               "should have", "shouldn't", "you forgot", "that's not", "thats not", "why did you", "remember that"]

    static func looksLikeFeedback(_ text: String) -> Bool {
        if ProcessInfo.processInfo.environment["SQUADDIVE_LEARN_ALWAYS"] == "1" { return true }
        let l = " " + text.lowercased() + " "
        return cues.contains { l.contains($0) }
    }

    /// Runs detached; never blocks the user. `previous` is the prior exchange (what was being corrected).
    static func review(agent: AgentProfile, request: String, previous: String, outcome: String, steps: [String]) {
        guard enabled, !agent.id.contains("-sub-"), looksLikeFeedback(request), Settings.shared.hasAnyKey else { return }
        let usedSkills = steps.compactMap { s -> String? in s.hasPrefix("Loaded skill · ") ? String(s.dropFirst("Loaded skill · ".count)) : nil }
        let writable = Set(Extensions.shared.skills.filter { $0.source == "squaddive" && $0.file == nil }.map(\.name))
        let rules = Crew.shared.learnedRules(agent.id)
        Task.detached {
            let prompt = """
            You review one exchange between a user and their AI agent "\(agent.name)" to extract durable lessons. The user's latest \
            message may correct the agent or state a standing preference. Extract ONLY what should change future behaviour:
            - rules: short imperative always/never rules (e.g. "Always reply in British English", "Never open Safari; use Chrome"). \
            Only if the user expressed a lasting preference or corrected a repeatable mistake. Not one-off task details.
            - notes: stable facts about the user or their setup worth remembering (max 2).
            - skill_notes: for skills used this turn, a one-line lesson to append to that skill (only for: \(writable.intersection(usedSkills).sorted().joined(separator: ", ").ifEmpty("none"))).
            Return empty arrays if there's nothing durable. Never include secrets.

            Existing rules (don't duplicate):
            \(rules.isEmpty ? "(none)" : rules.map { "- \($0)" }.joined(separator: "\n"))

            <previous_exchange>\(previous.prefix(3000))</previous_exchange>
            <user_message>\(request.prefix(3000))</user_message>
            <agent_actions>\(steps.suffix(30).joined(separator: "\n"))</agent_actions>
            <agent_reply>\(outcome.prefix(2000))</agent_reply>
            """
            let str: [String: Any] = ["type": "string"]
            let schema: [String: Any] = [
                "type": "object", "additionalProperties": false, "required": ["rules", "notes", "skill_notes"],
                "properties": [
                    "rules": ["type": "array", "items": str], "notes": ["type": "array", "items": str],
                    "skill_notes": ["type": "array", "items": ["type": "object", "additionalProperties": false, "required": ["skill", "note"],
                                                                "properties": ["skill": str, "note": str]]],
                ],
            ]
            let model = Settings.shared.resolve("balanced")
            let body: [String: Any] = ["model": model, "max_tokens": 2000,
                                       "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
                                       "messages": [["role": "user", "content": prompt]]]
            // A lesson that couldn't be read or paid for now is tried again later, a few times.
            var lesson: [String: Any]?
            for attempt in 0..<4 where lesson == nil {
                if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(MemoryStore.pause(after: attempt) * 1e9)) }
                guard await Spend.shared.blocked(agentID: agent.id) == nil, let resp = try? await AnthropicClient().send(body) else { continue }
                _ = await Spend.shared.record(resp, model: model, agentID: agent.id, kind: "learning")
                let text = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
                lesson = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            }
            guard let out = lesson else { return }
            await MainActor.run {
                var learned: [String] = []
                for r in (out["rules"] as? [String] ?? []).prefix(3) where !WorldState.looksSecret(r) {
                    let res = Crew.shared.addRule(agent.id, r)
                    if res.hasPrefix("Learned") { learned.append(r) }
                }
                for n in (out["notes"] as? [String] ?? []).prefix(2) where !WorldState.looksSecret(n) {
                    if Crew.shared.addMemory(agent.id, n).hasPrefix("Saved") { MemoryStore.shared.logFact(agent: agent, n) }
                }
                for s in out["skill_notes"] as? [[String: Any]] ?? [] {
                    guard let name = s["skill"] as? String, writable.contains(name), let note = s["note"] as? String, !WorldState.looksSecret(note),
                          let skill = Extensions.shared.skills.first(where: { $0.name == name && $0.source == "squaddive" }) else { continue }
                    appendSkillLesson(skill.dir.appendingPathComponent("SKILL.md"), note)
                    learned.append("\(name): \(note)")
                }
                if !learned.isEmpty {
                    MemoryStore.shared.logFact(agent: agent, "Learned from feedback: " + learned.joined(separator: "; "))
                    if ProcessInfo.processInfo.environment["SQUADDIVE_TRACE"] == "1" { print("[learning] " + learned.joined(separator: " | ")) }
                }
            }
        }
    }

    private static func appendSkillLesson(_ file: URL, _ note: String) {
        guard var text = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? text.write(to: file.deletingLastPathComponent().appendingPathComponent(".SKILL.md.bak"), atomically: true, encoding: .utf8)
        if !text.contains("## Lessons learned") { text = text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n## Lessons learned\n" }
        if !text.hasSuffix("\n") { text += "\n" }
        text += "- \(note.replacingOccurrences(of: "\n", with: " "))\n"
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }
}
