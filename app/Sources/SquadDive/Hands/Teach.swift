import AppKit
import SwiftUI

/// "Watch this and learn": a panel beside the dock lists what you do while SquadDive watches, until you press Done or say "done".
/// Then it is learned at once: the recording becomes a routine that replays without a model, and the chief writes a skill
/// around it in the background. Its name is a guess that a click (or "call it …") changes.
@MainActor
final class Teach: ObservableObject {
    static let shared = Teach()

    enum Phase: Equatable {
        case idle
        case watching
        case saving(name: String)
        case saved(routineID: String, name: String, steps: Int, inputs: Int)
        case running(name: String)
        case ran(ok: Bool, title: String, detail: String)
        case message(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var shown = false
    private var nameDraft = ""
    private var goalDraft = ""
    @Published var runLog: [String] = []
    private var markdown = ""
    private var folder: URL?
    private var recorded: [Demonstration.Step] = []
    fileprivate var panel: KeyPanel?
    private var dismissTask: Task<Void, Never>?

    var demo: Demonstration { Demonstration.shared }

    // MARK: Flow

    @discardableResult
    func start(name: String = "", goal: String = "") -> String {
        if demo.recording { show(); return "Already watching (\(demo.steps.count) steps so far). Say “done” or press Done when finished." }
        let r = demo.start(name: name, goal: goal)
        guard !r.hasPrefix("Error") else { phase = .message(r); show(); autoDismiss(8); return r }
        nameDraft = name; goalDraft = goal; runLog = []
        phase = .watching
        show()
        return "Watching now — do the task as you normally would. When you're finished say “done” (you can name it too: “done, call it …”) or press “Done, learn this” beside the dock. Passwords are never recorded."
    }

    /// Stops watching and learns it, under the name given or one made up from what was done.
    func done(name: String?, goal: String?, waitForSkill: Bool = false) async -> String {
        let named = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard demo.recording else {
            if case .saved(let id, _, _, _) = phase, !named.isEmpty { return rename(id, to: named) }
            return "I wasn't watching anything."
        }
        let (md, dir) = demo.stop()
        markdown = md; folder = dir; recorded = demo.steps
        guard !recorded.isEmpty else { phase = .message("Nothing was recorded."); autoDismiss(5); return "Nothing was recorded — no clicks or typing outside \(Brand.appName)." }
        if let g = goal, !g.isEmpty { goalDraft = g }
        let given = named.isEmpty ? nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) : named
        let made = Self.suggestedName(goal: goalDraft, apps: recorded.map(\.app), taken: Routines.shared.all.map(\.id))
        return await save(name: given.isEmpty ? made : given, goal: goalDraft, waitForSkill: waitForSkill)
    }

    /// Calls a learned task something else. It stays the same routine.
    @discardableResult
    func rename(_ id: String, to name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var r = Routines.shared.all.first(where: { $0.id == id }) else { return "Nothing to rename." }
        if r.name != name { r.name = name; Routines.shared.save(r) }
        if case .saved(id, _, let steps, let inputs) = phase { phase = .saved(routineID: id, name: name, steps: steps, inputs: inputs); autoDismiss(20) }
        return "It's called “\(name)” now."
    }

    func save(name rawName: String, goal: String, waitForSkill: Bool = false) async -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !recorded.isEmpty else { return "Nothing to save." }
        phase = .saving(name: name)
        let routines = Routines.shared
        var r = routines.compile(recorded, name: name, goal: goal, folder: folder)
        if let existing = routines.find(r.id), existing.id == r.id { r.runs = existing.runs; r.created = existing.created }
        routines.save(r)
        try? markdown.write(to: (folder ?? routines.dir).appendingPathComponent("routine-\(r.id).md"), atomically: true, encoding: .utf8)
        phase = .saved(routineID: r.id, name: r.name, steps: r.steps.count, inputs: r.inputs.count)
        autoDismiss(20)
        let routine = r, md = markdown, dir = folder
        let skill = Task { await demo.writeSkill(for: routine, markdown: md, folder: dir) }
        var reply = "Saved “\(r.name)” as a routine with \(r.steps.count) steps\(r.inputs.isEmpty ? "" : " and inputs \(r.inputs.map(\.name).joined(separator: ", "))"). It replays without a model (`routine run \(r.id)`)."
        if waitForSkill {
            let s = await skill.value
            if !s.reply.isEmpty { reply += s.written ? " " + s.reply : " The skill around it wasn't written: " + s.reply }
        } else {
            reply += " The chief is writing a skill around it in the background."
            Task {
                let s = await skill.value
                if s.written { Tools.notify(title: "Learned “\(routine.name)”", body: String(s.reply.prefix(200)), speak: false) }
                else if !s.reply.isEmpty { Tools.notify(title: "No skill for “\(routine.name)” yet", body: "The routine is saved and runs. " + s.reply.prefix(160), speak: false) }
            }
        }
        recorded = []
        return reply
    }

    func discard() {
        if demo.recording { _ = demo.stop() }
        recorded = []
        close()
    }

    /// Puts the panel away. Watching goes on.
    func close() {
        if !demo.recording, phase != .idle { hide(then: .idle) } else { hide() }
    }

    func runNow(_ id: String) {
        guard let r = Routines.shared.all.first(where: { $0.id == id }) else { return }
        phase = .running(name: r.name)
        runLog = []
        dismissTask?.cancel()
        trial = Task {
            let res = await Routines.shared.runAndRecord(id)
            trial = nil
            runLog = res.log
            let all = res.background + res.usedScreen
            phase = res.stopped ? .ran(ok: false, title: "Stopped", detail: "") : res.ok ? .ran(ok: true, title: "Done", detail: res.usedScreen == 0 ? "All \(all) steps, without taking your screen" : "All \(all) steps")
                : .ran(ok: false, title: "Stopped at step \((res.failedAt ?? 0) + 1)", detail: String((res.log.last ?? "").drop { !$0.isLetter }))
            autoDismiss(res.ok ? 10 : 25)
        }
    }

    /// "Try it", while it runs.
    private var trial: Task<Void, Never>?
    var isTrying: Bool { trial != nil }
    func stopTrying() { trial?.cancel() }

    /// What it was for, or the app most of it happened in. A name already taken gets a number.
    nonisolated static func suggestedName(goal: String, apps: [String], taken: [String]) -> String {
        let g = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = String(g.prefix(40))
        if name.isEmpty {
            var counts: [String: Int] = [:]
            for a in apps where !a.isEmpty { counts[a, default: 0] += 1 }
            let app = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first?.key
            name = app.map { "do the \($0) steps" } ?? "do this again"
        }
        name = name.prefix(1).uppercased() + name.dropFirst()
        guard taken.contains(Routine.slug(name)) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains(Routine.slug($0)) } ?? name
    }

    /// How a name reads in the middle of a sentence.
    nonisolated static func spoken(_ name: String) -> String {
        guard let a = name.first, name.dropFirst().first?.isUppercase != true else { return name }
        return a.lowercased() + name.dropFirst()
    }

    /// A recorded step in a few words, with its icon.
    nonisolated static func line(_ s: Demonstration.Step) -> (icon: LineIcon.Name, text: String) {
        func short(_ t: String, _ n: Int = 34) -> String { t.count > n ? t.prefix(n - 1).trimmingCharacters(in: .whitespaces) + "…" : t }
        let label = s.target?.label.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch s.kind {
        case "app":
            if let host = s.url.flatMap({ URL(string: $0)?.host }) { return (.click, "Opened \(host.replacingOccurrences(of: "www.", with: ""))") }
            return (.click, "Opened \(s.window.isEmpty ? s.app : short(s.window))")
        case "click", "right-click": return (.click, label.isEmpty ? "Clicked in \(s.app)" : "Clicked \(short(label))")
        case "type":
            if s.text.hasPrefix("[") || s.text == "•••" { return (.type, "Typed something private") }
            return (.type, "Typed “\(short(s.text.replacingOccurrences(of: "\n", with: " "), 24))”" + (label.isEmpty ? "" : " into \(short(label, 20))"))
        case "key":
            switch s.combo {
            case "cmd+c": return (.copy, "Copied from \(s.app)")
            case "cmd+x": return (.copy, "Cut from \(s.app)")
            case "cmd+v": return (.doc, "Pasted it into \(short(s.window.isEmpty ? s.app : s.window))")
            case "cmd+s": return (.doc, "Saved \(s.window.isEmpty ? "it" : short(s.window))")
            default: return (.type, "Pressed \(s.text)")
            }
        case "scroll": return (.click, "Scrolled in \(s.app)")
        case "private": return (.click, "Used a private app, not recorded")
        default: return (.click, s.kind.prefix(1).uppercased() + s.kind.dropFirst())
        }
    }

    // MARK: Voice and chat shortcuts

    /// "watch this and learn", "done", "done — call it weekly report": handled at once, without a model round trip.
    /// Returns the reply when the text was a teaching command.
    enum Command: Equatable { case start(goal: String), done(name: String?), name(String) }

    /// What a typed or spoken line means for teaching right now, if anything.
    func command(in text: String) -> Command? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"^(hey |ok |okay )?squad ?dive[, ]*"#, with: "", options: .regularExpression)
        // Just learned: "call it …" gives it another name.
        if !demo.recording, case .saved = phase, t.hasPrefix("call it ") || t.hasPrefix("name it "), let n = Self.nameAfterCue(text) { return .name(n) }
        if !demo.recording {
            let starts = [#"^(watch|watch me|watch this|watch and learn|learn this|learn how i do this|let me show you|i'll show you)( and learn| how (it'?s|this is) done| how to do (it|this))?( now| please)?$"#,
                          #"^(watch|watch me|watch this) (and learn|carefully|how i)"#]
            guard starts.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) else { return nil }
            var goal = ""
            if let r = text.range(of: #"(?i)\bhow (?:to|i)\s+(.+)$"#, options: .regularExpression) {
                goal = String(text[r]).replacingOccurrences(of: #"(?i)^how (to|i)\s+"#, with: "", options: .regularExpression)
            }
            return .start(goal: goal)
        }
        let doneCues = #"^(done|i'?m done|all done|that'?s it|that'?s all|finished|i'?m finished|stop( watching| recording)?|ok done|okay done|done watching)\b"#
        guard t.range(of: doneCues, options: .regularExpression) != nil else { return nil }
        return .done(name: Self.nameAfterCue(text))
    }

    func perform(_ c: Command) async -> String {
        switch c {
        case .start(let goal): return start(goal: goal)
        case .done(let name): return await done(name: name, goal: nil)
        case .name(let n): return await done(name: n, goal: nil)
        }
    }

    /// The name in "…call it X", "…name it X", "…save it as X".
    static func nameAfterCue(_ text: String) -> String? {
        guard let r = text.range(of: #"(?i)\b(?:call it|name it|save it as|save as|called)\s+[“"']?(.+?)[”"']?[.!]?$"#, options: .regularExpression) else { return nil }
        let n = String(text[r]).replacingOccurrences(of: #"(?i)^(call it|name it|save it as|save as|called)\s+[“"']?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "”\"'.! "))
        return n.isEmpty ? nil : n
    }

    // MARK: Panel

    func show() {
        dismissTask?.cancel()
        let p = panel ?? {
            let p = PanelFactory.make(KeyPanel.self, root: TeachPanelView(teach: self), size: NSSize(width: 372 + 2 * TeachPanelView.margin, height: 180))
            p.isMovableByWindowBackground = true
            p.level = .statusBar
            panel = p
            PanelFactory.onContentSize(p) { [weak self] size in self?.place(size) }
            return p
        }()
        guard !shown else { p.orderFrontRegardless(); return }
        p.setFrame(.zero, display: false)
        place(p.contentView?.fittingSize ?? p.frame.size, fresh: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        if Pour.shared.out("teach", from: Pour.shared.spout("tool.teach"), to: { [weak self] in self?.body ?? .zero }, corner: 24, tint: DS.red, landed: { [weak p] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p?.animator().alphaValue = 1 }
        }) { shown = true } else {
            p.alphaValue = 1
            withAnimation(Motion.pop) { shown = true }
        }
    }

    /// The glass itself, without the room for its shadow.
    private var body: NSRect { panel?.frame.insetBy(dx: TeachPanelView.margin, dy: TeachPanelView.margin) ?? .zero }

    func hide() { hide(then: nil) }

    /// `then` is where the lesson stands once the panel can no longer be seen.
    private func hide(then next: Phase?) {
        dismissTask?.cancel()
        guard shown else { if let next { phase = next }; panel?.orderOut(nil); return }
        Pour.shared.back("teach", from: body, to: Pour.shared.spout("tool.teach"), corner: 24, tint: DS.red)
        withAnimation(.easeIn(duration: 0.15)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.shown else { return }
            self.panel?.orderOut(nil)
            if let next { self.phase = next }
        }
    }

    /// Beside the button that opened it, level with its bottom. It grows upwards, and stays where the user drags it.
    private func place(_ size: CGSize, fresh: Bool = false) {
        guard let p = panel, size.height > 10 else { return }
        let m = TeachPanelView.margin
        guard fresh else {
            p.setFrame(PanelFactory.clamp(NSRect(x: p.frame.minX, y: p.frame.minY, width: size.width, height: size.height), margin: 4 - m), display: true)
            return
        }
        let b = Pour.shared.spout("tool.teach")
        let vf = (b.flatMap { b in NSScreen.screens.first { $0.frame.intersects(b) } } ?? PanelFactory.activeScreen()).visibleFrame
        let box = Self.spot(NSSize(width: size.width - 2 * m, height: size.height - 2 * m), beside: b, across: SquadHands.shared.dock.map { !$0.vertical } ?? false, in: vf)
        p.setFrame(PanelFactory.clamp(box.insetBy(dx: -m, dy: -m), margin: 4 - m), display: true)
    }

    nonisolated static func spot(_ s: NSSize, beside b: NSRect?, across: Bool, in vf: NSRect) -> NSRect {
        guard let b else { return NSRect(x: vf.midX - s.width / 2, y: vf.minY + 34, width: s.width, height: s.height) }
        if across { return NSRect(x: b.midX - s.width / 2, y: b.midY < vf.midY ? b.maxY + 34 : b.minY - 34 - s.height, width: s.width, height: s.height) }
        return NSRect(x: b.midX < vf.midX ? b.maxX + 90 : b.minX - 90 - s.width, y: b.minY - 3, width: s.width, height: s.height)
    }

    private func autoDismiss(_ seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            switch self.phase {
            case .watching, .saving, .running: return
            default: self.close()
            }
        }
    }

    func keepOpen() { dismissTask?.cancel() }

    /// For UI screenshots: show the panel in a given state.
    var panelWindowNumber: Int? { panel?.windowNumber }
    func preview(_ p: Phase, steps: [Demonstration.Step] = []) { sample = steps; phase = p; show(); dismissTask?.cancel() }
    fileprivate var sample: [Demonstration.Step] = []
}

struct TeachPanelView: View {
    static let margin: CGFloat = 26
    @ObservedObject var teach: Teach
    @ObservedObject private var demo = Demonstration.shared
    @ObservedObject private var routines = Routines.shared
    @State private var naming = false
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .frame(width: 372)
            .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .modifier(PanelPop(shown: teach.shown, anchor: .bottomLeading))
            .padding(Self.margin)
            .fixedSize()
            .onHover { if $0 { teach.keepOpen() } }
            .animation(Motion.snap, value: teach.phase)
            .onChange(of: teach.phase) { _, _ in naming = false }
    }

    private var chief: AgentProfile { Crew.shared.chief }

    @ViewBuilder private var content: some View {
        switch teach.phase {
        case .idle, .watching: watching
        case .saving(let n): lesson(.acting, "\(chief.name) is learning it", n)
        case .saved(let id, let n, _, _): learned(id, n)
        case .running(let n): lesson(.acting, "\(chief.name) is doing it", routines.progress.map { "Step \($0.index) of \($0.of): \($0.title)" } ?? n, stop: true)
        case .ran(let ok, let title, let detail): lesson(ok ? .idle : .failed, title, detail, close: true)
        case .message(let m):
            HStack(spacing: 12) {
                Text(m).font(.system(size: 13)).foregroundStyle(DS.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                RoundButton(symbol: "xmark", label: "Close") { teach.close() }
            }
        }
    }

    private var watching: some View {
        let steps = demo.recording ? demo.steps : teach.sample
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                BlinkingDot()
                Text("Watching. Do it once.").font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.ink)
            }
            VStack(alignment: .leading, spacing: 9) {
                if steps.isEmpty { Text("Do it the way you always do").font(.system(size: 13)).foregroundStyle(DS.ink2) }
                // The latest ones: a long task would push the panel off the screen.
                ForEach(Array(steps.enumerated()).suffix(6), id: \.offset) { _, s in
                    let l = Teach.line(s)
                    HStack(spacing: 10) {
                        LineIcon(l.icon, size: 15).foregroundStyle(DS.ink2)
                        Text(l.text).font(.system(size: 13)).foregroundStyle(DS.ink).lineLimit(1).truncationMode(.middle)
                    }
                    .transition(.placed)
                }
            }
            .padding(.top, 12).padding(.bottom, 14)
            .animation(Motion.row, value: steps.count)
            HStack {
                Button("Cancel") { teach.discard() }.buttonStyle(WordButton()).padding(.leading, -9).help("Stop, and keep nothing")
                Spacer()
                Button("Done, learn this") { Task { _ = await teach.done(name: nil, goal: nil) } }
                    .buttonStyle(ChipButton()).disabled(steps.isEmpty).help("Or say “done”")
            }
        }
    }

    private func learned(_ id: String, _ n: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                AgentAvatar(agent: chief, phase: .done, size: 44, lit: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(chief.name) can do this now").font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.ink)
                    if naming {
                        TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(DS.ink)
                            .focused($focused)
                            .onSubmit { teach.rename(id, to: name); naming = false }
                            .onExitCommand { naming = false }
                    } else {
                        (Text("Say “\(chief.name), ") + Text(Teach.spoken(n)).underline(pattern: .dot) + Text("”, or drop \(chief.name) on the next one"))
                            .font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                name = n; naming = true; teach.keepOpen(); teach.takeKeyboard()
                                DispatchQueue.main.async { focused = true }
                            }
                            .help("Click to name it yourself")
                            .accessibilityAddTraits(.isButton).accessibilityHint("Changes what it is called")
                    }
                }
            }
            HStack {
                Button("Close") { teach.close() }.buttonStyle(WordButton()).padding(.leading, -9)
                Spacer()
                Button("Try it") { teach.runNow(id) }.buttonStyle(ChipButton()).help("Does it now, with what you used")
            }
        }
    }

    private func lesson(_ phase: AgentSession.Phase, _ title: String, _ detail: String, close: Bool = false, stop: Bool = false) -> some View {
        HStack(spacing: 13) {
            AgentAvatar(agent: chief, phase: phase, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.ink)
                if !detail.isEmpty { Text(detail).font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineLimit(3).contentTransition(.opacity) }
            }
            if close { Spacer(minLength: 0); RoundButton(symbol: "xmark", label: "Close") { teach.close() } }
            if stop { Spacer(minLength: 0); RoundButton(symbol: "stop.fill", label: "Stop") { teach.stopTrying() } }
        }
    }
}

extension Teach { fileprivate func takeKeyboard() { panel?.makeKey() } }

/// On air: a red dot that breathes.
private struct BlinkingDot: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var dim = false
    var body: some View {
        Circle().fill(DS.red).frame(width: 9, height: 9).opacity(dim ? 0.35 : 1)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { dim = true } } }
            .accessibilityHidden(true)
    }
}
