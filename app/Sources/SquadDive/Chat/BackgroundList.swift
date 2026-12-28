import SwiftUI

/// Everything the squad is doing, waiting for or due to do, wherever it was asked.
@MainActor
final class Background {
    static let shared = Background()

    struct Job: Identifiable {
        let id: String
        let agent: AgentProfile
        let session: AgentSession
        var title: String
        var started: Date
        var stop: () -> Void
        /// The group it belongs to.
        var room: String?
    }

    /// What runs now: every busy session, and helpers that work for one that has already answered.
    var jobs: [Job] {
        var out: [Job] = [], seen: Set<ObjectIdentifier> = []
        for c in SubagentHub.shared.children where c.status == "running" {
            guard let owner = c.parent?.agent ?? Crew.shared.agents.first(where: { $0.id == c.session.agent.parentID }) else { continue }
            seen.insert(ObjectIdentifier(c.session))
            out.append(Job(id: c.id, agent: owner, session: c.session, title: c.name.firstUppercased, started: c.started, stop: { SubagentHub.shared.stop(c) }, room: c.parent?.groupID))
        }
        for s in Crew.shared.sessions where s.isBusy && !seen.contains(ObjectIdentifier(s)) {
            let who = Crew.shared.agents.first { $0.id == (s.agent.parentID ?? s.agent.id) } ?? s.agent
            out.append(Job(id: s.id.uuidString, agent: who, session: s, title: Self.title(of: s), started: Date().addingTimeInterval(-s.elapsed), stop: { s.cancel() }, room: s.groupID))
        }
        return out.sorted { $0.started < $1.started }
    }

    static func title(of s: AgentSession) -> String {
        if let id = s.groupID, let g = GroupChats.shared.room(id) { return "In \(g.title)" }
        if let w = widget(s.origin) { return w }
        let t = TaskBoard.shared.live.first { $0.value === s }.flatMap { TaskBoard.shared.task($0.key)?.title }
        // One opened from what was saved has only its title, "Morning report · Collect the numbers".
        if t == nil, s.lastCommand.isEmpty { return (s.title.hasPrefix(s.origin + " · ") ? String(s.title.dropFirst(s.origin.count + 3)) : s.title).firstUppercased }
        return (t ?? ConversationStore.title(from: s.lastCommand)).firstUppercased
    }

    /// The widget a run fills in, from where it came from ("Dashboard · Sales"). Its brief is between the board and the agent.
    static func widget(_ origin: String?) -> String? {
        let board = "Dashboard · "
        guard let o = origin, o.hasPrefix(board), o.count > board.count else { return nil }
        return String(o.dropFirst(board.count))
    }

    /// What a session is at, right now, in a few words.
    static func doing(_ s: AgentSession) -> String {
        if s.phase == .awaitingApproval { return "Waiting for your OK" }
        if let r = s.steps.last(where: { $0.state == .running }), r.kind != .thought { return r.title }
        if !s.liveText.isEmpty { return "Writing" }
        return s.steps.last { $0.kind == .tool }?.title ?? "Thinking"
    }

    /// Due later: everything on a clock.
    var later: [TaskItem] { TaskBoard.shared.tasks.filter { $0.enabled && $0.nextRun != nil && $0.status != .running }.sorted { $0.nextRun! < $1.nextRun! } }

    /// "9 AM" on the hour where clocks have twelve hours, "9:00" elsewhere.
    static func clock(_ d: Date, locale: Locale = .current) -> String {
        let twelve = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") ?? false
        guard twelve, Calendar.current.component(.minute, from: d) == 0 else { return d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)) }
        return d.formatted(Date.FormatStyle(locale: locale).hour())
    }

    static func when(_ t: TaskItem) -> String {
        if let r = t.recurrence, let at = r.dailyAt {
            let d = Calendar.current.date(bySettingHour: Int(at.prefix(2)) ?? 9, minute: Int(at.suffix(2)) ?? 0, second: 0, of: Date()) ?? Date()
            let time = clock(d)
            guard let w = r.weekdays, !w.isEmpty, w.count < 7 else { return "Every day at \(time)" }
            if Set(w) == [2, 3, 4, 5, 6] { return "Weekdays at \(time)" }
            return w.sorted().map { Calendar.current.shortWeekdaySymbols[max(0, min(6, $0 - 1))] }.joined(separator: ", ") + " at \(time)"
        }
        if let m = t.recurrence?.everyMinutes { return m == 1440 ? "Every day" : m % 1440 == 0 ? "Every \(m / 1440) days" : m == 60 ? "Every hour" : m % 60 == 0 ? "Every \(m / 60) hours" : "Every \(m) minutes" }
        return t.nextRun.map { TaskItem.short($0).firstUppercased } ?? ""
    }

    var line: String {
        let j = jobs, need = j.filter { $0.session.phase == .awaitingApproval }.count, run = j.count - need
        let parts = [run > 0 ? "\(run) running" : nil, need > 0 ? "\(need) need\(need == 1 ? "s" : "") you" : nil].compactMap { $0 }
        return parts.isEmpty ? "Nothing running" : parts.joined(separator: ", ")
    }

    func line(for a: AgentProfile) -> String {
        let mine = jobs.filter { $0.agent.id == a.id }
        if let w = mine.first(where: { $0.session.phase == .awaitingApproval }) { return "Needs your OK\(w.session.approval.map { ": \($0.title)" } ?? "")" }
        return mine.isEmpty ? "Ready when you are" : mine.count == 1 ? mine[0].title : "Doing \(mine.count) things"
    }

    /// The same in the pill over a chat, where there is less room.
    /// What somebody's face shows: asking comes before working.
    func phase(of id: String) -> AgentSession.Phase {
        let mine = jobs.filter { $0.agent.id == id }
        return mine.contains { $0.session.phase == .awaitingApproval } ? .awaitingApproval : mine.isEmpty ? .idle : .acting
    }

    func pill(for a: AgentProfile) -> String {
        let mine = jobs.filter { $0.agent.id == a.id }
        if mine.contains(where: { $0.session.phase == .awaitingApproval }) { return "" }
        return mine.isEmpty ? "" : mine.count == 1 ? "Working" : "Doing \(mine.count) things"
    }
}

extension String {
    var firstUppercased: String { prefix(1).uppercased() + dropFirst() }
}

/// "In the background", out of its button on the rail.
struct BackgroundList: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject private var crew = Crew.shared
    @ObservedObject private var hub = SubagentHub.shared
    @ObservedObject private var tasks = TaskBoard.shared

    var body: some View {
        let jobs = Background.shared.jobs, waiting = jobs.filter { $0.session.phase == .awaitingApproval }, now = jobs.filter { $0.session.phase != .awaitingApproval }
        let later = Background.shared.later
        VStack(alignment: .leading, spacing: 0) {
            Text("In the background").font(.system(size: 15, weight: .semibold)).tracking(-0.2).foregroundStyle(DS.ink).padding(.horizontal, 8).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !waiting.isEmpty {
                        head("Needs you")
                        ForEach(waiting) { j in
                            Button { open(j) } label: {
                                JobRow(title: j.session.approval?.title ?? j.title, detail: "Waiting for your OK", tiled: false) { AgentAvatar(agent: j.agent, phase: .awaitingApproval, size: 30) } trail: {
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(DS.ink2).frame(width: 30, height: 30)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !now.isEmpty {
                        head("Now")
                        ForEach(now) { j in
                            BackgroundRow(job: j, session: j.session).onTapGesture { open(j) }
                                .accessibilityAction { open(j) }
                        }
                    }
                    if !later.isEmpty {
                        head("Later")
                        ForEach(later.prefix(8)) { t in
                            JobRow(title: t.title, detail: Background.when(t), tiled: false) { AgentAvatar(agent: t.agent ?? crew.chief, size: 30) }
                                .onTapGesture { controller.go(.tasks) }
                                .contextMenu {
                                    Button("Do it now") { _ = TaskBoard.shared.run(t.id) }
                                    Button("Stop doing this", role: .destructive) { TaskBoard.shared.remove(t.id) }
                                }
                        }
                    }
                    if jobs.isEmpty, later.isEmpty {
                        Text("Nothing is running. Work you hand over shows here, and so does anything you ask for later or every day.")
                            .font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8).padding(.top, 9).padding(.bottom, 8)
                    }
                }
                .animation(Motion.row, value: jobs.map(\.id))
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 560).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 16).padding(.horizontal, 10).padding(.bottom, 10)
        .frame(width: 372, alignment: .leading)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel("In the background")
    }

    private func head(_ s: String) -> some View {
        Text(s).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink2).padding(.horizontal, 8).padding(.top, 13).padding(.bottom, 5)
    }

    private func open(_ j: Background.Job) {
        controller.over = nil
        // A helper asks on its own page; at work it shows with whoever it works for.
        if let r = j.room { controller.showGroup(r) } else if j.session.agent.parentID == nil || j.session.approval != nil { controller.show(run: j.session) } else { controller.look(at: j.agent.id) }
    }
}

private struct BackgroundRow: View {
    let job: Background.Job
    @ObservedObject var session: AgentSession
    var body: some View {
        JobRow(title: job.title, detail: Background.doing(session), tiled: false) { AgentAvatar(agent: job.agent, phase: .acting, size: 30) } trail: {
            RoundButton(symbol: "xmark", label: "Stop", action: job.stop)
        }
    }
}
