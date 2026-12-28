import AVFoundation
import AppKit
import Combine
import os

/// Live mode: switch it on once and SquadDive keeps listening and acting until you switch it off. Every pause in your
/// speech hands what you said to the chief agent at once; while it works, whatever you say next steers the run in
/// progress instead of waiting for it to finish. Talking over its spoken reply cuts it off. Your own mouse or
/// keyboard takes control back at any moment, and Esc twice stops everything.
@MainActor
final class LiveMode: ObservableObject {
    static let shared = LiveMode()
    static let log = Logger(subsystem: "com.agentos.shell", category: "live")

    enum State: Equatable { case off, loading, listening, failed(String) }

    /// How the agent trades depth for speed while live.
    enum Speed: String, CaseIterable, Identifiable {
        case smart, fast, fastest
        var id: String { rawValue }
        var label: String { switch self { case .smart: "Smart"; case .fast: "Fast"; case .fastest: "Fastest" } }
        var detail: String {
            switch self {
            case .smart: "Your chosen model, light reasoning"
            case .fast: "Mid-size model, light reasoning"
            case .fastest: "Smallest model — quickest clicks"
            }
        }
    }

    struct Timing: Codable {
        var at = Date()
        var text = ""
        /// Last word → end of turn detected.
        var endMs = 0
        /// End of turn → accurate text ready.
        var textMs = 0
        /// Last word → the agent's first action (or first reply words).
        var actMs: Int?
        var steer = false
        /// Ran as an instant command, with no model call.
        var instant: Bool? = nil
        /// Handed to this crew member instead of the chief.
        var agent: String? = nil
    }

    @Published private(set) var state: State = .off
    @Published private(set) var caption = ""
    @Published private(set) var lastHeard = ""
    private var lastSpeechEnd = Date.distantPast
    /// The mic level lives in its own object so only the meter redraws on every audio buffer, not the whole HUD.
    final class Meter: ObservableObject {
        @Published fileprivate(set) var level: Double = 0
        @Published fileprivate(set) var levels: [Double] = Array(repeating: 0, count: 28)
    }
    let meter = Meter()
    @Published private(set) var lastTiming: Timing?
    /// The user moved the mouse or typed while the agent was driving the screen.
    @Published var userHasControl = false
    /// Why nothing is being heard, while Live mode is on.
    @Published private(set) var problem: String?

    var isOn: Bool { state != .off }
    /// It has the microphone, or is about to.
    var isListening: Bool { state == .loading || state == .listening }

    var speed: Speed {
        get { Speed(rawValue: UserDefaults.standard.string(forKey: "live.speed") ?? "") ?? .fast }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "live.speed"); objectWillChange.send(); applyProfile() }
    }

    private let listener = LiveListener()
    /// The wake word listens again once Live mode is over.
    var wakeAfter = false
    /// The last turn on its way through `heard`.
    private var checking: Task<Void, Never>?
    private var stall: Timer?
    private var health: Timer?
    private var reopened = Date.distantPast
    private var bag = Set<AnyCancellable>()
    private var spokenAt = ScreenMoment.Taking()
    /// The pause the screen was last read at, so it's ready when the turn ends.
    private var readAt = Date.distantPast
    /// The start of a request cut at a breath ("Maya and Atlas," …), waiting for the rest.
    private var held: (text: String, turn: LiveListener.Turn, give: DispatchWorkItem)?
    /// First actions being waited for, by agent.
    private var watching: [String: AnyCancellable] = [:]
    private var pending: Timing?
    private var pendingSpeechEnd: Date?

    private init() {
        listener.onPartial = { [weak self] t in self?.partial(t) }
        listener.onTurn = { [weak self] t in self?.heard(t) }
        listener.onLevel = { [weak self] l in self?.push(level: l) }
    }

    // MARK: On / off

    func toggle() { isOn ? stop() : start() }

    func start() {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        let feedFile = ProcessInfo.processInfo.environment["SQUADDIVE_LIVE_FEED"].flatMap { $0.isEmpty ? nil : $0 }
        guard VoiceEngine.hasUsableInput() || feedFile != nil else { fail("No microphone found — connect or select one in System Settings › Sound › Input."); return }
        // A fed-in recording never opens the microphone, so it needs no microphone permission.
        switch feedFile != nil ? .granted : AVCaptureDeviceAuth.status {
        case .denied: fail("Allow the Microphone for SquadDive in System Settings › Privacy & Security › Microphone."); return
        case .undetermined:
            AVCaptureDeviceAuth.request { ok in Task { @MainActor in ok ? self.start() : self.fail("Microphone access was declined.") } }
            return
        case .granted: break
        }
        // Live mode owns the microphone: the wake listener and push-to-talk step aside.
        wakeAfter = WakeWord.shared.state != .off
        state = .loading
        caption = ""
        if VoiceID.shared.isLimited { Task { _ = await VoiceID.shared.load() } }
        WakeWord.shared.stop()
        if VoiceEngine.shared.isActive { VoiceEngine.shared.stop(submit: false) }
        applyProfile()
        watchSession()
        Task {
            do {
                try await listener.loadModels()
                guard state == .loading else { return }
                try listener.start(withoutMicrophone: feedFile != nil)
                state = .listening
                Screen.maxLongEdge = Self.liveLongEdge
                startStallWatch()
                if feedFile == nil { startMicrophoneWatch() }
                if let f = feedFile {
                    let l = listener
                    Task.detached { try? await Task.sleep(nanoseconds: 1_000_000_000); await l.inject(URL(fileURLWithPath: f)) }
                }
                Self.log.info("live: on (\(self.speed.rawValue, privacy: .public))")
            } catch {
                // Undo applyProfile()/watchSession(), or the chief keeps Live's fast model and short replies.
                bag.removeAll()
                Crew.shared.session(for: Crew.shared.chief).liveProfile = nil
                fail(error.localizedDescription)
                restoreWake()
            }
        }
    }

    /// Probes only: another recording through the microphone's path.
    func feed(_ file: URL) async { await listener.inject(file) }

    func stop() {
        guard isOn else { return }
        stall?.invalidate(); stall = nil
        health?.invalidate(); health = nil; problem = nil
        listener.stop()
        Screen.maxLongEdge = Screen.fullLongEdge
        bag.removeAll(); watching = [:]
        held?.give.cancel(); held = nil
        Crew.shared.session(for: Crew.shared.chief).liveProfile = nil
        state = .off
        caption = ""; meter.level = 0; meter.levels = Array(repeating: 0, count: meter.levels.count)
        userHasControl = false
        restoreWake()
        Self.log.info("live: off")
    }

    /// Esc twice: stop the agent and leave Live mode.
    func stopEverything() {
        Speaker.shared.stop()
        Crew.shared.stopEverything()
        stop()
    }

    private func restoreWake() {
        if wakeAfter, WakeWord.shared.enabled { WakeWord.shared.start() }
        wakeAfter = false
    }

    private func fail(_ m: String) {
        state = .failed(m)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if case .failed = self?.state { self?.state = .off }
        }
    }

    // MARK: Speed profile

    /// The model and effort the chief uses while live.
    func applyProfile() {
        let s = Crew.shared.session(for: Crew.shared.chief)
        guard isOn || state == .loading else { s.liveProfile = nil; return }
        let main = s.modelOverride ?? Crew.shared.chief.model ?? Settings.shared.model
        let p = Settings.provider(of: main), openAI = p == .openai
        // Other providers: the balanced and cheap picks of the same one. A local server keeps its one model.
        func other(_ tier: Int) -> String { ModelCatalog.shared.pick(tier, p, preferred: main) }
        let model: String
        switch speed {
        case .smart: model = main
        case .fast: model = p.isOther ? other(1) : openAI ? "gpt-6.1-terra" : "claude-sonnet-5-6"
        case .fastest: model = p.isOther ? other(2) : openAI ? "gpt-6-luna" : "claude-haiku-5-5"
        }
        // Use the fast model only when there's a key for it; otherwise stay on the main one.
        let usable = Settings.shared.key(forModel: model) != nil ? model : main
        s.liveProfile = (usable, "low")
    }

    // MARK: Hearing

    private func push(level l: Double) {
        guard state == .listening else { return }
        let v = meter.level * 0.5 + l * 0.5
        // Skip imperceptible changes so silence doesn't redraw anything.
        guard abs(v - meter.level) > 0.004 || v > 0.01 else { return }
        meter.level = v
        meter.levels.removeFirst(); meter.levels.append(v)
    }

    private func partial(_ t: String) {
        guard state == .listening else { return }
        caption = t
        spokenAt.hear(t)
        guard !t.isEmpty else { return }
        held?.give.cancel()
        // You started speaking: open the connection to the model now, while you finish the sentence.
        Crew.shared.session(for: Crew.shared.chief).warmConnection()
        // Barge-in: you started talking over SquadDive's spoken reply (and it isn't SquadDive hearing itself).
        // When only known voices count, whose it is has to be known first (`heard`).
        if Speaker.shared.speaking, !VoiceID.shared.isLimited, t.split(separator: " ").count >= 2, !VoiceConversation.isEcho(t, of: Speaker.shared.recentlySpoken) {
            Speaker.shared.stop()
        }
    }

    /// Ends a turn as soon as the words stop and the room goes quiet, without waiting for the speech model's own
    /// end-of-turn signal. A pause mid-sentence can split a request; the rest then arrives as a steer. The 1.4 s rule
    /// covers a noisy room that never goes quiet.
    private func startStallWatch() {
        stall?.invalidate()
        stall = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .listening else { return }
                let p = self.listener.partial
                guard !p.text.isEmpty else { return }
                let still = Date().timeIntervalSince(p.changed)
                // A short stop in the words may be the end of the turn: have the screen read by then.
                if still > 0.15, self.readAt != p.changed {
                    self.readAt = p.changed
                    Task { _ = await WorldState.shared.reading() }
                }
                if still > 1.4 || (still > Self.wordsSettled && self.listener.quietFor > Self.quietEnd) { self.listener.forceEnd() }
            }
        }
    }

    /// Says so when the microphone delivers nothing or went away, and keeps trying until it's back.
    private func startMicrophoneWatch() {
        health?.invalidate()
        reopened = Date()
        health = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkMicrophone() }
        }
    }

    private func checkMicrophone() {
        guard state == .listening else { return }
        let r = listener.microphone, open = listener.isRunning
        if open, r == .hearing { if problem != nil { problem = nil }; return }
        var p = open ? MicrophoneWatch.problem(r, device: listener.deviceName) ?? problem : problem
        // No audio at all: the device may be back, or another one in its place.
        if !open || r == .nothing, Date().timeIntervalSince(reopened) > 5 {
            reopened = Date()
            do { try listener.restart() } catch { p = error.localizedDescription }
        }
        if p != problem { problem = p }
    }
    static let wordsSettled: TimeInterval = 0.3
    static let quietEnd: TimeInterval = 0.6
    /// Screenshot long edge while live: about half the image tokens of a full-size shot.
    static let liveLongEdge: CGFloat = 1024

    /// With "only the voices it knows" on, somebody else's words go nowhere. Anyone may say stop.
    private func heard(_ t: LiveListener.Turn) {
        let moment = spokenAt.take(for: t.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard VoiceID.shared.isLimited else { return turn(t, moment: moment) }
        let before = checking
        checking = Task { [weak self] in
            let known = if VoiceConversation.ending(t.text, talking: false) != nil { true } else { await VoiceID.shared.check(t.audio, rate: t.rate) }
            await before?.value   // turns stay in order
            guard let self else { return }
            if known { self.turn(t, moment: moment); return }
            Self.log.info("live: not a voice it knows")
            if self.state == .listening { self.caption = "" }
        }
    }

    private func turn(_ t: LiveListener.Turn, moment: Task<ScreenMoment, Never>) {
        guard state == .listening else { return }
        var text = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let h = held {
            held = nil; h.give.cancel()
            if text.count >= 2 { text = SquadSpeech.joined(h.text, text) } else { return pass(h.text, h.turn, moment: moment) }
        }
        guard text.count >= 2 else { return }
        // SquadDive hearing its own voice through the speakers.
        let speakingNow = Speaker.shared.speaking || Date().timeIntervalSince(Speaker.shared.lastSpoke) < 1.5
        if speakingNow, VoiceConversation.isEcho(text, of: Speaker.shared.recentlySpoken) { return }
        // "Maya and Atlas," and a breath: whom it's for, but not yet what.
        if SquadHands.shared.speech().unfinished(text) {
            let give = DispatchWorkItem { [weak self] in
                guard let self, let h = self.held else { return }
                self.held = nil
                self.pass(h.text, h.turn, moment: moment)
            }
            held = (text, t, give)
            caption = text
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.sameBreath, execute: give)
            return
        }
        pass(text, t, moment: moment)
    }

    /// Hands a whole turn to whoever it is for.
    private func pass(_ text: String, _ t: LiveListener.Turn, moment: Task<ScreenMoment, Never>) {
        guard state == .listening else { return }
        let before = lastHeard, gap = Self.silence(before: text, endedAt: t.speechEnd, since: lastSpeechEnd)
        lastHeard = text; lastSpeechEnd = t.speechEnd
        var timing = Timing(text: text,
                            endMs: max(0, Int(t.endDetected.timeIntervalSince(t.speechEnd) * 1000)),
                            textMs: Int(t.ready.timeIntervalSince(t.endDetected) * 1000))
        // "Maya, stop" is for Maya. Talking over a reply may have silenced it before the turn was over.
        let member = Crew.shared.route(text).0
        let talking = Speaker.shared.speaking || t.speechEnd.timeIntervalSince(Speaker.shared.lastSpoke) < 2
        if let end = VoiceConversation.ending(text, talking: talking, named: !member.isChief) {
            Speaker.shared.stop()
            switch end {
            case .speech: break
            case .work: CommandRouter.working(.one, for: member).forEach { $0.cancel() }
            case .everything: Crew.shared.busySessions.forEach { $0.cancel() }
            }
            record(timing); return
        }
        if Self.isSignOff(text) { record(timing); stop(); return }

        Speaker.shared.stop()
        // The group basket, "drop Maya on this", a part for each of several agents: done at once, with no model call.
        SquadHands.shared.acted = { [weak self] in
            timing.instant = true
            timing.actMs = Int(Date().timeIntervalSince(t.speechEnd) * 1000)
            self?.record(timing)
        }
        if SquadHands.shared.take(text, spoken: true, moment: moment, otherwise: { [weak self] in
            SquadHands.shared.acted = nil
            self?.give(text, t, timing, moment, after: before, gap: gap)
        }) { return }
        SquadHands.shared.acted = nil
        give(text, t, timing, moment, after: before, gap: gap)
    }

    /// To the agent it names, or the lead.
    private func give(_ text: String, _ t: LiveListener.Turn, _ timing: Timing, _ moment: Task<ScreenMoment, Never>, after before: String, gap: TimeInterval) {
        var timing = timing
        let session = Crew.shared.session(for: Crew.shared.chief)
        // Said to a crew member by name: they take it in their own session, with their own memory and model, and work
        // in the background while the chief keeps the screen.
        let (member, rest) = Crew.shared.route(text)
        if !member.isChief {
            let s = Crew.shared.session(for: member)
            timing.agent = member.name
            timing.steer = s.isBusy
            hand(rest, to: member, moment: moment)
            caption = "\(member.name) · \(rest)"
            if timing.steer { record(timing) } else { time(s, timing, since: t.speechEnd) }
            Self.log.info("live: to \(member.name, privacy: .public)")
            return
        }
        // A plain direct command (scroll, a key, switch tab, open an app) runs at once, with no model call.
        if let c = LiveInstant.command(for: text, to: session, spoken: true) {
            let t0 = Date()
            Task { @MainActor in
                if let problem = await LiveInstant.run(c) { session.showNotice(problem) }
                timing.instant = true
                timing.actMs = Int(Date().timeIntervalSince(t.speechEnd) * 1000)
                self.record(timing)
                Self.log.info("live: instant in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
            }
            return
        }
        applyProfile()
        timing.steer = session.isBusy
        if session.isBusy {
            if gap < Self.sameBreath { lastHeard = before + " " + text }
            session.steer(gap < Self.sameBreath ? Self.continued(before, with: text) : text, moment: moment, display: text)
        } else {
            session.run(text, context: Self.context, viaVoice: true, keepThread: true, moment: moment)
        }
        pending = timing
        pendingSpeechEnd = t.speechEnd
        Self.log.info("live: \(timing.steer ? "steer" : "run", privacy: .public) end=\(timing.endMs)ms text=\(timing.textMs)ms")
    }

    /// Starts an agent on something said to it, or adds it to what it is doing.
    func hand(_ text: String, to a: AgentProfile, moment: Task<ScreenMoment, Never>?) {
        let s = Crew.shared.session(for: a)
        if a.isChief { applyProfile() }
        // The lead hears how it went if it is working, so the two can build on each other's results. An idle lead isn't woken
        // for it: its next run is told anyway (SharedTalk).
        else if Crew.shared.session(for: Crew.shared.chief).isBusy { CrewLink.shared.expectReply(from: a.id, to: Crew.shared.session(for: Crew.shared.chief)) }
        if s.isBusy { s.steer(text, moment: moment) }
        else { s.run(text, context: a.isChief ? Self.context : Self.crewContext, viaVoice: true, keepThread: true, moment: moment) }
    }

    /// A line in place of what was heard: what was done with it.
    func show(_ line: String) { caption = line }

    /// A pause shorter than this is a breath inside one request.
    nonisolated static let sameBreath: TimeInterval = 2

    /// How long the user was quiet before saying `text`, from when it ended and about how long it took to say.
    nonisolated static func silence(before text: String, endedAt end: Date, since last: Date) -> TimeInterval {
        end.timeIntervalSince(last) - Double(text.split(separator: " ").count) * 0.35
    }

    /// The end of a request that was cut at a breath, with the words before it: on its own it can mean the opposite
    /// ("…by hand, no" · "scripts").
    nonisolated static func continued(_ before: String, with text: String) -> String {
        let tail = before.split(separator: " ").suffix(12).joined(separator: " ")
        return "…\(tail) \(text)\n\(breath)"
    }
    nonisolated private static let breath = "(They only paused for breath: this is the end of the request they just made, not a new one.)"
    /// Chats kept from before the note was only for the agent still have it in them.
    nonisolated static func withoutNote(_ text: String) -> String {
        text.hasSuffix(breath) ? text.dropLast(breath.count).trimmingCharacters(in: .whitespacesAndNewlines) : text
    }

    /// Phrases that end Live mode.
    nonisolated static func isSignOff(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return ["stop listening", "go offline", "end live mode", "exit live mode", "stop live mode", "that's all", "thats all",
                "that's all for now"].contains(t)
            || (["squaddive", "squad dive"] + LiveInstant.names.withLock { $0 }).contains { t == "bye " + $0 || t == "goodbye " + $0 }
    }

    /// Situational note sent with each live request.
    static let context = """
    Live mode: the user is talking to you continuously while you operate this Mac in real time, and expects to see \
    things happen right away. More of what they say may arrive while you work, as <user_steer> notes — the newest \
    one wins. Start acting immediately and work silently: when they tell you to do something, do it without \
    describing, announcing or confirming it, before, during or after, and once it is finished end your turn with \
    just DONE. Use words only to answer a question they asked, to tell them something they asked to know, or when \
    you need something only they can give; then reply in 1–3 short plain sentences that read well aloud. When the next several actions are \
    predictable, put them all in one act call: its steps run as you write them and it returns the resulting \
    picture, so you never need a separate screenshot after acting. Apps receive input in order even while the \
    screen is still animating, so don't wait or pause between keystrokes or clicks. Look at the screen only when \
    you need to see something you can't otherwise know. Hand a long job that can run on its own to a crew member \
    with delegate: they work inside apps in the background while you stay with the user. When a request has several \
    independent parts, or names who does what, delegate them all in the same turn so everyone starts at once. Crew members the user \
    talks to work alongside you: <crew_now> shows what they are doing, their results reach you as <crew_update>, \
    and the crew tool passes them what they need or asks them something. When the screen changes as you act, work in quick cycles: look, send a \
    short burst of actions that the current state supports, then look again. The user watches you work, so don't \
    stop to report progress: keep going until the task is actually finished, or until they tell you to stop or \
    change course. Only end your turn when there is nothing left to do or you need something only the user can \
    give. The user can take the mouse or keyboard at any time; if they do, your actions wait until they let go.
    """

    /// Situational note for a crew member the user spoke to by name during Live mode.
    static let crewContext = """
    The user said this to you by name while working live with \(Crew.shared.chief.name), who is operating their screen. Work without \
    taking the screen: do anything inside apps with act naming the app, so the user and \(Crew.shared.chief.name) keep the pointer, \
    keyboard and front app. Anything more they say to you arrives as <user_steer> notes. \(Crew.shared.chief.name) and the rest of the \
    crew work at the same time: <crew_now> shows what they are doing, and the crew tool lets you hand them results \
    or ask them for what you need. When you're done, reply in 1–3 short plain sentences that read well aloud.
    """

    // MARK: Timing

    /// Watches the chief's run for its first action after each turn, to measure heard → acting.
    private func watchSession() {
        bag.removeAll()
        let s = Crew.shared.session(for: Crew.shared.chief)
        s.$steps.combineLatest(s.$liveText).receive(on: RunLoop.main).sink { [weak self] steps, live in
            guard let self, var p = self.pending, let end = self.pendingSpeechEnd else { return }
            let acted = steps.contains { $0.icon != "arrow.turn.down.right" } || !live.isEmpty
            guard acted else { return }
            p.actMs = Int(Date().timeIntervalSince(end) * 1000)
            self.pending = nil
            self.record(p)
        }.store(in: &bag)
    }

    /// Records a crew member's turn once it has acted or begun to answer.
    private func time(_ s: AgentSession, _ timing: Timing, since end: Date) {
        watching[s.agent.id] = s.$steps.combineLatest(s.$liveText, s.$phase).receive(on: RunLoop.main).sink { [weak self] steps, live, phase in
            guard let self, !steps.isEmpty || !live.isEmpty || phase == .done || phase == .failed, self.watching[s.agent.id] != nil else { return }
            var p = timing
            if !steps.isEmpty || !live.isEmpty { p.actMs = Int(Date().timeIntervalSince(end) * 1000) }
            self.watching[s.agent.id] = nil
            self.record(p)
        }
    }

    private func record(_ t: Timing) {
        lastTiming = t
        let url = Brand.dataDir.appendingPathComponent("live-latency.jsonl")
        guard let d = try? JSONEncoder().encode(t), var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}

/// Microphone permission.
enum AVCaptureDeviceAuth {
    /// Read once as the app starts: macOS can keep sending silence until a restart after it's allowed.
    static let atLaunch = status
    static var justAllowed: Bool { atLaunch != .granted && status == .granted }
    enum Status { case granted, denied, undetermined }
    static var status: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }
    static func request(_ done: @escaping @Sendable (Bool) -> Void) { AVCaptureDevice.requestAccess(for: .audio, completionHandler: done) }
}
