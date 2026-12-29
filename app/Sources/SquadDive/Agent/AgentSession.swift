import AppKit
import SwiftUI
import os

private let runLog = Logger(subsystem: "com.agentos.shell", category: "agent")

struct Step: Identifiable, Equatable {
    enum State { case running, ok, failed, blocked }
    enum Kind: String { case tool, thought, note, text }
    let id = UUID()
    var icon: String
    var title: String
    var state: State
    var started = Date()
    var ms: Int? = nil
    var kind: Kind = .note
    var tool: String? = nil       // tool name, for tool calls
    var input: String? = nil      // pretty JSON parameters (redacted, capped)
    var output: String? = nil     // result text (redacted, capped)
    var detail: String? = nil     // reasoning text, for thoughts

    /// Pretty-printed, size-capped text for the chat's tool cards.
    @MainActor static func pretty(_ v: Any?, cap: Int) -> String? {
        guard let v else { return nil }
        var s: String
        if let str = v as? String { s = str }
        else if let blocks = v as? [[String: Any]] {
            s = blocks.compactMap { b in (b["text"] as? String) ?? (b["type"] as? String).map { "[\($0)]" } }.joined(separator: "\n")
        } else if JSONSerialization.isValidJSONObject(v),
                  let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            s = String(decoding: d, as: UTF8.self)
        } else { s = "\(v)" }
        if !Vault.shared.entries.isEmpty { s = Vault.shared.redact(s) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "{\n\n}" || s == "{}" { return nil }
        return s.count > cap ? String(s.prefix(cap)) + "\n… (\(s.count - cap) more characters)" : s
    }
}

struct Approval: Equatable {
    let title: String
    let detail: String
    /// What the action would actually do (files touched, diff) and, for clicks, where it lands.
    var preview: String = ""
    var image: Data? = nil
}

/// One agent's conversation. Streams Claude's reply, starts each tool the moment its input is complete,
/// gates risky actions, and (in goal mode) keeps working until the goal is verifiably done.
@MainActor
final class AgentSession: ObservableObject, Identifiable {
    enum Phase: Equatable { case idle, thinking, acting, awaitingApproval, done, failed }

    struct Goal: Equatable {
        var objective: String
        var progress: [String] = []
        var outcome: String? = nil       // "done" | "blocked" | "unproven" (the check still found something missing)
        var started = Date()
        var maxMinutes: Double = 60
        var file: URL? = nil
        var judgeRejections = 0
        /// Why nobody but the agent itself can say it is done. Nil once somebody else has checked it.
        var unverified: String?, disproved = false
    }

    /// What the check of a finished goal came to.
    enum Verdict: Equatable { case done, missing(String), unchecked(String) }

    let id = UUID()
    @Published var agent: AgentProfile
    let isSubtask: Bool
    /// When the user last asked for something here; helpers and work that started by itself were never waited for.
    private(set) var askedAt = Date.distantPast
    /// Set when this session is one member's seat in a group chat.
    var groupID: String?
    /// The thread with one contact in another app (Telegram, iMessage…), apart from the agent's own chat.
    var isChannel = false
    /// The agent's own chat with the user.
    var isMain: Bool { !isSubtask && groupID == nil && !isChannel }

    @Published var phase: Phase = .idle { didSet { if phase != oldValue { AgentCursors.shared.phase(id.uuidString, phase) } } }
    @Published var steps: [Step] = []
    @Published var note: String = ""              // latest progress update (streamed)
    @Published var liveText: String = ""          // streamed answer text
    @Published var finalText: String = ""
    @Published var approval: Approval?
    @Published var lastCommand: String = "" { didSet { shown = nil } }
    /// What stands for the last request where the user reads it, when the agent got more than that to read.
    private var shown: String?
    var asked: String {
        shown ?? (lastCommand.hasPrefix(SecondLook.mark) ? "Second look" : lastCommand.hasPrefix(SecondLook.later) ? "Follow-up" : lastCommand)
    }
    @Published var costUSD: Double = 0
    @Published var goal: Goal?
    @Published var origin: String = ""            // e.g. "loop: daily inbox"
    @Published var hudVisible = false
    /// Action cards offered during the current run (attached to the reply when it finishes).
    @Published var offers: [Offer] = []
    @Published var undoGroupID: String?
    @Published var canUndo = false
    /// Per-chat model and effort (nil = the agent's / app default). Saved per conversation.
    @Published var modelOverride: String? { didSet { saveOverrides() } }
    @Published var effortOverride: String? { didSet { saveOverrides() } }
    /// The model the last turn actually ran on (differs from the chosen one after a fallback).
    @Published var lastModel = ""
    /// Whether this turn already brought the user's app back to the front for a screen tool.
    private(set) var userAppForward = false
    /// Tools that act on whatever app is in front (pointer, keyboard, screenshots). Accessibility actions and menu
    /// picks aren't here: they reach an app in the background, so the user keeps their screen.
    static let screenTools: Set<String> = Tools.computerToolsetMembers.union(["press_keys"])
    static let inputActions: Set<String> = screenTools.subtracting(["screenshot", "zoom", "cursor_position"])
    static let ownKeys: Set<String> = ["_label", "_readOnly", "_destructive", "_rule", "_does", "_approved", "_actRun", "_startAt", "_dryRun"]
    static func drivesScreen(_ name: String, _ input: [String: Any]) -> Bool {
        if screenTools.contains(name) { return true }
        // act drives the screen unless it works inside an app in the background.
        if name == "act" { return Act.appName(input["app"]) == nil }
        // Scripts that send keystrokes or clicks through System Events go to whatever is frontmost.
        guard name == "run_applescript", let script = (input["script"] as? String)?.lowercased() else { return false }
        return script.contains("keystroke") || script.contains("key code") || (script.contains("system events") && script.contains("click"))
    }

    // Conversation (persisted under the agent; see ConversationStore)
    @Published var conversationID = "c-" + UUID().uuidString.prefix(8).lowercased()
    @Published var title = ""
    @Published var transcript: [ChatItem] = []
    @Published var attachments: [String] = []      // files attached to the current turn
    private var created = Date()
    private var recordTurn = false
    /// Set for helpers and group seats of an agent in dry run: they change nothing either.
    var inheritsDryRun = false
    /// A run that began as a dry run stays one to its end: the agent has been told its steps count as done.
    private var rehearsing = false
    /// The last run in this conversation was a dry run, which the next real one has to know.
    private var rehearsed = false
    /// How much this agent may do right now. Dry run for the whole app holds for every agent, whatever its own setting.
    var trust: TrustMode {
        let app = Settings.shared.trust
        if inheritsDryRun || rehearsing && isBusy || app == .dryRun { return .dryRun }
        return agent.trust.flatMap(TrustMode.init(rawValue:)) ?? app
    }
    private var still = StillGuard()
    /// The model turn being carried out, so Stop can still note what it did.
    private var turn: ExecState?
    /// Set while a run resumes work interrupted by a restart (see RunLedger).
    private var resumingRun: RunLedger.Entry?
    @Published var hudHovering = false { didSet { if !hudHovering { scheduleHide() } } }

    var viaVoice = false
    /// Spoken requests: the reply is read aloud sentence by sentence as it streams.
    private var speech = VoiceConversation.SentenceChunker()
    /// Warms the connection to the model's API, e.g. while the user is still speaking.
    func warmConnection() {
        switch Settings.provider(of: effectiveModel) {
        case .anthropic: AnthropicClient.preconnect()
        case .openai: AnthropicClient.preconnect(openAI: true)
        default: break
        }
    }

    /// Live mode already said this run's reply aloud.
    private var liveSpoke = false
    private var speaksAloud: Bool { viaVoice && Settings.shared.speakReplies && !isSubtask && origin.isEmpty }
    var onPhaseChange: ((Phase) -> Void)?
    let tools: ToolContext

    private var messages: [[String: Any]] = []
    /// The system prompt is pinned per conversation so the cached prefix stays byte-identical across turns;
    /// memory saved mid-conversation is delivered as a note in the next user turn instead.
    /// Loop guard: identical call + identical result counts per run (key = tool + canonical input).
    private var repeats: [String: (result: Int, count: Int)] = [:]
    private var pinned: (key: String, system: String, core: String, notes: String)?
    private var pinnedSoul = ""
    private var previousExchange = ""
    private var lastActivity = Date.distantPast
    private var task: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var completions: [CheckedContinuation<String, Never>] = []
    private var hideWork: DispatchWorkItem?
    private let client = AnthropicClient()
    private var startedAt = Date()
    /// The last request, re-sent with max_tokens 0 to keep its prompt cache warm while the user is away.
    private var lastBody: [String: Any]?
    private var lastContextTokens = 0
    private var keepWarm: Task<Void, Never>?
    private var loadingOverrides = false

    init(agent: AgentProfile, isSubtask: Bool = false) {
        self.agent = agent
        self.isSubtask = isSubtask
        self.tools = ToolContext(agent: agent, isSubtask: isSubtask)
        self.tools.session = self
    }

    // MARK: Inbox (steering + background events)

    /// Text that arrived while the agent was working: user steers and background events
    /// (finished helpers, fired waiters). Delivered after the current tool batch.
    private var inbox: [(id: UUID, text: String)] = []
    /// The run's request, until it is in `messages`.
    private var unsent: String?
    /// The user answered an open approval with something else. Until the agent has read it, nothing more is asked of them.
    private var corrected = false
    /// Steers whose screen is still being read; the run doesn't end under them.
    private var looking = 0
    /// What the current run was told, in the squad's shared record, and up to when this conversation has seen that record.
    private var talk: [UUID] = []
    private var talkSeen = Date.distantPast
    /// What the user had in front of them when they last spoke to this agent.
    private(set) var moment: Task<ScreenMoment, Never>?
    /// Events for another conversation of this agent, or that arrived while busy elsewhere; run once idle.
    private var pendingWakes: [(conversationID: String, text: String, display: String, saved: (() -> Void)?)] = []

    /// A message typed while the agent is busy steers the current run (after the current step) instead of waiting.
    /// `moment`: what the user had in front of them when they said it; "this" in a steer is about that, not about the start.
    /// `byUser`: false when another agent or a guest says it, who has no say in what the user is being asked.
    /// `asGoal`: from here on the run goes on until this is done.
    func steer(_ text: String, attachments: [String] = [], moment: Task<ScreenMoment, Never>? = nil, about: String? = nil, byUser: Bool = true, asGoal: Bool = false, display: String? = nil) {
        guard isBusy else { run(text, asGoal: asGoal, attachments: attachments, keepThread: true, display: display, moment: moment, about: about); return }
        if byUser, attachments.isEmpty, teaches(text, viaVoice: false) { return }
        transcript.append(ChatItem(role: .user, text: display ?? text, attachments: attachments, from: "you"))
        askedAt = isSubtask ? .distantPast : Date()
        var t = "<user_steer>\n\(text)\n</user_steer>"
        if asGoal { t += "\n" + takeGoal(text) }
        if !attachments.isEmpty { t += "\nAttached files:\n" + attachments.map { "- \($0)" }.joined(separator: "\n") }
        if let about { t += "\nThis is about: \(about)" }
        if groupID == nil, !isSubtask {
            if let said = SharedTalk.shared.block(for: agent, conversation: conversationID, since: talkSeen) { t += "\n" + said }
            talkSeen = Date()
            talk.append(SharedTalk.shared.note(text, to: [agent.id], conversations: [conversationID], about: about))
        }
        addStep(icon: "arrow.turn.down.right", title: "Steer · \((display ?? text).prefix(60))", state: .ok)
        // The words are in line at once; what was on the screen joins them when it has been read.
        let slot = UUID()
        inbox.append((slot, t))
        // Said instead of a yes or no, it is the answer: the action they were asked about must not run on a later Yes.
        if byUser, phase == .awaitingApproval, !Self.agrees(text) { corrected = true; resolveApproval(false) }
        saveConversation()
        guard let moment, ScreenMoment.points(text) else { return }
        self.moment = moment
        let entry = talk.last
        looking += 1
        Task {
            let m = await moment.value
            looking -= 1
            let brief = "<context>\n\(m.brief)\n</context>"
            if let i = inbox.firstIndex(where: { $0.id == slot }) { inbox[i].text += "\n" + brief } else if isBusy { inbox.append((UUID(), brief)) }
            SharedTalk.shared.about(entry, m.pointing)
        }
    }

    /// Makes what the user added while the agent works a goal, or part of the one it already has. Returns what the agent is told.
    private func takeGoal(_ text: String) -> String {
        if var g = goal, g.outcome == nil { g.objective += "\n\nAlso: \(text)"; goal = g } else { goal = Goal(objective: text, file: Self.goalFile(for: text)) }
        writeGoalFile()
        if !isSubtask, let gid = undoGroupID { RunLedger.shared.goal(gid, goal?.objective ?? text) }
        return "This is a goal: when what you are doing is finished, go on by yourself until it is achieved and verified. State success criteria and a short plan with update_goal, and end with complete_goal."
    }

    /// A background event (a helper finished, a waiter fired). Joins the current run if it is working on that
    /// conversation; otherwise wakes the agent in the conversation the event belongs to. `saved` is called once the words are
    /// on disk with that conversation.
    func deliver(_ text: String, display: String, conversationID cid: String, saved: (() -> Void)? = nil) {
        if isBusy {
            if cid == conversationID {
                inbox.append((UUID(), text)); addStep(icon: "bell", title: display, state: .ok); saveConversation()
                ConversationStore.shared.afterSaving(saved)
            } else { pendingWakes.append((cid, text, display, saved)) }
            return
        }
        wake(cid, text: text, display: display, saved: saved)
    }

    private func wake(_ cid: String, text: String, display: String, saved: (() -> Void)?) {
        if cid != conversationID { open(cid) }
        run(text, origin: origin.isEmpty ? home : origin, keepThread: true, display: "⏰ " + display)
        // Nobody on the phone asked just now, so what comes of it is sent to them.
        if isChannel { Task { await Gateway.shared.pass(await outcome(), from: self) } }
        saveConversation()
        ConversationStore.shared.afterSaving(saved)
    }

    /// Puts words in a conversation without waking the agent: they are read with its next message. `shown` is what the user sees, if anything.
    func leave(_ text: String, shown: String?, conversationID cid: String, saved: (() -> Void)? = nil) {
        if isBusy, cid == conversationID { deliver(text, display: shown ?? "Stopped", conversationID: cid, saved: saved); return }
        if cid != conversationID, !isBusy, messages.isEmpty, transcript.isEmpty {
            open(cid)
            if transcript.isEmpty, isMain, !cleared, let last = ConversationStore.shared.lastChat(agent.id) { open(last.id) }
        }
        let item = shown.map { [ChatItem(role: .assistant, text: $0)] } ?? []
        if cid != conversationID, let c = ConversationStore.shared.load(cid, agentID: agent.parentID ?? agent.id) {
            ConversationStore.shared.save(id: cid, agentID: c.meta.agentID, title: c.meta.title, created: c.meta.created, origin: c.meta.origin,
                                          transcript: c.transcript + item, messages: Self.settled(c.messages, unread: [text]))
        } else if isBusy {
            deliver(text, display: shown ?? "Stopped", conversationID: conversationID, saved: saved); return
        } else {
            transcript += item
            messages = Self.settled(messages, unread: [text])
            saveConversation()
        }
        ConversationStore.shared.afterSaving(saved)
    }

    private(set) var cameBack = false
    private var held = ""

    /// Answers this run finished before more came in and it went on. They are part of its reply: the model counts them as said.
    private var answers: [(step: UUID?, text: String)] = []
    /// The part of the reply that hasn't been spoken yet, when there is more to it.
    private var closing = ""
    /// What the conversation had cost when this run began: a reply shows its own cost.
    private var costBefore = 0.0

    private func isDone(_ t: String) -> Bool { liveProfile != nil && t.range(of: #"^\W*DONE\W*$"#, options: .regularExpression) != nil }

    /// `spoken`: an answer that came before it and has been said aloud already.
    private func keepAnswer(_ t: String, after spoken: String?) {
        if let spoken { answers.append((nil, spoken)) }
        guard !t.isEmpty, !isDone(t), !(cameBack && t.contains("[SILENT]")) else { liveText = ""; held = ""; return }
        // It stays in view meanwhile, as one of the steps.
        let before = steps.last?.id
        flushText()
        answers.append((steps.last?.id == before ? nil : steps.last?.id, t))
        guard speaksAloud else { return }
        if liveProfile != nil {
            VoiceConversation.shared.replyStarted(agent: agent)
            Speaker.shared.say(t, as: agent)
        } else { for s in speech.flush() { Speaker.shared.enqueue(s, as: agent) } }
    }

    /// The reply of a run that is over: what it answered on the way, then its last words.
    private func whole(_ last: String) -> String {
        guard !answers.isEmpty else { return last }
        let shown = Set(answers.compactMap(\.step))
        steps.removeAll { shown.contains($0.id) }
        let end = cameBack && last.contains("[SILENT]") || isDone(last) ? "" : last
        let all = (answers.map(\.text) + [end]).filter { !$0.isEmpty }
        answers = []; closing = end; liveSpoke = liveSpoke || end.isEmpty
        return all.joined(separator: "\n\n")
    }

    private func drainInbox() -> [[String: Any]] {
        defer { inbox.removeAll(); corrected = false }
        return inbox.map { ["type": "text", "text": $0.text] }
    }

    /// Whether the user only said yes, which leaves an open approval for them to give.
    nonisolated static func agrees(_ text: String) -> Bool {
        let t = text.lowercased().filter { $0.isLetter || $0 == " " }.split(separator: " ").joined(separator: " ")
        return ["yes", "y", "yep", "yeah", "yup", "ok", "okay", "sure", "approve", "approved", "go", "go ahead", "do it", "yes please", "yes go ahead", "yes do it", "please do", "sounds good"].contains(t)
    }

    /// A run ended with words nobody has read: they stay in the conversation, so the next turn starts with them.
    private func keepUnread() {
        let words = [unsent].compactMap { $0 } + inbox.map(\.text)
        unsent = nil; corrected = false; inbox.removeAll()
        messages = Self.settled(messages, unread: words)
    }

    /// The history as the model may be sent it, with `unread` at its end: no tool call without a result, no empty turn, and
    /// never two turns by the same side in a row.
    nonisolated static func settled(_ messages: [[String: Any]], unread: [String]) -> [[String: Any]] {
        var out = messages, add: [[String: Any]] = []
        if let last = out.last, last["role"] as? String == "assistant" {
            let said = last["content"] as? [[String: Any]] ?? []
            if said.isEmpty { out[out.count - 1]["content"] = [["type": "text", "text": "(no answer)"]] }
            add = cutOff(said, "Interrupted before the result was recorded — this action may or may not have happened.")
        }
        add += unread.map { ["type": "text", "text": $0] }
        guard !add.isEmpty else { return out }
        if let last = out.last, last["role"] as? String == "user" {
            out[out.count - 1]["content"] = (last["content"] as? [[String: Any]] ?? []) + add
        } else { out.append(["role": "user", "content": add]) }
        return out
    }

    /// Results for the tool calls in a turn that never got one.
    nonisolated private static func cutOff(_ said: [[String: Any]], _ why: String) -> [[String: Any]] {
        said.filter { $0["type"] as? String == "tool_use" }.map { u in
            var r: [String: Any] = ["type": "tool_result", "tool_use_id": u["id"] as? String ?? "", "is_error": true, "content": why]
            if let ts = u["toolset_name"] { r["toolset_name"] = ts }
            return r
        }
    }

    private func flushPendingWakes() {
        guard !isBusy, !pendingWakes.isEmpty else { return }
        // After a Stop nothing starts by itself: what came in meanwhile waits to be read.
        if stopped {
            let left = pendingWakes
            pendingWakes = []
            for w in left { leave(w.text, shown: w.display, conversationID: w.conversationID, saved: w.saved) }
            return
        }
        let w = pendingWakes.removeFirst()
        // Merge further events for the same conversation into this wake.
        let same = pendingWakes.filter { $0.conversationID == w.conversationID }
        pendingWakes.removeAll { $0.conversationID == w.conversationID }
        let text = ([w.text] + same.map(\.text)).joined(separator: "\n\n")
        wake(w.conversationID, text: text, display: same.isEmpty ? w.display : "\(same.count + 1) events") { ([w] + same).forEach { $0.saved?() } }
    }

    /// Whether a reply says what the agent is about to do, rather than giving a result.
    nonisolated static func announcesWork(_ reply: String) -> Bool {
        reply.range(of: #"\b(I'?ll|I will|I'?m going to|going to|let me|let's|I'?m (now )?(opening|starting|working|checking|looking|getting|setting|going|trying)|on it|one moment|hang on|next,? I|then I)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    var isBusy: Bool { phase == .thinking || phase == .acting || phase == .awaitingApproval }
    /// Whether steers or background events are waiting to join the current run.
    var hasPendingMessages: Bool { !inbox.isEmpty }
    var elapsed: TimeInterval { Date().timeIntervalSince(startedAt) }

    // MARK: Control

    /// Watching starts and ends on the user's word, also while the agent works. False when that isn't what was said.
    private func teaches(_ text: String, shown: String? = nil, viaVoice: Bool, from: String? = "you") -> Bool {
        guard !isSubtask, let cmd = Teach.shared.command(in: text) else { return false }
        transcript.append(ChatItem(role: .user, text: shown ?? text, from: from))
        Task { @MainActor in
            let reply = await Teach.shared.perform(cmd)
            answered(reply)
            showNotice(reply, inChat: true)
            if viaVoice, Settings.shared.speakReplies { Speaker.shared.say(reply, as: agent) }
        }
        return true
    }

    /// A line in the chat that no model had a part in: what was typed, and what came of it.
    func answered(_ reply: String, to typed: String? = nil) {
        if let typed { transcript.append(ChatItem(role: .user, text: typed)) }
        transcript.append(ChatItem(role: .assistant, text: reply))
        saveConversation()
    }

    /// Runs a command. `context` is extra situational info (e.g. what an orb was dropped on). `moment` is the screen as it was
    /// when the user said it, already being read; without one it is read now. `about` is what they dropped or pointed at.
    func run(_ command: String, context: String? = nil, viaVoice: Bool = false, asGoal: Bool = false, origin: String = "",
             attachments: [String] = [], keepThread: Bool = false, resuming: RunLedger.Entry? = nil, display: String? = nil,
             moment: Task<ScreenMoment, Never>? = nil, about: String? = nil, from: String = "you") {
        guard !isBusy else { return }
        let moment = moment ?? Task { ScreenMoment(world: await WorldState.shared.reading()) }
        // "Watch this and learn" / "done, call it …" act at once, without a model round trip.
        if resuming == nil, attachments.isEmpty, teaches(command, shown: display, viaVoice: viaVoice, from: from) { return }
        // Quick commands continue the thread for 5 minutes; the chat window always keeps it. After that, and after a restart, the
        // user still sees one chat, so the agent takes the end of it along.
        earlier = nil; continued = false
        if resuming == nil {
            let idle = !keepThread && Date().timeIntervalSince(lastActivity) > 300, fresh = messages.isEmpty && transcript.isEmpty
            if asGoal { startNewConversation() }
            else if isMain, ConversationStore.chatOrigins.contains(origin) { if fresh ? !cleared : idle || messages.isEmpty || reopened && origin != "Wake" { continueTalk() } }
            else if idle { startNewConversation() }
        }
        reopened = false
        costBefore = costUSD
        resumingRun = resuming
        self.attachments = attachments
        if title.isEmpty { title = (origin.isEmpty ? "" : "\(origin) · ") + ConversationStore.title(from: resuming?.command ?? display.map { $0.hasPrefix("⏰ ") ? String($0.dropFirst(2)) : $0 } ?? command) }
        transcript.append(ChatItem(role: .user, text: resuming != nil ? "↻ Resume after restart" : (display ?? command), attachments: attachments, from: from))
        recordTurn = true
        self.viaVoice = viaVoice
        if viaVoice { SpeechLanguage.heard(command) }
        showsNotice = false
        speech = VoiceConversation.SentenceChunker()
        self.origin = origin
        askedAt = isSubtask || !origin.isEmpty || resuming != nil ? .distantPast : Date()
        lastCommand = resuming?.command ?? command
        shown = resuming == nil ? display.map { $0.hasPrefix("⏰ ") ? String($0.dropFirst(2)) : $0 } : nil
        CrewLink.shared.began(self, task: display ?? lastCommand)
        steps.removeAll(); finalText = ""; note = ""; liveText = ""; held = ""; offers = []; liveSpoke = false; answers = []; closing = ""; stopped = false
        unsent = command
        if let objective = resuming?.goalObjective {
            goal = Goal(objective: objective, file: Self.goalFile(for: objective))
        } else {
            goal = asGoal && resuming == nil ? Goal(objective: command, file: Self.goalFile(for: command)) : nil
        }
        // The user means the windows in front of them now; a message from the crew is about the ones already in hand.
        if origin.isEmpty, resuming == nil { HeldWindows.letGo(hand: hand.key); HeldTabs.letGo(hand: hand.key) }
        startedAt = Date()
        self.moment = moment
        keepWarm?.cancel()
        tools.agent = agent
        rehearsing = resuming?.dryRun == true || trust == .dryRun
        still = StillGuard()
        KeyboardGuard.begin(hand: hand.key)
        AgentClipboard.begin(hand: hand.key)
        let gid = "u-" + UUID().uuidString.prefix(8).lowercased()
        undoGroupID = gid; canUndo = false
        tools.undoGroup = gid
        UndoJournal.shared.begin(gid, agent: agent.name, title: asked)
        audit("start", title: asked)
        // Live runs happen while the user watches; one cut off by a quit or crash isn't picked up again later.
        if !isSubtask, liveProfile == nil {
            RunLedger.shared.begin(.init(id: gid, agentID: agent.id, conversationID: conversationID, command: lastCommand,
                                         goalObjective: goal?.objective, origin: origin, startedAt: startedAt, updatedAt: Date(),
                                         resumes: (resuming?.resumes ?? -1) + 1, dryRun: rehearsing ? true : nil, place: isMain ? nil : Seat.place(of: self)))
        }
        limitWaited = false
        SendOnce.began(hand: hand.key, ledger: !isSubtask && liveProfile == nil ? gid : nil, resumed: resuming?.sent ?? [])
        // What was said to the others comes before this, so it's taken down first.
        let said = isSubtask || !origin.isEmpty && groupID == nil ? nil : SharedTalk.shared.block(for: agent, conversation: conversationID, since: talkSeen)
        if !isSubtask { talkSeen = Date() }
        talk = isSubtask || !origin.isEmpty || resuming != nil ? [] : [SharedTalk.shared.note(display ?? command, to: [agent.id], conversations: [conversationID], about: about)]
        setPhase(.thinking)
        task = Task { await self.loop(command, context: context, moment: moment, said: said) }
    }

    /// Runs a command and returns the final reply (used for delegation and loops).
    func runAndWait(_ command: String, context: String? = nil, origin: String = "", keepThread: Bool = false, resuming: RunLedger.Entry? = nil) async -> String {
        // If another run is in progress, wait for it first: run() would otherwise ignore this command and
        // the caller would get that run's reply.
        let asked = Date()
        while isBusy { _ = await withCheckedContinuation { c in completions.append(c) } }
        if Crew.shared.stoppedAt > asked { return "Stopped." }
        run(command, context: context, origin: origin, keepThread: keepThread, resuming: resuming)
        return await outcome()
    }

    /// What an agent answers when there is nothing the user needs to hear. A word between it and the app.
    nonisolated static let silent = "[SILENT]"

    /// The agent returns to this chat by itself, once whatever it is doing is over.
    @discardableResult
    func comeBack(_ text: String, display: String) async -> String {
        let asked = Date()
        while isBusy { _ = await withCheckedContinuation { c in completions.append(c) } }
        if Crew.shared.stoppedAt > asked { return "Stopped." }
        let before = costUSD, was = (command: lastCommand, shown: shown, answer: finalText, steps: steps)
        cameBack = true
        run(text, origin: isMain ? "Wake" : home, keepThread: true, display: "⏰ " + display)
        let reply = await outcome()
        cameBack = false
        // Nothing to say: what stood there before stands there again.
        if reply.contains(Self.silent), !isBusy { lastCommand = was.command; shown = was.shown; finalText = was.answer; steps = was.steps }
        Heartbeat.shared.charge(max(0, costUSD - before))
        await Gateway.shared.pass(reply, from: self)
        return reply
    }

    /// The last run was stopped, so nothing that still comes of it may start another one.
    private(set) var stopped = false

    /// Stop: the tool that is running ends, those in line never start, and whoever works only for this agent stops too.
    func cancel() {
        let first = isBusy && !stopped
        if isBusy { stopped = true }
        task?.cancel()
        turn?.stop()
        if first {
            SubagentHub.shared.stopAll(of: self)
            CrewLink.shared.stopped(self)
        }
        resolveApproval(false)
        if let turn { keepPartial(turn, "Stopped by the user.") }
        guard isBusy else { return }
        for i in steps.indices where steps[i].state == .running { steps[i].state = .failed }
        finalText = "Stopped."
        setPhase(.failed)
    }

    /// Its agent left the crew: it stops, and nothing wakes it again.
    func retire() { pendingWakes = []; cancel(); inbox = [] }

    /// One `act` call of an agent outside the app (see `Outside`), through the same gate, guards and log as the crew's own.
    /// The run stays open between calls, so what it does is one run in Activity, with one Stop.
    func actOutside(_ input: [String: Any], title: String, origin: String) async -> [String: Any] {
        if !isBusy {
            steps = []; finalText = ""; note = ""; liveText = ""; offers = []; repeats = [:]; stopped = false
            self.origin = origin; lastCommand = title; startedAt = Date()
            undoGroupID = "u-" + UUID().uuidString.prefix(8).lowercased(); canUndo = false
            still = StillGuard()
            KeyboardGuard.begin(hand: hand.key)
            AgentClipboard.begin(hand: hand.key)
            CrewLink.shared.began(self, task: title)
            audit("start", title: title)
        }
        var result: [String: Any] = [:]
        let call = Task { result = await self.execute(["id": UUID().uuidString, "name": "act", "input": input], invalidJSON: false, exec: ExecState()) }
        task = call
        await call.value
        if isBusy { setPhase(.thinking) }
        return result
    }

    func endOutside() {
        guard isBusy else { return }
        let n = steps.filter { $0.kind == .tool }.count
        finalText = "\(n) action\(n == 1 ? "" : "s")."
        setPhase(.done)
    }

    /// A quick command within five minutes of a reply still belongs to that conversation (see `run`).
    var justReplied: Bool { transcript.last?.role == .assistant && Date().timeIntervalSince(lastActivity) < 300 }
    /// The last reply ended by asking the user something, and they haven't answered yet.
    var awaitsAnswer: Bool { justReplied && Self.asks(transcript.last?.text ?? "") }

    /// Whether a reply's last paragraph asks something (a "?" inside a link doesn't count).
    nonisolated static func asks(_ reply: String) -> Bool {
        let last = reply.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n").last ?? ""
        return last.range(of: #"\?["”’)*_]*(\s|$)"#, options: .regularExpression) != nil
    }

    /// The pill shows a notice, not the outcome of a run.
    private(set) var showsNotice = false
    /// It can be read in the chat as well.
    private(set) var noticeInChat = false

    /// A short confirmation shown as a finished pill (e.g. "Scheduled every 30m …").
    /// While the agent works it gets a pill of its own beside the one that shows the work.
    func showNotice(_ message: String, inChat: Bool = false) {
        guard !isBusy else {
            let crew = Crew.shared
            (crew.sessions.first { $0.isSubtask && $0.showsNotice && !$0.isBusy && $0.agent.id == agent.id } ?? crew.subtaskSession(for: agent)).showNotice(message, inChat: inChat)
            return
        }
        showsNotice = true; noticeInChat = inChat
        steps = []; note = ""; liveText = ""; goal = nil
        undoGroupID = nil; canUndo = false
        finalText = message
        setPhase(.done)
    }

    /// What its pill says is the answer to something the user did a moment ago.
    var answersUser: Bool { showsNotice || (phase == .done || phase == .failed) && Date().timeIntervalSince(askedAt) < 120 }

    /// Reverses every file change this run made.
    func undo() {
        guard let gid = undoGroupID, canUndo else { return }
        let r = UndoJournal.shared.undo(gid)
        canUndo = UndoJournal.shared.canUndo(gid)
        withAnimation(.easeOut(duration: 0.2)) { finalText = r }
        scheduleHide()
    }

    func reset() { cancel(); startNewConversation(); steps.removeAll(); finalText = ""; note = ""; liveText = ""; goal = nil; setPhase(.idle) }

    /// The end of the talk so far, for a run whose conversation doesn't hold it.
    private var earlier: String?
    /// This run goes on with a talk from before, so its words may lean on that.
    private var continued = false
    /// The conversation was read back from disk and nothing was said in it since.
    private var reopened = false
    /// A new conversation was asked for, so nothing from before belongs in it.
    private var cleared = false

    /// Goes on with the agent's last talk with the user. A short one is simply opened again. A long one would cost its whole
    /// length to send once more, so a new conversation starts with the end of it.
    private func continueTalk() {
        if messages.isEmpty, transcript.isEmpty {
            guard let last = ConversationStore.shared.lastChat(agent.id) else { return }
            open(last.id)
        }
        // The user started fresh there, so what came before stays out of it.
        guard transcript.contains(where: { $0.role != .notice }) else { title = ""; return }
        continued = true
        if !messages.isEmpty, Self.weight(messages) <= 48_000 { return }
        let end = Self.recap(transcript, unread: Self.unread(messages))
        if !messages.isEmpty { startNewConversation() }
        earlier = end
    }

    /// Roughly how many characters a history is.
    nonisolated static func weight(_ o: Any) -> Int {
        switch o {
        case let s as String: return s.utf8.count
        case let a as [Any]: return a.reduce(0) { $0 + weight($1) }
        case let d as [String: Any]: return d.values.reduce(0) { $0 + weight($1) }
        default: return 1
        }
    }

    /// Words at the end of a history that the agent never answered.
    nonisolated private static func unread(_ messages: [[String: Any]]) -> [String] {
        guard let last = messages.last, last["role"] as? String == "user" else { return [] }
        return (last["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.filter { !$0.hasPrefix("<context>") }
    }

    /// The last few things said, newest kept first when room runs out.
    nonisolated static func recap(_ items: [ChatItem], unread: [String] = []) -> String {
        var lines: [String] = [], room = 8000
        for i in items.reversed() where i.role != .notice && !i.text.isEmpty {
            let most = min(room, lines.count < 2 ? 3000 : 800)
            guard most > 40, lines.count < 12 else { break }
            var l = (i.role == .user ? "User: " : "You: ") + (i.text.count > most ? i.text.prefix(most) + "…" : i.text)
            if !i.attachments.isEmpty { l += "\n(files: \(i.attachments.joined(separator: ", ")))" }
            lines.append(l); room -= l.count
        }
        var out = "<earlier_conversation>\nThe end of your talk with the user before this message; they still see it above. What they say now may be about it. search_chats has all of it.\n"
            + lines.reversed().joined(separator: "\n\n")
        if !unread.isEmpty { out += "\n\nYou haven't answered this yet:\n" + String(unread.joined(separator: "\n").suffix(8000)) }
        return out + "\n</earlier_conversation>"
    }

    /// The user wants to begin again. A line in the chat says so, and it is saved, so that a restart doesn't bring the old talk back.
    func startFresh() {
        guard !isBusy, transcript.last?.role != .notice, !transcript.isEmpty || ConversationStore.shared.lastChat(agent.id) != nil else { return }
        startNewConversation()
        steps = []; finalText = ""; goal = nil; origin = ""
        transcript = [ChatItem(role: .notice, text: "Starting fresh")]
        saveConversation()
    }

    /// Starts a fresh conversation (the previous one is already saved).
    func startNewConversation() {
        cleared = true
        // A model or effort picked for a chat that never got a message carries into the new one.
        let carry = messages.isEmpty ? (model: modelOverride, effort: effortOverride) : nil
        if carry != nil, carry?.model != nil || carry?.effort != nil {
            var all = UserDefaults.standard.dictionary(forKey: "chatOverrides") as? [String: [String: String]] ?? [:]
            all[conversationID] = nil
            UserDefaults.standard.set(all, forKey: "chatOverrides")
        }
        conversationID = "c-" + UUID().uuidString.prefix(8).lowercased()
        title = ""; transcript = []; messages = []; costUSD = 0; created = Date(); lastActivity = .distantPast
        talkSeen = .distantPast
        keepWarm?.cancel(); lastBody = nil
        loadOverrides()
        if let carry {
            if let m = carry.model { modelOverride = m }
            if let e = carry.effort { effortOverride = e }
        }
    }

    var effectiveModel: String { liveProfile?.model ?? modelOverride ?? agent.model ?? Settings.shared.model }
    /// Model and effort used while Live mode is on (set by `LiveMode`); nil otherwise.
    var liveProfile: (model: String, effort: String)?

    private func saveOverrides() {
        guard !loadingOverrides else { return }
        var all = UserDefaults.standard.dictionary(forKey: "chatOverrides") as? [String: [String: String]] ?? [:]
        var o: [String: String] = [:]
        if let m = modelOverride { o["model"] = m }
        if let e = effortOverride { o["effort"] = e }
        all[conversationID] = o.isEmpty ? nil : o
        UserDefaults.standard.set(all, forKey: "chatOverrides")
    }

    private func loadOverrides() {
        loadingOverrides = true
        let o = (UserDefaults.standard.dictionary(forKey: "chatOverrides") as? [String: [String: String]])?[conversationID]
        modelOverride = o?["model"]; effortOverride = o?["effort"]
        loadingOverrides = false
    }

    /// Opens a saved conversation so the next message continues it.
    func open(_ id: String) {
        guard !isBusy, let c = ConversationStore.shared.load(id, agentID: agent.parentID ?? agent.id) else { return }
        talkSeen = .distantPast
        conversationID = c.meta.id; title = c.meta.title; transcript = c.transcript; messages = c.messages
        created = c.meta.created; steps = []; finalText = ""; note = ""; liveText = ""; costUSD = 0
        lastActivity = Date(); cleared = false; reopened = true
        keepWarm?.cancel(); lastBody = nil
        loadOverrides()
    }

    /// Saves the raw history after every model turn and tool batch, so a crash loses at most one step.
    private func checkpoint() {
        saveConversation()
        if !isSubtask, let gid = undoGroupID { RunLedger.shared.touch(gid) }
    }

    /// Resumes a run that a restart interrupted: reopens its conversation and continues it.
    @discardableResult
    func resume(_ e: RunLedger.Entry) -> Bool {
        guard !isBusy else { return false }
        if conversationID != e.conversationID || transcript.isEmpty { open(e.conversationID) }
        guard conversationID == e.conversationID else { return false }
        run(RunLedger.resumeNote(for: e), origin: e.origin, keepThread: true, resuming: e)
        return true
    }

    /// The reply of the run that is going, once it is over.
    func outcome() async -> String {
        await withCheckedContinuation { c in
            if isBusy { completions.append(c) } else { c.resume(returning: finalText) }
        }
    }

    /// What a run that starts by itself is filed under, so it stays with the talk it belongs to.
    private var home: String {
        if !origin.isEmpty, !isMain { return origin }
        return groupID != nil ? "Group" : Gateway.shared.contact(of: self).map(Gateway.origin) ?? "Wake"
    }

    private func saveConversation() {
        // Words still in line are saved with it, so quitting or a crash doesn't take them either.
        ConversationStore.shared.save(id: conversationID, agentID: agent.parentID ?? agent.id, title: title, created: created,
                                      origin: isSubtask ? (origin.isEmpty ? "Delegated" : origin) : origin,
                                      transcript: transcript, messages: unsent == nil && inbox.isEmpty ? messages : Self.settled(messages, unread: [unsent].compactMap { $0 } + inbox.map(\.text)))
    }

    /// Adds this run's outcome to the transcript and saves the conversation.
    private func recordOutcome() {
        guard recordTurn else { return }
        recordTurn = false
        // Coming back and finding nothing to say leaves no trace in the chat.
        if cameBack, finalText.contains("[SILENT]") {
            if let i = transcript.lastIndex(where: { $0.role == .user }), transcript[i].text.hasPrefix("⏰ ") {
                transcript.removeSubrange(i...)
                saveConversation(); dismissHUD()
                return
            }
        }
        let records = steps.map {
            ChatItem.StepRecord(icon: $0.icon, title: $0.title, ok: $0.state == .ok, ms: $0.ms, kind: $0.kind.rawValue, tool: $0.tool,
                                input: $0.input.map { String($0.prefix(3000)) }, output: $0.output.map { String($0.prefix(4000)) },
                                detail: $0.detail.map { String($0.prefix(6000)) }, blocked: $0.state == .blocked ? true : nil)
        }
        transcript.append(ChatItem(role: .assistant, text: finalText, steps: records, costUSD: max(0, costUSD - costBefore),
                                   seconds: elapsed, undoGroup: canUndo ? undoGroupID : nil, failed: phase == .failed,
                                   offers: offers.isEmpty ? nil : offers))
        saveConversation()
        let channel = goal != nil ? "goal" : isSubtask ? (origin.isEmpty ? "delegated" : origin.lowercased()) : viaVoice ? "voice" : "chat"
        var logAs = agent
        if let p = agent.parentID, let parent = Crew.shared.agents.first(where: { $0.id == p }) { logAs = parent }
        MemoryStore.shared.logTurn(agent: logAs, channel: agent.parentID != nil ? "sub-agent \(agent.name)" : channel,
                                   request: lastCommand, outcome: (rehearsing ? "(dry run, nothing was changed) " : "") + finalText, ok: phase == .done)
        // What a dry run "did" is nothing to learn from, and after Stop nothing asks a model any more.
        if !isSubtask, goal == nil, !rehearsing {
            if !stopped { Learning.review(agent: agent, request: lastCommand, previous: previousExchange, outcome: finalText, steps: steps.map(\.title)) }
            previousExchange = "User: \(lastCommand.prefix(1500))\nAgent: \(finalText.prefix(1500))"
            if phase == .done, groupID == nil { SecondLook.after(self, request: lastCommand, reply: finalText, steps: steps) }
        }
    }

    func resolveApproval(_ ok: Bool) {
        approval = nil
        approvalContinuation?.resume(returning: ok)
        approvalContinuation = nil
    }

    private func setPhase(_ p: Phase) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
            phase = p
            if p != .idle { hudVisible = true }
        }
        // What it said so far stands by itself while it works; `finishTurn` ends the reply of a run that is done.
        if p != .done, speaksAloud { Speaker.shared.finished(agent) }
        if p == .failed, speaksAloud { VoiceConversation.shared.replyEnded() }
        if p == .done || p == .failed, let gid = undoGroupID, !canUndo {
            canUndo = UndoJournal.shared.finish(gid, open: working.contains(gid))
        }
        if p == .done || p == .failed {
            audit("end", title: p == .done ? "Finished" : "Failed", output: String(finalText.prefix(4000)), ok: p == .done)
            keepUnread()
            recordOutcome()
            if let gid = undoGroupID { RunLedger.shared.end(gid) }
            SendOnce.ended(hand: hand.key)
        }
        if p == .done || p == .failed {
            for t in talk { SharedTalk.shared.result(t, from: agent.id, (p == .done ? "" : "(didn't finish) ") + (rehearsing ? "(dry run) " : "") + finalText) }
            talk = []
            completions.forEach { $0.resume(returning: finalText) }
            completions.removeAll()
            CrewLink.shared.ended(self, ok: p == .done)
            scheduleHide()
            if !pendingWakes.isEmpty { DispatchQueue.main.async { [weak self] in self?.flushPendingWakes() } }
        } else {
            hideWork?.cancel()
        }
        if p == .idle { withAnimation(.easeIn(duration: 0.2)) { hudVisible = false } }
        onPhaseChange?(p)
    }

    func addOffer(_ o: Offer) {
        guard !offers.contains(where: { $0.title == o.title }) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { offers.append(o) }
        if !isBusy, recordTurn == false, let i = transcript.lastIndex(where: { $0.role == .assistant }) {
            transcript[i].offers = (transcript[i].offers ?? []) + [o]
            saveConversation()
            GroupChats.shared.offered(o, by: self)
        }
        // Nobody looks into a helper's own talk: what only the user can give is asked for in the agent's chat.
        if isSubtask, !origin.hasPrefix("Dashboard ·"), o.actions.contains(where: { Need($0) != nil }) {
            let chat = Crew.shared.session(for: Crew.shared.agents.first { $0.id == agent.parentID ?? agent.id } ?? Crew.shared.chief)
            if !chat.isBusy, chat.transcript.last?.role != .assistant { chat.post(offer: o) } else { chat.addOffer(o) }
        }
    }

    /// A card on its own line, when there is no reply it could go under.
    private func post(offer o: Offer) {
        guard !offers.contains(where: { $0.title == o.title }) else { return }
        withAnimation(Motion.reveal) { transcript.append(ChatItem(role: .assistant, text: "", offers: [o])) }
        saveConversation()
    }

    func resolveOffer(_ id: String, with label: String) {
        if let i = offers.firstIndex(where: { $0.id == id }) { offers[i].resolved = label }
        for t in transcript.indices { if let j = transcript[t].offers?.firstIndex(where: { $0.id == id }) { transcript[t].offers?[j].resolved = label } }
        saveConversation()
        if let groupID { GroupChats.shared.resolved(id, with: label, in: groupID) }
    }

    func dismissHUD() { hideWork?.cancel(); withAnimation(.easeIn(duration: 0.22)) { hudVisible = false }; if isSubtask { setPhase(.idle) } }

    private func scheduleHide() {
        hideWork?.cancel()
        guard phase == .done || phase == .failed else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.hudHovering, self.phase == .done || self.phase == .failed else { return }
            self.dismissHUD()
        }
        hideWork = w
        let base: Double = phase == .failed ? 14 : 9
        DispatchQueue.main.asyncAfter(deadline: .now() + base + min(Double(finalText.count) / 40, 12), execute: w)
    }

    // MARK: Loop

    private var maxSteps: Int { goal != nil ? 300 : 80 }

    private func loop(_ command: String, context: String?, moment: Task<ScreenMoment, Never>, said: String?) async {
        let crewNow = CrewLink.shared.tracks(self) ? CrewLink.shared.board(for: CrewLink.key(self), canMessage: !isSubtask) : nil
        let dryNote = rehearsing ? DryRun.note : rehearsed ? DryRun.over : nil
        rehearsed = rehearsing
        let parts = [dryNote, context, earlier, GroupChats.shared.contextBlock(for: self), crewNow].compactMap { $0 }
        let context: String? = parts.isEmpty ? nil : parts.joined(separator: "\n")
        let tStart = Date()
        let apiKey = Settings.shared.key(forModel: effectiveModel)
        trace(String(format: "keychain %.2fs", Date().timeIntervalSince(tStart)), nil)
        // Fast path: Apple's on-device model answers simple standalone messages itself (~0.3 s, free, private).
        if apiKey != nil, !isSubtask, goal == nil, resumingRun == nil, attachments.isEmpty, origin.isEmpty, context == nil || parts.count == 1 && earlier != nil,
           messages.isEmpty || continued, !continued || command.split(separator: " ").count > 3, said == nil && !continued || !SharedTalk.leansBack(command) {
            let t0 = Date()
            let quick = await LocalModel.fastReply(command, name: agent.name, style: Personality.shared.compactStyle)
            if Task.isCancelled { return }
            if let local = quick {
                completeLocally(command, answer: local, note: String(format: "Answered on-device · %.1f s", Date().timeIntervalSince(t0)))
                return
            }
        }
        guard var key = apiKey else {
            // The on-device model can't read a file or look anything up, and makes up an answer when it is asked to. It gets small talk only.
            if attachments.isEmpty, let local = await LocalModel.fastReply(command, name: agent.name, style: Personality.shared.compactStyle, always: true) {
                if Task.isCancelled { return }
                completeLocally(command, answer: local, note: "No AI model yet: answered by the Mac's own")
                return
            }
            if Task.isCancelled { return }
            finalText = "I need an AI model for that. Add an Anthropic or OpenAI key, or connect another model, in Settings › AI model."
            addOffer(Offer(title: "Connect an AI model", icon: "link", actions: [.init(label: "Choose one", kind: "open_view", value: "ai model")]))
            setPhase(.failed); return
        }
        let settings = Settings.shared
        let tWorld = Date()
        let seen = await moment.value
        if Task.isCancelled { return }
        var world = seen.world
        if ScreenMoment.points(command), let p = seen.pointing { world += "\npointing_at: " + p; SharedTalk.shared.about(talk.first, p) }
        if let m = Personality.shared.moment { world += "\n" + m + (viaVoice ? " · speaking aloud" : "") }
        // The record of what was just said covers the newest of these.
        let recent = MemoryStore.shared.recentActivity(for: agent, limit: said == nil ? 8 : 4)
        if !recent.isEmpty { world += "\nrecent_crew_activity:\n\(recent)" }
        if let said { world += "\n" + said }
        trace(String(format: "world state %.2fs", Date().timeIntervalSince(tWorld)), nil)
        // Pin the system prompt for this conversation (see `pinned`).
        let pinKey = "\(conversationID)|\(goal != nil)|\(Extensions.shared.skills.count)|\(MCPHub.shared.summary.count)|\(Personality.shared.signature)|\(AboutYou.shared.signature)"
        let mem = Prompt.memorySnapshot(for: agent)
        var memoryNote = ""
        if let p = pinned, p.key == pinKey {
            if mem.notes != p.notes {
                let added = mem.notes.hasPrefix(p.notes) ? String(mem.notes.dropFirst(p.notes.count)) : String(mem.notes.suffix(3000))
                memoryNote += "\n<memory_update>Notes saved since this conversation started:\n\(added.trimmingCharacters(in: .whitespacesAndNewlines).suffix(3000))\n</memory_update>"
            }
            if mem.core != p.core { memoryNote += "\n<core_memory_update>\n\(mem.core.prefix(2000))\n</core_memory_update>" }
            if agent.soul != pinnedSoul {
                // Learned rules change mid-conversation: send them as a note instead of rebuilding (and un-caching) the prompt.
                let rules = Crew.shared.learnedRules(agent.parentID ?? agent.id)
                memoryNote += "\n<soul_update>Your SOUL.md changed. Current learned rules (follow them):\n\(rules.map { "- \($0)" }.joined(separator: "\n").ifEmpty("(none)"))\n</soul_update>"
                pinnedSoul = agent.soul
            }
            pinned = (p.key, p.system, mem.core, mem.notes)
        } else {
            pinned = (pinKey, Prompt.system(for: agent, isSubtask: isSubtask, goalMode: goal != nil), mem.core, mem.notes)
            pinnedSoul = agent.soul
        }
        var userContent: [[String: Any]] = [["type": "text", "text": "<context>\n\(world)\(context.map { "\n\($0)" } ?? "")\(viaVoice && liveProfile == nil ? "\nThis request was spoken: reply in 1–3 plain sentences that read well aloud (no tables or code blocks)." : "")\(memoryNote)\n</context>"]]
        if resumingRun != nil {
            // Close any tool calls the restart cut off, then explain the situation.
            messages = Self.settled(messages, unread: [])
            userContent.append(["type": "text", "text": command])
        } else if let g = goal {
            userContent.append(["type": "text", "text": "<goal>\n\(g.objective)\n</goal>\nWork autonomously until this goal is achieved and verified. Start by stating success criteria and a short plan with update_goal."])
        } else {
            userContent += Self.attachmentBlocks(attachments)
            userContent.append(["type": "text", "text": command])
        }
        appendUser(userContent)
        unsent = nil
        checkpoint()
        // The user's app comes back to the front only when a tool is about to work on the screen (see runTool),
        // so a reply that needs no screen leaves the window the user is in alone.
        userAppForward = false

        let system = pinned?.system ?? Prompt.system(for: agent, isSubtask: isSubtask, goalMode: goal != nil)
        var model = settings.resolve(effectiveModel)
        let effort = liveProfile?.effort ?? effortOverride ?? agent.effort ?? (goal != nil ? "medium" : settings.effort)
        var nudges = 0
        var drops = 0     // connections lost in a row
        var alive = Date() // when the model was last heard from
        // Live mode: a run that stops gets one "finish it or say DONE" check, re-armed whenever it acts again.
        var liveChecked = false
        var liveReply = ""
        repeats = [:]

        // Counted, not a range: a goal the user adds on the way gives it more room.
        var turns = 0
        while turns < maxSteps {
            turns += 1
            if Task.isCancelled { return }
            if let stop = Spend.shared.blocked(agentID: agent.id) {
                finalText = stop + " Raise it in Usage to continue — say \"continue\" afterwards."
                setPhase(.failed); return
            }
            setPhase(.thinking)
            flushText()
            var defs = Tools.definitions(for: tools, screenshots: settings.allowScreenshots) + Tools.webTools(model: model)
            if goal != nil { defs.insert(contentsOf: Self.goalTools, at: 0) }
            var body: [String: Any] = [
                "model": model,
                "max_tokens": 32000,
                "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
                "tools": defs,
                "output_config": ["effort": effort],
                "cache_control": ["type": "ephemeral"],
                "messages": messages,
            ]
            if liveProfile != nil { body["_clearOldTools"] = true }

            let exec = ExecState()
            turn = exec
            let resp: [String: Any]
            let tAPI = Date()
            runLog.info("agent \(self.agent.name, privacy: .public): model call (\(model, privacy: .public))")
            defer { runLog.info("agent \(self.agent.name, privacy: .public): step done in \(Int(Date().timeIntervalSince(tAPI) * 1000))ms") }
            do {
                if !trouble.isEmpty { throw trouble.removeFirst() }
                resp = try await client.stream(body, apiKey: key) { [weak self] ev in
                    guard let self, !exec.stopped else { return }
                    switch ev {
                    case .textDelta(let t):
                        if exec.thought != nil { self.closeThought(exec); exec.thinking = "" }
                        // "[SILENT]" is a word between the agent and the app: it is never shown on its way in.
                        let all = self.held + t
                        if self.cameBack, self.liveText.isEmpty, "[SILENT]".hasPrefix(all.prefix(8)) { self.held = all; return }
                        self.held = ""; self.liveText += all
                        if self.speaksAloud, self.liveProfile == nil {
                            let sentences = self.speech.feed(t)
                            if !sentences.isEmpty, self.speech.emitted == sentences.count { VoiceConversation.shared.replyStarted(agent: self.agent) }
                            for s in sentences { Speaker.shared.enqueue(s, as: self.agent) }
                        }
                    case .thinkingDelta(let t):
                        exec.thinking += t
                        self.thinkingChunk(exec)
                        withAnimation(.easeOut(duration: 0.15)) { self.note = String(exec.thinking.suffix(220)) }
                    case .serverTool(let name):
                        self.closeThought(exec)
                        self.flushText()
                        exec.thinking = ""
                        if self.phase == .thinking { self.setPhase(.acting) }
                        self.addStep(icon: name == "web_fetch" ? "doc.richtext" : "magnifyingglass", title: name == "web_fetch" ? "Reading a web page" : "Searching the web", state: .ok)
                    case .compacting:
                        self.addStep(icon: "rectangle.compress.vertical", title: "Compacting older context", state: .ok)
                    case .notice(let text):
                        self.addStep(icon: "info.circle", title: text, state: .ok)
                    case .toolInputDelta(let id, let json):
                        guard let a = exec.acts[id] else { return }
                        for step in a.parser.feed(json) { a.feed.yield(step) }
                    case .toolStarted(let id, let name):
                        if name == "act" { self.beginActStream(id: id, exec: exec) }
                        self.closeThought(exec)
                        self.flushText()
                        exec.thinking = ""
                        if self.phase == .thinking { self.setPhase(.acting) }
                    case .blockDone(let block, let invalid):
                        exec.blocks.append(block)
                        guard block["type"] as? String == "tool_use" else { return }
                        // Delegated tasks run concurrently (each in its own agent session).
                        if block["name"] as? String == "delegate" {
                            exec.parallel.append(Task { @MainActor in
                                let r = await self.execute(block, invalidJSON: invalid, exec: exec)
                                exec.results[block["id"] as? String ?? ""] = r
                            })
                            return
                        }
                        let prev = exec.chain
                        // An act call's steps have been running as they streamed; the tool run finishes it.
                        if let id = block["id"] as? String, let a = exec.acts[id] {
                            a.feed.finish()
                            exec.queue(Task { @MainActor in
                                await prev?.value
                                await a.task?.value
                                exec.results[id] = await self.execute(block, invalidJSON: invalid, exec: exec)
                            })
                            return
                        }
                        // Start this tool now, while the model keeps streaming; other tools run one after another.
                        exec.queue(Task { @MainActor in
                            await prev?.value
                            let r = await self.execute(block, invalidJSON: invalid, exec: exec)
                            exec.results[block["id"] as? String ?? ""] = r
                        })
                    }
                }
            } catch {
                for a in exec.acts.values { a.halted = true; a.feed.finish() }
                if Task.isCancelled { return }
                // Tools start while the model is still writing, so some may have run. Whoever goes on from here (the next
                // model, or this one after "continue") has to see that, or it would do them again.
                for a in exec.acts.values { await a.task?.value }
                await exec.chain?.value
                for t in exec.parallel { await t.value }
                if Task.isCancelled { return }
                let acted = keepPartial(exec, "The connection dropped while you were writing this.")
                // Overloaded or rate-limited even after retries: continue this turn on the next model down.
                if let e = error as? AnthropicClient.APIError, e.retryable, settings.autoFallback,
                   let next = Settings.fallback(after: model) {
                    addStep(icon: "arrow.triangle.branch", title: "\(SidebarFooter.modelName(model)) is busy — continuing on \(SidebarFooter.modelName(next))", state: .ok)
                    model = next
                    continue
                }
                // The Mac slept through the request, and its network may still be on its way back.
                if AnthropicClient.lost(error), SleepWatch.shared.justWoke(since: alive) {
                    liveText = ""
                    if steps.last?.title != Self.sleptTitle { addStep(icon: "powersleep", title: Self.sleptTitle, state: .ok) }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    if Task.isCancelled { return }
                    continue
                }
                // Nobody is watching, and the plan says when it can be used again: wait for that, once.
                if case CodexPlanClient.PlanError.usageLimit(let resets?) = error, unattended, !limitWaited {
                    limitWaited = true
                    if await waitForLimit(until: resets, model: model) {
                        model = settings.resolve(effectiveModel); key = settings.key(forModel: effectiveModel) ?? key
                        liveText = ""
                        continue
                    }
                    if Task.isCancelled { return }
                }
                // The connection was lost halfway through the answer: what ran is on record, so go on from there.
                if AnthropicClient.dropped(error), drops < 2 {
                    drops += 1; liveText = ""
                    addStep(icon: "arrow.clockwise", title: "The connection dropped — picking up where it stopped", state: .ok)
                    continue
                }
                // Offline: the on-device model answers what it can, so you're never left with nothing.
                if error is URLError, !acted, attachments.isEmpty,
                   let local = await LocalModel.fastReply(command, name: agent.name, style: Personality.shared.compactStyle, always: true) {
                    if Task.isCancelled { return }
                    finalText = local
                    addStep(icon: "wifi.slash", title: "Offline — answered by the on-device model", state: .ok)
                    messages.append(["role": "assistant", "content": [["type": "text", "text": local]]])
                    setPhase(.done); finishTurn(); return
                }
                let plain = error is CodexPlanClient.PlanError || (error as? AnthropicClient.APIError)?.status == AnthropicClient.APIError.plain
                finalText = plain ? error.localizedDescription : "Couldn't reach \(Settings.provider(of: model).label) — \(error.localizedDescription)"
                setPhase(.failed); return
            }
            // Every event was handed over before the stream returned; now wait for the tools that started mid-stream.
            await Task.yield()
            closeThought(exec)
            await exec.chain?.value
            for t in exec.parallel { await t.value }
            // Stopped meanwhile: the turn is on record, and the conversation may have gone on without this run.
            if Task.isCancelled { return }
            turn = nil; drops = 0; alive = Date()
            trace(String(format: "model turn %.2fs", Date().timeIntervalSince(tAPI)), resp["usage"] as? [String: Any])

            lastActivity = Date()
            tallyCost(resp, model: model)
            lastModel = model
            lastBody = body
            if let u = resp["usage"] as? [String: Any] {
                lastContextTokens = (u["input_tokens"] as? Int ?? 0) + (u["cache_read_input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
            }
            let content = resp["content"] as? [[String: Any]] ?? []
            messages.append(["role": "assistant", "content": content])
            checkpoint()
            let stop = resp["stop_reason"] as? String ?? ""
            if stop == "refusal" { finalText = "\(SidebarFooter.modelName(model)) declined this request."; setPhase(.failed); return }

            let toolUses = content.filter { $0["type"] as? String == "tool_use" }
            let texts = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.filter { !$0.isEmpty }

            if toolUses.isEmpty {
                if stop == "pause_turn" { continue }
                // Something arrived while the model was answering (a steer, a finished helper): keep going.
                while looking > 0, !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
                if Task.isCancelled { return }
                let reply = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !inbox.isEmpty { keepAnswer(reply, after: liveChecked ? liveReply : nil); liveChecked = false; appendUser(drainInbox()); continue }
                if liveProfile != nil, !isSubtask, goal == nil {
                    // Carried out what was asked and has nothing to say: finish quietly, no reply and no check.
                    if reply.isEmpty || reply.range(of: #"^\W*DONE\W*$"#, options: .regularExpression) != nil {
                        finalText = whole(""); note = ""; liveText = ""
                        setPhase(.done); finishTurn(); return
                    }
                    if !liveChecked, !reply.hasSuffix("?") {
                        liveChecked = true; liveReply = reply
                        // An answer or a question for the user: say it now, then make sure nothing was left undone.
                        if speaksAloud {
                            liveSpoke = true
                            VoiceConversation.shared.replyStarted(agent: agent)
                            Speaker.shared.say(reply, as: agent)
                        }
                        // An answer that doesn't promise more work is the end of the turn; only a reply that announces
                        // what it will do next gets a check that it was actually done (a model call saved per answer).
                        guard Self.announcesWork(reply) else {
                            finalText = whole(reply); note = ""; liveText = ""
                            setPhase(.done); finishTurn(); return
                        }
                        appendUser([["type": "text", "text": "<live_check>If the user's request is not fully done yet, carry on now without asking. If it is done, or you need something only the user can give, reply with just DONE.</live_check>"]])
                        continue
                    }
                    // "DONE", optionally followed by a fresh summary.
                    let isDone = reply.isEmpty || reply.range(of: #"^\W*DONE\b"#, options: .regularExpression) != nil
                    if isDone {
                        let rest = reply.replacingOccurrences(of: #"^\W*DONE\W*"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rest.isEmpty { liveSpoke = false }
                        finalText = whole(!rest.isEmpty ? rest : liveReply)
                        note = ""; liveText = ""
                        setPhase(.done); finishTurn(); return
                    }
                }
                // Goal mode: an agent that stops talking before proving the goal is done gets nudged to keep going.
                if var g = goal, g.outcome == nil, nudges < 8, Date().timeIntervalSince(g.started) < g.maxMinutes * 60 {
                    nudges += 1
                    g.progress.append(reply.isEmpty ? "(paused)" : reply)
                    goal = g; writeGoalFile()
                    appendUser([["type": "text", "text": "Keep going toward the goal. If it is truly achieved, verify it and call complete_goal with evidence. If you are blocked on something only the user can do, call complete_goal with status \"blocked\" and say exactly what is needed."]])
                    continue
                }
                note = ""
                if let g = goal, g.outcome == nil {
                    // Out of time or out of pushes, and never shown to be done.
                    finalText = [whole(reply), "I stopped before I could show that this goal is reached."].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    setPhase(.failed)
                } else {
                    finalText = whole(reply).ifEmpty(goal?.progress.last ?? "Done.")
                    setPhase(goal.map { $0.outcome != "done" } ?? false ? .failed : .done)
                }
                finishTurn()
                return
            }
            liveChecked = false
            if !texts.isEmpty { note = texts.joined(separator: " ") }

            // Results in the same order as the tool_use blocks.
            let results: [[String: Any]] = toolUses.map { u in
                let id = u["id"] as? String ?? ""
                if let r = exec.results[id] { return r }
                var r: [String: Any] = ["type": "tool_result", "tool_use_id": id, "is_error": true, "content": "Not executed."]
                if let ts = u["toolset_name"] { r["toolset_name"] = ts }
                return r
            }
            messages.append(["role": "user", "content": results])
            // While a search or its code is still to run, nothing else may be said: what arrived goes along with the turn after.
            if !inbox.isEmpty, AnthropicClient.waiting(in: messages.suffix(2)).isEmpty { appendUser(drainInbox()) }
            checkpoint()
            SendOnce.settled(hand: hand.key)
            if Task.isCancelled { return }

            if let g = goal, let outcome = g.outcome {
                finalText = [g.progress.last ?? (outcome == "done" ? "Goal complete." : "Blocked."), outcome == "blocked" ? nil : g.unverified].compactMap { $0 }.joined(separator: "\n\n")
                setPhase(outcome == "done" ? .done : .failed)
                finishTurn()
                return
            }
        }
        finalText = "Stopped after \(maxSteps) steps — tell me how to continue."
        setPhase(.failed)
    }

    private static let sleptTitle = "The Mac was asleep — picking up where it stopped"

    /// Work the user isn't waiting in front of: scheduled tasks, goals and helpers. The board tries its own refreshes again.
    private var unattended: Bool { goal != nil || isSubtask && !origin.hasPrefix("Dashboard ·") }
    private var limitWaited = false
    /// What the next requests run into (tests).
    var trouble: [Error] = []
    /// Until when this run waits for the plan's limit to reset.
    private(set) var limitedUntil: Date?

    /// Waits for the limit to reset. The run stays open meanwhile, on the board and in the ledger, so a restart picks it up like
    /// any other and Stop ends it. Picking another model ends the wait too. False when it was stopped.
    func waitForLimit(until: Date, model: String) async -> Bool {
        limitedUntil = until
        defer { limitedUntil = nil }
        let text = "The ChatGPT limit is used up. Going on when it resets, \(CodexPlanClient.when(until))"
        addStep(icon: "hourglass", title: text, state: .ok)
        note = text
        while Date() < until.addingTimeInterval(5), !Task.isCancelled, Settings.shared.resolve(effectiveModel) == model {
            if !isSubtask, let gid = undoGroupID { RunLedger.shared.touch(gid) }
            try? await Task.sleep(nanoseconds: UInt64(min(30, max(0.05, until.addingTimeInterval(5).timeIntervalSinceNow)) * 1e9))
        }
        note = ""
        return !Task.isCancelled
    }

    private func completeLocally(_ command: String, answer: String, note: String) {
        unsent = nil
        appendUser([earlier, command].compactMap { $0 }.map { ["type": "text", "text": $0] })
        messages.append(["role": "assistant", "content": [["type": "text", "text": answer]]])
        addStep(icon: "cpu", title: note, state: .ok)
        finalText = answer; liveText = ""; self.note = ""
        setPhase(.done)
        finishTurn()
    }

    /// Every run, action, approval and refusal goes to the on-disk audit log (Activity page).
    func audit(_ kind: String, title: String, tool: String? = nil, input: String? = nil, output: String? = nil, ok: Bool = true, ms: Int? = nil) {
        guard let gid = undoGroupID else { return }
        Audit.shared.log(.init(run: gid, agent: agent.name + (agent.isOutside ? " (outside)" : isSubtask ? " (helper)" : ""), agentID: agent.id, kind: kind, title: String(title.prefix(300)),
                               tool: tool, input: input, output: output, ok: ok, ms: ms, origin: origin.isEmpty ? nil : origin))
    }

    private func finishTurn() {
        if speaksAloud, liveProfile != nil {
            if !finalText.isEmpty, !liveSpoke {
                VoiceConversation.shared.replyStarted(agent: agent)
                Speaker.shared.say(closing.ifEmpty(finalText), as: agent)
            }
        } else if speaksAloud {
            if speech.emitted == 0 {
                VoiceConversation.shared.replyStarted(agent: agent)
                Speaker.shared.say(finalText, as: agent)
            } else {
                for s in speech.flush() { Speaker.shared.enqueue(s, as: agent) }
            }
        }
        if speaksAloud { Speaker.shared.finished(agent); VoiceConversation.shared.replyEnded() }
        if goal != nil { writeGoalFile() }
        scheduleKeepWarm()
    }

    /// While the user is away, re-send the last request with max_tokens 0 just before the 5-minute cache expires,
    /// so their next message reads the long context from cache (≈0.05× input price) instead of re-writing it (1.25×).
    /// Only for big contexts, only for a limited idle window, and never for one-off sub-tasks.
    private func scheduleKeepWarm() {
        keepWarm?.cancel()
        let minutes = Settings.shared.keepWarmMinutes
        let minTokens = Int(ProcessInfo.processInfo.environment["SQUADDIVE_KEEPWARM_MIN"] ?? "") ?? 30_000
        // Claude's prompt cache expires after 5 idle minutes; OpenAI's caching needs no keep-alive.
        guard !isSubtask, minutes > 0, lastContextTokens > minTokens, var body = lastBody,
              Settings.provider(of: body["model"] as? String ?? "") == .anthropic, let key = Settings.shared.apiKey else { return }
        // Re-send the last request as it was (it ends on a user turn; ending on the reply would be a prefill).
        // Its cached prefix is a prefix of the next real request, so that request reads it.
        body["max_tokens"] = 0
        let cid = conversationID, model = body["model"] as? String ?? effectiveModel
        let interval = Double(ProcessInfo.processInfo.environment["SQUADDIVE_KEEPWARM_SECONDS"] ?? "") ?? 270
        let pings = max(1, minutes * 60 / 270)
        keepWarm = Task { @MainActor [weak self] in
            for _ in 0..<pings {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
                guard let self, !Task.isCancelled, !self.isBusy, self.conversationID == cid,
                      Spend.shared.blocked(agentID: self.agent.id) == nil else { return }
                let resp: [String: Any]
                do { resp = try await self.client.send(body, apiKey: key) } catch {
                    self.trace("keep-warm failed: \(error.localizedDescription)", nil); return
                }
                Spend.shared.record(resp, model: model, agentID: self.agent.parentID ?? self.agent.id, kind: "keep-warm")
                self.trace("keep-warm", resp["usage"] as? [String: Any])
            }
        }
    }

    /// Puts a turn that broke off on record: what the model had finished writing, and the results of what already ran.
    /// Returns whether anything had.
    @discardableResult
    private func keepPartial(_ exec: ExecState, _ why: String) -> Bool {
        turn = nil
        for (id, a) in exec.acts where exec.results[id] == nil {
            a.halted = true
            if let r = a.run { r.stopped = true; SendOnce.doubt(r.sent, hand: hand.key) }
        }
        guard let t = Self.partialTurn(exec, why) else { return false }
        messages.append(["role": "assistant", "content": t.said])
        messages.append(["role": "user", "content": t.results])
        checkpoint()
        SendOnce.settled(hand: hand.key)
        return true
    }

    /// The turn as the model would have seen it, with an `act` call that was still being written cut to the steps that ran.
    static func partialTurn(_ exec: ExecState, _ why: String) -> (said: [[String: Any]], results: [[String: Any]])? {
        var said = exec.blocks.filter { ["text", "thinking", "redacted_thinking", "tool_use"].contains($0["type"] as? String ?? "") }
        let whole = Set(said.compactMap { $0["id"] as? String })
        for (id, a) in exec.acts where !whole.contains(id) {
            guard let r = a.run, !r.ran.isEmpty else { continue }
            said.append(["type": "tool_use", "id": id, "name": "act", "input": ["app": a.parser.app ?? "screen", "steps": r.ran] as [String: Any]])
        }
        let calls = said.filter { $0["type"] as? String == "tool_use" }
        guard !calls.isEmpty else { return nil }
        return (said, calls.map { u in
            let id = u["id"] as? String ?? ""
            if let r = exec.results[id] { return r }
            var r: [String: Any] = ["type": "tool_result", "tool_use_id": id, "is_error": true]
            if let ts = u["toolset_name"] { r["toolset_name"] = ts }
            if let run = exec.acts[id]?.run, run.done > 0 {
                let sent = run.sent.isEmpty ? "" : " You \(run.sent.map(\.what).joined(separator: ", "))."
                r["content"] = "\(why) The first \(run.done) step\(run.done == 1 ? "" : "s") of this call ran.\(sent) Later steps were not run. Look before going on, and don't give the same steps again."
            } else {
                r["content"] = exec.started.contains(id) ? "\(why) This had started and may or may not have happened: check before doing it again." : "\(why) This was not run."
            }
            return r
        })
    }

    /// Consecutive user turns are merged so the transcript always alternates.
    private func appendUser(_ blocks: [[String: Any]]) {
        if var last = messages.last, last["role"] as? String == "user" {
            var c = last["content"] as? [[String: Any]] ?? []
            c.append(contentsOf: blocks)
            last["content"] = c
            messages[messages.count - 1] = last
        } else {
            messages.append(["role": "user", "content": blocks])
        }
    }

    /// Images and PDFs go to Claude as content; every attachment's path is listed so tools can open it.
    static func attachmentBlocks(_ paths: [String]) -> [[String: Any]] {
        guard !paths.isEmpty else { return [] }
        var blocks: [[String: Any]] = []
        let images = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]
        for p in paths {
            let url = URL(fileURLWithPath: p)
            let ext = url.pathExtension.lowercased()
            guard let size = (try? FileManager.default.attributesOfItem(atPath: p)[.size]) as? Int else { continue }
            if let mime = images[ext], size < 4_500_000, let data = try? Data(contentsOf: url) {
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": mime, "data": data.base64EncodedString()]])
            } else if ext == "pdf", size < 24_000_000, let data = try? Data(contentsOf: url) {
                blocks.append(["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": data.base64EncodedString()],
                               "title": url.lastPathComponent])
            }
        }
        blocks.append(["type": "text", "text": "Attached files:\n" + paths.map { "- \($0)" }.joined(separator: "\n")])
        return blocks
    }

    // MARK: Tool execution

    final class ExecState { var chain: Task<Void, Never>?; var parallel: [Task<Void, Never>] = []; var results: [String: [String: Any]] = [:]; var blocks: [[String: Any]] = []; var started: Set<String> = []; var computerBatchFailed = false; var thinking = ""
        var thought: Int?; var thoughtStart = Date()
        /// `act` calls whose steps run while their input is still streaming, by tool_use id.
        var acts: [String: ActStream] = [:]
        /// The calls that run one after another; `chain` is the last of them.
        private var calls: [Task<Void, Never>] = []
        private(set) var stopped = false

        func queue(_ call: Task<Void, Never>) { chain = call; calls.append(call) }

        /// Ends the call that is running and the ones behind it. They run in tasks of their own, which don't end with the run's.
        func stop() {
            stopped = true
            for c in calls + parallel { c.cancel() }
            for a in acts.values { a.halted = true; a.run?.stopped = true; a.task?.cancel(); a.feed.finish() }
        }
    }

    /// An `act` call in flight: steps arrive from the stream one by one and run as they come.
    final class ActStream {
        var parser = StepStream()
        let steps: AsyncStream<[String: Any]>
        let feed: AsyncStream<[String: Any]>.Continuation
        var task: Task<Void, Never>?
        var run: Act.Run?
        var stepIndex: Int?
        /// A step needs the user's OK (or the app wasn't found): the rest waits for the tool's own run.
        var halted = false
        init() { (steps, feed) = AsyncStream.makeStream(of: [String: Any].self) }
    }

    /// Replays one streamed `act` call through the same path a model turn uses (for probes; no model call).
    /// With `dropped`, the connection breaks off after the text, and the turn put on record comes back instead.
    func replayActStream(_ json: String, chunk: Int = 4, dropped: Bool = false) async -> [String: Any] {
        let exec = ExecState()
        let id = "toolu_replay_" + UUID().uuidString.prefix(6)
        beginActStream(id: id, exec: exec)
        var i = json.startIndex
        while i < json.endIndex {
            let j = json.index(i, offsetBy: chunk, limitedBy: json.endIndex) ?? json.endIndex
            if let a = exec.acts[id] { for step in a.parser.feed(String(json[i..<j])) { a.feed.yield(step) } }
            i = j
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let block: [String: Any] = ["type": "tool_use", "id": id, "name": "act", "input": input]
        let a = exec.acts[id]!
        a.feed.finish()
        await a.task?.value
        if dropped { keepPartial(exec, "The connection dropped while you were writing this."); return messages.last ?? [:] }
        return await execute(block, invalidJSON: false, exec: exec)
    }

    /// Runs any other tool call the way a model turn does: policy, dry run, guards and all (for probes; no model call).
    func replay(_ name: String, _ input: [String: Any]) async -> [String: Any] {
        await execute(["type": "tool_use", "id": "toolu_replay_" + UUID().uuidString.prefix(6), "name": name, "input": input], invalidJSON: false, exec: ExecState())
    }

    /// Starts running an `act` call's steps as the model writes them, after any tool before it in this turn.
    private func beginActStream(id: String, exec: ExecState) {
        let a = ActStream()
        exec.acts[id] = a
        let prev = exec.chain
        a.task = Task { @MainActor [weak self] in
            await prev?.value
            var driving = false
            defer { if driving { Takeover.shared.agentInput(false, begin: false) } }
            for await step in a.steps {
                guard let self, !a.halted, !Task.isCancelled, !exec.computerBatchFailed else { continue }
                if a.run == nil {
                    // Work that was cut off after sending something, or that changes nothing, is judged as a whole call.
                    guard !SendOnce.inDoubt(hand: self.hand.key), !self.still.stuck else { a.halted = true; continue }
                    // Steps only run early once it's known where they go: an app named after them waits for the tool run.
                    guard a.parser.appKnown, let r = Act.makeRun(appName: a.parser.app, window: a.parser.window) else { a.halted = true; continue }
                    guard !Hand.$current.withValue(self.hand, operation: { Act.unclearWindow(r) }) else { a.halted = true; continue }
                    // The mouse and keyboard are the user's while they work: the tool run sorts out whose turn it is.
                    guard r.background || !Front.$asked.withValue(self.askedAt, operation: { Front.isTheirs }) else { a.halted = true; continue }
                    a.run = r
                    r.dry = self.trust == .dryRun
                    if !r.background, !r.dry {
                        if !self.isSubtask, !self.userAppForward {
                            self.userAppForward = true
                            if WorldState.shared.reactivateUserApp() { try? await Task.sleep(nanoseconds: 150_000_000) }
                            if Task.isCancelled { continue }
                        }
                        Takeover.shared.agentInput(false, begin: true); driving = true
                    }
                    if self.phase != .acting { self.setPhase(.acting) }
                    a.stepIndex = self.addStep(icon: Self.icon("act"), title: r.appName.map { "Acting in \($0)…" } ?? "Acting…", state: .running)
                }
                guard let r = a.run, r.failed == nil, !r.stopped else { continue }
                // Each step passes the same safety gate as a whole call; one that needs the user's OK waits for the tool run.
                switch Hand.$current.withValue(self.hand, operation: { Policy.check(tool: "act", input: ["steps": [step], "app": a.parser.app ?? ""], trust: self.trust) }) {
                case .allow: break
                case .dryRun: r.dry = true
                case .ask, .deny: a.halted = true; continue
                }
                await Front.$asked.withValue(self.askedAt) { await Hand.$current.withValue(self.hand) { _ = await Act.perform(step, r) } }
                if let i = a.stepIndex, !exec.stopped { self.updateStep(i, title: "\(r.appName.map { "Acting in \($0)" } ?? "Acting") · \(r.done) step\(r.done == 1 ? "" : "s")", state: .running, ms: 0) }
            }
        }
    }

    /// Reasoning streams into a "thought" step; it closes when the model starts acting or answering.
    private func thinkingChunk(_ exec: ExecState) {
        if let i = exec.thought, steps.indices.contains(i) {
            steps[i].detail = exec.thinking
        } else {
            exec.thoughtStart = Date()
            let i = addStep(icon: "brain", title: "Thinking", state: .running)
            steps[i].kind = .thought; steps[i].detail = exec.thinking
            exec.thought = i
        }
    }

    /// Text the model wrote before acting becomes its own step, so the chat shows it in order between tool calls.
    private func flushText() {
        let t = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let i = addStep(icon: "text.alignleft", title: String(t.prefix(80)), state: .ok)
        steps[i].kind = .text; steps[i].detail = t
        liveText = ""
    }

    private func closeThought(_ exec: ExecState) {
        guard let i = exec.thought, steps.indices.contains(i) else { exec.thought = nil; return }
        let secs = Date().timeIntervalSince(exec.thoughtStart)
        steps[i].detail = exec.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        steps[i].title = secs < 1 ? "Thought briefly" : "Thought for \(Int(secs.rounded()))s"
        steps[i].state = .ok; steps[i].ms = Int(secs * 1000)
        exec.thought = nil
    }

    private func execute(_ use: [String: Any], invalidJSON: Bool, exec: ExecState) async -> [String: Any] {
        let id = use["id"] as? String ?? ""
        let name = use["name"] as? String ?? ""
        let toolset = use["toolset_name"] as? String
        var result: [String: Any] = ["type": "tool_result", "tool_use_id": id]
        if let toolset { result["toolset_name"] = toolset }
        func fail(_ msg: String) -> [String: Any] { var r = result; r["is_error"] = true; r["content"] = msg; return r }

        if Task.isCancelled { return fail("Cancelled by user.") }
        if toolset != nil, exec.computerBatchFailed { return fail("Not executed: an earlier computer action in this turn failed.") }
        if invalidJSON { return fail("INVALID_JSON: the tool input was not valid JSON (possibly truncated). Retry with a complete input.") }

        // Goal bookkeeping happens inside the session.
        if name == "update_goal" || name == "complete_goal" {
            let input = use["input"] as? [String: Any] ?? [:]
            var g = goal ?? Goal(objective: lastCommand)
            let text = (input["progress"] as? String) ?? (input["summary"] as? String) ?? ""
            if !text.isEmpty { g.progress.append(text) }
            let running = SubagentHub.shared.children(of: self).filter { $0.status == "running" }
            if name == "complete_goal", (input["status"] as? String) != "blocked", !running.isEmpty {
                result["is_error"] = true
                result["content"] = "\(running.count) helper(s) are still running: \(running.map { "\($0.id) \($0.name)" }.joined(separator: ", ")). Wait for them (subagents action wait) or stop them before completing the goal."
                return result
            }
            if name == "complete_goal", (input["status"] as? String) != "blocked" {
                // An independent judge checks the claim against the work actually done before the goal can close.
                let stepIndex = addStep(icon: "checkmark.seal", title: "Verifying the goal is really done…", state: .running)
                let verdict = await judgeGoal(g, summary: input["summary"] as? String ?? "", evidence: input["evidence"] as? String ?? "")
                if Task.isCancelled { return fail("Stopped.") }
                if let now = goal, now.objective != g.objective {
                    updateStep(stepIndex, title: "You added to the goal", state: .ok, ms: 0)
                    result["is_error"] = true
                    result["content"] = "The user added to the goal while this was being verified. It is now:\n\(now.objective)\nContinue with that, then call complete_goal again."
                    return result
                }
                if case .missing(let missing) = verdict, g.judgeRejections < 2 {
                    g.judgeRejections += 1
                    g.progress.append("Verifier: not done yet — \(missing)")
                    goal = g; writeGoalFile()
                    updateStep(stepIndex, title: "Not done yet · \(missing.prefix(70))", state: .failed, ms: 0)
                    result["is_error"] = true
                    result["content"] = "An independent verifier reviewed your claim and the work log and judged the goal NOT done yet:\n\(missing)\nContinue working on what is missing, verify it, then call complete_goal again with concrete evidence."
                    return result
                }
                g.unverified = Self.unverified(verdict)
                if case .missing = verdict { g.disproved = true }
                if g.unverified == nil { updateStep(stepIndex, title: "Verified", state: .ok, ms: 0) }
                else { updateStep(stepIndex, title: "Not verified", state: .failed, ms: 0) }
            }
            if name == "complete_goal" {
                g.outcome = (input["status"] as? String) == "blocked" ? "blocked" : g.disproved ? "unproven" : "done"
                if let ev = input["evidence"] as? String, !ev.isEmpty { g.progress.append("Evidence: \(ev)") }
                if let u = g.unverified, g.outcome != "blocked" { g.progress.append(u) }
                if let summary = input["summary"] as? String { g.progress.append(summary) }
            }
            goal = g; writeGoalFile()
            addStep(icon: name == "complete_goal" ? "flag.checkered" : "target", title: (name == "complete_goal" ? "Goal \(g.outcome ?? "")" : "Progress") + " · " + text.prefix(70), state: .ok)
            result["content"] = "Recorded."
            return result
        }

        // Our own notes to the tools start with an underscore; the model doesn't get to write them.
        let given = (use["input"] as? [String: Any] ?? [:]).filter { !Self.ownKeys.contains($0.key) }
        var input = Hand.$current.withValue(hand) { Tools.annotate(name, given) }
        let streamed = name == "act" ? exec.acts[id] : nil
        // The run is handed over by id: tool inputs must stay plain JSON (they're logged, audited and serialized).
        if let r = streamed?.run { Act.streamed[id] = r; input["_actRun"] = id; input["_startAt"] = r.done }
        let trust = self.trust
        var dry = streamed?.run?.dry == true
        switch Hand.$current.withValue(hand, operation: { Policy.check(tool: name, input: input, trust: trust) }) {
        case .deny(let why):
            Act.streamed[id] = nil
            addStep(icon: "hand.raised.fill", title: why, state: .blocked)
            audit("blocked", title: why, tool: name, input: Step.pretty(use["input"], cap: 4000), ok: false)
            if toolset != nil { exec.computerBatchFailed = true }
            return fail(why)
        case .ask(let what):
            let pv = await ActionPreview.make(name, input)
            if Task.isCancelled { Act.streamed[id] = nil; return fail("Stopped.") }
            let ok = await askApproval(Approval(title: what, detail: Self.describe(name, input), preview: pv.text, image: pv.image))
            audit("approval", title: (ok ? "Approved: " : "Declined: ") + what, tool: name,
                  input: Step.pretty(use["input"], cap: 4000), output: pv.text.isEmpty ? nil : pv.text, ok: ok)
            if Task.isCancelled { Act.streamed[id] = nil; return fail("Stopped.") }
            if !ok {
                Act.streamed[id] = nil
                addStep(icon: "xmark.circle.fill", title: "Declined: \(what)", state: .blocked)
                if toolset != nil { exec.computerBatchFailed = true }
                if corrected { return fail("Not done: when asked about this action, the user said something else instead (see their message). Do what they say now. If this action is still needed afterwards, ask again.") }
                return fail("The user declined this action. Do not retry it; continue another way or stop and explain.")
            }
            input["_approved"] = true
            setPhase(.acting)
        case .dryRun(let what) where name != "act":
            await Hand.$current.withValue(hand) { await DryRun.point(name, input) }
            if Task.isCancelled { return fail("Stopped.") }
            addStep(icon: Self.icon(name), title: "Would have \(what)", state: .ok)
            audit("dry run", title: "Would have \(what)", tool: name, input: Step.pretty(use["input"], cap: 4000), ok: true)
            result["content"] = DryRun.result(what)
            return result
        // An act call goes through its steps, showing each target, without carrying them out.
        case .dryRun: dry = true
        case .allow: break
        }
        if dry { input["_dryRun"] = true }

        // Loop guard: a call that keeps returning the same thing is not making progress.
        let callKey = name + "|" + Self.canonical(use["input"] ?? [:])
        if !Self.inputActions.contains(name), let r = repeats[callKey], r.count >= 6 {
            addStep(icon: "arrow.triangle.2.circlepath", title: "Stopped a repeating \(name) call", state: .blocked)
            return fail("Not run again: this exact call returned the same result \(r.count) times. Change your approach (different input, another tool, or ask the user) — do not repeat it.")
        }

        let acts = name == "act" ? StillGuard.counts((input["steps"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }) : Self.inputActions.contains(name) && name != "wait"
        if still.stuck, acts, !dry, streamed?.run == nil {
            addStep(icon: "arrow.triangle.2.circlepath", title: "Stopped: nothing on screen was changing", state: .blocked)
            if toolset != nil { exec.computerBatchFailed = true }
            return fail(still.refuse())
        }
        // Sent just before a restart cut the run off: the first time it comes up again it is held back.
        if !dry, let s = Hand.$current.withValue(hand, operation: { SendOnce.repeated(key: callKey) }) {
            addStep(icon: "arrow.triangle.2.circlepath", title: "Held back: this already went out", state: .blocked)
            return fail("Not run: this same call went out just before the restart (you \(s.what)). Check whether it went through. If it didn't, give the call again.")
        }

        if phase != .acting { setPhase(.acting) }
        let stepIndex = streamed?.stepIndex ?? addStep(icon: Self.icon(name), title: Self.pendingTitle(name, input, working: helpersAtWork), state: .running)
        if steps.indices.contains(stepIndex) {
            steps[stepIndex].kind = .tool; steps[stepIndex].tool = name
            steps[stepIndex].input = Step.pretty(use["input"], cap: 4000)
        }
        // Screen-driving tools act on the user's app: bring it back in front of SquadDive once, right before the first.
        let drives = !dry && Self.drivesScreen(name, input)
        if !isSubtask, !userAppForward, drives {
            userAppForward = true
            if WorldState.shared.reactivateUserApp() { try? await Task.sleep(nanoseconds: 150_000_000) }
            if Task.isCancelled { return fail("Stopped.") }
        }
        // You outrank the agent: while you're using the mouse or keyboard, screen actions wait for you to let go.
        // Working at the same time as you, an agent has its own way in: inside an app, by name.
        let alongside = drives && Front.$asked.withValue(askedAt) { Front.isTheirs }
        if alongside {
            updateStep(stepIndex, title: "You have control — continuing when you pause", state: .running, ms: 0)
            guard await Takeover.shared.letGo() else {
                if Task.isCancelled { return fail("Stopped.") }
                updateStep(stepIndex, title: "Left the mouse and keyboard to you", state: .ok, ms: 0)
                return fail("Not done: the user is working with the mouse and keyboard themselves, in another app. Do this inside the app it is about instead, by naming it: `act` with `app`, `ax_act`, `menu`, or a script without keystrokes. That runs alongside them.")
            }
            updateStep(stepIndex, title: Self.pendingTitle(name, input, working: helpersAtWork), state: .running, ms: 0)
        } else if !isSubtask, drives, Takeover.shared.userActive {
            updateStep(stepIndex, title: "You have control — continuing when you pause", state: .running, ms: 0)
            _ = await Takeover.shared.yield()
            if Task.isCancelled { return fail("Stopped.") }
            updateStep(stepIndex, title: Self.pendingTitle(name, input, working: helpersAtWork), state: .running, ms: 0)
        }
        let t0 = Date()
        exec.started.insert(id)
        // Only what the ask-first mode would ask about: things that go out or can't be taken back.
        let sending: Sent? = Hand.$current.withValue(hand) {
            guard name != "act", !dry, case .ask = Policy.check(tool: name, input: input, trust: .askFirst) else { return nil }
            return SendOnce.begin(tool: name, key: callKey, what: DryRun.wouldHave(name, input))
        }
        if drives { Takeover.shared.agentInput(name == "run_applescript", begin: true) }
        defer { if drives { Takeover.shared.agentInput(name == "run_applescript", begin: false) } }
        // Note every file this call writes, so it shows up in Files and in this chat's file list later.
        let cwdBefore = tools.cwd
        let watch = name == "bash" || name == "coding_agent" ? FileWatch() : nil
        let gid = undoGroupID
        let opsBefore = UndoJournal.shared.group(gid)?.ops.count ?? 0
        if let gid { working.append(gid) }
        runLog.info("tool start \(name, privacy: .public)")
        defer { runLog.info("tool end \(name, privacy: .public) \(Int(Date().timeIntervalSince(t0) * 1000))ms") }
        var out = name == "coding_agent"
            ? await Tools.runWorker(input, ctx: tools) { [weak self] line in self?.updateStep(stepIndex, title: String(line.prefix(90)), state: .running, ms: 0) }
            : await Front.$asked.withValue(askedAt) { await Hand.$current.withValue(hand) { await Tools.run(name, input, ctx: tools) } }
        if let gid, let i = working.firstIndex(of: gid) { working.remove(at: i) }
        // Stopped while it ran: the run is over, and the next one may have begun. What was done is still on record.
        if Task.isCancelled { afterStop(gid, name, use, out, since: t0, opsBefore: opsBefore, watched: watch?.stop() ?? []); return fail("Stopped.") }
        if out.isError, let sending { SendOnce.undo(sending) }
        if name != "act", !Self.screenTools.contains(name), !DryRun.readsOnly(name, input) { Hand.$current.withValue(hand) { KeyboardGuard.loosen() } }
        if !out.isError, Tools.computerToolsetMembers.contains(name), !["screenshot", "zoom", "cursor_position", "wait"].contains(name) {
            HandsStats.shared.record(background: false)
        }
        if !out.isError, name == "menu" { HandsStats.shared.record(background: !((out.content as? String) ?? "").contains("forward for a moment")) }
        let newOps = Array((UndoJournal.shared.group(gid)?.ops ?? []).dropFirst(opsBefore))
        let roots = [cwdBefore, tools.cwd] + [input["cwd"], input["dir"], input["directory"]].compactMap { ($0 as? String).map { ($0 as NSString).expandingTildeInPath } }
        FileHistory.shared.collect(session: self, outcome: out, input: input, since: t0, ops: newOps, watched: watch?.stop() ?? [], roots: roots)
        updateStep(stepIndex, title: out.summary, state: out.isError ? .failed : .ok, ms: Int(Date().timeIntervalSince(t0) * 1000))
        if steps.indices.contains(stepIndex) { steps[stepIndex].output = Step.pretty(out.content, cap: 6000) }
        audit("tool", title: out.summary, tool: name, input: steps.indices.contains(stepIndex) ? steps[stepIndex].input : nil,
              output: steps.indices.contains(stepIndex) ? steps[stepIndex].output : nil, ok: !out.isError, ms: Int(Date().timeIntervalSince(t0) * 1000))
        if !Vault.shared.entries.isEmpty, name != "vault" {
            if let text = out.content as? String { out.content = Vault.shared.redact(text) }
            else if let blocks = out.content as? [[String: Any]] {
                out.content = blocks.map { b -> [String: Any] in
                    guard let t = b["text"] as? String else { return b }
                    var b = b; b["text"] = Vault.shared.redact(t); return b
                }
            }
        }
        if let text = out.content as? String {
            out.content = Self.capped(text, id: id)
        }
        // Input actions (a key, a click, a scroll) answer "OK" every time while the screen changes underneath, so a
        // run of identical ones is progress — a game, a long list — not a loop.
        if let text = out.content as? String, !Self.inputActions.contains(name) {
            let h = text.hashValue
            let n = repeats[callKey].map { $0.result == h ? $0.count + 1 : 1 } ?? 1
            repeats[callKey] = (h, n)
            // Waiting again for the next helper is how several of them are waited for.
            if n >= 3, !(name == "wait_for" || name == "subagents" && input["action"] as? String == "wait") { out.content = (out.content as? String ?? "") + "\n\n[SquadDive note: this identical call has now returned the same result \(n) times. Try a different approach instead of repeating it.]" }
        }
        if !dry, let note = still.note(name, changed: out.changed) {
            if let blocks = out.content as? [[String: Any]] { out.content = blocks + [["type": "text", "text": note]] }
            else { out.content = (out.content as? String ?? "") + "\n\n" + note }
        }
        result["content"] = out.content
        if out.isError { result["is_error"] = true; if toolset != nil { exec.computerBatchFailed = true } }
        // Dead ends (permission, sign-in) become a one-click fix under the reply instead of "not connected".
        if out.isError || (out.content as? String)?.localizedCaseInsensitiveContains("not authorized") == true,
           let o = Offers.fromError(tool: name, text: (out.content as? String) ?? "\(out.content)") {
            addOffer(o)
            let note = "[SquadDive: the user now sees a “\(o.actions.first?.label ?? "")” button for this. Tell them briefly; don't just report failure. SquadDive resumes the task when they've fixed it.]"
            if let blocks = result["content"] as? [[String: Any]] { result["content"] = blocks + [["type": "text", "text": note]] }
            else { result["content"] = ((result["content"] as? String) ?? "") + "\n\n" + note }
        }
        return result
    }

    /// The runs that have a tool at work, by their undo group. One that was stopped can still be ending its tool.
    private var working: [String] = []

    /// A tool that was cut short may have changed something all the same: that shows up in Files, in Activity and in Undo.
    private func afterStop(_ gid: String?, _ name: String, _ use: [String: Any], _ out: Tools.Outcome, since t0: Date, opsBefore: Int,
                           watched: [(path: String, created: Bool)]) {
        let input = use["input"] as? [String: Any] ?? [:], ops = Array((UndoJournal.shared.group(gid)?.ops ?? []).dropFirst(opsBefore))
        FileHistory.shared.collect(session: self, outcome: out, input: input, since: t0, ops: ops, watched: watched, roots: [tools.cwd])
        guard let gid else { return }
        Audit.shared.log(.init(run: gid, agent: agent.name, agentID: agent.id, kind: "tool", title: "Stopped: " + String(out.summary.prefix(280)), tool: name,
                               input: Step.pretty(input, cap: 4000), output: Step.pretty(out.content, cap: 6000), ok: false, ms: Int(Date().timeIntervalSince(t0) * 1000), origin: origin.isEmpty ? nil : origin))
        guard !working.contains(gid) else { return }
        let undoable = UndoJournal.shared.finish(gid)
        guard undoGroupID == gid, !isBusy, undoable, !canUndo else { return }
        canUndo = true
        if let i = transcript.lastIndex(where: { $0.role == .assistant }) { transcript[i].undoGroup = gid; saveConversation() }
    }

    /// What the user is told about a goal that closes without the check behind it. It never traps the agent, but it isn't hidden.
    static func unverified(_ v: Verdict) -> String? {
        switch v {
        case .done: return nil
        case .missing(let what): return "Not verified: an independent check still found this missing: \(what)"
        case .unchecked(let why): return "Not verified: \(why)"
        }
    }

    /// The check's answer, read. One that can't be read says nothing either way.
    static func verdict(_ text: String) -> Verdict {
        guard let out = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], let v = out["verdict"] as? String, ["done", "continue"].contains(v) else {
            return .unchecked("the check's answer couldn't be read.")
        }
        if v == "done" { return .done }
        let missing = (out["missing"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .missing(missing.isEmpty ? "the success criteria are not yet shown to be met" : missing)
    }

    /// Asks a cheap model whether the goal is truly achieved.
    private func judgeGoal(_ g: Goal, summary: String, evidence: String) async -> Verdict {
        guard Settings.shared.hasAnyKey else { return .unchecked("there is no model to check it with.") }
        let judge = Settings.shared.resolve("cheap")
        let log = steps.suffix(40).map { "- [\($0.state)] \($0.title)" }.joined(separator: "\n")
        let prompt = """
        You verify whether an autonomous agent really finished a goal. Judge strictly from the record below.
        Rules: "done" requires the deliverable to actually exist and the success criteria to be met with evidence. \
        A plan, a partial batch, or a claim without evidence is "continue". If the goal names a number of items, fewer is \
        "continue". A single failed step with no retry is "continue". Do not demand things outside the goal.

        <goal>\(g.objective)</goal>
        <progress_notes>
        \(g.progress.suffix(20).joined(separator: "\n"))
        </progress_notes>
        <work_log>
        \(log)
        </work_log>
        <final_claim>\(summary)\nEvidence: \(evidence)</final_claim>
        """
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["verdict", "missing"],
                                     "properties": ["verdict": ["type": "string", "enum": ["done", "continue"]],
                                                    "missing": ["type": "string", "description": "What is still missing (empty if done)"]]]
        let body: [String: Any] = [
            "model": judge, "max_tokens": 2000,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": prompt]],
        ]
        guard let resp = try? await AnthropicClient().stream(body, onEvent: { _ in }) else { return .unchecked("the check couldn't be made.") }
        tallyCost(resp, model: judge, kind: "goal-judge")
        let text = (resp["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        return Self.verdict(text)
    }

    /// Stable text form of a tool input (sorted keys) for repeat detection.
    static func canonical(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return "\(v)" }
        return String(decoding: d, as: UTF8.self)
    }

    /// Keeps huge tool outputs out of the context: the full text goes to ~/.squaddive/tool-output, the model gets
    /// the head and tail plus the path (it can read more with bash if needed).
    static func capped(_ text: String, id: String, limit: Int = 40_000) -> String {
        guard text.count > limit else { return text }
        let dir = Brand.dataDir.appendingPathComponent("tool-output", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(id.isEmpty ? UUID().uuidString : id).txt")
        try? text.write(to: file, atomically: true, encoding: .utf8)
        return String(text.prefix(limit * 2 / 3)) + "\n\n…[\(text.count - limit) characters omitted — full output: \(file.path)]…\n\n" + String(text.suffix(limit / 4))
    }

    func askApproval(_ a: Approval) async -> Bool {
        if corrected || Task.isCancelled { return false }
        return await withCheckedContinuation { c in
            approvalContinuation = c
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { approval = a }
            setPhase(.awaitingApproval)
            NSSound(named: "Tink")?.play()
            if BackgroundMode.shared.isOn {
                Tools.notify(title: "\(agent.name) needs your OK", body: "Open \(Brand.appName) to approve or decline (background mode is on).", speak: false, from: agent)
            }
        }
    }

    private var helpersAtWork: [String] { SubagentHub.shared.children(of: self).filter { $0.status == "running" }.map(\.name) }

    @discardableResult
    private func addStep(icon: String, title: String, state: Step.State) -> Int {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { steps.append(Step(icon: icon, title: title, state: state)) }
        CrewLink.shared.step(self, title)
        if steps.count > 200 { steps.removeFirst(steps.count - 200) }
        return steps.count - 1
    }

    private func updateStep(_ i: Int, title: String, state: Step.State, ms: Int) {
        guard steps.indices.contains(i) else { return }
        withAnimation(.easeOut(duration: 0.2)) { steps[i].title = title; steps[i].state = state; steps[i].ms = ms }
    }

    private func tallyCost(_ resp: [String: Any], model: String, kind: String = "chat") {
        costUSD += Spend.shared.record(resp, model: model, agentID: agent.parentID ?? agent.id, kind: kind)
    }

    private func trace(_ what: String, _ usage: [String: Any]?) {
        guard ProcessInfo.processInfo.environment["SQUADDIVE_TRACE"] == "1" else { return }
        let u = usage ?? [:]
        print("        · [\(agent.name)] \(what)  in=\(u["input_tokens"] as? Int ?? 0) cache_read=\(u["cache_read_input_tokens"] as? Int ?? 0) out=\(u["output_tokens"] as? Int ?? 0)")
        fflush(stdout)
    }

    // MARK: Goal mode

    static let goalTools: [[String: Any]] = [
        Tools.tool("update_goal", "Record your success criteria, plan, or a progress checkpoint for the current goal. Call at the start and after each milestone.",
                   ["progress": ["type": "string"]], required: ["progress"]),
        Tools.tool("complete_goal", "Finish goal mode. status=done only after you have verified the success criteria (give concrete evidence); status=blocked if only the user can unblock it (say exactly what is needed).",
                   ["status": ["type": "string", "enum": ["done", "blocked"]], "summary": ["type": "string"], "evidence": ["type": "string"]],
                   required: ["status", "summary"]),
    ]

    private static func goalFile(for objective: String) -> URL {
        let dir = Brand.dataDir.appendingPathComponent("goals", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let slug = objective.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.split(separator: " ").prefix(6).joined(separator: "-")
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(16).replacingOccurrences(of: ":", with: "")
        return dir.appendingPathComponent("\(stamp)-\(slug.isEmpty ? "goal" : slug).md")
    }

    private func writeGoalFile() {
        guard let g = goal, let f = g.file else { return }
        var md = "# Goal\n\n\(g.objective)\n\nAgent: \(agent.name) · started \(g.started) · status: \(g.outcome ?? "in progress")\n\n## Log\n"
        for p in g.progress { md += "- \(p.replacingOccurrences(of: "\n", with: " "))\n" }
        md += "\n## Steps\n" + steps.map { "- \($0.title)" }.joined(separator: "\n") + "\n"
        try? md.write(to: f, atomically: true, encoding: .utf8)
    }

    // MARK: Presentation helpers

    static func icon(_ tool: String) -> String {
        if tool.hasPrefix("mcp__") { return "puzzlepiece.extension" }
        switch tool {
        case "bash", "start_job", "job_output", "stop_job": return "terminal"
        case "str_replace_based_edit_tool": return "doc.text"
        case "run_applescript": return "applescript"
        case "ax_snapshot": return "eye"
        case "ax_act": return "hand.tap"
        case "personality": return "theatermasks"
        case "menu": return "menubar.rectangle"
        case "open": return "arrow.up.forward.app"
        case "clipboard": return "doc.on.clipboard"
        case "remember", "recall", "kg_upsert", "kg_search", "dream": return "brain"
        case "undo_last_action": return "arrow.uturn.backward"
        case "show_in_canvas", "create_artifact": return "rectangle.on.rectangle"
        case "show_ui": return "macwindow"
        case "files": return "folder"
        case "browser_tabs", "browser_navigate", "browser_read", "browser_act", "browser_js": return "globe"
        case "load_skill": return "book.closed"
        case "delegate", "spawn_subagents", "squad": return "person.2.wave.2"
        case "schedule_loop", "list_loops", "cancel_loop", "create_task", "list_tasks", "update_task", "run_task", "delete_task", "show_task_board": return "rectangle.3.group"
        case "save_workflow": return "square.stack.3d.up"
        case "screenshot", "zoom": return "viewfinder"
        case "screen_capture": return "camera.viewfinder"
        case "search_personal": return "magnifyingglass.circle"
        case "proactive": return "bell.badge"
        case "learn_by_watching": return "eye"
        case "type": return "keyboard"
        case "key", "hold_key", "press_keys": return "command"
        case "act": return "cursorarrow.rays"
        case "point_at": return "hand.point.up.left"
        case "scroll": return "scroll"
        default: return "cursorarrow.click.2"
        }
    }

    /// `working`: the names of this session's helpers still at work.
    static func pendingTitle(_ tool: String, _ input: [String: Any], working: [String] = []) -> String {
        switch tool {
        case "bash": return "$ " + String((input["command"] as? String ?? "").replacingOccurrences(of: "\n", with: " ; ").prefix(70))
        case "run_applescript": return "Scripting " + String((input["script"] as? String ?? "").split(separator: "\n").first?.prefix(50) ?? "")
        case "ax_snapshot": return "Reading \(input["app"] as? String ?? "window")…"
        case "menu": return "Menu › " + (input["path"] as? [String] ?? []).joined(separator: " › ")
        case "open": return "Opening \(input["target"] as? String ?? "")"
        case "delegate": return "\(input["agent"] as? String ?? "Agent") is working on it…"
        case "spawn_subagents": return "\((input["tasks"] as? [Any])?.count ?? 0) sub-agents working in parallel…"
        case "str_replace_based_edit_tool": return "\((input["command"] as? String ?? "edit").capitalized) \(((input["path"] as? String) ?? "") as NSString).lastPathComponent)"
        case "screenshot": return "Looking at the screen…"
        case "act": return "Working in \((input["app"] as? String).flatMap { $0 == "screen" ? nil : $0 } ?? "the screen")…"
        case "point_at": return "Pointing at \((input["target"] as? String).map { "“\($0.prefix(50))”" } ?? "it")…"
        case "see_window": return "Looking at \(input["app"] as? String ?? "a window")…"
        case "browser_navigate": return "Opening \(Browser.site(input["url"] as? String ?? ""))…"
        case "browser_read": return "Reading the page…"
        case "browser_screenshot": return "Looking at the page…"
        case "browser_act": return "Working on the page…"
        case "crew": return input["action"] as? String == "status" ? "Checking on the others…" : (input["wait"] as? Bool == true ? "Asking " : "Telling ") + "\(input["agent"] as? String ?? "a teammate")…"
        case "wait_for", "subagents": return waitingTitle(tool, input, for: working) ?? tool.replacingOccurrences(of: "_", with: " ").capitalized
        default: return tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Exact payload shown on approval cards, so an injected prompt can't disguise what will actually run.
    static func describe(_ tool: String, _ input: [String: Any]) -> String {
        switch tool {
        case "bash": return input["command"] as? String ?? ""
        case "run_applescript": return input["script"] as? String ?? ""
        case "browser_js": return input["code"] as? String ?? ""
        case "browser_act": return "\(input["action"] as? String ?? "") \(input["_label"] as? String ?? "")\(input["value"].map { " = \($0)" } ?? "")"
        case "ax_act", "left_click", "double_click", "triple_click", "right_click", "middle_click":
            return "Target: \(input["_label"] as? String ?? "?")"
        case "menu": return (input["path"] as? [String] ?? []).joined(separator: " › ")
        case "key": return input["text"] as? String ?? ""
        case "str_replace_based_edit_tool": return "\(input["command"] as? String ?? "") \(input["path"] as? String ?? "")"
        default:
            let clean = input.filter { !$0.key.hasPrefix("_") }
            let data = (try? JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Who or what a wait is for, in words.
    static func waitingTitle(_ tool: String, _ input: [String: Any], for working: [String]) -> String? {
        let kind = input["kind"] as? String ?? "", action = input["action"] as? String ?? ""
        if tool == "subagents" ? action == "wait" : kind == "subagents" {
            var seen = Set<String>()
            let names = working.filter { seen.insert($0).inserted }
            return names.isEmpty ? "Waiting for helpers…" : names.count > 3 ? "Waiting for \(names.count) agents…" : "Waiting for \(ListFormatter.localizedString(byJoining: names))…"
        }
        guard tool == "wait_for", !["", "list", "cancel"].contains(kind) else { return nil }
        return kind == "time" ? "Waiting a moment…" : "Waiting for \(kind == "url" ? "a page" : "a \(kind)")…"
    }
}
