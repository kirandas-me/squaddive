import AppKit
import Foundation

/// When you step away from the Mac (locked, display asleep, or idle), the crew keeps working and reaches you on your
/// phone over a paired channel: Telegram, or Messages. You get:
/// - approvals: "Maya wants to …" → reply YES / NO (with the code if several are waiting);
/// - results of work you started at the Mac that finished while you were away;
/// - proactive nudges and briefings (routed here by `Proactive`).
/// Replies are normal messages to the crew, so you can also just ask for things.
@MainActor
final class AwayMode: ObservableObject {
    static let shared = AwayMode()

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "away.enabled") } }
    @Published var idleMinutes: Int { didSet { UserDefaults.standard.set(idleMinutes, forKey: "away.idle") } }
    /// Set by "I'm out" from the phone or the menu; cleared when you're back at the Mac.
    @Published var manualAway = false { didSet { if manualAway { backAfter = Date().addingTimeInterval(Double(idleMinutes) * 60) } } }
    /// Mouse or keys of the user's after this moment mean they are back. It starts a while after "I'm out", so finishing up
    /// before they go doesn't count, and is now from when the Mac sees for itself that nobody is there.
    private var backAfter = Date.distantFuture
    @Published private(set) var away = false
    @Published private(set) var sentWhileAway = 0
    @Published private(set) var lastError: String?

    /// Outbound transport. Defaults to the gateway; replaceable for probes.
    var sender: (_ channel: String, _ handle: String, _ text: String) async -> String? = { c, h, t in
        await Gateway.shared.send(channel: c, handle: h, text: t)
    }
    /// Presence source; replaceable for probes.
    var isAwayNow: () -> Bool = { Presence.isAway(idleAfter: Double(AwayMode.shared.idleMinutes) * 60) }

    struct PendingApproval { let code: String; let sessionID: UUID; let title: String; let sent: Date }
    private(set) var approvals: [PendingApproval] = []
    private var lastPhase: [UUID: AgentSession.Phase] = [:]
    private var startedAtMac: Set<UUID> = []
    /// When the user themselves last used the mouse or keys.
    var lastUsed: () -> Date = { Takeover.shared.lastUserInput }
    private var timer: Timer?

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "away.enabled") as? Bool ?? true
        idleMinutes = d.object(forKey: "away.idle") as? Int ?? 5
    }

    func start() {
        Proactive.shared.forwardWhenAway = { [weak self] title, body in
            guard let self, self.enabled, self.away || self.isAwayNow() else { return false }
            return await self.send("🔔 \(title)\n\(body)")
        }
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in Task { @MainActor in await AwayMode.shared.tick() } }
    }

    /// Where the owner reads messages away from the Mac: Telegram first, since it reaches any phone.
    var target: ChannelContact? {
        let owners = Gateway.shared.contacts.filter(\.owner)
        for ch in ["telegram", "sms", "imessage"] { if let c = owners.first(where: { $0.channel == ch }) { return c } }
        return nil
    }

    var statusLine: String {
        guard let t = target else { return "No phone paired yet. Pair Telegram or Messages as the owner in Settings › Advanced › Messages from other apps." }
        return "\(away ? "Away" : "At the Mac") · phone: \(Gateway.label(t.channel))\(lastError.map { " · last error: \($0)" } ?? "")"
    }

    @discardableResult
    func send(_ text: String) async -> Bool {
        guard let t = target else { lastError = "no phone channel paired"; return false }
        if let err = await sender(t.channel, t.handle, text) { lastError = err; return false }
        lastError = nil; sentWhileAway += 1
        return true
    }

    // MARK: Loop

    func tick() async {
        let gone = isAwayNow()
        // "I'm out" holds until they use the Mac again. What agents do with the mouse and keys isn't them.
        if manualAway {
            if gone { backAfter = Date() } else if lastUsed() > backAfter { manualAway = false }
        }
        let now = enabled && (manualAway || gone)
        if now != away {
            away = now
            if now { sentWhileAway = 0 }
            else {
                approvals.removeAll()
                if sentWhileAway > 0 { Activity.shared.post(title: "Welcome back", body: "Sent \(sentWhileAway) update(s) to your phone while you were away.") }
            }
        }
        let live = Set(Crew.shared.sessions.map(\.id))
        lastPhase = lastPhase.filter { live.contains($0.key) }
        for s in Crew.shared.sessions {
            let prev = lastPhase[s.id]
            lastPhase[s.id] = s.phase
            // Work you started here (not from the phone, not proactive) is reported when it ends while you're away.
            if s.origin.isEmpty, s.phase == .thinking || s.phase == .acting, prev != s.phase, !away { startedAtMac.insert(s.id) }
            guard away, target != nil else { continue }
            if s.phase == .awaitingApproval, let a = s.approval, !approvals.contains(where: { $0.sessionID == s.id }) {
                let code = Self.code(approvals.map(\.code))
                approvals.append(PendingApproval(code: code, sessionID: s.id, title: a.title, sent: Date()))
                let multi = approvals.count > 1
                await send("🔐 \(s.agent.name) needs your OK\n\(a.title)\n\(a.detail.prefix(600))\(a.preview.isEmpty ? "" : "\n\nWhat it will do:\n" + a.preview.prefix(700))\n\nReply YES or NO\(multi ? " \(code)" : "") (code \(code)).")
            }
            if let prev, prev != s.phase, s.phase == .done || s.phase == .failed, startedAtMac.contains(s.id) {
                startedAtMac.remove(s.id)
                let result = Speaker.speakable(s.finalText).prefix(1500)
                await send("\(s.phase == .done ? "✅" : "⚠️") \(s.agent.name) finished: \(s.lastCommand.prefix(80))\n\n\(result)")
            }
        }
        // Approvals answered at the Mac (or that ended) are no longer pending.
        approvals.removeAll { p in Crew.shared.sessions.first(where: { $0.id == p.sessionID })?.phase != .awaitingApproval }
    }

    static func code(_ taken: [String]) -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        var c = ""
        repeat { c = String((0..<2).map { _ in letters.randomElement()! }) } while taken.contains(c)
        return c
    }

    // MARK: Replies from the phone

    /// Called by the gateway for the owner's messages before they go to an agent. Returns a reply if handled.
    func handle(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = t.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if ["I'M OUT", "IM OUT", "AWAY", "I AM OUT"].contains(t.uppercased().replacingOccurrences(of: "’", with: "'")) {
            manualAway = true
            return "Away mode on — I'll send approvals, results and alerts here."
        }
        guard !approvals.isEmpty, let first = words.first else { return nil }
        let yes = ["YES", "Y", "OK", "OKAY", "APPROVE", "APPROVED", "GO", "SURE", "YEP", "YEAH"].contains(first)
        let no = ["NO", "N", "DENY", "DENIED", "STOP", "CANCEL", "NOPE", "DONT"].contains(first)
        guard yes || no, words.count <= 3 else { return nil }
        let code = words.dropFirst().first { w in approvals.contains { $0.code == w } }
        guard let p = code.flatMap({ c in approvals.first { $0.code == c } }) ?? (approvals.count == 1 ? approvals.first : nil) else {
            return "Several things are waiting — reply YES or NO with the code: " + approvals.map { "\($0.code) (\($0.title.prefix(40)))" }.joined(separator: ", ")
        }
        approvals.removeAll { $0.code == p.code }
        guard let s = Crew.shared.sessions.first(where: { $0.id == p.sessionID }), s.phase == .awaitingApproval else { return "That one isn't waiting anymore." }
        s.resolveApproval(yes)
        return yes ? "Approved — \(s.agent.name) is continuing." : "Declined — \(s.agent.name) won't do that."
    }
}
