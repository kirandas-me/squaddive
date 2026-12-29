import AppKit
import SwiftUI

// The first run, and every agent after the first: one question at a time, over the whole screen. It opens by itself while something is
// missing, picks up at the first step that is, and ends with the agent's face flying to its place on the rail.

@MainActor
final class Welcome: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = Welcome()

    enum Step: Int { case name, about, agent, call, brain, access }
    enum Kind { case first, again, another, lesson }

    @Published private(set) var steps: [Step] = [.name, .about, .agent, .call, .brain, .access]
    @Published private(set) var at = 0
    @Published private(set) var kind = Kind.first
    @Published private(set) var shown = false
    @Published private(set) var leaving = false
    /// Finished or closed, and on the way out: nothing that was still to come happens any more.
    private var going = false
    /// What was known about the user when this opened.
    private var before = AboutYou.Details()
    /// Where the face flies to, in the window, from its top left.
    @Published private(set) var goal: CGPoint?
    @Published private(set) var backdrop = Backdrop()

    @Published var you = ""
    @Published var agent = ""
    /// Name, "Hey" name, "Hello" name, or something else.
    @Published var way = 0
    @Published var own = ""
    @Published private(set) var teaching = false
    let teacher = VoiceTeacher()
    let brain = BrainSetup()

    private(set) var window: NSWindow?
    private(set) var made: AgentProfile?
    /// Hides the dock while this is open, and brings it back.
    var dockAside: ((Bool) -> Void)?
    /// Where an agent's face is on the rail, on screen, once its window shows.
    var home: ((String) -> NSPoint?)?
    /// Opens the window at an agent's chat.
    var open: ((AgentProfile) -> Void)?
    /// The agent is in its place and asks what to take care of: the answer can be typed right away.
    var arrived: (() -> Void)?

    var step: Step { steps[min(at, steps.count - 1)] }
    var name: String { agent.trimmingCharacters(in: .whitespacesAndNewlines) }
    var calls: [String] { [name, "Hey \(name)", "Hello \(name)"] }
    var call: String {
        let o = own.trimmingCharacters(in: .whitespacesAndNewlines)
        return way < 3 ? calls[way] : o.contains(where: \.isLetter) ? o : name
    }
    /// Its colour to be.
    var tint: NSColor { NSColor(Color(hex: made?.color ?? Crew.shared.freeColor) ?? DS.accent) }

    // MARK: When

    private static var d: UserDefaults { .standard }
    /// Without a model only plain commands work, so this comes back at every launch until there is one or the user has said no. A missing
    /// permission only brings it up the first time: some people choose to go without.
    static var isDue: Bool { !missing.isEmpty }
    static var missing: [Step] {
        missing(hasAgent: Crew.shared.agents.contains(where: \.isChief), hasName: !Personality.shared.callMe.isEmpty, hasAbout: d.bool(forKey: "welcome.about"), hasModel: Settings.shared.hasAnyKey || d.bool(forKey: "welcome.noModel"),
                allowed: AXIsProcessTrusted(), finished: d.bool(forKey: "setupDone"))
    }
    nonisolated static func missing(hasAgent: Bool, hasName: Bool, hasAbout: Bool, hasModel: Bool, allowed: Bool, finished: Bool) -> [Step] {
        var s: [Step] = []
        if !hasAgent { s = (hasName ? [] : [.name]) + (hasAbout ? [] : [.about]) + [.agent, .call] }
        if !hasModel { s.append(.brain) }
        if !finished, !allowed || !s.isEmpty { s.append(.access) }
        return s
    }

    /// Somebody else than the user is teaching.
    private(set) var guest = false

    /// The same lesson, for an agent that is already here.
    func teach(_ a: AgentProfile, someoneElse: Bool = false) {
        guard window == nil else { return }
        guest = someoneElse
        show(.lesson, for: a)
        guest = someoneElse
    }

    /// The first questions come before anything else. Coming back to them from System Settings or a browser, by the Dock icon say, must
    /// not open the window over them with nobody in it.
    func comesFirst() -> Bool {
        guard kind == .first, !going, let window else { return false }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        return true
    }

    func show(_ kind: Kind = .first, for one: AgentProfile? = nil) {
        guard window == nil else { window?.makeKeyAndOrderFront(nil); return }
        self.kind = kind
        if kind != .lesson { guest = false }
        steps = switch kind {
        case .first: Self.missing.isEmpty ? [.access] : Self.missing
        case .again: [.name, .about, .brain, .access]
        case .another: [.agent, .call]
        case .lesson: guest ? [.name, .call] : [.call]
        }
        reset()
        if let one {
            made = one; agent = one.name; if guest { you = "" }
            way = calls.firstIndex(of: one.spokenCall) ?? 3
            if way == 3 { own = one.spokenCall }
        }
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        present(size: screen?.frame ?? NSRect(x: 0, y: 0, width: 1240, height: 820), on: screen)
        AccessModel.shared.start()
        // So the lesson can follow along: about half a gigabyte, once.
        VoiceEngine.shared.preload()
        dockAside?(true)
        withAnimation(.easeOut(duration: Motion.allowed ? 0.45 : 0.15)) { shown = true }
    }

    private func reset() {
        at = 0; leaving = false; going = false; goal = nil; shown = false; teaching = false; made = nil
        before = AboutYou.shared.details
        you = Personality.shared.callMe; agent = ""; way = 0; own = ""; brain.clear()
        if steps.first != .agent, !steps.contains(.agent) { made = Crew.shared.chief; agent = Crew.shared.chief.name }
    }

    private func present(size: NSRect, on screen: NSScreen?) {
        let w = WelcomeWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.title = kind == .another ? "New agent" : kind == .lesson ? "Teach \(agent)" : "Welcome to \(Brand.appName)"
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.delegate = self
        w.contentView = NSHostingView(rootView: WelcomeView(model: self, teacher: teacher, brain: brain))
        w.setFrame(size, display: true)
        window = w
        MainMenu.shared.activate()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { backdrop = await Backdrop.ofDesktop(screen) }
    }

    // MARK: Steps

    func next() {
        guard !going else { return }
        switch step {
        case .name where guest: break
        case .name: Personality.shared.callMe = you.trimmingCharacters(in: .whitespacesAndNewlines)
        case .about: Self.d.set(true, forKey: "welcome.about")
        case .call: teacher.stop(); teaching = teacher.isDone
        default: break
        }
        if at + 1 < steps.count { withAnimation(Motion.allowed ? Motion.settle : nil) { at += 1 } } else { finish() }
    }

    /// Leaves out what was just filled in, and keeps what was there before.
    func skipAbout() {
        AboutYou.shared.stopLocating()
        AboutYou.shared.set { $0 = before }
        next()
    }

    /// Why the agent can't have this name.
    var nameProblem: String? { name.isEmpty ? nil : Crew.shared.problem(withName: name) }

    /// Why it can't be called this.
    var callProblem: String? {
        let c = WakeWord.words(in: call).map(\.1)
        guard way == 3 || !c.isEmpty else { return nil }
        return Crew.shared.agents.first { a in a.id != made?.id && WakeWord.words(in: a.spokenCall).map(\.1) == c }.map { "\($0.name) already answers to that." }
    }

    func teach() { guard callProblem == nil else { return }; teaching = true; teacher.start(call: call) }

    /// The lesson is over: heard to the end, or left early.
    func taught() {
        guard !going else { return }
        make()
        if let a = made, teacher.isDone {
            if guest { teacher.give(to: a.id, person: you.trimmingCharacters(in: .whitespacesAndNewlines)) } else { teacher.give(to: a.id); Crew.shared.setCall(a.id, call) }
            if !WakeWord.shared.enabled { WakeWord.shared.setEnabled(true) }
        }
        next()
    }

    func onlyType() {
        guard callProblem == nil, !going else { return }
        make()
        if kind == .lesson, !guest, let a = made { Crew.shared.setCall(a.id, call); VoiceID.shared.rephrase(call, for: a.id) }
        // Nobody on this Mac is going to call anyone, so the microphone stays off.
        if kind == .first, !VoiceID.shared.isEnrolled { WakeWord.shared.setEnabled(false) }
        next()
    }

    private func make() {
        guard made == nil else { return }
        made = Crew.shared.add(name, call: call)
    }

    func withoutModel() { Self.d.set(true, forKey: "welcome.noModel"); next() }

    /// Leaves without adding anyone.
    func cancel() {
        guard kind != .first, !going else { return }
        going = true
        teacher.stop()
        withAnimation(.easeOut(duration: 0.25)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { self.close() }
    }

    // MARK: The end

    private func finish() {
        guard !going, let a = made ?? Crew.shared.agents.first(where: \.isChief) else { cancel(); return }
        going = true
        Self.d.set(true, forKey: "setupDone")
        StartAtLogin.shared.settle()
        dockAside?(false)
        // Over the window that opens now, so the face is seen on its way to its place there.
        window?.level = .floating
        open?(a)
        window?.orderFrontRegardless()
        Task {
            // A window that has just been made knows where the face belongs once it has been laid out.
            for _ in 0..<20 where home?(a.id) == nil { try? await Task.sleep(for: .milliseconds(16)) }
            if let w = window, let to = home?(a.id) { goal = CGPoint(x: to.x - w.frame.minX, y: w.frame.maxY - to.y) }
            withAnimation(Motion.allowed ? Motion.home : .easeOut(duration: 0.2)) { leaving = true }
            try? await Task.sleep(for: .seconds(Motion.allowed ? 0.76 : 0.2))
            let first = kind == .first
            close()
            arrived?()
            // What the squad can do, once the first agent is in its place.
            if first { try? await Task.sleep(for: .seconds(0.6)); Showing.shared.offer() }
        }
    }

    private func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        teacher.stop()
        AccessModel.shared.stop()
        window = nil
        shown = false
        dockAside?(false)
        WakeWord.shared.start()   // does nothing when it's off or already listening
    }

    // MARK: Pictures

    /// Shows one moment, at the design's own size, for comparing with it.
    func pose(_ s: Step, size: NSSize, you: String = "", agent: String = "", teaching line: Int? = nil, said: Int = 0) {
        kind = .first; steps = [.name, .about, .agent, .call, .brain, .access]
        if window == nil {
            present(size: NSRect(origin: NSPoint(x: 200, y: 140), size: size), on: nil)
        }
        at = s.rawValue; leaving = false; made = nil; self.you = you; self.agent = agent; way = 0; own = ""; shown = true
        backdrop = Backdrop.make(nil, size)
        teaching = line != nil
        teacher.pose(line: line ?? 0, said: said, call: call)
    }
}

private final class WelcomeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

// MARK: View

struct WelcomeView: View {
    static let space = "welcome"
    @ObservedObject var model: Welcome
    @ObservedObject var teacher: VoiceTeacher
    @ObservedObject var brain: BrainSetup
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var access = AccessModel.shared
    @ObservedObject private var gemma = Gemma.shared
    @ObservedObject private var about = AboutYou.shared
    @State private var age = ""
    @State private var pasting = false
    @State private var asked: Set<String> = []
    @State private var face = CGRect.zero
    @FocusState private var focus: Field?
    private enum Field { case you, age, agent, own, key }

    private let ink2 = Color.white.opacity(0.84), ink3 = Color.white.opacity(0.72)

    var body: some View {
        GeometryReader { g in
            ZStack {
                ZStack {
                    if let i = model.backdrop.sharp { Image(decorative: i, scale: 1).resizable() } else { Color(red: 0.15, green: 0.2, blue: 0.33) }
                    Veil()
                }
                .opacity(model.leaving ? 0 : 1)
                .animation(.easeOut(duration: 0.6), value: model.leaving)

                VStack(spacing: model.step == .about ? 18 : 26) {
                    hero
                    column.id(model.at).transition(.settle)
                        .modifier(Leaves(on: model.leaving))
                    dots.modifier(Leaves(on: model.leaving))
                }
                .padding(.top, 33)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.kind != .first { closeButton.modifier(Leaves(on: model.leaving)) }
            }
            .environment(\.softWall, (model.backdrop.soft, g.size))
        }
        .coordinateSpace(name: Self.space)
        .opacity(model.shown ? 1 : 0)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onExitCommand { model.cancel() }
        .onAppear { aim() }
        .onChange(of: model.at) { _, _ in aim() }
        .onChange(of: brain.note?.good) { _, good in if good == true { moveOn() } }
        .onChange(of: settings.hasAnyKey) { was, has in if has, !was, brain.note == nil { moveOn() } }
        .onChange(of: teacher.line) { _, l in
            guard l == 3, model.teaching else { return }
            Task { try? await Task.sleep(for: .seconds(1.9)); if model.step == .call, model.teaching { model.taught() } }
        }
    }

    /// The model works: a moment to see that, then on.
    private func moveOn() {
        guard model.step == .brain else { return }
        Task { try? await Task.sleep(for: .seconds(1.1)); if model.step == .brain { model.next() } }
    }

    private func aim() {
        DispatchQueue.main.async {
            focus = switch model.step { case .name: .you; case .agent: .agent; default: nil }
        }
    }

    // MARK: Face, dots, close

    private var hero: some View {
        let teaching = model.teaching && (model.step == .call || teacher.isDone), known = teaching && teacher.isDone
        let named = model.step.rawValue >= Welcome.Step.agent.rawValue, size: CGFloat = model.step == .about ? 112 : 168
        return HeroFace(name: named ? model.name : "", globe: teaching && !known, tint: teaching ? model.tint : nil, ringTint: model.tint,
                        level: teacher.level, taught: teaching ? teacher.progress : nil)
            .animation(.linear(duration: 0.25), value: teacher.progress)
            .frame(width: size, height: size)
            .background(GeometryReader { g in Color.clear.onAppear { face = g.frame(in: .named(Self.space)) }.onChange(of: g.frame(in: .named(Self.space))) { _, f in if !model.leaving { face = f } } })
            .shadow(color: Color(red: 6 / 255, green: 10 / 255, blue: 30 / 255).opacity(0.5), radius: 18, y: 18)
            .scaleEffect(model.leaving ? 0.25 : 1)
            .offset(model.leaving ? flight : .zero)
            .zIndex(2)
    }

    private var flight: CGSize {
        guard let to = model.goal else { return .zero }
        return CGSize(width: to.x - face.midX, height: to.y - face.midY)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(model.steps.indices, id: \.self) { i in
                Capsule().fill(.white.opacity(i == model.at ? 1 : 0.4)).frame(width: i == model.at ? 22 : 7, height: 7)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: model.at)
        .opacity(model.steps.count > 1 ? 1 : 0)
        .accessibilityElement().accessibilityLabel("Step \(model.at + 1) of \(model.steps.count)")
    }

    private var closeButton: some View {
        Button { model.cancel() } label: {
            LineIcon(.close, size: 15).frame(width: 36, height: 36).frosted(Circle(), white: 0.14, edge: 0.35).contentShape(Circle())
        }
        .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 44).padding(.trailing, 24)
    }

    // MARK: Steps

    private var column: some View {
        VStack(spacing: model.step == .about ? 16 : 20) {
            switch model.step {
            case .name: nameStep
            case .about: aboutStep
            case .agent: agentStep
            case .call: callStep
            case .brain: brainStep
            case .access: accessStep
            }
        }
        .multilineTextAlignment(.center)
        .frame(width: 480)
        .frame(minHeight: 228, alignment: .top)
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 30, weight: .medium)).tracking(-0.9).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
    private func words(_ s: String, size: CGFloat = 14) -> some View {
        Text(s).font(.system(size: size)).lineSpacing(size * 0.3).foregroundStyle(ink2).fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
    }
    private func hint(_ s: String) -> some View { words(s, size: 12.5).padding(.top, -6) }

    private func field(_ prompt: String, _ text: Binding<String>, _ f: Field, go: @escaping () -> Void) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundStyle(ink3))
            .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 25, weight: .medium)).tracking(-0.6)
            .focused($focus, equals: f).onSubmit(go)
            .padding(.horizontal, 24).frame(height: 64)
            .frosted(Capsule(), white: 0.14, edge: focus == f ? 0.8 : 0.34, line: focus == f ? 1.5 : 1)
            .accessibilityLabel(prompt)
    }

    @ViewBuilder private var nameStep: some View {
        let ready = model.you.contains(where: \.isLetter), go = { if model.you.contains(where: \.isLetter) { model.next() } }
        title(model.guest ? "Who is teaching \(model.name)?" : "First, what’s your name?")
        field("Your name", Binding(get: { model.you }, set: { model.you = String($0.prefix(24)) }), .you, go: go)
        Button("Continue", action: go).buttonStyle(.welcome).disabled(!ready)
        if Self.needsMove { hint("Drag \(Brand.appName) to Applications and open it from there first, so macOS remembers what you allow.") }
    }

    /// Running from the disk image, or from the read-only copy macOS makes of an app opened where it was downloaded.
    private static let needsMove = ["/Volumes/", "/AppTranslocation/"].contains { Bundle.main.bundlePath.contains($0) }

    @ViewBuilder private var aboutStep: some View {
        title("Hi \(model.you.trimmingCharacters(in: .whitespaces)). A little about you?")
        words("The more your agents know, the better they suggest.")
        VStack(spacing: 4) {
            aboutRow("Age") {
                TextField("", text: Binding(get: { age }, set: { t in age = String(t.filter(\.isNumber).prefix(3)); about.set { $0.age = AboutYou.age(from: age) } }), prompt: Text("–").foregroundStyle(ink3))
                    .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 15, weight: .medium)).focused($focus, equals: .age)
                    .frame(width: 74, height: 36).background(Capsule().fill(.white.opacity(0.16)))
                    .overlay(Capsule().strokeBorder(.white.opacity(focus == .age ? 1 : 0.35), lineWidth: focus == .age ? 1.5 : 0.5))
                    .accessibilityLabel("Age")
                    .onAppear { age = about.details.age.map(String.init) ?? "" }
            }
            aboutRow("Gender") {
                HStack(spacing: 6) {
                    ForEach(AboutYou.genders, id: \.self) { g in
                        Button(g) { about.set { $0.gender = $0.gender == g ? nil : g } }.buttonStyle(ChoicePill(on: about.details.gender == g, small: true))
                            .accessibilityAddTraits(about.details.gender == g ? .isSelected : [])
                    }
                }
            }
            aboutRow("Location") {
                if let p = about.details.place {
                    Button { about.forgetPlace() } label: {
                        HStack(spacing: 6) { LineIcon(.pin, size: 16); Text(p.split(separator: ",").first.map(String.init) ?? p).font(.system(size: 13, weight: .semibold)) }
                            .padding(.leading, 10).padding(.trailing, 14).frame(height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("\(p). Click to take it out.")
                } else {
                    Button(about.locating ? "Looking…" : "Use my location") { about.locate() }.buttonStyle(CardPill(height: 36, size: 13)).disabled(about.locating)
                }
            }
        }
        .padding(6).frosted(RoundedRectangle(cornerRadius: 26, style: .continuous), white: 0.13, edge: 0.3)
        HStack(spacing: 10) {
            Button("Skip") { model.skipAbout() }.buttonStyle(WelcomeButton(quiet: true, wide: true))
            Button("Continue") { model.next() }.buttonStyle(WelcomeButton(wide: true)).keyboardShortcut(.defaultAction).disabled(about.details.isEmpty)
        }
        hint(about.problem ?? "Saved on this Mac, and seen only by the AI you choose.")
    }

    private func aboutRow(_ t: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 13) {
            HStack(spacing: 9) {
                Text(t).font(.system(size: 14, weight: .semibold))
                Text("Optional").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.86))
                    .padding(.horizontal, 9).padding(.top, 2).padding(.bottom, 3).background(Capsule().fill(.white.opacity(0.24)))
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.leading, 18).padding(.trailing, 10).frame(height: 54).background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white.opacity(0.12)))
    }

    @ViewBuilder private var agentStep: some View {
        let why = model.nameProblem, go = { if !model.name.isEmpty, model.nameProblem == nil { model.next() } }
        title(model.kind == .another ? "Name your next assistant" : "Name your first assistant")
        field("Any name you like", Binding(get: { model.agent }, set: { model.agent = String($0.prefix(24)) }), .agent, go: go)
        Button("Continue", action: go).buttonStyle(.welcome).disabled(model.name.isEmpty || why != nil)
        if let why { hint(why) }
    }

    @ViewBuilder private var callStep: some View {
        let n = model.name
        if !model.teaching {
            title("How will you call \(n)?")
            FlowText(spacing: 8, line: 8, centered: true) {
                ForEach(Array((model.calls.map { "“\($0)”" } + ["Something else"]).enumerated()), id: \.offset) { i, c in
                    Button(c) { model.way = i; if i == 3 { focus = .own } }.buttonStyle(ChoicePill(on: model.way == i)).accessibilityAddTraits(model.way == i ? .isSelected : [])
                }
            }
            .padding(.horizontal, -20)
            if model.way == 3 {
                TextField("", text: Binding(get: { model.own }, set: { model.own = String($0.prefix(32)) }), prompt: Text("Your own words").foregroundStyle(ink3))
                    .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 15, weight: .medium)).focused($focus, equals: .own)
                    .padding(.horizontal, 14).frame(width: 300, height: 40).background(Capsule().fill(.white.opacity(0.14))).overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                    .accessibilityLabel("Your own words")
            }
            Button { model.teach() } label: { HStack(spacing: 7) { LineIcon(.talk, size: 15); Text("Teach \(n) my voice") } }.buttonStyle(.welcome).keyboardShortcut(.defaultAction).disabled(model.callProblem != nil)
            quiet("I’ll only type") { model.onlyType() }
            if let why = model.callProblem { hint(why) }
        } else if !teacher.isDone {
            title("Say it out loud")
            FlowText(spacing: 4.6, line: 6, centered: true) {
                let all = teacher.words
                ForEach(Array(all.enumerated()), id: \.offset) { i, w in
                    Text((i == 0 ? "“" : "") + w + (i == all.count - 1 ? "”" : "")).font(.system(size: 25, weight: .medium)).tracking(-0.6)
                        .opacity(i < teacher.said ? 1 : 0.42).animation(.easeInOut(duration: 0.3), value: teacher.said)
                }
            }
            .frame(minHeight: 33).id(teacher.line)
            .accessibilityElement(children: .ignore).accessibilityLabel(teacher.words.joined(separator: " "))
            words(teacher.problem ?? "Line \(teacher.line + 1) of 3. Your voice stays on this Mac.")
            HStack(spacing: 6) {
                if teacher.problem != nil, !teacher.listening {
                    if teacher.problem == VoiceTeacher.off { quiet("Open System Settings") { AccessModel.openPane("Privacy_Microphone") } }
                    quiet("Try again") { model.teach() }
                }
                quiet("Skip") { model.taught() }
            }
        } else {
            title("\(n) knows your voice")
            words("Say “\(model.call)” any time, from any app. Others who use this Mac can add their voice later.")
        }
    }

    private func quiet(_ t: String, _ act: @escaping () -> Void) -> some View { Button(t, action: act).buttonStyle(QuietWord()).padding(.top, -8) }

    // MARK: What it thinks with

    @ViewBuilder private var brainStep: some View {
        title("What should \(model.name) think with?")
        VStack(spacing: 4) {
            if pasting, !hasKey {
                row {
                    SecureField("", text: $brain.key, prompt: Text("Paste your key").foregroundStyle(ink3)).textFieldStyle(.plain).font(.system(size: 14)).focused($focus, equals: .key).onSubmit { brain.save() }
                        .padding(.horizontal, 14).frame(height: 36).background(Capsule().fill(.white.opacity(0.16))).overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5)).padding(.leading, -8)
                } trail: {
                    Button(brain.checking != nil && brain.checking != .chatgpt ? "Checking…" : "Save") { brain.save() }.buttonStyle(AccentPill())
                        .disabled(brain.checking != nil || brain.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                option("My API key", "Claude, OpenAI or Gemini") {
                    if hasKey { ok } else { Button("Paste a key") { pasting = true; focus = .key }.buttonStyle(AccentPill()) }
                }
            }
            option("My ChatGPT plan", "Sign in through OpenAI’s Codex") {
                if settings.hasKey(for: .chatgpt) { ok }
                else { Button(brain.checking == .chatgpt ? "Checking…" : "Sign in") { brain.connect(.chatgpt) }.buttonStyle(CardPill()).disabled(brain.checking != nil) }
            }
            option("A model on this Mac", localNote) { local }
        }
        .padding(6).frosted(RoundedRectangle(cornerRadius: 26, style: .continuous), white: 0.13, edge: 0.3)
        .task { await gemma.look() }
        if let note = brain.note, !note.good { hint(note.text) }
        else if pasting, !hasKey {
            HStack(spacing: 14) {
                Text("Get one from")
                Link("Claude", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                Link("OpenAI", destination: URL(string: "https://platform.openai.com/api-keys")!)
                Link("Google", destination: URL(string: Settings.Provider.gemini.keyLink!)!)
            }
            .font(.system(size: 12.5)).foregroundStyle(ink2).underline(false).padding(.top, -6)
        } else { hint("You can use several, and change this any time.") }
        if settings.hasAnyKey { Button("Continue") { model.next() }.buttonStyle(.welcome).keyboardShortcut(.defaultAction) }
        else { quiet("Not now") { model.withoutModel() } }
    }

    private var hasKey: Bool { [Settings.Provider.anthropic, .openai, .gemini].contains { settings.hasKey(for: $0) } }

    private var gemmaPick: Gemma.Size { Gemma.fitting(memoryGB: Gemma.memoryGB) }
    private var localNote: String {
        switch gemma.state {
        case .fetching(_, let f): return f.map { "Downloading \(gemmaPick.name), \(Int($0 * 100))%" } ?? "Starting…"
        case .failed(let why): return why
        case .missing where asked.contains("ollama"): return "It runs in Ollama. Install that, then come back here."
        case .stopped where asked.contains("ollama"): return "Ollama isn’t running yet."
        default: return "Free and private, but less capable"
        }
    }
    @ViewBuilder private var local: some View {
        switch gemma.state {
        case .fetching: Button("Cancel") { gemma.cancel() }.buttonStyle(CardPill())
        case .failed: Button("Try again") { gemma.dismiss() }.buttonStyle(CardPill())
        case .ready where settings.model.hasPrefix("ollama/") && settings.hasKey(for: .ollama): ok
        case .ready:
            Button(gemma.installed.contains(gemmaPick.tag) ? "Use it" : asked.contains("ollama") ? "Download \(gemmaPick.size)" : "Set up") {
                // The size is worth a look before several gigabytes start to arrive.
                if gemma.installed.contains(gemmaPick.tag) { gemma.get(gemmaPick.tag, bytes: 0) } else if asked.insert("ollama").inserted { } else { gemma.get(gemmaPick.tag, bytes: gemmaPick.bytes) }
            }
            .buttonStyle(CardPill())
        case .stopped: Button(asked.contains("ollama") ? "Start Ollama" : "Set up") { asked.insert("ollama"); gemma.start() }.buttonStyle(CardPill())
        case .missing, .looking:
            Button(asked.contains("ollama") ? "Check again" : "Set up") {
                if asked.insert("ollama").inserted { NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!) } else { gemma.dismiss() }
            }
            .buttonStyle(CardPill()).disabled(gemma.state == .looking)
        }
    }

    // MARK: What it may do

    @ViewBuilder private var accessStep: some View {
        let n = model.name.isEmpty ? Brand.appName : model.name
        title("Let \(n) work on your Mac")
        VStack(spacing: 4) {
            permission("mic", "Hear you", "So you can call \(n) by name")
            permission("screen", "See the window you’re in", "So “this” means what you’re looking at")
            permission("ax", "Click and type", "So \(n) can work in your apps")
        }
        .padding(6).frosted(RoundedRectangle(cornerRadius: 26, style: .continuous), white: 0.13, edge: 0.3)
        Button("Meet \(n)") { model.next() }.buttonStyle(.welcome).keyboardShortcut(.defaultAction)
    }

    private func permission(_ id: String, _ t: String, _ d: String) -> some View {
        let p = access.permissions.first { $0.id == id }, steps = id == "ax" && asked.contains(id) ? ControlPermission.steps() : nil
        return option(t, p?.state == .granted ? d : steps ?? d) {
            if p?.state == .granted { ok }
            else { Button("Allow") { asked.insert(id); if let p { access.grant(p) } }.buttonStyle(CardPill()).accessibilityLabel("Allow: \(t)") }
        }
    }

    // MARK: Rows

    private var ok: some View { DoneMark(size: 26, tint: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? DS.green : Color(red: 0.086, green: 0.639, blue: 0.29)).padding(.trailing, 8).transition(.scale(scale: 0.4).combined(with: .opacity)) }

    private func row(@ViewBuilder _ lead: () -> some View, @ViewBuilder trail: () -> some View) -> some View {
        HStack(spacing: 13) { lead(); Spacer(minLength: 0); trail() }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 12).padding(.leading, 18).padding(.trailing, 12).frame(minHeight: 64)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white.opacity(0.12)))
    }

    private func option(_ t: String, _ d: String, @ViewBuilder _ trail: () -> some View) -> some View {
        row {
            VStack(alignment: .leading, spacing: 5) {
                Text(t).font(.system(size: 14, weight: .semibold))
                Text(d).font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(ink2).fixedSize(horizontal: false, vertical: true)
            }
        } trail: { trail() }
    }
}

/// The words and the dots fade and shrink a little as the face leaves.
private struct Leaves: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View { content.opacity(on ? 0 : 1).scaleEffect(on ? 0.94 : 1).animation(.easeInOut(duration: 0.3), value: on) }
}

// MARK: Buttons

/// The big white one, and its see-through twin.
private struct WelcomeButton: ButtonStyle {
    var quiet = false
    var wide = false
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 14.5, weight: .medium)).tracking(-1.05)
            .foregroundStyle(quiet ? .white : Color(red: 16 / 255, green: 19 / 255, blue: 31 / 255))
            .padding(.horizontal, 26).frame(minWidth: wide ? 128 : nil).frame(height: 44)
            .background(Capsule().fill(.white.opacity(quiet ? (hover ? 0.3 : 0.2) : 1)))
            .overlay { if quiet { Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1) } }
            .opacity(enabled ? 1 : 0.45).scaleEffect(c.isPressed ? 0.97 : 1).animation(Motion.snap, value: c.isPressed)
            .contentShape(Capsule()).onHover { hover = $0 }
    }
}
private extension ButtonStyle where Self == WelcomeButton { static var welcome: WelcomeButton { WelcomeButton() } }

private struct ChoicePill: ButtonStyle {
    var on: Bool
    var small = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: small ? 13 : 14, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, small ? 14 : 18).frame(height: small ? 36 : 38)
            .background(Capsule().fill(.white.opacity(on ? 0.32 : 0.13)))
            .overlay(Capsule().strokeBorder(.white.opacity(on ? 1 : 0.35), lineWidth: on ? 1.5 : 0.5))
            .animation(.easeInOut(duration: 0.2), value: on).contentShape(Capsule())
    }
}

private struct CardPill: ButtonStyle {
    var height: CGFloat = 30, size: CGFloat = 12.5
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: size, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 16).frame(height: height)
            .background(Capsule().fill(.white.opacity(c.isPressed ? 0.3 : 0.2))).overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5)).contentShape(Capsule())
    }
}

private struct AccentPill: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize().foregroundStyle(.white).padding(.horizontal, 16).frame(height: 30)
            .background(Capsule().fill(Color(red: 0.106, green: 0.42, blue: 0.965))).opacity(enabled ? (c.isPressed ? 0.85 : 1) : 0.45).contentShape(Capsule())
    }
}

private struct QuietWord: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.84)).padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(hover ? 0.12 : 0))).contentShape(Rectangle()).onHover { hover = $0 }
    }
}
