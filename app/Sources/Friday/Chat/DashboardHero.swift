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

    static func greeting(_ d: Date) -> String {
        let h = Calendar.current.component(.hour, from: d)
        let part = h < 5 ? "Good night" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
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
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 16) {
            crewTile
            handsTile
            rewindTile
            accessTile
        }
        .onAppear { access.refreshPermissions(); access.refreshFootprint() }
    }

    private var crewTile: some View {
        let busy = crew.sessions.filter(\.isBusy)
        return StatCard(label: "Crew", symbol: "person.2.fill", tint: AppleStyle.blue,
                        value: "\(busy.count)", unit: "working",
                        detail: busy.first.map { "\($0.agent.name) · \($0.title.isEmpty ? "on a task" : $0.title)" } ?? "\(crew.agents.count) agents ready",
                        action: { ChatWindowController.shared.go(.agents) })
    }

    private var handsTile: some View {
        let pct = Int((hands.share * 100).rounded())
        return StatCard(label: "In the background", symbol: "macwindow.on.rectangle", tint: AppleStyle.green,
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
        return StatCard(label: "Rewind", symbol: "clock.arrow.circlepath", tint: AppleStyle.orange,
                        value: "\(open.count)", unit: open.count == 1 ? "run" : "runs", detail: detail,
                        action: { ChatWindowController.shared.go(.files) }) {
            if let g = last {
                Button { undoNote = undo.undo(g.id) } label: { Text("Undo").font(.system(size: 12, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(AppleStyle.orange)
                    .help("Undo \(g.agentName)'s last run (⌃⌥Z)")
            }
        }
    }

    private var accessTile: some View {
        let missing = access.permissions.filter { $0.state != .granted }.map { $0.name.components(separatedBy: " &").first ?? $0.name }
        return StatCard(label: "Access", symbol: "lock.fill", tint: AppleStyle.indigo,
                        value: "\(access.grantedCount)", unit: "of \(access.permissions.count)",
                        detail: missing.isEmpty ? "All permissions granted" : "\(missing.joined(separator: ", ")) off",
                        action: { ChatWindowController.shared.go(.settings, settingsTab: .permissions) })
    }
}

/// A Health-style summary card: tinted label on top, a big number, one quiet line under it.
private struct StatCard<Trailing: View>: View {
    let label: String
    let symbol: String
    let tint: Color
    let value: String
    let unit: String
    let detail: String
    var progress: Double? = nil
    let action: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(label).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                trailing()
                if action != nil, Trailing.self == EmptyView.self {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(tint)
            Spacer(minLength: 14)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 34, weight: .semibold, design: .rounded)).contentTransition(.numericText())
                Text(unit).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
            if let progress {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(tint).frame(width: max(4, g.size.width * min(1, progress)))
                    }
                }
                .frame(height: 4).padding(.top, 6).padding(.bottom, 2)
                .animation(.spring(response: 0.6, dampingFraction: 0.9), value: progress)
            }
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 3)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 148, maxHeight: 148, alignment: .topLeading)
        .appleCard(hover: hover && action != nil)
        .contentShape(RoundedRectangle(cornerRadius: AppleStyle.radius, style: .continuous))
        .onHover { hover = $0 }
        .onTapGesture { action?() }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

extension StatCard where Trailing == EmptyView {
    init(label: String, symbol: String, tint: Color, value: String, unit: String, detail: String, progress: Double? = nil, action: (() -> Void)?) {
        self.init(label: label, symbol: symbol, tint: tint, value: value, unit: unit, detail: detail, progress: progress, action: action) { EmptyView() }
    }
}

/// Learned routines, one click to run; and the way to teach a new one.
struct RoutinesStrip: View {
    @ObservedObject var routines = Routines.shared
    @ObservedObject var teach = Teach.shared
    @State private var running: String?
    @State private var result: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "Learned Skills") {
                LinkButton(title: "Teach by Showing", symbol: "record.circle") { teach.start() }
                    .help("Do a task once while \(Brand.appName) watches (⌃⌥W)")
            }
            if routines.all.isEmpty { emptyCard } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                    ForEach(routines.all) { r in routineCard(r) }
                }
            }
        }
    }

    private var emptyCard: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(systemName: "hand.point.up.left.and.text")
                .font(.system(size: 28, weight: .regular)).foregroundStyle(AppleStyle.pink)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Show it once. \(Brand.appName) does it from then on.").font(.system(size: 15, weight: .semibold))
                Text("Press ⌃⌥W or say “watch this and learn”, do the task, then say “done”. It replays in seconds, without model calls.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button { teach.start() } label: { Text("Start Teaching").padding(.horizontal, 6) }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .appleCard()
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
                    Circle().fill(AppleStyle.blue).frame(width: 32, height: 32)
                    if running == r.id { ProgressView().controlSize(.small).tint(.white) }
                    else { Image(systemName: "play.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).offset(x: 1) }
                }
            }
            .buttonStyle(.plain).disabled(running != nil || !r.inputs.isEmpty).opacity(r.inputs.isEmpty ? 1 : 0.4)
            .help(r.inputs.isEmpty ? "Run now" : "Needs \(r.inputs.map(\.name).joined(separator: ", ")) — ask an agent to run it")
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(result[r.id] ?? "\(r.steps.count) steps\(r.inputs.isEmpty ? "" : " · \(r.inputs.count) input\(r.inputs.count == 1 ? "" : "s")") · run \(r.runs) time\(r.runs == 1 ? "" : "s")")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .appleCard(radius: 14)
    }
}
