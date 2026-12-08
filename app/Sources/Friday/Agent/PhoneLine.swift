import Combine
import Foundation

/// Live phone conversations over Twilio ConversationRelay. Twilio does speech-to-text and text-to-speech on the
/// call and talks to Friday over a WebSocket: each thing the caller says arrives as a `prompt`, and the reply is
/// streamed back sentence by sentence while the agent is still writing it, so the caller hears it almost at once.
/// The caller can talk over Friday (Twilio stops the speech and sends `interrupt`), steer work in progress,
/// answer approvals by voice, and hang up while Friday keeps working — the result follows as a text.
///
/// Calls are tied to a paired contact. The socket URL carries a one-time ticket that only appears in TwiML
/// returned to a Twilio-signed request (or in a call Friday placed itself), so nobody else can open a session.
@MainActor
final class PhoneLine: ObservableObject {
    static let shared = PhoneLine()

    struct Ticket { let handle: String; let reason: String?; let created: Date }

    @Published private(set) var calls: [String: PhoneCall] = [:]
    @Published var lastError: String?

    private var tickets: [String: Ticket] = [:]

    /// Voice settings for calls (Twilio's text-to-speech; empty = Twilio's default).
    @Published var ttsProvider: String = UserDefaults.standard.string(forKey: "phone.ttsProvider") ?? "" {
        didSet { UserDefaults.standard.set(ttsProvider, forKey: "phone.ttsProvider") }
    }
    @Published var voice: String = UserDefaults.standard.string(forKey: "phone.voice") ?? "" {
        didSet { UserDefaults.standard.set(voice, forKey: "phone.voice") }
    }
    @Published var language: String = UserDefaults.standard.string(forKey: "phone.language") ?? "" {
        didSet { UserDefaults.standard.set(language, forKey: "phone.language") }
    }

    private init() {}

    /// The socket address Twilio connects to, or nil when there's no https public URL yet.
    func relayBase() -> String? {
        let u = Gateway.shared.publicURL.trimmingCharacters(in: .whitespaces)
        guard u.hasPrefix("https://") else { return nil }
        var host = String(u.dropFirst("https://".count))
        while host.hasSuffix("/") { host.removeLast() }
        return "wss://" + host + "/twilio/relay"
    }

    /// TwiML that connects a call to a live session with this contact. `greeting` is spoken as soon as it connects;
    /// `reason` (for calls Friday places) tells the agent why it called.
    func connectTwiML(contact c: ChannelContact, greeting: String, reason: String? = nil) -> String? {
        guard let base = relayBase() else { return nil }
        let now = Date()
        tickets = tickets.filter { now.timeIntervalSince($0.value.created) < 600 }
        let token = Gateway.newToken() + Gateway.newToken()
        tickets[token] = Ticket(handle: c.handle, reason: reason, created: now)
        var attrs: [(String, String)] = [
            ("url", base + "?t=" + token),
            ("welcomeGreeting", String(Gateway.plain(greeting).prefix(600))),
            ("welcomeGreetingInterruptible", "any"),
            ("interruptible", "any"),
            ("dtmfDetection", "true"),
        ]
        let lang = language.trimmingCharacters(in: .whitespaces)
        if !lang.isEmpty { attrs.append(("language", lang)) }
        if !ttsProvider.isEmpty { attrs.append(("ttsProvider", ttsProvider)) }
        let v = voice.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { attrs.append(("voice", v)) }
        let action = Gateway.shared.publicURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/twilio/voice/ended"
        let a = attrs.map { "\($0.0)=\"\(Self.attr($0.1))\"" }.joined(separator: " ")
        return "<Response><Connect action=\"\(Self.attr(action))\"><ConversationRelay \(a)/></Connect></Response>"
    }

    nonisolated static func attr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A WebSocket upgrade on /twilio/relay. Accepts it only with a live, unused ticket.
    func accept(_ req: HTTPServer.Request, _ ws: WebSocket) -> Bool {
        guard req.path.split(separator: "/").map(String.init) == ["twilio", "relay"],
              Gateway.shared.enabled.contains("twilio"),
              let given = req.query["t"],
              let key = tickets.keys.first(where: { Gateway.constantTimeEqual($0, given) }),
              let ticket = tickets.removeValue(forKey: key),
              Date().timeIntervalSince(ticket.created) < 600,
              let contact = Gateway.shared.contact("call", ticket.handle)
        else { return false }
        let call = PhoneCall(ticket: ticket, contact: contact, ws: ws)
        calls[call.id] = call
        // One ordered stream of messages per call.
        let (stream, feed) = AsyncStream.makeStream(of: String.self)
        ws.onText = { feed.yield($0) }
        ws.onClose = { feed.finish() }
        Task { @MainActor in
            for await m in stream { call.receive(m) }
            call.closed()
            PhoneLine.shared.calls[call.id] = nil
        }
        return true
    }

    func note(_ error: String) {
        lastError = error
        Gateway.shared.status["twilio"] = error
    }
}

/// One live call.
@MainActor
final class PhoneCall: Identifiable {
    let id = UUID().uuidString
    let ticket: PhoneLine.Ticket
    let contact: ChannelContact
    let ws: WebSocket
    let session: AgentSession
    let started = Date()
    private(set) var callSid = ""

    private var chunker = VoiceConversation.SentenceChunker()
    private var muted = false
    /// A steer arrived mid-reply: the rest of the current (now stale) reply is dropped and speech resumes with the
    /// model's next step, which sees the steer.
    private var resumeAtNextStep = false
    private var spokeThisTurn = false
    private var speakingUntil = Date()
    private var lastFiller = Date.distantPast
    private var awaitingApproval = false
    private var ended = false
    private var firstTurn = true
    private var heartbeat: Task<Void, Never>?
    private var approvalWatch: AnyCancellable?

    init(ticket: PhoneLine.Ticket, contact: ChannelContact, ws: WebSocket) {
        self.ticket = ticket
        self.contact = contact
        self.ws = ws
        self.session = Gateway.shared.session(for: contact)
        // Rough length of the greeting Twilio is speaking, so the silence filler doesn't talk over it.
        speakingUntil = Date().addingTimeInterval(3)
        session.speechSink = { [weak self] t in self?.stream(t) }
        session.speechBreak = { [weak self] in self?.flushSpeech() }
        session.speechStep = { [weak self] in self?.nextStep() }
        approvalWatch = session.$approval.sink { [weak self] a in
            Task { @MainActor in self?.approvalChanged(a) }
        }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    // MARK: Messages from Twilio

    func receive(_ text: String) {
        guard let m = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
        switch m["type"] as? String ?? "" {
        case "setup":
            callSid = m["callSid"] as? String ?? ""
            session.audit("call", title: "Phone call with \(contact.name) connected", ok: true)
        case "prompt":
            if (m["last"] as? Bool) == false { return }
            prompt(m["voicePrompt"] as? String ?? "")
        case "interrupt":
            // Twilio already stopped speaking; drop the rest of this reply until they say what they want.
            muted = true
            chunker = VoiceConversation.SentenceChunker()
            speakingUntil = Date()
        case "dtmf":
            let d = m["digit"] as? String ?? ""
            if awaitingApproval, d == "1" || d == "2" { resolveApproval(d == "1") }
        case "error":
            PhoneLine.shared.note("Live call error: \(m["description"] as? String ?? "unknown")")
        default:
            break
        }
    }

    private func prompt(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !ended else { return }
        if awaitingApproval {
            switch Self.yesNo(t) {
            case .some(let ok): resolveApproval(ok)
            case .none: say("Sorry, was that a yes or a no?")
            }
            return
        }
        switch VoiceConversation.command(t) {
        case .cancel:
            if session.isBusy { session.cancel(); muted = true; say("Okay, I've stopped.") } else { say("Okay.") }
            return
        case .stop:
            muted = true
            say(Self.isThanks(t) ? "Anytime." : "Okay.")
            return
        case .other: break
        }
        if Self.isGoodbye(t) {
            say(session.isBusy ? "Okay. I'll keep at it and text you when it's done. Bye." : "Bye.")
            hangUp()
            return
        }
        if contact.owner, let handled = AwayMode.shared.handle(t) { say(handled); return }
        let framed = contact.owner ? t : Gateway.guestFramed(t, channel: "call", name: contact.name)
        if session.isBusy {
            session.steer(framed)
            muted = false
            say("Got it.")
            muted = true
            resumeAtNextStep = true
            chunker = VoiceConversation.SentenceChunker()
            return
        }
        startTurn(framed)
    }

    private func nextStep() {
        flushSpeech()
        if resumeAtNextStep {
            resumeAtNextStep = false
            muted = false
            chunker = VoiceConversation.SentenceChunker()
        }
    }

    private func startTurn(_ text: String) {
        resumeAtNextStep = false
        muted = false
        spokeThisTurn = false
        chunker = VoiceConversation.SentenceChunker()
        let ctx = context()
        firstTurn = false
        Task { [self] in
            let reply = await session.runAndWait(text, context: ctx, origin: "Call · \(contact.name)", keepThread: true)
            turnFinished(reply)
        }
    }

    private func context() -> String {
        var s = """
        <phone_call>
        This is a live phone call with \(contact.name) (\(contact.owner ? "the owner" : "a paired guest")), who is probably away from the Mac. \
        Everything you write is turned into speech and played to them as you write it, so write the way you'd talk: short plain \
        sentences, no markdown, lists, tables, code, emoji or URLs. Before anything that takes more than a moment, say a few words \
        first so the line isn't silent. If something needs reading rather than hearing, offer to send it with send_message. \
        They can talk over you to redirect you.
        """
        if firstTurn, let r = ticket.reason {
            s += "\nYou placed this call to tell them: \"\(r.prefix(1500))\". They answered and heard that."
        }
        return s + "\n</phone_call>"
    }

    private func turnFinished(_ reply: String) {
        if ended {
            // They hung up while the work was still going: send the result as a text instead.
            guard contact.owner, !reply.isEmpty else { return }
            Task { await PhoneCall.textAfterCall(contact, reply) }
            return
        }
        if muted { return }
        flushSpeech()
        if !spokeThisTurn { send(reply.isEmpty ? "Done." : reply) }
    }

    static func textAfterCall(_ c: ChannelContact, _ reply: String) async {
        let g = Gateway.shared
        let text = "From our call: " + Gateway.plain(reply)
        if g.enabled.contains("twilio"), await g.send(channel: "twilio-sms", handle: c.handle, text: text) == nil { return }
        // Otherwise any other channel where the owner is paired.
        for o in g.contacts where o.owner && o.channel != "call" {
            if await g.send(channel: o.channel, handle: o.handle, replyTo: o.replyTo, text: text) == nil { return }
        }
    }

    // MARK: Speaking

    private func stream(_ t: String) {
        guard !muted, !ended else { return }
        for p in chunker.feed(t) { send(p) }
    }

    private func flushSpeech() {
        guard !muted, !ended else { return }
        for p in chunker.flush() { send(p) }
    }

    private func say(_ text: String) {
        flushSpeech()
        send(text)
    }

    /// Each piece goes out as a complete utterance (`last: true`), so Twilio speaks it at once instead of
    /// waiting for more tokens — important when the agent stops mid-thought to run a tool.
    private func send(_ text: String) {
        let s = Self.speakable(text)
        guard !s.isEmpty, !ended else { return }
        ws.send(json: ["type": "text", "token": s, "last": true])
        spokeThisTurn = true
        speakingUntil = max(Date(), speakingUntil).addingTimeInterval(Double(s.count) / 14)
    }

    private func hangUp() {
        // Let the goodbye finish playing (estimated), but never leave the line hanging for long.
        let wait = min(max(0.8, speakingUntil.timeIntervalSinceNow + 0.5), 6)
        Task { [self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !ended else { return }
            ws.send(json: ["type": "end", "handoffData": "{\"reason\":\"goodbye\"}"])
        }
    }

    /// While the agent works in silence, a short line now and then so the caller knows the line is alive.
    private func tick() {
        guard !ended, session.isBusy, !awaitingApproval, !muted else { return }
        let now = Date()
        guard now.timeIntervalSince(speakingUntil) > 8, now.timeIntervalSince(lastFiller) > 25 else { return }
        lastFiller = now
        send(["Still on it.", "Bear with me.", "Still working on it.", "Nearly there, I think."].randomElement()!)
    }

    // MARK: Approvals by voice

    private func approvalChanged(_ a: Approval?) {
        guard !ended else { return }
        guard let a else { awaitingApproval = false; return }
        guard contact.owner else {
            say("That needs the owner's okay, so it's waiting for them.")
            return
        }
        awaitingApproval = true
        muted = false
        let detail = a.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        say("Before I do that, I need your okay. \(a.title).\(detail.isEmpty ? "" : " " + String(detail.prefix(240))) Should I go ahead?")
    }

    private func resolveApproval(_ ok: Bool) {
        awaitingApproval = false
        say(ok ? "Okay." : "Okay, I won't.")
        session.resolveApproval(ok)
    }

    // MARK: End

    func closed() {
        guard !ended else { return }
        ended = true
        heartbeat?.cancel()
        approvalWatch = nil
        session.speechSink = nil
        session.speechBreak = nil
        session.speechStep = nil
        session.audit("call", title: String(format: "Phone call with %@ ended after %.0fs", contact.name, Date().timeIntervalSince(started)), ok: true)
    }

    // MARK: Helpers

    nonisolated static func yesNo(_ text: String) -> Bool? {
        let t = " " + text.lowercased().replacingOccurrences(of: #"[^a-z' ]"#, with: " ", options: .regularExpression) + " "
        let no = [" no ", " nope ", " don't ", " do not ", " dont ", " cancel ", " stop ", " wait ", " hold on ", " not now ", " never mind ", " negative "]
        if no.contains(where: t.contains) { return false }
        let yes = [" yes ", " yeah ", " yep ", " yup ", " sure ", " go ahead ", " do it ", " okay ", " ok ", " approve ", " approved ",
                   " confirm ", " please do ", " go for it ", " absolutely ", " of course ", " affirmative ", " send it "]
        if yes.contains(where: t.contains) { return true }
        return nil
    }

    nonisolated static func isGoodbye(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        let words = t.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        guard words.count <= 5 else { return false }
        let s = words.joined(separator: " ")
        let byes = ["bye", "goodbye", "good bye", "bye bye", "bye friday", "goodbye friday", "hang up", "that's all", "thats all",
                    "that's it", "thats it", "talk later", "talk to you later", "see you", "see ya", "ok bye", "okay bye", "thanks bye",
                    "thank you bye", "that's all thanks", "that's all thank you"]
        return byes.contains(s) || s.hasSuffix(" bye") || s.hasPrefix("bye ")
    }

    nonisolated static func isThanks(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("thank") || t.contains("thanks")
    }

    /// Text as it should be heard: no markdown, no raw links, no list bullets.
    static func speakable(_ s: String) -> String {
        var t = Gateway.plain(s)
        t = t.replacingOccurrences(of: #"\s*\(https?://[^)\s]+\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"https?://\S+"#, with: "the link", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*(?:[-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[*#`|]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
