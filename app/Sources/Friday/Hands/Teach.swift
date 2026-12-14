import AppKit
import SwiftUI

/// "Watch this and learn": a floating panel that stays on top while Friday watches, a Done button (or say "done"),
/// then name it and save. Saving compiles the recording into a routine that replays without a model, and the chief
/// writes a skill around it in the background.
@MainActor
final class Teach: ObservableObject {
    static let shared = Teach()

    enum Phase: Equatable {
        case idle
        case watching
        case naming(suggested: String)
        case saving(name: String)
        case saved(routineID: String, name: String, steps: Int, inputs: Int)
        case running(name: String)
        case message(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published var nameDraft = ""
    @Published var goalDraft = ""
    @Published var runLog: [String] = []
    private var markdown = ""
    private var folder: URL?
    private var recorded: [Demonstration.Step] = []
    private var panel: KeyPanel?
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
        return "Watching now — do the task as you normally would. When you're finished say “done” (you can name it too: “done, call it …”) or press Done on the floating panel. Passwords are never recorded."
    }

    /// Stops watching. With a name it saves straight away; without one the panel asks for it.
    func done(name: String?, goal: String?, waitForSkill: Bool = false) async -> String {
        guard demo.recording else {
            if case .naming = phase, let name, !name.isEmpty { return await save(name: name, goal: goal ?? goalDraft, waitForSkill: waitForSkill) }
            return "I wasn't watching anything."
        }
        let (md, dir) = demo.stop()
        markdown = md; folder = dir; recorded = demo.steps
        guard !recorded.isEmpty else { phase = .message("Nothing was recorded."); autoDismiss(5); return "Nothing was recorded — no clicks or typing outside \(Brand.appName)." }
        if let g = goal, !g.isEmpty { goalDraft = g }
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return await save(name: name, goal: goalDraft, waitForSkill: waitForSkill)
        }
        let suggested = nameDraft.isEmpty ? suggestName() : nameDraft
        nameDraft = suggested
        phase = .naming(suggested: suggested)
        show(focus: true)
        return "Stopped watching after \(recorded.count) steps. Name it in the panel (suggested: “\(suggested)”), or tell me what to call it."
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
            if !s.isEmpty { reply += " " + s }
        } else {
            reply += " The chief is writing a skill around it in the background."
            Task {
                let s = await skill.value
                if !s.isEmpty { Tools.notify(title: "Learned “\(routine.name)”", body: String(s.prefix(200)), speak: false) }
            }
        }
        recorded = []
        return reply
    }

    func discard() {
        if demo.recording { _ = demo.stop() }
        recorded = []
        phase = .idle
        hide()
    }

    func runNow(_ id: String) {
        guard let r = Routines.shared.all.first(where: { $0.id == id }) else { return }
        phase = .running(name: r.name)
        runLog = []
        dismissTask?.cancel()
        Task {
            let res = await Routines.shared.runAndRecord(id)
            runLog = res.log
            phase = .message(res.ok ? "Ran “\(r.name)” — \(res.background) of \(res.background + res.usedScreen) steps without taking your screen."
                                    : "Stopped at step \((res.failedAt ?? 0) + 1): \(res.log.last?.dropFirst(2) ?? "")")
            autoDismiss(res.ok ? 10 : 25)
        }
    }

    private func suggestName() -> String {
        if !goalDraft.isEmpty { return String(goalDraft.prefix(40)) }
        var counts: [String: Int] = [:]
        for s in recorded { counts[s.app, default: 0] += 1 }
        let app = counts.max { $0.value < $1.value }?.key ?? "Mac"
        return "\(app) task \(Date().formatted(.dateTime.month(.abbreviated).day()))"
    }

    // MARK: Voice and chat shortcuts

    /// "watch this and learn", "done", "done — call it weekly report": handled at once, without a model round trip.
    /// Returns the reply when the text was a teaching command.
    enum Command: Equatable { case start(goal: String), done(name: String?), name(String) }

    /// What a typed or spoken line means for teaching right now, if anything.
    func command(in text: String) -> Command? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"^(hey |ok |okay )?friday[, ]*"#, with: "", options: .regularExpression)
        if !demo.recording, case .naming = phase {
            if let n = Self.nameAfterCue(text) { return .name(n) }
            if t.count <= 60, !t.contains("?"), t.split(separator: " ").count <= 8 {
                return .name(text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)))
            }
            return nil
        }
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
        case .name(let n): return await save(name: n, goal: goalDraft)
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

    func show(focus: Bool = false) {
        dismissTask?.cancel()
        if panel == nil {
            let p = PanelFactory.make(KeyPanel.self, root: TeachPanelView(teach: self), size: NSSize(width: 380, height: 90))
            p.isMovableByWindowBackground = true
            p.level = .statusBar
            panel = p
            PanelFactory.onContentSize(p) { [weak self] size in self?.place(size) }
        }
        place(panel?.contentView?.fittingSize ?? NSSize(width: 380, height: 90))
        if focus { panel?.makeKeyAndOrderFront(nil) } else { panel?.orderFrontRegardless() }
    }

    func hide() {
        dismissTask?.cancel()
        panel?.orderOut(nil)
    }

    private var userMoved: NSPoint?
    private func place(_ size: CGSize) {
        guard let p = panel else { return }
        if p.isVisible, let top = Optional(p.frame.maxY), p.frame.origin != .zero {
            // Keep where it is (the user may have dragged it); grow downwards from the top edge.
            p.setFrame(PanelFactory.clamp(NSRect(x: p.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)), display: true)
            return
        }
        let vf = PanelFactory.activeScreen().visibleFrame
        p.setFrame(PanelFactory.clamp(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 14, width: size.width, height: size.height)), display: true)
    }

    private func autoDismiss(_ seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            switch self.phase {
            case .watching, .naming, .saving, .running: return
            default: self.phase = .idle; self.hide()
            }
        }
    }

    func keepOpen() { dismissTask?.cancel() }

    /// For UI screenshots (`--demo-dash`): show the panel in a given state.
    var panelWindowNumber: Int? { panel?.windowNumber }
    func preview(_ p: Phase) { phase = p; show(); dismissTask?.cancel() }
}

struct TeachPanelView: View {
    @ObservedObject var teach: Teach
    @ObservedObject var demo = Demonstration.shared
    @FocusState private var nameFocused: Bool
    @State private var pulse = false

    var body: some View {
        content
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(width: 380)
            .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(10)
            .preferredColorScheme(.dark)
            .onHover { if $0 { teach.keepOpen() } }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: teach.phase)
    }

    @ViewBuilder private var content: some View {
        switch teach.phase {
        case .idle, .watching: watching
        case .naming: naming
        case .saving(let name):
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Learning “\(name)”…").font(.system(size: 13, weight: .medium)); Spacer() }
        case .saved(let id, let name, let steps, let inputs):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Color(nsColor: .systemGreen))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Learned “\(name)”").font(.system(size: 13, weight: .semibold))
                        Text("\(steps) steps\(inputs > 0 ? " · \(inputs) input\(inputs == 1 ? "" : "s")" : "") · replays without a model")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    closeButton
                }
                HStack(spacing: 8) {
                    Button { teach.runNow(id) } label: { Label("Run it now", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).tint(Color(nsColor: .systemBlue))
                    Button("Show") { ChatWindowController.shared.go(.dashboard); teach.hide() }.buttonStyle(.bordered)
                    Spacer()
                }
                .controlSize(.small)
            }
        case .running(let name):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Running “\(name)”").font(.system(size: 13, weight: .medium))
                    if let p = Routines.shared.progress { Text("Step \(p.index) of \(p.of) · \(p.title)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
            }
        case .message(let m):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(Color(nsColor: .systemBlue))
                Text(m).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                closeButton
            }
        }
    }

    private var watching: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color(nsColor: .systemRed).opacity(0.25)).frame(width: 22, height: 22).scaleEffect(pulse ? 1.25 : 0.8).opacity(pulse ? 0 : 1)
                Circle().fill(Color(nsColor: .systemRed)).frame(width: 10, height: 10)
            }
            .onAppear { withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true } }
            VStack(alignment: .leading, spacing: 1) {
                Text("Watching and learning").font(.system(size: 13, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let secs = Int(Date().timeIntervalSince(demo.started ?? Date()))
                    Text("\(demo.steps.count) step\(demo.steps.count == 1 ? "" : "s") · \(secs / 60):\(String(format: "%02d", secs % 60)) · say “done” when finished")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer(minLength: 6)
            Button { Task { _ = await teach.done(name: nil, goal: nil) } } label: { Text("Done").frame(minWidth: 44) }
                .buttonStyle(.borderedProminent).tint(Color(nsColor: .systemBlue)).controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            Button { teach.discard() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22) }
                .buttonStyle(.plain).foregroundStyle(.secondary).background(Circle().fill(.white.opacity(0.08)))
                .help("Stop without saving")
        }
    }

    private var naming: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Name this skill").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(demo.steps.count) steps recorded").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            TextField("Name", text: $teach.nameDraft)
                .textFieldStyle(.roundedBorder).font(.system(size: 13))
                .focused($nameFocused)
                .onSubmit(save)
            TextField("What's it for? (optional)", text: $teach.goalDraft)
                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                .onSubmit(save)
            HStack {
                Button("Discard", role: .destructive) { teach.discard() }.buttonStyle(.bordered)
                Spacer()
                Button("Save", action: save).buttonStyle(.borderedProminent).tint(Color(nsColor: .systemBlue))
                    .disabled(teach.nameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.regular)
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { nameFocused = true } }
    }

    private var closeButton: some View {
        Button { teach.hide() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20) }
            .buttonStyle(.plain).foregroundStyle(.secondary).background(Circle().fill(.white.opacity(0.08)))
    }

    private func save() {
        let n = teach.nameDraft
        Task { _ = await teach.save(name: n, goal: teach.goalDraft) }
    }
}
