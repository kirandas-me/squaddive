import AppKit
import SwiftUI

// MARK: Board

struct TaskBoardView: View {
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared
    @State private var composing = false
    @State private var agentFilter: String?
    @State private var search = ""

    static let columns: [(TaskItem.Status, String, String, Color)] = [
        (.inbox, "Inbox", "tray", DS.ink3),
        (.todo, "To do", "circle.dashed", DS.ink3),
        (.scheduled, "Scheduled", "clock", DS.ink3),
        (.running, "Running", "circle.dotted.circle", DS.accent),
        (.needsYou, "Needs you", "hand.raised", DS.amber),
        (.done, "Done", "checkmark.circle", DS.green),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if composing {
                TaskComposer(onClose: { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { composing = false } })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            GeometryReader { geo in
                let n = CGFloat(Self.columns.count)
                let colWidth = max(200, (geo.size.width - (n - 1) * 12) / n)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Self.columns, id: \.0) { col in
                            TaskColumn(status: col.0, title: col.1, symbol: col.2, accent: col.3,
                                       tasks: filtered(board.column(col.0)), width: colWidth)
                        }
                    }
                    .frame(height: geo.size.height)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 40).padding(.bottom, 16)
        .frame(minWidth: 560, minHeight: 420)
    }

    private func filtered(_ list: [TaskItem]) -> [TaskItem] {
        list.filter { t in
            (agentFilter == nil || t.agentID == agentFilter) &&
            (search.isEmpty || t.title.localizedCaseInsensitiveContains(search) || t.notes.localizedCaseInsensitiveContains(search))
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Tasks").text(.title)
                Text("\(board.openCount) open · \(board.live.count) running · \(board.column(.scheduled).count) scheduled")
                    .text(.body, DS.ink2).contentTransition(.numericText())
            }
            .padding(.leading, 4)
            Spacer(minLength: 20)
            // Crew avatars: click to filter, drop a card on one to assign it.
            HStack(spacing: 6) {
                ForEach(crew.agents) { a in
                    AgentDropAvatar(agent: a, selected: agentFilter == a.id,
                                    busy: board.live.values.contains { $0.agent.id == a.id }) {
                        agentFilter = agentFilter == a.id ? nil : a.id
                    }
                }
            }
            SearchField(prompt: "Search tasks", text: $search).frame(width: 180)
            Button { withAnimation(Motion.soft) { composing.toggle() } } label: { Label("New task", systemImage: "plus") }
                .buttonStyle(.pill(.primary))
        }
    }
}

struct AgentDropAvatar: View {
    let agent: AgentProfile
    var selected: Bool
    var busy: Bool
    var onTap: () -> Void
    @State private var targeted = false

    var body: some View {
        AgentAvatar(agent: agent, phase: busy ? .acting : .idle, size: 24)
            .padding(3)
            .background(Circle().fill(selected || targeted ? DS.tile : .clear))
            .overlay(Circle().strokeBorder(selected || targeted ? DS.accent.opacity(0.8) : .clear, lineWidth: 1.2))
            .scaleEffect(targeted ? 1.2 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: targeted)
            .onTapGesture(perform: onTap)
            .help("\(agent.name) — click to filter, drop a task here to assign")
            .dropDestination(for: String.self) { ids, _ in
                ids.forEach { TaskBoard.shared.assign($0, to: agent.id) }
                if !ids.isEmpty { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
                return !ids.isEmpty
            } isTargeted: { targeted = $0 }
    }
}

// MARK: Column

struct TaskColumn: View {
    let status: TaskItem.Status
    let title: String
    let symbol: String
    let accent: Color
    let tasks: [TaskItem]
    var width: CGFloat = 236
    @State private var targeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(accent)
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink)
                Text("\(tasks.count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3)
                    .contentTransition(.numericText())
                Spacer()
            }
            .padding(.horizontal, 4).frame(height: 22)
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 9) {
                    ForEach(tasks) { t in TaskCard(task: t).draggable(t.id) }
                    if tasks.isEmpty {
                        Text(emptyHint).font(.system(size: 11.5)).foregroundStyle(DS.ink3)
                            .frame(maxWidth: .infinity).padding(.vertical, 22)
                            .overlay(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous)
                                .strokeBorder(DS.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .padding(10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(shape.fill(targeted ? DS.boardHover : DS.board))
        .overlay(shape.strokeBorder(targeted ? DS.accent.opacity(0.6) : .clear, lineWidth: 1.2))
        .animation(.easeOut(duration: 0.15), value: targeted)
        .dropDestination(for: String.self) { ids, _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { ids.forEach { TaskBoard.shared.move($0, to: status) } }
            if !ids.isEmpty { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
            return !ids.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private var emptyHint: String {
        switch status {
        case .inbox: return "Unassigned to-dos land here"
        case .todo: return "Assigned, ready to run"
        case .scheduled: return "Timed and recurring work"
        case .running: return "Drop a task here to start it"
        case .needsYou: return "Approvals and blockers"
        default: return "Finished work"
        }
    }
}

// MARK: Card

struct TaskCard: View {
    let task: TaskItem
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared
    @State private var hover = false
    @State private var expanded = false

    var body: some View {
        let agent = task.agent
        let session = board.live[task.id]
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                if let agent { AgentAvatar(agent: agent, phase: session?.phase ?? .idle, size: 18) }
                else { Circle().strokeBorder(DS.lineStrong, style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2])).frame(width: 16, height: 16).padding(1) }
                Text(task.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink)
                    .lineLimit(expanded ? 6 : 2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if task.priority == .high { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(DS.amber).padding(.top, 3) }
            }
            if !task.notes.isEmpty, task.notes != task.title {
                Text(task.notes).font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                    .lineLimit(expanded ? 12 : 2).fixedSize(horizontal: false, vertical: true)
            }
            if let s = session, s.isBusy {
                if let a = s.approval, s.phase == .awaitingApproval {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(a.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.amber)
                        Text(a.detail).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink2).lineLimit(4)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading).well(radius: 8)
                        HStack(spacing: 6) {
                            Button("Approve") { s.resolveApproval(true) }.buttonStyle(.pill(.primary, small: true))
                            Button("Deny") { s.resolveApproval(false) }.buttonStyle(.pill(.secondary, small: true))
                        }
                    }
                } else {
                    ShimmerText(text: s.steps.last(where: { $0.state == .running })?.title ?? (s.note.isEmpty ? "Working…" : s.note),
                                font: .system(size: 10.5, weight: .medium, design: .monospaced), base: DS.ink2)
                }
            } else if let r = task.lastResult, task.status == .done || task.status == .failed || (expanded && task.recurrence != nil) {
                Text(r).font(.system(size: 11))
                    .foregroundStyle(task.status == .failed ? DS.red : DS.ink2)
                    .lineLimit(expanded ? 12 : 3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(alignment: .bottom, spacing: 6) {
                FlowLayout(spacing: 4) {
                if let sched = task.scheduleLabel {
                    Badge(symbol: task.recurrence != nil ? "repeat" : "clock", text: task.status == .scheduled ? (task.nextRun.map(TaskItem.short) ?? sched) : sched, tint: DS.ink2)
                    if task.recurrence != nil, task.status == .scheduled { Badge(symbol: nil, text: task.recurrence!.label, tint: DS.ink3) }
                }
                if let n = agent?.name { Badge(symbol: nil, text: n, tint: DS.ink3) }
                }
                Spacer(minLength: 0)
                if hover { actions }
            }
            if expanded, !task.history.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(task.history.prefix(5).enumerated()), id: \.offset) { _, run in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: run.ok ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 9))
                                .foregroundStyle(run.ok ? DS.green : DS.red)
                            Text("\(TaskItem.short(run.at)) · \(run.result)").font(.system(size: 10.5))
                                .foregroundStyle(DS.ink2).lineLimit(2)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(shape.fill(hover ? DS.tileHover : DS.tile)
            .shadow(color: .black.opacity(hover ? 0.07 : 0.035), radius: hover ? 8 : 1.5, y: hover ? 3 : 1))
        .overlay(shape.strokeBorder(borderColor(session), lineWidth: 1))
        .overlay(BorderBeam(shape: shape, colors: session?.phase == .awaitingApproval ? [DS.amber, .white, DS.amber] : [DS.accent, .white, DS.accent],
                            intensity: session?.isBusy == true ? 0.6 : 0, speed: 0.5, lineWidth: 1))
        .offset(y: hover ? -1 : 0)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hover)
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { expanded.toggle() } }
        .contextMenu { menuItems }
    }

    private func borderColor(_ s: AgentSession?) -> Color {
        if s?.phase == .awaitingApproval { return DS.amber.opacity(0.5) }
        if task.status == .failed { return DS.red.opacity(0.5) }
        return DS.line
    }

    private var actions: some View {
        HStack(spacing: 4) {
            if task.status != .running && task.status != .needsYou {
                Button { board.run(task.id) } label: { Image(systemName: "play.fill") }.buttonStyle(IconButton())
                    .help("Run now\(task.agent == nil ? " (with Friday)" : "")")
            } else if let s = board.live[task.id] {
                Button { s.cancel() } label: { Image(systemName: "stop.fill") }.buttonStyle(IconButton()).help("Stop")
            }
            Menu { menuItems } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18).help("More actions")
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Run now") { board.run(task.id) }
        Menu("Assign to") {
            ForEach(crew.agents) { a in Button(a.name) { board.assign(task.id, to: a.id) } }
            Divider()
            Button("Nobody (my to-do)") { board.assign(task.id, to: nil) }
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
            Button("Undo this run's file changes") { _ = UndoJournal.shared.undo(gid) }
        }
        Button(task.status == .done ? "Reopen" : "Mark done") { board.move(task.id, to: task.status == .done ? .todo : .done) }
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

struct IconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.ink)
            .frame(width: 18, height: 18).background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.25 : 0.12)))
    }
}

struct CardButton: ButtonStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.45 : 0.28)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.6), lineWidth: 0.7))
    }
}

// MARK: Composer

struct TaskComposer: View {
    var onClose: () -> Void
    @ObservedObject var crew = Crew.shared
    @State private var title = ""
    @State private var notes = ""
    @State private var agentID: String? = "friday"
    @State private var when = 0                     // 0 now, 1 later, 2 repeat, 3 no time
    @State private var at = Date().addingTimeInterval(3600)
    @State private var repeatKind = 1               // 0 every N min, 1 daily, 2 chosen weekdays
    @State private var everyMinutes = 60
    @State private var timeOfDay = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    @State private var priority: TaskItem.Priority = .normal
    @FocusState private var focused: Bool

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
                        .labelsHidden().frame(width: 100)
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
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Spacer()
                Button(when == 0 && agentID != nil ? "Start" : "Add", action: add)
                    .buttonStyle(.pill(.primary))
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .background(shape.fill(DS.tile).shadow(color: .black.opacity(0.06), radius: 16, y: 6))
        .overlay(shape.strokeBorder(DS.line, lineWidth: 1))
        .onAppear { focused = true }
    }

    private func add() {
        let t0 = title.trimmingCharacters(in: .whitespaces)
        guard !t0.isEmpty else { return }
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
        .buttonStyle(.plain)
        .animation(Motion.snap, value: on)
    }
}
