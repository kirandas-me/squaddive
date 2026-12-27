import Combine
import Foundation

/// One line in a group chat.
struct GroupMessage: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case user, post, reply, notice }
    var id = UUID().uuidString
    var from: String                 // an agent id, or "you"
    var kind: Kind
    var text: String
    var at = Date()
    var attachments: [String] = []
    /// The members an agent said it to. Nil: to everyone.
    var to: [String]?
    /// The parts the user split it into, and who got each.
    var shares: [GroupShare]?
    /// Buttons offered under a reply.
    var offers: [Offer]?
}

extension GroupMessage: Kept {
    static var blank: Self { .init(from: "", kind: .notice, text: "") }
    static var needs: [String] { ["from", "kind", "text"] }
}

/// What a group was pointed at (a folder, file, tab, window, or nothing).
struct GroupTarget: Codable, Equatable {
    var label: String
    var symbol: String
    var context: String
    var paths: [String] = []

    /// What it is, for the squad's shared record.
    var about: String { context.replacingOccurrences(of: #"^The (user dropped the group on|group's work is about) "#, with: "", options: .regularExpression) }

    init(label: String, symbol: String, context: String, paths: [String] = []) {
        self.label = label; self.symbol = symbol; self.context = context; self.paths = paths
    }

    init(_ t: DropTarget) {
        label = t.shortLabel; symbol = t.symbol; paths = t.paths
        context = t.contextLine.replacingOccurrences(of: "dropped you on", with: "dropped the group on")
            .replacingOccurrences(of: "dragged these onto you", with: "gave the group these")
    }

    /// A target named in words (a path or a URL), e.g. by the chief.
    init?(named s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("http://") || t.hasPrefix("https://") {
            label = URL(string: t)?.host ?? t; symbol = "globe"; context = "The group's work is about the web page \(t)."
            return
        }
        let path = (t as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        label = (path as NSString).lastPathComponent
        symbol = exists && isDir.boolValue ? "folder.fill" : "doc.fill"
        context = exists ? "The group's work is about the \(isDir.boolValue ? "folder" : "file") \(path)." : "The group's work is about \(t)."
    }
}

/// A group chat: the user and several agents working on one request together. Each agent works in its own session;
/// what anyone says here reaches the others, and agents coordinate through the `team` tool.
@MainActor
final class GroupChat: ObservableObject, Identifiable {
    let id: String
    let created: Date
    @Published var title: String
    @Published var memberIDs: [String]
    @Published var target: GroupTarget?
    @Published var messages: [GroupMessage] = []
    /// Files and folders an agent is changing right now (path → agent id). Released when that agent's run ends.
    @Published var claims: [String: String] = [:]
    @Published var updated: Date
    /// Who's on what, newest first.
    @Published var parts: [GroupPart] = []
    /// Members in a `team` wait, and who for (empty: for anyone). Members of `sources` are using what that teammate sent.
    @Published var waitingFor: [String: [String]] = [:]
    var sources: [String: String] = [:]
    /// Started by voice: the lead's final answer is spoken when the whole group is done.
    var announce = false
    /// Started by an agent in dry run (its id): the whole group stays in dry run until the user, with that over, writes to it.
    var dryRunBy: String?
    var conversations: [String: String] = [:]          // agent id → its conversation for this group
    /// What its members are called, also once they have left.
    fileprivate(set) var names: [String: String] = [:]

    fileprivate var sessions: [String: AgentSession] = [:]
    fileprivate var watchers: [String: AnyCancellable] = [:]
    fileprivate var wakesSinceUser: [String: Int] = [:]
    fileprivate var leadNotifiedAt = 0                  // message count when the lead was last woken for a round-up
    fileprivate var talk: UUID?                         // the user's latest message in the squad's shared record
    fileprivate var round: Set<String> = []             // members the user's latest message went to
    fileprivate var deleted = false                     // nothing that ends late writes it back
    fileprivate(set) var halted = false                 // stopped: nobody is woken until the user writes again

    init(id: String, title: String, memberIDs: [String], target: GroupTarget?, created: Date = Date()) {
        self.id = id; self.title = title; self.memberIDs = memberIDs; self.target = target
        self.created = created; self.updated = created
    }

    var members: [AgentProfile] { memberIDs.compactMap { id in Crew.shared.agents.first { $0.id == id } } }

    /// The chief leads when it is in the group; otherwise the first agent added.
    var leadID: String {
        memberIDs.first { id in Crew.shared.agents.first { $0.id == id }?.isChief == true } ?? memberIDs.first ?? ""
    }

    func name(_ id: String) -> String {
        id == "you" ? "You" : Crew.shared.agents.first { $0.id == id }?.name ?? names[id] ?? "Someone who left"
    }

    /// The live session of a member, if it has been created.
    func liveSession(_ agentID: String) -> AgentSession? { sessions[agentID] }
    var busy: Bool { sessions.values.contains { $0.isBusy } }

    func status(_ agentID: String) -> String {
        guard let s = sessions[agentID] else { return "idle" }
        if waitingFor[agentID] != nil { return "waiting for teammates" }
        switch s.phase {
        case .awaitingApproval: return "waiting for the user's approval: \(s.approval?.title ?? "")"
        case .thinking, .acting:
            let doing = s.steps.last(where: { $0.state == .running })?.title ?? s.steps.last?.title ?? ""
            return doing.isEmpty ? "working" : "working · \(doing.prefix(80))"
        default: return "idle"
        }
    }
}

@MainActor
final class GroupChats: ObservableObject {
    static let shared = GroupChats()
    typealias Outcome = Tools.Outcome

    @Published private(set) var rooms: [GroupChat] = []
    /// Shows a group in the main window (set by the app).
    var onShow: ((GroupChat) -> Void)?
    /// Most wakes one agent message can cause per member between two user messages (stops ping-pong loops).
    static let wakeLimit = 8

    private var loaded = false
    var dir: URL { Brand.dataDir.appendingPathComponent("groups", isDirectory: true) }

    // MARK: Store

    private struct Saved: Codable {
        var id: String, title: String, memberIDs: [String], target: GroupTarget?, created: Date, updated: Date
        var messages: [GroupMessage], conversations: [String: String]
        var dryRunBy: String?
        var parts: [GroupPart]?
        var names: [String: String]?
    }

    func load() {
        loaded = true
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [GroupChat] = []
        for f in files where f.pathExtension == "json" {
            guard let s: Saved = SafeStore.load(f, salvage: { r in
                guard let id: String = r.value("id"), let members: [String] = r.value("memberIDs"), let messages: [GroupMessage] = r.list("messages") else { return nil }
                let made = r.value("created") ?? messages.first?.at ?? Date()
                return Saved(id: id, title: r.value("title") ?? "Group", memberIDs: members, target: r.value("target"), created: made, updated: r.value("updated") ?? made,
                             messages: messages, conversations: r.value("conversations") ?? [:], dryRunBy: r.value("dryRunBy"), parts: r.value("parts"), names: r.value("names"))
            }) else { continue }
            if let live = rooms.first(where: { $0.id == s.id }) { out.append(live); continue }
            let g = GroupChat(id: s.id, title: s.title, memberIDs: s.memberIDs, target: s.target, created: s.created)
            g.messages = s.messages; g.updated = s.updated; g.conversations = s.conversations; g.dryRunBy = s.dryRunBy; g.names = s.names ?? [:]
            // Nothing runs across a restart, so what was going then has stopped.
            g.parts = (s.parts ?? []).map { var p = $0; if p.state == .going { p.state = .stopped; p.note = nil }; return p }
            out.append(g)
        }
        rooms = out.sorted { $0.updated > $1.updated }
    }

    func save(_ g: GroupChat) {
        guard !g.deleted else { return }
        for a in g.members { g.names[a.id] = a.name }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        let s = Saved(id: g.id, title: g.title, memberIDs: g.memberIDs, target: g.target, created: g.created, updated: g.updated,
                      messages: g.messages, conversations: g.conversations, dryRunBy: g.dryRunBy, parts: g.parts, names: g.names)
        SafeStore.write(try? enc.encode(s), to: dir.appendingPathComponent("\(g.id).json"))
    }

    func room(_ id: String) -> GroupChat? {
        if !loaded { load() }
        return rooms.first { $0.id == id }
    }

    func room(for s: AgentSession?) -> GroupChat? { s?.groupID.flatMap { room($0) } }

    func delete(_ g: GroupChat) {
        g.deleted = true
        for id in Array(g.sessions.keys) { letGo(of: id, in: g) }
        try? FileManager.default.trashItem(at: dir.appendingPathComponent("\(g.id).json"), resultingItemURL: nil)
        rooms.removeAll { $0 === g }
    }

    /// Ends a member's seat, and everything the group waits for or keeps for it.
    private func letGo(of agentID: String, in g: GroupChat) {
        g.watchers[agentID] = nil
        if let s = g.sessions.removeValue(forKey: agentID) { Crew.shared.retire(s) }
        g.claims = g.claims.filter { $0.value != agentID }
        g.waitingFor[agentID] = nil
        g.round.remove(agentID)
        g.close(agentID, stopped: true)
    }

    /// An agent that is being removed leaves its groups. What it said stays under its name. Like its tasks, a group nobody is left in
    /// goes to the lead.
    func leave(_ agent: AgentProfile) {
        if !loaded { load() }
        for g in rooms where g.memberIDs.contains(agent.id) {
            letGo(of: agent.id, in: g)
            g.names[agent.id] = agent.name
            g.memberIDs.removeAll { $0 == agent.id }
            var notice = "\(agent.name) left."
            if g.members.isEmpty, Crew.shared.chief.id != agent.id { g.memberIDs = [Crew.shared.chief.id]; notice += " \(Crew.shared.chief.name) joined." }
            g.messages.append(GroupMessage(from: "you", kind: .notice, text: notice))
            save(g)
        }
    }

    func rename(_ g: GroupChat, to t: String) { g.title = t; save(g) }

    func stop(_ g: GroupChat) {
        // First, so the lead isn't woken to sum up what is being stopped, nor a member by the last words of another.
        g.halted = true
        g.waitingFor.removeAll()
        g.round = []
        for s in g.sessions.values where s.isBusy { s.cancel() }
    }

    // MARK: Starting

    /// Opens a group with these agents. With a request, everyone starts on it at once; without, the group waits
    /// for the user's first message.
    @discardableResult
    func start(members: [AgentProfile], target: GroupTarget?, request: String?, attachments: [String] = [], show: Bool = false, dryRunBy: String? = nil,
               moment: Task<ScreenMoment, Never>? = nil) -> GroupChat {
        if !loaded { load() }
        var ids: [String] = []
        for m in members where !ids.contains(m.id) { ids.append(m.id) }
        let req = request?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = req.isEmpty ? ids.map { id in Crew.shared.agents.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
                                : ConversationStore.title(from: req)
        let g = GroupChat(id: "g-" + UUID().uuidString.prefix(8).lowercased(), title: title, memberIDs: ids, target: target)
        g.dryRunBy = dryRunBy
        rooms.insert(g, at: 0)
        let names = g.members.map(\.name)
        let lead = g.name(g.leadID)
        var notice = "\(Self.list(names)) joined. \(lead) leads."
        if let t = target { notice += " Working on \(t.label)." }
        g.messages.append(GroupMessage(from: "you", kind: .notice, text: notice))
        save(g)
        if show { onShow?(g) }
        if !req.isEmpty { post(req, to: g, attachments: attachments + (target?.paths ?? []), moment: moment) }
        return g
    }

    /// The first few sentences of a reply, as plain speech.
    static func spokenSummary(_ reply: String) -> String {
        let plain = Speaker.speakable(reply)
        var out = ""
        for s in plain.components(separatedBy: ". ") {
            if !out.isEmpty, out.count + s.count > 320 { break }
            out += (out.isEmpty ? "" : ". ") + s
        }
        return "The group's done. " + out
    }

    static func list(_ names: [String]) -> String {
        names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    // MARK: Sessions

    func session(_ g: GroupChat, _ agentID: String) -> AgentSession? {
        guard let agent = Crew.shared.agents.first(where: { $0.id == agentID }) else { return nil }
        if let s = g.sessions[agentID] { return s }
        let s = Crew.shared.groupSession(for: agent, groupID: g.id)
        if let cid = g.conversations[agentID] { s.open(cid) }
        if s.title.isEmpty { s.title = "Group · \(g.title)" }
        g.conversations[agentID] = s.conversationID
        g.sessions[agentID] = s
        var was = s.phase
        g.watchers[agentID] = s.$phase.receive(on: DispatchQueue.main).sink { [weak self, weak g, weak s] p in
            guard let self, let g, let s else { return }
            let wasBusy = was == .thinking || was == .acting || was == .awaitingApproval
            was = p
            if wasBusy, p == .done || p == .failed { self.finished(s, agentID: agentID, in: g, failed: p == .failed) }
            g.objectWillChange.send()
        }
        return s
    }

    // MARK: Messages

    /// The user says something in the group. It reaches the members it @mentions, or everyone. With `shares`, the user has said
    /// who does which part: each of those members gets the whole message and their own part.
    func post(_ text: String, to g: GroupChat, attachments: [String] = [], shares: [GroupShare] = [], moment: Task<ScreenMoment, Never>? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !attachments.isEmpty else { return }
        let body = t.isEmpty ? "See the attached files." : t
        g.messages.append(GroupMessage(from: "you", kind: .user, text: body, attachments: attachments, shares: shares.isEmpty ? nil : shares))
        g.wakesSinceUser = [:]; g.halted = false
        g.leadNotifiedAt = g.messages.count
        let addressed = shares.isEmpty ? mentions(in: body, g: g, excluding: nil) : Set(shares.map(\.agentID))
        // Something said to one member is that member's part. Said to everyone, the lead splits it (`team` post with parts).
        g.give(shares.isEmpty && t.count > 0 && addressed.count == 1 ? addressed.map { GroupShare(agentID: $0, text: Self.unaddressed(body, by: g.members)) } : shares)
        touch(g)
        if let by = g.dryRunBy, trust(of: by) != .dryRun { g.dryRunBy = nil }
        let recipients = g.members.map(\.id).filter { addressed.isEmpty || addressed.contains($0) }
        g.round = Set(recipients)
        // Everyone gets the same look at the screen, taken once.
        let moment = moment ?? Task { ScreenMoment(world: await WorldState.shared.reading()) }
        let seats = recipients.compactMap { id in session(g, id).map { (id, $0) } }
        g.talk = SharedTalk.shared.note(body, to: recipients, conversations: Set(seats.map { $0.1.conversationID }), about: g.target?.about)
        for (id, s) in seats {
            let said = shares.isEmpty ? body : g.brief(body, shares: shares, for: id)
            if !s.isBusy { s.inheritsDryRun = g.dryRunBy != nil }
            if s.isBusy { s.steer(said, attachments: attachments, moment: moment) }
            else { s.run(said, origin: "Group", attachments: attachments, keepThread: true, moment: moment) }
        }
    }

    /// An agent says something in the group (a `team` post or its final reply).
    func agentSays(_ text: String, from agentID: String, in g: GroupChat, kind: GroupMessage.Kind, to explicit: [String] = [], files: [String] = [], wakes: Bool = true) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let named = Set(explicit.compactMap { n in g.members.first { Self.matches($0, n) }?.id }).union(mentions(in: t, g: g, excluding: agentID)).subtracting([agentID])
        g.messages.append(GroupMessage(from: agentID, kind: kind, text: t, attachments: files, to: named.isEmpty || named.count >= g.memberIDs.count - 1 && named.count > 1 ? nil : g.memberIDs.filter(named.contains)))
        touch(g)
        let allIdle = g.memberIDs.filter { $0 != g.leadID }.allSatisfy { !(g.sessions[$0]?.isBusy ?? false) }
        let wrapped = "<team_message from=\"\(g.name(agentID))\"\(kind == .reply ? " kind=\"final reply\"" : "")>\n\(t)\(files.isEmpty ? "" : "\nFiles: " + files.joined(separator: ", "))\n</team_message>"
        for id in g.memberIDs where id != agentID {
            if g.waitingFor[id] != nil { continue }                       // their `team wait` returns it
            guard let s = session(g, id) else { continue }
            if s.isBusy { s.deliver(wrapped, display: "\(g.name(agentID)): \(t.prefix(60))", conversationID: s.conversationID); continue }
            // Idle members are woken only when someone asks for them, or (the lead) when everyone else has finished.
            guard wakes, !g.halted else { continue }
            let roundUp = id == g.leadID && kind == .reply && allIdle && !s.stopped && g.round.count > 1 && g.round.contains(id)
                && g.messages.count > g.leadNotifiedAt
            guard named.contains(id) || roundUp else { continue }
            guard g.wakesSinceUser[id, default: 0] < Self.wakeLimit else { continue }
            g.wakesSinceUser[id, default: 0] += 1
            var text = wrapped
            if roundUp {
                g.leadNotifiedAt = g.messages.count
                let finals = g.messages.suffix(30).filter { $0.kind == .reply && $0.from != id && !$0.text.isEmpty }.suffix(g.memberIDs.count)
                text = "Everyone else in the group has finished. Their latest replies:\n" +
                    finals.map { "<team_message from=\"\(g.name($0.from))\" kind=\"final reply\">\n\($0.text)\n</team_message>" }.joined(separator: "\n") +
                    "\nCheck the combined result against the request, fix or ask for anything missing, then give the user the team's answer."
            }
            // Asked by an agent in dry run, a teammate rehearses too.
            s.inheritsDryRun = g.dryRunBy != nil || named.contains(id) && g.sessions[agentID]?.trust == .dryRun
            s.deliver(text, display: "\(g.name(agentID)) in \(g.title.prefix(30))", conversationID: s.conversationID)
        }
    }

    private func finished(_ s: AgentSession, agentID: String, in g: GroupChat, failed: Bool) {
        g.conversations[agentID] = s.conversationID
        g.claims = g.claims.filter { $0.value != agentID }
        g.waitingFor[agentID] = nil
        g.close(agentID, stopped: failed)
        let reply = s.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        SharedTalk.shared.result(g.talk, from: agentID, reply)
        // Came back to it by itself and had nothing to say.
        if !reply.contains("[SILENT]") {
            let said = g.messages.count
            agentSays(failed && reply.isEmpty ? "Stopped." : reply, from: agentID, in: g, kind: .reply, wakes: !s.stopped)
            // What it offers stays under what it said. When it only offered something, that is its reply.
            if !s.offers.isEmpty {
                if g.messages.count == said { g.messages.append(GroupMessage(from: agentID, kind: .reply, text: "")) }
                g.messages[said].offers = s.offers
            }
        }
        save(g)
        if g.announce, agentID == g.leadID, !g.busy, !reply.isEmpty {
            g.announce = false
            Speaker.shared.say(Self.spokenSummary(reply), as: s.agent)
        }
    }

    /// Something offered once a member had answered already goes under its last reply.
    func offered(_ o: Offer, by s: AgentSession) {
        guard let g = room(for: s), let i = g.messages.lastIndex(where: { $0.from == s.agent.id && $0.kind == .reply }) else { return }
        g.messages[i].offers = (g.messages[i].offers ?? []) + [o]
        save(g)
    }

    /// The user chose one of the buttons under a reply.
    func resolved(_ offerID: String, with label: String, in groupID: String) {
        guard let g = room(groupID) else { return }
        for i in g.messages.indices { if let j = g.messages[i].offers?.firstIndex(where: { $0.id == offerID }) { g.messages[i].offers?[j].resolved = label; save(g) } }
    }

    private func trust(of agentID: String) -> TrustMode {
        let app = Settings.shared.trust
        return app == .dryRun ? app : Crew.shared.agents.first { $0.id == agentID }?.trust.flatMap(TrustMode.init(rawValue:)) ?? app
    }

    private func touch(_ g: GroupChat) {
        g.updated = Date()
        if let i = rooms.firstIndex(where: { $0 === g }), i != 0 { rooms.remove(at: i); rooms.insert(g, at: 0) }
        save(g)
    }

    static func matches(_ a: AgentProfile, _ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@ ,.:;!?"))
        return a.calls.contains(n) || n == a.id
    }

    /// The parts of a split as an agent wrote them. Names nobody in the group has are left out.
    static func shares(_ raw: Any?, among members: [AgentProfile]) -> [GroupShare] {
        (raw as? [[String: Any]] ?? []).compactMap { p in
            guard let n = p["agent"] as? String, let m = members.first(where: { matches($0, n) }),
                  let t = (p["part"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return GroupShare(agentID: m.id, text: t)
        }
    }

    /// A request without the name it opens with ("@Maya, take the PDFs" → "Take the PDFs").
    static func unaddressed(_ text: String, by members: [AgentProfile]) -> String {
        guard let first = text.split(whereSeparator: { $0.isWhitespace || ",:".contains($0) }).first, members.contains(where: { matches($0, String(first)) }) else { return text }
        let rest = text.dropFirst(first.count).drop { $0.isWhitespace || ",:".contains($0) }
        return rest.isEmpty ? text : rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Members named with @Name anywhere, or by name at the very start ("Maya, take the PDFs").
    func mentions(in text: String, g: GroupChat, excluding: String?) -> Set<String> {
        var out = Set<String>()
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ":" || $0 == ";" }).map(String.init)
        for w in words where w.hasPrefix("@") {
            if let m = g.members.first(where: { Self.matches($0, w) }) { out.insert(m.id) }
        }
        if let first = words.first, !first.hasPrefix("@"), let m = g.members.first(where: { Self.matches($0, first) }),
           text.dropFirst(first.count).first.map({ ",:".contains($0) }) == true {
            out.insert(m.id)
        }
        if let e = excluding { out.remove(e) }
        return out
    }

    // MARK: What an agent sees

    /// Added to every run of a group member's session.
    func contextBlock(for s: AgentSession) -> String? {
        guard let g = room(for: s) else { return nil }
        let me = s.agent.id
        var lines = ["<group_chat title=\"\(g.title)\">",
                     "You are \(s.agent.name), in a group chat with the user and teammates, all working on the user's requests together. Members:"]
        for a in g.members {
            var l = "- \(a.name)"
            var tags: [String] = []
            if a.id == me { tags.append("you") }
            if a.id == g.leadID { tags.append("lead") }
            if !tags.isEmpty { l += " (\(tags.joined(separator: ", ")))" }
            if !a.role.isEmpty { l += " — \(a.role)" }
            if a.id != me { l += " · \(g.status(a.id))" }
            lines.append(l)
        }
        if let t = g.target { lines.append(t.context) }
        let going = g.partsReport
        if !going.isEmpty { lines.append("Who's on what right now:"); lines += going }
        let others = g.claims.filter { $0.value != me }
        if !others.isEmpty { lines.append("Being changed by teammates right now: " + others.map { "\($0.key) (\(g.name($0.value)))" }.sorted().joined(separator: "; ")) }
        lines += [
            "How the group works:",
            "- The user's messages reach everyone, or only the members they address by name. Teammates' messages reach you as <team_message from=\"…\">.",
            "- Use the `team` tool to post to the group, read it, claim files before changing them, and wait for teammates. Naming @Someone in a post or reply wakes that teammate if they are idle; do it only when you need them to act.",
            "- \(g.name(g.leadID)) leads. When a request doesn't already say who does what, the lead posts the split first (with `parts`, so the user sees who is on what) and the others wait for it (`team` wait) before starting; anyone whose part is already clear starts right away. Split by what each member is best at, and so that no two members change the same thing.",
            "- Don't redo what a teammate has claimed or reported done. If you need something another member is changing, ask them.",
            "- Your final reply is posted to the group for the user and teammates: keep it about your part. When everyone else has finished, the lead is woken to check the combined result and give the user the team's answer.",
            "</group_chat>",
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: Claims

    static func normalize(_ path: String, cwd: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        if !p.hasPrefix("/") { p = (cwd as NSString).appendingPathComponent(p) }
        p = (p as NSString).standardizingPath
        // One spelling per file whether or not it exists yet (/tmp vs /private/tmp, symlinked folders):
        // resolve the deepest existing folder for real and keep the rest as written.
        var head = p, tail: [String] = []
        while head.count > 1, !FileManager.default.fileExists(atPath: head) {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        if let r = realpath(head, nil) { head = String(cString: r); free(r) }
        return tail.reduce(head) { ($0 as NSString).appendingPathComponent($1) }
    }

    static func overlaps(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }

    /// The member holding a claim that covers `path`, other than `me`.
    func holder(of path: String, in g: GroupChat, except me: String) -> String? {
        g.claims.first { $0.value != me && Self.overlaps($0.key, path) }?.value
    }

    /// Before a file edit by a group member: refuses it when a teammate is changing that file, otherwise claims it.
    func editGuard(_ input: [String: Any], ctx: ToolContext) -> Outcome? {
        guard let s = ctx.session, let g = room(for: s) else { return nil }
        let cmd = input["command"] as? String ?? "view"
        guard cmd != "view", let raw = input["path"] as? String, !raw.isEmpty else { return nil }
        let path = Self.normalize(raw, cwd: ctx.cwd)
        if let other = holder(of: path, in: g, except: s.agent.id) {
            return Outcome(content: "\(g.name(other)) is changing \(path) right now. Ask them in the group (team post) or wait for them (team wait) before editing it.",
                           isError: true, summary: "\(g.name(other)) has \((path as NSString).lastPathComponent)")
        }
        if g.claims[path] == nil, !g.claims.contains(where: { $0.value == s.agent.id && Self.overlaps($0.key, path) && path.hasPrefix($0.key) }) {
            g.claims[path] = s.agent.id
        }
        return nil
    }

    // MARK: Tools

    static func definitions(for ctx: ToolContext) -> [[String: Any]] {
        var defs: [[String: Any]] = []
        if ctx.session?.groupID != nil {
            defs.append(Tools.tool("team",
                "Work with your group. post: say something to the group (message; `to` names teammates to wake; `parts` says who does what when you split the work, wakes them, and shows the user; `paths` are files to show with it). progress: a few words on how far your own part is (message), shown to the user beside it. read: recent messages, what each member is doing, and current claims. claim: mark files or folders you are about to change (paths) so teammates leave them alone — edits through the file editor claim automatically, and claims last until your run ends. release: drop your claims (paths, or all). wait: pause until a teammate posts or finishes; with `for`, until those teammates are all idle (timeout_seconds, default 300, max 900).",
                ["action": ["type": "string", "enum": ["post", "progress", "read", "claim", "release", "wait"]],
                 "message": ["type": "string"],
                 "to": ["type": "array", "items": ["type": "string"], "description": "teammate names"],
                 "parts": ["type": "array", "items": ["type": "object", "properties": ["agent": ["type": "string"], "part": ["type": "string", "description": "a few words"]], "required": ["agent", "part"]]],
                 "paths": ["type": "array", "items": ["type": "string"]],
                 "for": ["type": "array", "items": ["type": "string"], "description": "teammate names, or [\"all\"]"],
                 "limit": ["type": "integer", "description": "messages to read, default 30"],
                 "timeout_seconds": ["type": "integer"]],
                required: ["action"]))
        }
        if !ctx.isSubtask, ctx.session?.groupID == nil, Crew.shared.agents.count > 1 {
            defs.append(Tools.tool("team_up",
                "Start a group chat in which several crew members (you can include yourself) work on a task together: they coordinate with each other, and the user can read along and join in. Returns at once; the group works in the background and its result appears in the group chat. Use it when the user asks for agents to work as a group or team.",
                ["agents": ["type": "array", "items": ["type": "string", "enum": Crew.shared.agents.map(\.name)], "description": "two or more"],
                 "task": ["type": "string", "description": "the request, as the group should receive it"],
                 "target": ["type": "string", "description": "optional file or folder path, or URL, the work is about"],
                 "show": ["type": "boolean", "description": "open the group chat in the main window (default false)"]],
                required: ["agents", "task"]))
        }
        return defs
    }

    func run(_ name: String, _ input: [String: Any], ctx: ToolContext) async -> Outcome? {
        switch name {
        case "team_up":
            let names = input["agents"] as? [String] ?? []
            var members: [AgentProfile] = []
            for n in names {
                guard let a = Crew.shared.agents.first(where: { Self.matches($0, n) }) else {
                    return Outcome(content: "No crew member called \(n). Crew: \(Crew.shared.agents.map(\.name).joined(separator: ", ")).", isError: true, summary: "Unknown agent \(n)")
                }
                if !members.contains(a) { members.append(a) }
            }
            guard members.count >= 2 else { return Outcome(content: "A group needs at least two agents.", isError: true, summary: "Group needs two agents") }
            let task = (input["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { return Outcome(content: "Give the group a task.", isError: true, summary: "No task") }
            let target = (input["target"] as? String).flatMap { GroupTarget(named: $0) }
            let g = start(members: members, target: target, request: task, show: input["show"] as? Bool == true,
                          dryRunBy: ctx.session?.trust == .dryRun ? ctx.agent.id : nil)
            g.announce = ctx.session?.viaVoice == true
            return Outcome(content: "Started the group chat \"\(g.title)\" (\(g.id)) with \(Self.list(members.map(\.name))); \(g.name(g.leadID)) leads. They're working on it now; the user can follow and join in: the group is on the rail, under the agents.",
                           summary: "Group: \(members.map(\.name).joined(separator: ", "))")

        case "team":
            guard let s = ctx.session, let g = room(for: s) else { return Outcome(content: "You're not in a group chat.", isError: true, summary: "Not in a group") }
            let me = s.agent.id
            switch input["action"] as? String ?? "read" {
            case "post":
                let m = (input["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !m.isEmpty else { return Outcome(content: "Nothing to post.", isError: true, summary: "Empty post") }
                let shares = Self.shares(input["parts"], among: g.members)
                g.give(shares)
                agentSays(m, from: me, in: g, kind: .post, to: (input["to"] as? [String] ?? []) + shares.map { g.name($0.agentID) },
                          files: (input["paths"] as? [String] ?? []).map { Self.normalize($0, cwd: ctx.cwd) }.filter(FileManager.default.fileExists(atPath:)))
                return Outcome(content: "Posted.", summary: "Team · \(m.prefix(60))")
            case "progress":
                let m = (input["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let i = g.parts.firstIndex(where: { $0.agentID == me && $0.state == .going }) else { return Outcome(content: "You have no part listed; nothing to update.", summary: "No part") }
                g.parts[i].note = m.isEmpty ? nil : String(m.prefix(60))
                save(g)
                return Outcome(content: "Shown.", summary: "Progress · \(m.prefix(60))")
            case "claim":
                let paths = (input["paths"] as? [String] ?? []).map { Self.normalize($0, cwd: ctx.cwd) }
                guard !paths.isEmpty else { return Outcome(content: "No paths given.", isError: true, summary: "Claim failed") }
                var taken: [String] = [], got: [String] = []
                for p in paths {
                    if let other = holder(of: p, in: g, except: me) { taken.append("\(p) — \(g.name(other))") }
                    else { g.claims[p] = me; got.append(p) }
                }
                var out = got.isEmpty ? "" : "Claimed:\n" + got.map { "- \($0)" }.joined(separator: "\n")
                if !taken.isEmpty { out += (out.isEmpty ? "" : "\n") + "Already being changed by a teammate:\n" + taken.map { "- \($0)" }.joined(separator: "\n") }
                return Outcome(content: out, isError: got.isEmpty, summary: "Claimed \(got.count)\(taken.isEmpty ? "" : ", \(taken.count) taken")")
            case "release":
                let paths = (input["paths"] as? [String] ?? []).map { Self.normalize($0, cwd: ctx.cwd) }
                let before = g.claims.count
                g.claims = g.claims.filter { $0.value != me || (!paths.isEmpty && !paths.contains($0.key)) }
                return Outcome(content: "Released \(before - g.claims.count).", summary: "Released claims")
            case "wait":
                let timeout = min(max(Double(input["timeout_seconds"] as? Int ?? 300), 5), 900)
                var forIDs = (input["for"] as? [String] ?? []).compactMap { n in n.lowercased() == "all" ? nil : g.members.first { Self.matches($0, n) }?.id }
                if (input["for"] as? [String] ?? []).contains(where: { $0.lowercased() == "all" }) { forIDs = g.memberIDs.filter { $0 != me } }
                return await wait(g, me: me, for: forIDs, timeout: timeout)
            default:
                let limit = max(1, min(input["limit"] as? Int ?? 30, 200))
                return Outcome(content: transcript(g, limit: limit) + "\n\n" + statusReport(g, me: me), summary: "Read the group")
            }
        default:
            return nil
        }
    }

    private func wait(_ g: GroupChat, me: String, for ids: [String], timeout: TimeInterval) async -> Outcome {
        let start = g.messages.count, deadline = Date().addingTimeInterval(timeout)
        g.waitingFor[me] = ids
        defer { g.waitingFor[me] = nil }
        var reason = "Timed out after \(Int(timeout))s."
        while !Task.isCancelled, Date() < deadline {
            let fresh = g.messages[start...].filter { $0.from != me }
            if ids.isEmpty {
                if !fresh.isEmpty { reason = ""; break }
            } else {
                if ids.allSatisfy({ !(g.sessions[$0]?.isBusy ?? false) }) { reason = "\(Self.list(ids.map { g.name($0) })) \(ids.count == 1 ? "is" : "are") done."; break }
                if fresh.contains(where: { $0.kind == .user }) { reason = "The user posted."; break }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        let fresh = Array(g.messages[start...].filter { $0.from != me })
        g.sources[me] = fresh.last { $0.from != "you" }?.from
        var out = fresh.isEmpty ? "No new messages." : fresh.map { render($0, g) }.joined(separator: "\n\n")
        if !reason.isEmpty { out = reason + "\n\n" + out }
        if fresh.contains(where: { $0.kind == .user }) { out += "\n\n(The user's messages also reach you directly.)" }
        return Outcome(content: out + "\n\n" + statusReport(g, me: me), summary: fresh.isEmpty ? "Waited · \(reason)" : "Waited · \(fresh.count) new")
    }

    private func render(_ m: GroupMessage, _ g: GroupChat) -> String {
        let who = m.from == "you" ? "user" : g.name(m.from)
        switch m.kind {
        case .notice: return "· \(m.text)"
        case .reply: return "[\(who) · final reply] \(m.text)"
        default: return "[\(who)] \(m.text)" + (m.attachments.isEmpty ? "" : "\nAttached: " + m.attachments.joined(separator: ", "))
        }
    }

    func transcript(_ g: GroupChat, limit: Int) -> String {
        let msgs = g.messages.suffix(limit)
        return msgs.isEmpty ? "No messages yet." : msgs.map { render($0, g) }.joined(separator: "\n\n")
    }

    private func statusReport(_ g: GroupChat, me: String) -> String {
        var lines = ["Members:"] + g.members.map { "- \($0.name)\($0.id == me ? " (you)" : ""): \($0.id == me ? "this run" : g.status($0.id))" }
        if !g.claims.isEmpty { lines.append("Claims: " + g.claims.map { "\($0.key) → \(g.name($0.value))" }.sorted().joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }
}
