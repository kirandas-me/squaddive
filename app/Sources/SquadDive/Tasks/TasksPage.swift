import AppKit
import SwiftUI

/// Everything the crew is doing, will do and has done, in one list: what needs you first, then live work, to-dos,
/// scheduled and repeating work, and finished runs. Agents move their own tasks along, so there are no columns to drag between.
struct TasksPage: View {
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared
    @ObservedObject private var chat = ChatWindowController.shared
    @State private var composing = false
    @State private var agentFilter: String?
    @State private var search = ""
    @State private var allDone = false
    private static let doneShown = 8

    private struct Section: Identifiable {
        let title: String
        let color: Color
        let statuses: [TaskItem.Status]
        var id: String { title }
    }

    private static let sections: [Section] = [
        Section(title: "Needs you", color: DS.amber, statuses: [.needsYou]),
        Section(title: "Working", color: DS.accent, statuses: [.running]),
        Section(title: "To do", color: DS.ink3, statuses: [.todo, .inbox]),
        Section(title: "Scheduled", color: DS.ink3, statuses: [.scheduled]),
        Section(title: "Done", color: DS.green, statuses: [.done]),
    ]

    var body: some View {
        PageScaffold(title: "Tasks", subtitle: subtitle, actions: {
            HStack(spacing: 8) {
                if crew.agents.count > 1 {
                    Menu {
                        Button("Everyone") { agentFilter = nil }
                        Divider()
                        ForEach(crew.agents) { a in Button(a.name) { agentFilter = a.id } }
                    } label: { Text(crew.agents.first { $0.id == agentFilter }?.name ?? "Everyone") }
                    .fixedSize()
                }
                SearchField(prompt: "Search tasks", text: $search).frame(width: 170)
                Button { withAnimation(Motion.soft) { composing.toggle() } } label: { Label("New task", systemImage: "plus") }
                    .buttonStyle(.pill(.primary))
            }
        }) {
            if composing {
                TaskComposer(onClose: { withAnimation(Motion.soft) { composing = false } })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            let shown = Self.sections.map { ($0, filtered($0.statuses.flatMap(board.column))) }.filter { !$0.1.isEmpty }
            if shown.isEmpty, !composing { empty }
            ForEach(shown, id: \.0.id) { section, tasks in list(section, tasks) }
            if !shown.isEmpty {
                HStack(spacing: 10) {
                    Hint("Ask any agent for work on a schedule (“every weekday at 9, summarize my inbox”), or use /every, /daily and /goal.")
                    Spacer()
                    Button("Goal logs") { openGoalLogs() }.buttonStyle(.pill(.ghost, small: true)).help("Open the folder with each goal's plan and progress")
                }
                .padding(.horizontal, 4)
            }
        }
        // File › New Task.
        .onChange(of: chat.newTask, initial: true) { _, new in if new { chat.newTask = false; withAnimation(Motion.soft) { composing = true } } }
    }

    private var subtitle: String {
        let scheduled = board.column(.scheduled).count
        return "\(board.openCount) open · \(board.live.count) working · \(scheduled) scheduled"
    }

    private func filtered(_ list: [TaskItem]) -> [TaskItem] {
        list.filter { t in
            (agentFilter == nil || t.agentID == agentFilter) &&
            (search.isEmpty || t.title.localizedCaseInsensitiveContains(search) || t.notes.localizedCaseInsensitiveContains(search))
        }
    }

    private func list(_ s: Section, _ tasks: [TaskItem]) -> some View {
        let folds = s.statuses == [.done] && !allDone && tasks.count > Self.doneShown
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                StatusDot(color: s.color, pulse: s.statuses == [.running], size: 6)
                Text(s.title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                Text("\(tasks.count)").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3)
                    .contentTransition(.numericText())
                Spacer()
                if s.statuses == [.done], tasks.count > Self.doneShown {
                    Button(allDone ? "Show fewer" : "Show all") { withAnimation(Motion.soft) { allDone.toggle() } }
                        .buttonStyle(.pill(.ghost, small: true))
                }
            }
            .padding(.leading, 2)
            VStack(spacing: 4) {
                ForEach(folds ? Array(tasks.prefix(Self.doneShown)) : tasks) { TaskRow(task: $0) }
            }
            .board(padding: 6)
        }
    }

    private var empty: some View {
        let searching = !search.isEmpty || agentFilter != nil
        return VStack(spacing: 14) {
            EmptyState(symbol: "checklist", title: searching ? "Nothing matches" : "Nothing to do",
                       detail: searching ? "Try different words, or show everyone's tasks." : "Hand an agent something now, for later or on repeat. It shows up here while it works.")
            if !searching {
                Button { withAnimation(Motion.soft) { composing = true } } label: { Label("New task", systemImage: "plus") }.buttonStyle(.pill(.primary))
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 70)
    }

    private func openGoalLogs() {
        let d = Brand.dataDir.appendingPathComponent("goals")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        NSWorkspace.shared.open(d)
    }
}

// MARK: Row

/// One task: who has it, what it is, the latest thing that happened, and when it runs. Click for the full brief and past runs.
struct TaskRow: View {
    let task: TaskItem
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared
    @State private var hover = false
    @State private var expanded = false
    /// How undoing its last run went.
    @State private var undid = ""

    var body: some View {
        let agent = task.agent
        let session = board.live[task.id]
        let shape = RoundedRectangle(cornerRadius: DS.rTile, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                if let agent { AgentAvatar(agent: agent, phase: session?.phase ?? .idle, size: 24) }
                else { Circle().strokeBorder(DS.lineStrong, style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2])).frame(width: 22, height: 22).padding(1) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(task.title).font(.system(size: 13, weight: .medium)).foregroundStyle(task.status == .done ? DS.ink2 : DS.ink)
                            .lineLimit(expanded ? 4 : 1)
                        if task.priority == .high { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(DS.amber).help("High priority") }
                    }
                    detail(session)
                }
                Spacer(minLength: 12)
                if hover { actions }
                trailing
            }
            if let s = session, let a = s.approval, s.phase == .awaitingApproval { approval(a, s) }
            if !undid.isEmpty { Text(undid).font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true).padding(.leading, 35) }
            if expanded { more }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(shape.fill(hover ? DS.tileHover : DS.tile))
        .overlay(shape.strokeBorder(session?.phase == .awaitingApproval ? DS.amber.opacity(0.5) : DS.line, lineWidth: 1))
        .contentShape(shape)
        .onHover { h in withAnimation(Motion.snap) { hover = h } }
        .onTapGesture { withAnimation(Motion.soft) { expanded.toggle() } }
        .contextMenu { menuItems }
    }

    @ViewBuilder private func detail(_ session: AgentSession?) -> some View {
        if let s = session, s.isBusy, s.phase != .awaitingApproval {
            ShimmerText(text: s.steps.last(where: { $0.state == .running })?.title ?? (s.note.isEmpty ? "Working…" : s.note),
                        font: .system(size: 11.5, weight: .medium), base: DS.ink2)
        } else {
            let failed = task.status == .failed
            let text = failed || task.status == .done ? task.lastResult ?? "" : task.notes == task.title ? "" : task.notes
            let who = task.agentName ?? "You"
            Text(text.isEmpty ? who : "\(who) · \(text.replacingOccurrences(of: "\n", with: " "))")
                .font(.system(size: 11.5)).foregroundStyle(failed ? DS.red : DS.ink2).lineLimit(1)
        }
    }

    @ViewBuilder private var trailing: some View {
        if let sched = task.scheduleLabel {
            let next = task.status == .scheduled ? task.nextRun.map(TaskItem.short) : nil
            HStack(spacing: 4) {
                if task.recurrence != nil { Badge(symbol: "repeat", text: sched, tint: DS.ink2) }
                if let next { Badge(symbol: task.recurrence == nil ? "clock" : nil, text: next, tint: DS.ink3) }
            }
        }
        if task.recurrence != nil {
            Toggle("Repeat", isOn: Binding(get: { task.enabled }, set: { var t = task; t.enabled = $0; board.update(t) }))
                .toggleStyle(SquadSwitch(alone: true)).help(task.enabled ? "Pause this repeating task" : "Resume this repeating task")
        } else if task.status == .done || task.status == .failed {
            Text(task.updatedAt, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(DS.ink3)
        }
    }

    private func approval(_ a: Approval, _ s: AgentSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink)
            Text(a.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2).lineLimit(expanded ? 14 : 4)
                .padding(9).frame(maxWidth: .infinity, alignment: .leading).well(radius: 9)
            HStack(spacing: 6) {
                Button("Approve") { s.resolveApproval(true) }.buttonStyle(.pill(.primary, small: true))
                Button("Deny") { s.resolveApproval(false) }.buttonStyle(.pill(.secondary, small: true))
            }
        }
        .padding(.leading, 35)
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !task.notes.isEmpty, task.notes != task.title {
                Text(task.notes).font(.system(size: 12)).foregroundStyle(DS.ink2).textSelection(.enabled)
            }
            if let r = task.lastResult {
                Text(r).font(.system(size: 12)).foregroundStyle(task.status == .failed ? DS.red : DS.ink).lineLimit(16).textSelection(.enabled)
            }
            ForEach(Array(task.history.prefix(5).enumerated()), id: \.offset) { _, run in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: run.ok ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 9.5)).foregroundStyle(run.ok ? DS.green : DS.red)
                    Text("\(TaskItem.short(run.at)) · \(run.result)").font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 35)
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if board.live[task.id] != nil {
                Button { board.stop(task.id) } label: { Image(systemName: "stop.fill") }.buttonStyle(.icon(24)).help("Stop")
            } else {
                Button { board.run(task.id) } label: { Image(systemName: "play.fill") }.buttonStyle(.icon(24))
                    .help("Run now\(task.agent == nil ? " (with \(crew.chief.name))" : "")")
                if task.status != .done {
                    Button { board.move(task.id, to: .done) } label: { Image(systemName: "checkmark") }.buttonStyle(.icon(24)).help("Mark done")
                }
            }
            Menu { menuItems } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("More actions")
        }
        .transition(.opacity)
    }

    @ViewBuilder private var menuItems: some View {
        let running = board.live[task.id] != nil
        if running { Button("Stop") { board.stop(task.id) } } else {
            Button("Run now") { board.run(task.id) }
            Menu("Assign to") {
                ForEach(crew.agents) { a in Button(a.name) { board.assign(task.id, to: a.id) } }
                Divider()
                Button("Nobody (my to-do)") { board.assign(task.id, to: nil) }
            }
        }
        Menu("Schedule") {
            Button("In 1 hour") { sched(["run_at": "in 60m"]) }
            Button("Tomorrow 9:00") { sched(["run_at": tomorrowAt9]) }
            Button("Every hour") { sched(["every_minutes": 60]) }
            Button("Every day at 9:00") { sched(["daily_at": "09:00"]) }
            Button("Weekdays at 9:00") { sched(["daily_at": "09:00", "weekdays": [2, 3, 4, 5, 6]]) }
            Divider()
            Button("Clear schedule") { var t = task; t.runAt = nil; t.recurrence = nil; t.nextRun = nil; t.status = t.agentID == nil ? .inbox : .todo; board.update(t) }
        }
        Menu("Priority") {
            ForEach(TaskItem.Priority.allCases, id: \.self) { p in Button(p.rawValue.capitalized) { var t = task; t.priority = p; board.update(t) } }
        }
        if let gid = task.history.first?.undoGroup, UndoJournal.shared.canUndo(gid) {
            Button("Undo this run's file changes") { undid = UndoJournal.shared.undo(gid) }
        }
        if task.status == .done { Button("Reopen") { board.reopen(task.id) } }
        else if !running { Button("Mark done") { board.move(task.id, to: .done) } }
        Divider()
        Button("Delete", role: .destructive) { board.remove(task.id) }
    }

    private var tomorrowAt9: String {
        let d = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d) + " 09:00"
    }

    private func sched(_ input: [String: Any]) {
        var t = task
        t.runAt = nil; t.recurrence = nil; t.nextRun = nil
        _ = TaskBoard.applySchedule(&t, input)
        if t.agentID == nil { t.agentID = Crew.shared.chief.id }
        t.status = .scheduled
        board.update(t)
    }
}

struct Badge: View {
    var symbol: String?
    var text: String
    var tint: Color
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold)) }
            Text(text).font(.system(size: 10.5, weight: .medium)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6).frame(height: 19)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.board))
    }
}

// MARK: Composer

struct TaskComposer: View {
    var onClose: () -> Void
    @ObservedObject var crew = Crew.shared
    @State private var title = ""
    @State private var notes = ""
    @State private var agentID: String? = Crew.shared.chief.id
    @State private var when = 0                     // 0 now, 1 later, 2 repeat, 3 no time
    @State private var at = Date().addingTimeInterval(3600)
    @State private var repeatKind = 1               // 0 every N min, 1 daily, 2 chosen weekdays
    @State private var everyMinutes = 60
    @State private var timeOfDay = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    @State private var priority: TaskItem.Priority = .normal
    @FocusState private var focused: Bool

    private var ready: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty && !(when == 2 && repeatKind == 2 && weekdays.isEmpty) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("What needs doing?", text: $title).textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .medium)).tracking(-0.2).focused($focused)
                    .onSubmit(add)
                Button { onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.icon(26)).help("Close")
            }
            TextField("Brief for the agent (optional) — details, files, links, what done looks like", text: $notes, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...4)
                .padding(9).well(radius: DS.rControl)
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Text("Who").text(.caption, DS.ink3)
                    WhoChip(label: "Me", agent: nil, on: agentID == nil) { agentID = nil }
                    ForEach(crew.agents) { a in WhoChip(label: a.name, agent: a, on: agentID == a.id) { agentID = a.id } }
                }
                Spacer()
                PillTabs(selection: $priority, options: TaskItem.Priority.allCases.map { ($0, $0.rawValue.capitalized) }, small: true)
            }
            HStack(spacing: 10) {
                Text("When").text(.caption, DS.ink3)
                PillTabs(selection: $when, options: [(0, "Now"), (1, "Later"), (2, "Repeat"), (3, "No time")], small: true)
                if when == 1 { DatePicker("", selection: $at).labelsHidden() }
                if when == 2 {
                    Picker("", selection: $repeatKind) { Text("Every…").tag(0); Text("Daily").tag(1); Text("Weekdays").tag(2) }
                        .pill()
                    if repeatKind == 0 {
                        Stepper(value: $everyMinutes, in: 5...1440, step: everyMinutes < 60 ? 5 : 30) {
                            Text(everyMinutes % 60 == 0 ? "\(everyMinutes / 60)h" : "\(everyMinutes)m").font(.system(size: 12, design: .monospaced))
                        }
                    } else {
                        DatePicker("", selection: $timeOfDay, displayedComponents: .hourAndMinute).labelsHidden()
                    }
                    if repeatKind == 2 {
                        HStack(spacing: 3) {
                            ForEach(1...7, id: \.self) { d in
                                let on = weekdays.contains(d)
                                Button { if on { weekdays.remove(d) } else { weekdays.insert(d) } } label: {
                                    Text(["S", "M", "T", "W", "T", "F", "S"][d - 1]).font(.system(size: 10.5, weight: .semibold))
                                        .frame(width: 20, height: 20)
                                        .foregroundStyle(on ? .white : DS.ink2)
                                        .background(Circle().fill(on ? DS.accent : DS.ink.opacity(0.06)))
                                }.buttonStyle(.plain).accessibilityLabel(Calendar.current.weekdaySymbols[d - 1]).accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    }
                }
                Spacer()
                Button(when == 0 && agentID != nil ? "Start" : "Add", action: add)
                    .buttonStyle(.pill(.primary))
                .disabled(!ready)
            }
        }
        .padding(16)
        .background(shape.fill(DS.tile).shadow(color: .black.opacity(0.06), radius: 16, y: 6))
        .overlay(shape.strokeBorder(DS.line, lineWidth: 1))
        .onAppear { focused = true }
    }

    private func add() {
        let t0 = title.trimmingCharacters(in: .whitespaces)
        guard ready else { return }
        var t = TaskItem(title: t0, notes: notes, agentID: agentID, priority: priority)
        let hm: String = { let c = Calendar.current.dateComponents([.hour, .minute], from: timeOfDay); return String(format: "%02d:%02d", c.hour ?? 9, c.minute ?? 0) }()
        switch when {
        case 1: t.runAt = at
        case 2:
            switch repeatKind {
            case 0: t.recurrence = .init(everyMinutes: everyMinutes)
            case 1: t.recurrence = .init(dailyAt: hm)
            default: t.recurrence = .init(dailyAt: hm, weekdays: Array(weekdays))
            }
        default: break
        }
        t.status = agentID == nil ? .inbox : .todo
        t.createdBy = "You"
        TaskBoard.shared.add(t)
        if when == 0, agentID != nil { TaskBoard.shared.run(t.id) }
        title = ""; notes = ""
        onClose()
    }
}


/// A selectable person in the task composer: an avatar and a name in a capsule.
private struct WhoChip: View {
    let label: String
    let agent: AgentProfile?
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let agent { AgentAvatar(agent: agent, size: 16) } else { Image(systemName: "person.fill").font(.system(size: 9)).frame(width: 16, height: 16) }
                Text(label).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(on ? DS.ink : DS.ink2)
            .padding(.leading, 4).padding(.trailing, 9).frame(height: 24)
            .background(Capsule(style: .continuous).fill(on ? DS.tile : DS.ink.opacity(0.04)))
            .overlay(Capsule(style: .continuous).strokeBorder(on ? DS.accent.opacity(0.7) : .clear, lineWidth: 1.2))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        .animation(Motion.snap, value: on)
    }
}
