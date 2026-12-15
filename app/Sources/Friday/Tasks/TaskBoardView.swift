import AppKit
import SwiftUI

@MainActor
final class TaskBoardWindowController {
    private var window: NSWindow?
    var frame: NSRect? { window?.frame }
    func close() { window?.orderOut(nil) }
    var isVisible: Bool { window?.isVisible ?? false }

    func toggle() { isVisible ? close() : show() }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1460, height: 800),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.backgroundColor = .clear
            w.minSize = NSSize(width: 880, height: 520)
            w.title = "Mission Control"
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            let host = NSHostingView(rootView: TaskBoardView())
            host.sizingOptions = []
            host.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: effect.leadingAnchor), host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                host.topAnchor.constraint(equalTo: effect.topAnchor), host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            w.contentView = effect
            // Center on first open; afterwards the saved frame (if any) wins.
            if let screen = NSScreen.main {
                let vf = screen.visibleFrame
                let size = NSSize(width: min(1460, vf.width - 40), height: min(800, vf.height - 40))
                w.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: false)
            }
            w.setFrameAutosaveName("FridayMissionControl")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: Board

struct TaskBoardView: View {
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared
    @State private var composing = false
    @State private var agentFilter: String?
    @State private var search = ""

    static let columns: [(TaskItem.Status, String, String, Color)] = [
        (.inbox, "Inbox", "tray", Color.primary.opacity(0.55)),
        (.todo, "To Do", "circle", Color.primary.opacity(0.55)),
        (.scheduled, "Scheduled", "clock", Color.primary.opacity(0.55)),
        (.running, "Running", "bolt.fill", Palette.accent),
        (.needsYou, "Needs You", "hand.raised.fill", Palette.amber),
        (.done, "Done", "checkmark", Color.primary.opacity(0.55)),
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
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 16)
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
            Image(systemName: "rectangle.3.group").font(.system(size: 20, weight: .medium)).foregroundStyle(Color.primary.opacity(0.8))
            VStack(alignment: .leading, spacing: 1) {
                Text("Tasks").font(.system(size: 20, weight: .semibold, design: .rounded))
                Text("\(board.openCount) open · \(board.live.count) running · \(board.column(.scheduled).count) scheduled")
                    .font(.system(size: 11.5, design: .rounded)).foregroundStyle(Color.primary.opacity(0.5))
            }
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
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.primary.opacity(0.5))
                TextField("Search", text: $search).textFieldStyle(.plain).font(.system(size: 12.5)).frame(width: 130)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { composing.toggle() } } label: {
                Label("New task", systemImage: "plus")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Palette.accent.opacity(0.22)))
            }
            .buttonStyle(.plain)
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
            .background(Circle().fill(agent.tint.opacity(selected || targeted ? 0.3 : 0)))
            .overlay(Circle().strokeBorder(agent.tint.opacity(selected || targeted ? 0.9 : 0), lineWidth: 1.2))
            .scaleEffect(targeted ? 1.2 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: targeted)
            .onTapGesture(perform: onTap)
            .help("\(agent.name) — click to filter, drop a task here to assign")
            .dropDestination(for: String.self) { ids, _ in
                ids.forEach { TaskBoard.shared.assign($0, to: agent.id) }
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
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                Text(title.uppercased()).font(.system(size: 11, weight: .bold, design: .rounded)).kerning(1).foregroundStyle(Color.primary.opacity(0.85))
                Text("\(tasks.count)").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(Color.primary.opacity(0.5))
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.primary.opacity(0.08)))
                Spacer()
            }
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 9) {
                    ForEach(tasks) { t in TaskCard(task: t).draggable(t.id) }
                    if tasks.isEmpty {
                        Text(emptyHint).font(.system(size: 11, design: .rounded)).foregroundStyle(Color.primary.opacity(0.3))
                            .frame(maxWidth: .infinity).padding(.vertical, 18)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .padding(12)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(shape.fill(Color.primary.opacity(targeted ? 0.07 : 0.03)))
        .overlay(shape.strokeBorder(targeted ? Palette.accent.opacity(0.7) : Color.primary.opacity(0.07), lineWidth: targeted ? 1.4 : 0.7))
        .animation(.easeOut(duration: 0.15), value: targeted)
        .dropDestination(for: String.self) { ids, _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { ids.forEach { TaskBoard.shared.move($0, to: status) } }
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
        let tint = agent?.tint ?? Color.primary.opacity(0.6)
        let session = board.live[task.id]
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                if session?.isBusy == true { FridayOrb(phase: session!.phase, size: 18) }
                else if let agent { Circle().fill(agent.tint).frame(width: 7, height: 7).padding(.top, 5).padding(.horizontal, 3) }
                else { Circle().strokeBorder(Color.primary.opacity(0.35), lineWidth: 1).frame(width: 8, height: 8).padding(.top, 5).padding(.horizontal, 3) }
                Text(task.title).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
                    .lineLimit(expanded ? 6 : 2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if task.priority == .high { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(Palette.amber) }
            }
            if !task.notes.isEmpty, task.notes != task.title {
                Text(task.notes).font(.system(size: 11, design: .rounded)).foregroundStyle(Color.primary.opacity(0.55))
                    .lineLimit(expanded ? 12 : 2).fixedSize(horizontal: false, vertical: true)
            }
            if let s = session, s.isBusy {
                if let a = s.approval, s.phase == .awaitingApproval {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(a.title).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(Palette.amber)
                        Text(a.detail).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.primary.opacity(0.75)).lineLimit(4)
                        HStack(spacing: 6) {
                            Button("Approve") { s.resolveApproval(true) }.buttonStyle(CardButton(tint: Palette.amber))
                            Button("Deny") { s.resolveApproval(false) }.buttonStyle(CardButton(tint: Color.primary.opacity(0.5)))
                        }
                    }
                } else {
                    ShimmerText(text: s.steps.last(where: { $0.state == .running })?.title ?? (s.note.isEmpty ? "Working…" : s.note),
                                font: .system(size: 10.5, weight: .medium, design: .monospaced), base: Color.primary.opacity(0.6))
                }
            } else if let r = task.lastResult, task.status == .done || task.status == .failed || (expanded && task.recurrence != nil) {
                Text(r).font(.system(size: 11, design: .rounded))
                    .foregroundStyle(task.status == .failed ? Palette.red.opacity(0.9) : Color.primary.opacity(0.7))
                    .lineLimit(expanded ? 12 : 3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(alignment: .bottom, spacing: 6) {
                FlowLayout(spacing: 4) {
                if let sched = task.scheduleLabel {
                    Badge(symbol: task.recurrence != nil ? "repeat" : "clock", text: task.status == .scheduled ? (task.nextRun.map(TaskItem.short) ?? sched) : sched, tint: Color.primary.opacity(0.6))
                    if task.recurrence != nil, task.status == .scheduled { Badge(symbol: nil, text: task.recurrence!.label, tint: Color.primary.opacity(0.5)) }
                }
                if let n = agent?.name { Badge(symbol: nil, text: n, tint: Color.primary.opacity(0.6)) }
                }
                Spacer(minLength: 0)
                if hover { actions }
            }
            if expanded, !task.history.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(task.history.prefix(5).enumerated()), id: \.offset) { _, run in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: run.ok ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 9))
                                .foregroundStyle(run.ok ? Palette.mint : Palette.red)
                            Text("\(TaskItem.short(run.at)) · \(run.result)").font(.system(size: 10, design: .rounded))
                                .foregroundStyle(Color.primary.opacity(0.55)).lineLimit(2)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(shape.fill(Color.primary.opacity(hover ? 0.07 : 0.045)))
        .overlay(shape.strokeBorder(borderColor(session).opacity(hover ? 0.35 : 0.18), lineWidth: 0.7))
        .overlay(BorderBeam(shape: shape, colors: session?.phase == .awaitingApproval ? [Palette.amber, .white, Palette.amber] : [Palette.accent, .white, Palette.accent],
                            intensity: session?.isBusy == true ? 0.7 : 0, speed: 0.5, lineWidth: 1))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hover)
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { expanded.toggle() } }
        .contextMenu { menuItems }
    }

    private func borderColor(_ s: AgentSession?) -> Color {
        if s?.phase == .awaitingApproval { return Palette.amber }
        if task.status == .failed { return Palette.red }
        return .primary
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
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)) }
            Text(text).font(.system(size: 9.5, weight: .semibold, design: .rounded)).lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
    }
}

struct IconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 9, weight: .bold)).foregroundStyle(Color.primary.opacity(0.85))
            .frame(width: 18, height: 18).background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.25 : 0.12)))
    }
}

struct CardButton: ButtonStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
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
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("What needs doing?", text: $title).textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .light, design: .rounded)).focused($focused)
                    .onSubmit(add)
                Button { onClose() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Color.primary.opacity(0.5)).help("Close")
            }
            TextField("Brief for the agent (optional) — details, files, links, what done looks like", text: $notes, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12.5, design: .rounded)).lineLimit(1...4)
                .padding(8).background(RoundedRectangle(cornerRadius: 9).fill(Palette.well))
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Text("Who").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.5))
                    Button { agentID = nil } label: {
                        Text("Me").font(.system(size: 11, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Color.primary.opacity(agentID == nil ? 0.25 : 0.06)))
                    }.buttonStyle(.plain)
                    ForEach(crew.agents) { a in
                        Button { agentID = a.id } label: {
                            Text(a.name).font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(Color.primary.opacity(agentID == a.id ? 0.18 : 0.05)))
                                .overlay(Capsule().strokeBorder(agentID == a.id ? a.tint : Color.primary.opacity(0.12), lineWidth: agentID == a.id ? 1.2 : 0.7))
                        }.buttonStyle(.plain)
                    }
                }
                Spacer()
                Picker("", selection: $priority) { ForEach(TaskItem.Priority.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 190)
            }
            HStack(spacing: 10) {
                Text("When").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.5))
                Picker("", selection: $when) { Text("Now").tag(0); Text("Later").tag(1); Text("Repeat").tag(2); Text("No time").tag(3) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 260)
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
                                    Text(["S", "M", "T", "W", "T", "F", "S"][d - 1]).font(.system(size: 10.5, weight: .bold))
                                        .frame(width: 20, height: 20)
                                        .background(Circle().fill(on ? Palette.violet.opacity(0.5) : Color.primary.opacity(0.07)))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Spacer()
                Button(action: add) {
                    Text(when == 0 && agentID != nil ? "Start" : "Add")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .background(Capsule().fill(Palette.cyan.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .background(shape.fill(Color.primary.opacity(0.06)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.7))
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
