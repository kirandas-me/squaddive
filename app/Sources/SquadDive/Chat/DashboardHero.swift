import AppKit
import SwiftUI

/// The top of the dashboard (a greeting; the crew at work is in CrewStage.swift) and the routines SquadDive has learned. Everything shown is read from the running app, nothing is sample data.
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
