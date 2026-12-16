import AppKit
import SwiftUI

/// The top of the dashboard: a greeting, a row of live summary cards (crew, background hands, Rewind, access) and the
/// routines Friday has learned. Everything shown is read from the running app, nothing is sample data.
struct DashboardGreeting: View {
    var subtitle: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            PageTitle(eyebrow: ctx.date.formatted(.dateTime.weekday(.wide).day().month(.wide)),
                      title: Self.greeting(ctx.date) + ".", subtitle: subtitle)
        }
    }

    /// Screenshot runs use a placeholder name instead of the real account name.
    nonisolated(unsafe) static var nameOverride: String?

    static func greeting(_ d: Date) -> String {
        let h = Calendar.current.component(.hour, from: d)
        let part = h < 5 ? "Good night" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        // The name set in Settings › Personality ("Call me"), else the first name on the Mac account.
        let callMe = Personality.shared.callMe.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = nameOverride ?? (callMe.isEmpty ? NSFullUserName().split(separator: " ").first.map(String.init) ?? "" : callMe)
        return name.isEmpty ? part : "\(part), \(name)"
    }
}

struct DashboardTiles: View {
    @ObservedObject var crew = Crew.shared
    @ObservedObject var hands = HandsStats.shared
    @ObservedObject var undo = UndoJournal.shared
    @ObservedObject var access = AccessModel.shared
    @State private var undoNote = ""

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            crewTile
            handsTile
            rewindTile
            accessTile
        }
        .onAppear { access.refreshPermissions(); access.refreshFootprint() }
    }

    private var crewTile: some View {
        let busy = crew.sessions.filter(\.isBusy)
        return StatCard(label: "Crew", symbol: "person.2", value: "\(busy.count)", unit: busy.count == 1 ? "working" : "working",
                        detail: busy.first.map { "\($0.agent.name) · \($0.title.isEmpty ? "on a task" : $0.title)" } ?? "\(crew.agents.count) agents ready",
                        live: !busy.isEmpty,
                        action: { ChatWindowController.shared.go(.agents) }) {
            HStack(spacing: -5) {
                ForEach(crew.agents.prefix(5)) { a in
                    AgentAvatar(agent: a, phase: busy.contains { $0.agent.id == a.id } ? .acting : .idle, size: 20)
                        .overlay(Circle().strokeBorder(DS.board, lineWidth: 2))
                }
            }
        }
    }

    private var handsTile: some View {
        let pct = Int((hands.share * 100).rounded())
        return StatCard(label: "In the background", symbol: "macwindow.on.rectangle",
                        value: hands.total == 0 ? "0" : "\(pct)", unit: hands.total == 0 ? "actions" : "%",
                        detail: hands.total == 0 ? "App actions show up here" : "\(hands.background) of \(hands.total) app actions left your screen alone",
                        progress: hands.total == 0 ? nil : hands.share, action: nil)
    }

    private var rewindTile: some View {
        let open = undo.groups.filter { !$0.undone && !$0.ops.isEmpty }
        let last = open.last
        let detail: String = {
            if !undoNote.isEmpty { return undoNote }
            guard let g = last else { return "Agent changes you can undo" }
            return "\(g.title.isEmpty ? "\(g.agentName)'s run" : g.title) · \(g.at.formatted(.relative(presentation: .named)))"
        }()
        return StatCard(label: "Rewind", symbol: "clock.arrow.circlepath",
                        value: "\(open.count)", unit: open.count == 1 ? "run" : "runs", detail: detail,
                        action: { ChatWindowController.shared.go(.files) }) {
            if let g = last {
                Button("Undo") { undoNote = undo.undo(g.id) }
                    .buttonStyle(.pill(.secondary, small: true))
                    .help("Undo \(g.agentName)'s last run (⌃⌥Z)")
            }
        }
    }

    private var accessTile: some View {
        let missing = access.permissions.filter { $0.state != .granted }.map { $0.name.components(separatedBy: " &").first ?? $0.name }
        return StatCard(label: "Access", symbol: "lock",
                        value: "\(access.grantedCount)", unit: "of \(access.permissions.count)",
                        detail: missing.isEmpty ? "All permissions granted" : "\(missing.joined(separator: ", ")) off",
                        progress: access.permissions.isEmpty ? nil : Double(access.grantedCount) / Double(access.permissions.count),
                        warn: !missing.isEmpty,
                        action: { ChatWindowController.shared.go(.settings, settingsTab: .permissions) })
    }
}

/// A summary board: a quiet label, a big number with its unit, and one line under it (BoardUI's stat widget).
private struct StatCard<Trailing: View>: View {
    let label: String
    let symbol: String
    let value: String
    let unit: String
    let detail: String
    var progress: Double? = nil
    var live = false
    var warn = false
    let action: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3)
                Text(label).text(.label)
                if live { StatusDot(color: DS.accent, pulse: true, size: 6) }
                if warn { StatusDot(color: DS.amber, size: 6) }
                Spacer(minLength: 4)
                trailing()
                if action != nil, Trailing.self == EmptyView.self {
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.ink3)
                        .opacity(hover ? 1 : 0).offset(x: hover ? 0 : -3, y: hover ? 0 : 3)
                }
            }
            .frame(height: 22)
            Spacer(minLength: 12)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).text(.number(30)).contentTransition(.numericText()).animation(Motion.soft, value: value)
                Text(unit).text(.caption)
            }
            if let progress {
                SegmentMeter(fraction: min(1, progress), segments: 20, tint: warn ? DS.amber : DS.accent, height: 6)
                    .padding(.top, 8).padding(.bottom, 2)
            }
            Text(detail).text(.caption, DS.ink3).lineLimit(1).padding(.top, 5)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 140, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous).fill(hover && action != nil ? DS.boardHover : DS.board))
        .contentShape(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous))
        .onHover { hover = $0 }
        .onTapGesture { action?() }
        .animation(Motion.snap, value: hover)
    }
}

extension StatCard where Trailing == EmptyView {
    init(label: String, symbol: String, value: String, unit: String, detail: String, progress: Double? = nil,
         live: Bool = false, warn: Bool = false, action: (() -> Void)?) {
        self.init(label: label, symbol: symbol, value: value, unit: unit, detail: detail, progress: progress, live: live, warn: warn, action: action) { EmptyView() }
    }
}

/// Learned routines, one click to run; and the way to teach a new one.
struct RoutinesStrip: View {
    @ObservedObject var routines = Routines.shared
    @ObservedObject var teach = Teach.shared
    @State private var running: String?
    @State private var result: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Learned skills", detail: "Show it once, \(Brand.appName) repeats it.") {
                Button { teach.start() } label: { Label("Teach by showing", systemImage: "record.circle") }
                    .buttonStyle(.pill(.ghost, small: true))
                    .help("Do a task once while \(Brand.appName) watches (⌃⌥W)")
            }
            if routines.all.isEmpty { emptyCard } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(routines.all) { r in routineCard(r) }
                }
            }
        }
    }

    private var emptyCard: some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(symbol: "hand.point.up.left", size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("Teach a skill by doing it once").text(.headline)
                Text("Press ⌃⌥W or say “watch this and learn”, do the task, then say “done”. It replays in seconds, without model calls.")
                    .text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Start teaching") { teach.start() }.buttonStyle(.pill(.primary))
        }
        .board(padding: 16)
    }

    private func routineCard(_ r: Routine) -> some View {
        HStack(spacing: 12) {
            Button {
                running = r.id
                Task {
                    let res = await routines.runAndRecord(r.id)
                    result[r.id] = res.ok ? "Done · \(res.background) of \(res.background + res.usedScreen) steps in the background" : "Stopped at step \((res.failedAt ?? 0) + 1)"
                    running = nil
                }
            } label: {
                ZStack {
                    Circle().fill(DS.accent).frame(width: 30, height: 30)
                    if running == r.id { ProgressView().controlSize(.small).tint(.white) }
                    else { Image(systemName: "play.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).offset(x: 1) }
                }
            }
            .buttonStyle(.plain).disabled(running != nil || !r.inputs.isEmpty).opacity(r.inputs.isEmpty ? 1 : 0.4)
            .help(r.inputs.isEmpty ? "Run now" : "Needs \(r.inputs.map(\.name).joined(separator: ", ")) — ask an agent to run it")
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).text(.headline).lineLimit(1)
                Text(result[r.id] ?? "\(r.steps.count) steps\(r.inputs.isEmpty ? "" : " · \(r.inputs.count) input\(r.inputs.count == 1 ? "" : "s")") · run \(r.runs) time\(r.runs == 1 ? "" : "s")")
                    .text(.caption, DS.ink3).lineLimit(1).contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .board(padding: 14)
    }
}
