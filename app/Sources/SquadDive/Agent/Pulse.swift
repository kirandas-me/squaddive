import Foundation

/// An agent's own heartbeat: a short list of what it keeps an eye on (`HEARTBEAT.md` in its folder), looked over again and again
/// while SquadDive is open. The look is one quiet run on a cheap model that touches nothing. Only when something on the list needs
/// the agent is it woken in its own chat, where it knows what was said and does what is needed.
struct Pulse: Codable, Equatable {
    /// Minutes between looks: nil is the pace for everyone, 0 is off.
    var every: Int?
    var last: Date?
    /// How things stood at the last look, so that only what changed counts.
    var seen = ""
    var result = ""

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        every = try c.decodeIfPresent(Int.self, forKey: .every)
        last = try c.decodeIfPresent(Date.self, forKey: .last)
        seen = try c.decodeIfPresent(String.self, forKey: .seen) ?? ""
        result = try c.decodeIfPresent(String.self, forKey: .result) ?? ""
    }

    func minutes(_ everyone: Int) -> Int { max(every ?? everyone, every == 0 ? 0 : 5) }

    func isDue(_ now: Date, everyone: Int) -> Bool {
        let m = minutes(everyone)
        guard m > 0 else { return false }
        return last.map { now.timeIntervalSince($0) >= Double(m) * 60 } ?? true
    }

    /// The things on a list, one a line, without bullets, headings and blank lines.
    static func items(in text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap {
            var l = $0.trimmingCharacters(in: .whitespaces)
            guard !l.hasPrefix("#"), !l.hasPrefix("<!--") else { return nil }
            for b in ["- [ ] ", "- ", "* ", "• "] where l.hasPrefix(b) { l = String(l.dropFirst(b.count)); break }
            l = l.trimmingCharacters(in: .whitespaces)
            return l.contains(where: { $0.isLetter || $0.isNumber }) ? l : nil
        }
    }

    /// What a line is about, short enough for a row: its name, before the colon.
    static func name(of line: String) -> String {
        let n = line.range(of: ": ").map { String(line[..<$0.lowerBound]) } ?? line
        return n.count > 60 ? String(n.prefix(58)) + "…" : n
    }

    /// What a look came back with. An answer in no known shape counts as nothing to do, and is kept as how things stood.
    static func read(_ reply: String) -> (needs: String, seen: String) {
        func part(_ tag: String) -> String? {
            guard let a = reply.range(of: "<\(tag)>"), let b = reply.range(of: "</\(tag)>", range: a.upperBound..<reply.endIndex) else { return nil }
            return reply[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Prose in the wrong place mustn't wake anybody: only the plain verdict does.
        let act = part("verdict")?.lowercased().hasPrefix("act") == true
        let needs = act ? part("needs_you") ?? "" : ""
        return (needs, String((part("seen") ?? reply).prefix(3000)))
    }
}

/// Every agent's list and pace, kept in its folder.
@MainActor
final class Pulses: ObservableObject {
    static let shared = Pulses()
    @Published private(set) var changes = 0
    @Published private(set) var looking: Set<String> = []
    private var known: [String: Pulse] = [:]
    static let most = 20

    private func folder(_ id: String) -> URL { Crew.shared.dir.appendingPathComponent(id, isDirectory: true) }
    func file(_ id: String) -> URL { folder(id).appendingPathComponent("HEARTBEAT.md") }

    func pulse(_ id: String) -> Pulse {
        if let p = known[id] { return p }
        let p = (try? Data(contentsOf: folder(id).appendingPathComponent("heartbeat.json"))).flatMap { try? JSONDecoder().decode(Pulse.self, from: $0) } ?? Pulse()
        known[id] = p
        return p
    }

    func change(_ id: String, _ edit: (inout Pulse) -> Void) {
        var p = pulse(id)
        edit(&p)
        known[id] = p
        if FileManager.default.fileExists(atPath: folder(id).path), let d = try? JSONEncoder().encode(p) {
            try? d.write(to: folder(id).appendingPathComponent("heartbeat.json"), options: .atomic)
        }
        changes += 1
    }

    func items(_ id: String) -> [String] { Pulse.items(in: (try? String(contentsOf: file(id), encoding: .utf8)) ?? "") }

    /// Writes the list. What it had seen belongs to the old list, so the next look starts afresh and comes soon.
    @discardableResult
    func set(_ id: String, _ items: [String]) -> Bool {
        let text = items.isEmpty ? "" : "# Keeping an eye on\n\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n"
        do { try text.write(to: file(id), atomically: true, encoding: .utf8) } catch { return false }
        change(id) { $0.seen = ""; $0.result = "" }
        return true
    }

    // MARK: Looking

    /// Whose list is up: one with something on it, whose agent is free right now.
    func due(_ now: Date = Date()) -> [AgentProfile] {
        Crew.shared.agents.filter { a in
            !a.id.hasPrefix("plugin-") && !looking.contains(a.id) && pulse(a.id).isDue(now, everyone: Heartbeat.shared.minutes)
                && !Crew.shared.sessions.contains { $0.agent.id == a.id && $0.isBusy } && !items(a.id).isEmpty
        }
    }

    /// One look over an agent's list. Returns what came of it, in a line.
    @discardableResult
    func look(_ agent: AgentProfile) async -> String {
        let list = items(agent.id)
        guard !list.isEmpty else { return "Nothing on the list." }
        guard !looking.contains(agent.id) else { return "Already looking." }
        looking.insert(agent.id)
        defer { looking.remove(agent.id) }
        let before = pulse(agent.id), asked = Date()
        change(agent.id) { $0.last = asked }
        var eyes = agent
        if !Heartbeat.shared.model.isEmpty { eyes.model = Heartbeat.shared.model }
        let s = Crew.shared.subtaskSession(for: eyes)
        let reply = await s.runAndWait(Self.brief(list, before, asked), origin: "Heartbeat · \(agent.name)")
        Heartbeat.shared.charge(s.costUSD)
        guard s.phase == .done, items(agent.id) == list else {
            change(agent.id) { $0.result = "Didn’t get through the last look." }
            return pulse(agent.id).result
        }
        let r = Pulse.read(reply)
        change(agent.id) { $0.seen = r.seen; $0.result = r.needs.isEmpty ? "Nothing new." : r.needs }
        guard !r.needs.isEmpty, Crew.shared.stoppedAt < asked, let now = Crew.shared.agents.first(where: { $0.id == agent.id }) else { return pulse(agent.id).result }
        await Crew.shared.session(for: now).comeBack(Self.wake(r.needs), display: "Heartbeat")
        return r.needs
    }

    static func brief(_ list: [String], _ before: Pulse, _ now: Date) -> String {
        """
        Heartbeat, \(now.formatted(date: .complete, time: .shortened)). Nobody asked you anything. Look over the list of what you keep an eye on \
        and find out how each thing stands right now. This is only the look: change, send and start nothing. If something has to be done, \
        you are called right after this to do it.

        <list>
        \(list.map { "- \($0)" }.joined(separator: "\n"))
        </list>
        <last_look at="\(before.last?.formatted(date: .abbreviated, time: .shortened) ?? "never")">
        \(before.seen.isEmpty ? "(this is the first)" : before.seen)
        </last_look>

        Answer in exactly this shape:
        <verdict>act, if something new since the last look calls for doing something or telling the user; otherwise quiet</verdict>
        <needs_you>only with act: what it is, with the facts found</needs_you>
        <seen>how each thing stands now, in a line each, for you to compare with next time</seen>
        On a first look only what already calls for action counts as new. What you couldn't find out goes in seen and stays quiet, unless it has stayed that way for several looks.
        """
    }

    static func wake(_ needs: String) -> String {
        """
        <heartbeat>
        You just looked over what you keep an eye on, and this came up:
        \(needs)
        Do what is yours to do about it and tell the user in a sentence or two. Use `notify` as well if it can't wait until they look here. \
        What is over comes off your list (`heartbeat`). If it turns out there is nothing to do or say, reply exactly [SILENT].
        </heartbeat>
        """
    }
}

// MARK: - The `heartbeat` tool

extension Tools {
    static var heartbeatDefinition: [String: Any] {
        tool("heartbeat",
             "What you keep an eye on by yourself: a short list that is looked over every so often while SquadDive is open, outside quiet hours. You are brought back to this chat when something on it needs you; otherwise nothing is said. Put something on it whenever the user wants to be told, or something done, once a thing changes or comes true, and take it off when it is over. Each line stands alone and reads `name: the rest`: a name of a few words, which is what the user sees, then what to look at, how, and what to do about it. For work at a set time, or that is done every time whatever happens, use create_task.",
             ["action": ["type": "string", "enum": ["list", "add", "remove", "write", "every", "check_now"]],
              "text": ["type": "string", "description": "add: the line; remove: the line, or enough of it to know it by; write: the whole new list, one a line"],
              "minutes": ["type": "integer", "description": "every: how often to look, 5 or more; 0 stops looking, -1 goes back to the usual pace"]],
             required: ["action"])
    }

    @MainActor
    static func runHeartbeat(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let id = ctx.agent.parentID ?? ctx.agent.id, all = Pulses.shared
        var list = all.items(id)
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "Heartbeat · \(s.prefix(50))") }
        guard let me = Crew.shared.agents.first(where: { $0.id == id }), !id.hasPrefix("plugin-") else { return fail("Only the user's own agents have one.") }
        let text = (input["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func now(_ did: String) -> Outcome {
            let p = all.pulse(id), m = p.minutes(Heartbeat.shared.minutes)
            let pace = !Heartbeat.shared.enabled ? "Off: the user has turned following up off in Settings." : m == 0 ? "Looking is off." : "Looked over every \(m) min, quiet from \(Heartbeat.shared.quiet.first ?? 23):00 to \(Heartbeat.shared.quiet.last ?? 7):00."
            return Outcome(content: "\(did)\(list.isEmpty ? "The list is empty." : list.map { "- \($0)" }.joined(separator: "\n"))\n\(pace)\(p.seen.isEmpty ? "" : "\nLast look: \(p.seen)")",
                           summary: did.isEmpty ? "Heartbeat · \(list.count) on the list" : "Heartbeat · \(did.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        switch input["action"] as? String ?? "list" {
        case "list": return now("")
        case "add":
            let new = Pulse.items(in: text)
            guard !new.isEmpty else { return fail("Give text.") }
            guard !new.contains(where: WorldState.looksSecret) else { return fail("Refused: that looks like a secret.") }
            list += new.filter { n in !list.contains { $0.caseInsensitiveCompare(n) == .orderedSame } }
            guard list.count <= Pulses.most else { return fail("At most \(Pulses.most) lines. Take something off first.") }
            return all.set(id, list) ? now("Added.\n") : fail("Couldn't write the list.")
        case "remove":
            let hit = Pulse.items(in: text).first ?? ""
            guard !hit.isEmpty, let i = list.firstIndex(where: { $0.localizedCaseInsensitiveContains(hit) }) else { return fail("No such line. The list:\n" + list.map { "- \($0)" }.joined(separator: "\n")) }
            list.remove(at: i)
            return all.set(id, list) ? now("Taken off.\n") : fail("Couldn't write the list.")
        case "write":
            list = Pulse.items(in: text)
            guard list.count <= Pulses.most else { return fail("At most \(Pulses.most) lines.") }
            guard !list.contains(where: WorldState.looksSecret) else { return fail("Refused: that looks like a secret.") }
            return all.set(id, list) ? now("Written.\n") : fail("Couldn't write the list.")
        case "every":
            guard let m = input["minutes"] as? Int, m <= 0 || m >= 5 else { return fail("minutes is 5 or more, 0 to stop looking, or -1 for the usual pace.") }
            all.change(id) { $0.every = m < 0 ? nil : m }
            return now("Pace set.\n")
        case "check_now":
            guard !list.isEmpty else { return fail("The list is empty.") }
            Task { await all.look(me) }
            return Outcome(content: "Looking now. You are brought back here if something needs you.", summary: "Heartbeat · looking now")
        default: return fail("Unknown action.")
        }
    }
}
