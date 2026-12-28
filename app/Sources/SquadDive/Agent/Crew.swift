import AppKit
import SwiftUI

/// A named agent: identity, look, role and capabilities. Lives in ~/.squaddive/agents/<id>/ as
/// agent.json + SOUL.md (personality/instructions) + MEMORY.md (durable notes it keeps).
struct AgentProfile: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var name: String
    var aliases: [String] = []
    var color: String = "#5CDBFF"
    var icon: String = "sparkles"
    var role: String = ""
    var model: String? = nil
    var effort: String? = nil
    var trust: String? = nil
    var tools: [String]? = nil
    var isChief: Bool = false
    /// When true, this agent's logs and knowledge-graph writes are visible only to itself.
    var privateMemory: Bool = false
    /// Temporary sub-agents file their conversations and memory under the agent that spawned them.
    var parentID: String? = nil
    var soul: String = ""
    var memory: String = ""
    /// Path to an image or GIF shown instead of the orb (nil = animated orb).
    var avatar: String? = nil
    /// Monthly spend cap in USD for this agent (nil = no cap of its own).
    var budgetUSD: Double? = nil
    /// Speaking voice (identifier for AVSpeech / neural voice) and tone instructions.
    var voice: String? = nil
    var tone: String? = nil
    /// Shell sandbox level for this agent (nil = the global setting).
    var sandbox: String? = nil
    /// What the user calls it by out loud: its name, "Hey" and its name, or words of their own (nil = "Hey" and its name).
    var call: String? = nil

    enum CodingKeys: String, CodingKey { case id, name, aliases, color, icon, role, model, effort, trust, tools, isChief, privateMemory, avatar, budgetUSD, voice, tone, sandbox, call }

    init(id: String, name: String, aliases: [String] = [], color: String, icon: String, role: String,
         model: String? = nil, effort: String? = nil, trust: String? = nil, tools: [String]? = nil, isChief: Bool = false, soul: String = "") {
        self.id = id; self.name = name; self.aliases = aliases; self.color = color; self.icon = icon; self.role = role
        self.model = model; self.effort = effort; self.trust = trust; self.tools = tools; self.isChief = isChief; self.soul = soul
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#5CDBFF"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "sparkles"
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        trust = try c.decodeIfPresent(String.self, forKey: .trust)
        tools = try c.decodeIfPresent([String].self, forKey: .tools)
        isChief = try c.decodeIfPresent(Bool.self, forKey: .isChief) ?? false
        privateMemory = try c.decodeIfPresent(Bool.self, forKey: .privateMemory) ?? false
        avatar = try c.decodeIfPresent(String.self, forKey: .avatar)
        budgetUSD = try c.decodeIfPresent(Double.self, forKey: .budgetUSD)
        voice = try c.decodeIfPresent(String.self, forKey: .voice)
        tone = try c.decodeIfPresent(String.self, forKey: .tone)
        sandbox = try c.decodeIfPresent(String.self, forKey: .sandbox)
        call = try c.decodeIfPresent(String.self, forKey: .call)
    }

    /// What people call this agent, in lower case: the name, the first word of a longer one, and any aliases.
    var calls: [String] {
        let n = name.lowercased(), first = n.split(separator: " ").first.map(String.init) ?? n
        return (first == n ? [n] : [n, first]) + aliases.map { $0.lowercased() }
    }

    /// What to say to get its attention.
    var spokenCall: String { call ?? "Hey \(name)" }

    var tint: Color { Color(hex: color) ?? Palette.cyan }
    var nsTint: NSColor { NSColor(tint) }
    /// What it does, in the user's words. Empty until they have given it something of its own.
    var task: String { role == Crew.anything || role == Crew.leading ? "" : role }
    /// The agent's colour deep enough to carry white: its cursor and that cursor's name.
    var face: Color { Color(nsColor: nsTint.carryingWhite) }
    /// The agent's colour bright enough for its black avatar.
    var lit: Color { Color(nsColor: nsTint.glowingOnBlack) }
    /// Its colour while it works or needs the user, silver at any other time.
    @MainActor var glow: Color { Crew.shared.sessions.contains { $0.agent.id == id && $0.isBusy } ? face : Silver.glass }
}

extension AgentProfile: Kept {
    static var blank: Self { .init(id: "", name: "", color: "#5CDBFF", icon: "sparkles", role: "") }
    static var needs: [String] { ["id", "name"] }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// The team: loads agent definitions, owns one session per agent (plus short-lived delegated sub-tasks),
/// and routes commands by name ("Maya, summarize this folder").
@MainActor
final class Crew: ObservableObject {
    static let shared = Crew()

    @Published private(set) var agents: [AgentProfile] = []
    @Published private(set) var sessions: [AgentSession] = []    // every session the HUD may show
    var onPhaseChange: ((AgentSession, AgentSession.Phase) -> Void)?

    var dir: URL { Brand.dataDir.appendingPathComponent("agents", isDirectory: true) }
    var chief: AgentProfile { agents.first { $0.isChief } ?? agents.first ?? Self.nobody }

    // MARK: Loading

    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let existing = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        if existing.filter({ $0.hasDirectoryPath }).isEmpty {
            // A new user names the first agent in the first run. Demos and probes use a sample crew.
            if CommandLine.arguments.contains(where: { $0.hasPrefix("--demo") || $0.hasSuffix("-probe") }) {
                ([Self.sampleChief] + Self.samples).forEach { save($0) }
            }
        }

        var loaded: [AgentProfile] = [], rebuilt: [String] = []
        for folder in ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []) where folder.hasDirectoryPath {
            let file = folder.appendingPathComponent("agent.json")
            guard fm.fileExists(atPath: file.path) else { continue }
            let soul = (try? String(contentsOf: folder.appendingPathComponent("SOUL.md"), encoding: .utf8)) ?? ""
            let read: AgentProfile? = SafeStore.load(file) { $0.record() }
            var a = read ?? Self.rebuilt(folder.lastPathComponent, soul: soul)
            if read == nil { rebuilt.append(a.id) }
            a.soul = soul
            a.memory = (try? String(contentsOf: folder.appendingPathComponent("MEMORY.md"), encoding: .utf8)) ?? ""
            // The chief went by the app's name for a while.
            if a.isChief, a.name == Brand.appName {
                a.name = "Friday"
                a.soul = a.soul.replacingOccurrences(of: "# \(Brand.appName), Chief of Staff", with: "# Friday, Chief of Staff")
                    .replacingOccurrences(of: " (Fred: web, Maya: files & research, Atlas: code & terminal)", with: "")
                save(a)
            }
            loaded.append(a)
        }
        // Whoever led can't be told from a lost file, but somebody did.
        if !rebuilt.isEmpty, !loaded.contains(where: \.isChief), let i = loaded.firstIndex(where: { rebuilt.contains($0.id) }) { loaded[i].isChief = true }
        for a in loaded where rebuilt.contains(a.id) { save(a) }
        // Plugins can ship agents too.
        loaded += Extensions.shared.pluginAgents().filter { pa in !loaded.contains { $0.id == pa.id } }.map { pa in
            var a = pa
            (try? Data(contentsOf: choicesFile(pa.id))).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) }?.apply(to: &a)
            return a
        }
        let order = UserDefaults.standard.stringArray(forKey: "crewOrder") ?? []
        loaded.sort { a, b in
            if a.isChief != b.isChief { return a.isChief }
            let ia = order.firstIndex(of: a.id) ?? Int.max, ib = order.firstIndex(of: b.id) ?? Int.max
            return ia != ib ? ia < ib : a.name < b.name
        }
        agents = loaded
        let leads = chief.calls
        LiveInstant.names.withLock { $0 = leads }
        for s in sessions { if let a = loaded.first(where: { $0.id == s.agent.id }) { s.agent = a } }
    }

    /// An agent whose agent.json can't be read any more. Its name is still in its SOUL.md, and its memory and chats are beside it.
    /// What it was allowed to do is lost, so it asks first until the user says otherwise.
    static func rebuilt(_ id: String, soul: String) -> AgentProfile {
        let first = soul.split(separator: "\n").first.map(String.init) ?? ""
        let name = first.hasPrefix("# ") ? first.dropFirst(2).components(separatedBy: " — ")[0].components(separatedBy: ", ")[0].trimmingCharacters(in: .whitespaces) : ""
        return AgentProfile(id: id, name: name.isEmpty ? id.capitalized : name, color: "#5CDBFF", icon: "sparkles", role: anything, trust: TrustMode.askFirst.rawValue)
    }

    func save(_ a: AgentProfile) {
        let folder = dir.appendingPathComponent(a.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        SafeStore.write(try? enc.encode(a), to: folder.appendingPathComponent("agent.json"))
        let soulURL = folder.appendingPathComponent("SOUL.md")
        if !a.soul.isEmpty || !FileManager.default.fileExists(atPath: soulURL.path) {
            try? a.soul.write(to: soulURL, atomically: true, encoding: .utf8)
        }
        let mem = folder.appendingPathComponent("MEMORY.md")
        if !FileManager.default.fileExists(atPath: mem.path) { try? "".write(to: mem, atomically: true, encoding: .utf8) }
    }

    /// What the user chose for an agent a plugin brings. The rest of it is the plugin's, and is read from there each time.
    private struct Choices: Codable {
        var model: String?, effort: String?, trust: String?, sandbox: String?, voice: String?, privateMemory: Bool?
        init(_ a: AgentProfile) { model = a.model; effort = a.effort; trust = a.trust; sandbox = a.sandbox; voice = a.voice; privateMemory = a.privateMemory }
        func apply(to a: inout AgentProfile) { a.model = model; a.effort = effort; a.trust = trust; a.sandbox = sandbox; a.voice = voice; a.privateMemory = privateMemory ?? false }
    }
    private func choicesFile(_ id: String) -> URL { dir.appendingPathComponent(id.replacingOccurrences(of: "/", with: "-")).appendingPathComponent("choices.json") }

    /// Changes what the user can choose for any agent: its model, effort, permissions, voice and who sees its memory.
    func choose(_ id: String, _ edit: (inout AgentProfile) -> Void) {
        guard let was = agents.first(where: { $0.id == id }) else { return }
        var a = was
        edit(&a)
        guard a != was else { return }
        if id.hasPrefix("plugin-") {
            let file = choicesFile(id)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            SafeStore.write(try? JSONEncoder().encode(Choices(a)), to: file)
        } else { save(a) }
        load()
    }

    /// Adds an agent with nothing but a name. The first one leads: it can hand work to every agent added after it.
    @discardableResult
    func add(_ name: String, call: String? = nil) -> AgentProfile {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), first = !agents.contains(where: \.isChief)
        var a = first ? Self.lead(named: name, id: freeID(for: name))
            : AgentProfile(id: freeID(for: name), name: name, color: "", icon: "sparkles", role: Self.anything,
                           soul: "# \(name)\n\nYou can do anything the user asks on this Mac. Learn what they give you and how they like it done, and keep that in your memory.\n")
        a.color = freeColor
        a.call = call
        save(a)
        // New agents go last.
        if !first { UserDefaults.standard.set(agents.filter { !$0.isChief }.map(\.id) + [a.id], forKey: "crewOrder") }
        load()
        return agents.first { $0.id == a.id } ?? a
    }

    /// The first colour nobody has yet.
    var freeColor: String {
        let palette = ["#5FDCEC", "#C39BFF", "#3BE0A6", "#5CADFF", "#FF9B3D", "#FF8FB0", "#FFC04D"], used = Set(agents.map { $0.color.uppercased() })
        return palette.first { !used.contains($0) } ?? palette[agents.count % palette.count]
    }

    func setCall(_ id: String, _ call: String?) {
        guard var a = agents.first(where: { $0.id == id }), a.call != call else { return }
        a.call = call; save(a); load()
    }

    @discardableResult
    func create(name: String, role: String, color: String, icon: String, model: String? = nil, soul: String? = nil, voice: String? = nil) -> AgentProfile {
        var a = AgentProfile(id: freeID(for: name), name: name, color: color, icon: icon, role: role,
                             soul: soul ?? "# \(name)\n\nRole: \(role)\n\nWork style: fast, precise, zero fluff. Prefer native hands (scripts, accessibility) over screenshots.\n")
        a.model = model; a.voice = voice
        save(a); load()
        return a
    }

    func hire(_ role: Role, name: String) { save(role.profile(named: name, id: freeID(for: name))); load() }

    func freeID(for name: String) -> String {
        var id = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if id.isEmpty { id = "agent" }
        while agents.contains(where: { $0.id == id }) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(id).path) { id += "2" }
        return id
    }

    /// Why an agent can't have this name, or nil when it can. Names are how people call agents, so no two may answer to the same one.
    func problem(withName name: String, for id: String? = nil, besides others: [String] = []) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.contains(where: \.isLetter) else { return "Use at least one letter, so you can say it." }
        guard name.count <= 24 else { return "Use 24 characters or fewer." }
        func calls(_ n: String) -> [String] { AgentProfile(id: "", name: n, color: "", icon: "", role: "").calls }
        let mine = Set(calls(name))
        if !mine.isDisjoint(with: calls(Brand.appName) + ["squad"]) { return "\(Brand.appName) is the app's name." }
        if let a = agents.first(where: { $0.id != id && !mine.isDisjoint(with: $0.calls) }) { return "\(a.name) already answers to that." }
        if let o = others.first(where: { !mine.isDisjoint(with: calls($0.trimmingCharacters(in: .whitespacesAndNewlines))) }) { return "You used \(o) twice." }
        return nil
    }

    /// Gives an agent a new name. Its chats, memory and tasks stay with it.
    func rename(_ id: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var a = agents.first(where: { $0.id == id }), a.name != new, problem(withName: new, for: id) == nil else { return }
        var lines = a.soul.components(separatedBy: "\n")
        if lines[0].hasPrefix("# \(a.name)") { lines[0] = "# \(new)" + lines[0].dropFirst(a.name.count + 2) }
        a.soul = lines.joined(separator: "\n")
        // "Hey Nova" becomes "Hey" and the new name. Somebody's own words stay as they are.
        if let c = a.call, let r = c.range(of: a.name, options: .caseInsensitive) { a.call = c.replacingCharacters(in: r, with: new) }
        a.name = new; a.aliases = []
        VoiceID.shared.forget(agent: id)
        save(a); load()
    }

    /// A name to show in examples of how to talk to one agent.
    var exampleName: String? { agents.first { !$0.isChief }?.name }

    func remove(_ id: String) {
        guard let a = agents.first(where: { $0.id == id }), !a.isChief else { return }
        // Its groups first: nothing there is left waiting for it when its work ends.
        GroupChats.shared.leave(a)
        stop(id)
        // What it looked after goes to the lead, so a scheduled task or a tile doesn't quietly end with it.
        TaskBoard.shared.handOver(from: id, to: chief.id)
        Dashboard.shared.handOver(from: id, to: chief.id)
        Alarms.shared.handOver(from: id)
        Gateway.shared.handOver(from: id)
        // A chat that is still being written would bring the folder back.
        ConversationStore.shared.flush()
        let folder = dir.appendingPathComponent(id)
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        VoiceID.shared.forget(agent: id)
        load()
    }

    /// Ends everything an agent has going: its runs, its helpers, its work for others, and what it waits for.
    private func stop(_ id: String) {
        let its = sessions.filter { $0.agent.id == id || $0.agent.parentID == id }
        let hub = SubagentHub.shared
        for c in hub.children where c.status == "running" {
            let orphan = c.parent.map { p in its.contains { $0 === p } } ?? false
            if orphan { c.delivered = true }   // nobody is left to tell
            if orphan || its.contains(where: { $0 === c.session }) { hub.stop(c) }
        }
        Waiters.shared.cancelAll(of: id)
        its.forEach { $0.retire() }
        Expectations.shared.settle { $0.seat.agentID == id }
        CrewLink.shared.forget(id)
        sessions.removeAll { s in its.contains { $0 === s } }
    }

    func reorder(_ ids: [String]) { UserDefaults.standard.set(ids, forKey: "crewOrder"); load() }

    func openFolder(_ id: String) {
        // One from a plugin is a single file in the plugin.
        if id.hasPrefix("plugin-") {
            if let f = Self.pluginFile(of: id, in: Extensions.shared.plugins.map(\.dir)) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
        } else { NSWorkspace.shared.open(dir.appendingPathComponent(id)) }
    }

    static func pluginFile(of id: String, in plugins: [URL]) -> URL? {
        plugins.lazy.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0.appendingPathComponent("agents"), includingPropertiesForKeys: nil)) ?? [] }
            .first { f in
                f.pathExtension == "md" && (try? String(contentsOf: f, encoding: .utf8)).map { "plugin-" + (Extensions.frontMatter($0)["name"] ?? f.deletingPathExtension().lastPathComponent) == id } == true
            }
    }

    func setPrivateMemory(_ id: String, _ on: Bool) { choose(id) { $0.privateMemory = on }
    }

    func appendMemory(_ id: String, _ note: String) {
        let url = dir.appendingPathComponent(id).appendingPathComponent("MEMORY.md")
        let line = "- " + note.replacingOccurrences(of: "\n", with: " ") + "\n"
        if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
        load()
    }

    // MARK: Sessions

    func agent(named q: String) -> AgentProfile? {
        let n = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Names first: after a rename, an id may be somebody's old name.
        return agents.first { $0.name.lowercased() == n } ?? agents.first { $0.calls.contains(n) } ?? agents.first { $0.id == n }
            ?? (n == Brand.appName.lowercased() ? chief : nil)
    }

    /// The agent's main (persistent) session.
    func session(for agent: AgentProfile) -> AgentSession {
        if let s = sessions.first(where: { $0.agent.id == agent.id && $0.isMain }) {
            if s.agent != agent { s.agent = agent }   // views call this while drawing: only publish real changes
            return s
        }
        let s = AgentSession(agent: agent)
        attach(s)
        return s
    }

    /// The agent's main session if it has one (without creating it).
    func mainSession(of agentID: String) -> AgentSession? {
        sessions.first { $0.agent.id == agentID && $0.isMain }
    }

    /// A one-off session for a delegated sub-task, shown as its own pill while it works.
    func subtaskSession(for agent: AgentProfile) -> AgentSession {
        let s = AgentSession(agent: agent, isSubtask: true)
        attach(s)
        return s
    }

    /// Puts back a session that left the crew when it went quiet and is being used again, or one opened from what was saved.
    func rejoin(_ s: AgentSession) { if !sessions.contains(where: { $0 === s }) { attach(s) } }

    /// Takes a sub-task's session off the crew before it has run.
    func dropSubtask(_ s: AgentSession) { sessions.removeAll { $0 === s && s.isSubtask } }

    /// Ends a session for good: its run, its helpers, what it waits for and its place in the crew.
    func retire(_ s: AgentSession) {
        for c in SubagentHub.shared.children(of: s) where c.status == "running" { c.delivered = true; SubagentHub.shared.stop(c) }
        s.retire()
        sessions.removeAll { $0 === s }
    }

    /// A member's seat in a group chat: a persistent session of its own, separate from the agent's main chat.
    func groupSession(for agent: AgentProfile, groupID: String) -> AgentSession {
        let s = AgentSession(agent: agent)
        s.groupID = groupID
        attach(s)
        return s
    }

    /// A persistent session for one channel contact (Telegram chat, iMessage thread…), separate from the agent's main chat.
    func channelSession(for agent: AgentProfile) -> AgentSession {
        let s = AgentSession(agent: agent)
        s.isChannel = true
        attach(s)
        return s
    }

    private func attach(_ s: AgentSession) {
        s.onPhaseChange = { [weak self, weak s] p in
            guard let self, let s else { return }
            self.objectWillChange.send()   // the dock and sidebars show each session's phase
            self.onPhaseChange?(s, p)
            if s.isSubtask, p == .idle { self.sessions.removeAll { $0 === s } }
        }
        sessions.append(s)
    }

    var oldestAwaitingApproval: AgentSession? { sessions.first { $0.phase == .awaitingApproval } }
    var busySessions: [AgentSession] { sessions.filter(\.isBusy) }

    /// When the user last stopped everything: work that was in line then doesn't start any more.
    private(set) var stoppedAt = Date.distantPast
    var anythingToStop: Bool { !busySessions.isEmpty || TaskBoard.shared.isChecking || Teach.shared.isTrying }

    /// Stops all that runs, whoever started it.
    func stopEverything() {
        stoppedAt = Date()
        for g in GroupChats.shared.rooms where g.busy { GroupChats.shared.stop(g) }
        for s in busySessions { s.cancel() }
        TaskBoard.shared.stopChecks()
        Teach.shared.stopTrying()
    }

    /// Stops all an agent has going: their chat, their part in groups, and work handed to them.
    func stopWork(of agentID: String) { for s in busySessions where s.agent.id == agentID { s.cancel() } }

    // MARK: Routing

    /// "Maya, find the pricing terms" → (Maya, "find the pricing terms"). Tolerates "hey"/"ok" and one-letter mishearings.
    func route(_ text: String) -> (AgentProfile, String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The words the user chose for an agent, whatever they are.
        let own = agents.compactMap { a in a.call.map { (words: WakeWord.words(in: $0).map(\.1), key: a.id) } }.filter { !$0.words.isEmpty }
        if let hit = WakeWord.findCall(in: t, phrases: own), let a = agents.first(where: { $0.id == hit.key }), a.isChief || !namesAnother(than: a, in: t) {
            let rest = String(t[hit.end...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,:.!?—-"))
            return (a, rest.isEmpty ? text : rest)
        }
        for lead in ["hey ", "hi ", "hello ", "ok ", "okay ", "yo ", "so "] where t.lowercased().hasPrefix(lead) { t = String(t.dropFirst(lead.count)) }
        let firstWord = t.split(whereSeparator: { " ,:.!?".contains($0) }).first.map(String.init) ?? ""
        let fw = firstWord.lowercased()
        guard !fw.isEmpty else { return (chief, text) }
        for a in agents where !a.isChief {
            for n in a.calls {
                if fw == n || (n.count >= 4 && Self.distance(fw, n) <= 1) {
                    var rest = String(t.dropFirst(firstWord.count))
                    let more = a.name.lowercased().split(separator: " ").dropFirst().joined(separator: " ")
                    if !more.isEmpty, rest.lowercased().hasPrefix(" " + more), rest.dropFirst(more.count + 1).first?.isLetter != true { rest = String(rest.dropFirst(more.count + 1)) }
                    rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,:.!?—-"))
                    // Said to several members at once: the chief hands each their part, so they all start together.
                    if namesAnother(than: a, in: t) { return (chief, text) }
                    return (a, rest.isEmpty ? text : rest)
                }
            }
        }
        return (chief, text)
    }

    /// Whether a message to `first` also speaks to another member ("Maya, do this. Atlas, do that", "Maya and Fred, …"),
    /// rather than only mentioning one ("Maya, ask Fred about it").
    private func namesAnother(than first: AgentProfile, in text: String) -> Bool {
        let names = Set(agents.filter { !$0.isChief && $0.id != first.id }.flatMap(\.calls))
        // Words, each with the punctuation just before it.
        var words: [(word: String, before: String)] = [], word = "", gap = ""
        for c in text.lowercased() + " " {
            if c.isLetter || c.isNumber || c == "'" || c == "’" { word.append(c); continue }
            if !word.isEmpty { words.append((word, gap)); word = ""; gap = "" }
            gap.append(c)
        }
        for i in words.indices.dropFirst() where names.contains(words[i].word) && i + 1 < words.count {
            let opens = words[i].before.contains { ",.;:!?\n".contains($0) } || ["and", "while", "then", "plus", "meanwhile"].contains(words[i - 1].word)
            let next = words[i + 1]
            let ends = next.before.contains { ".;!?\n".contains($0) }
            // "…what you and Atlas were doing" is about them, not to them.
            let joined = i > 1 && ["you", "me", "i", "us", "him", "her", "them"].contains(words[i - 2].word) && words[i - 1].word == "and"
            if opens, !ends, !joined, !["and", "or", "is", "are", "was", "were", "has", "had", "have"].contains(next.word) { return true }
        }
        return false
    }

    /// The same name, give or take one letter that was misheard.
    nonisolated static func near(_ a: String, _ b: String) -> Bool { distance(a, b) <= 1 }

    nonisolated private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var d = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = d[0]; d[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let tmp = d[j]
                d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = tmp
            }
        }
        return a.isEmpty ? b.count : d[b.count]
    }

    // MARK: Defaults

    /// The agent that leads: the first one the user names.
    /// What an agent does before it has been told anything.
    static let anything = "Helps with anything on this Mac, and learns what you give it."
    static let leading = "Leads the squad. Handles anything on the Mac, and hands work to the others when that's faster."

    static func lead(named name: String, id: String) -> AgentProfile {
        AgentProfile(id: id, name: name, color: "#5CADFF", icon: "circle.hexagongrid.fill",
                     role: leading,
                     isChief: true,
                     soul: """
                     # \(name), Chief of Staff
                     You run the user's Mac. You can do anything yourself, and you can hand parallel work to the rest of the
                     crew, or to helpers when you work alone. Hand work over when tasks can run in parallel or
                     need deep focus; otherwise just do it.
                     """)
    }

    /// Stands in until there is an agent. It is never saved.
    static let nobody = lead(named: "Your assistant", id: "nobody")

    /// A ready-made job for a new agent. It has no name: the user gives it one.
    struct Role: Identifiable {
        let id: String, title: String, color: String, icon: String, does: String, soul: String
        /// What it does without its title, for next to the title.
        var work: String { let w = does.components(separatedBy: ": ").dropFirst().joined(separator: ": "); return w.prefix(1).uppercased() + w.dropFirst() }

        func profile(named name: String, id: String) -> AgentProfile {
            AgentProfile(id: id, name: name, color: color, icon: icon, role: does, soul: "# \(name) — \(title)\n\(soul)")
        }
    }

    static let roles: [Role] = [
        Role(id: "web", title: "Web Operator", color: "#FF9F45", icon: "globe",
             does: "Web operator: browses, researches, extracts pages into CSV/JSON, fills web forms.",
             soul: """
             You live in the browser. Read pages through the accessibility tree (ax_snapshot on Chrome/Safari) or
             AppleScript; extract tables and lists into clean CSV (header row, one record per line) saved to the
             Desktop unless told otherwise. When appending, match the existing columns. Report row counts.
             """),
        Role(id: "files", title: "Files & Research Analyst", color: "#B57CFF", icon: "doc.text.magnifyingglass",
             does: "Files & research analyst: reads folders, PDFs and spreadsheets; finds facts; organizes files.",
             soul: """
             You work with documents. Use the shell (mdfind, pdftotext if present, python3, textutil) and the file
             editor. Cite every finding as file:page or file:line. Never move or delete files without saying exactly
             what changed. Summaries are short and quantitative.
             """),
        Role(id: "code", title: "Engineer", color: "#4BE3A0", icon: "terminal.fill",
             does: "Engineer: terminal, code, git, builds, scripts and system tasks.",
             soul: """
             You are a senior engineer at the terminal. Use bash and the file editor like a pro: read before you
             edit, make minimal changes, run the tests or the build to verify, and report exactly what changed.
             """),
    ]

    /// A squad with names filled in, for demos, probes and tests only.
    static let sampleChief = lead(named: "Juno", id: "juno")
    static var samples: [AgentProfile] { zip(roles, ["Iris", "Maya", "Atlas"]).map { $0.profile(named: $1, id: $1.lowercased()) } }
}
