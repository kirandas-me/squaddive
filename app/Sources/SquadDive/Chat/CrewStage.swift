import AppKit
import ScreenCaptureKit
import SwiftUI
import ThinkingOrbsKit

/// The crew at the top of the dashboard. Whoever is working gets a live view of what they're working in, with their
/// cursor moving in it; everyone else waits below. Everything shown is real: previews are pictures of the actual window.
struct CrewStage: View {
    @ObservedObject var crew = Crew.shared
    @ObservedObject var eyes = LiveEyes.shared

    var body: some View {
        // Sessions publish their own changes; a slow clock keeps this list right when one starts or stops.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let busy = crew.sessions.filter(\.isBusy)
            let resting = crew.agents.filter { a in !busy.contains { $0.agent.id == a.id } }
            VStack(alignment: .leading, spacing: 12) {
                if !busy.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: busy.count == 1 ? 1 : busy.count % 3 == 0 ? 3 : 2), spacing: 12) {
                        ForEach(busy, id: \.id) { s in
                            StageCard(session: s, wide: busy.count == 1).transition(.scale(scale: 0.96).combined(with: .opacity))
                        }
                    }
                }
                if !resting.isEmpty {
                    HStack(spacing: 10) { ForEach(resting.prefix(6)) { RestingAgent(agent: $0) } }
                }
                StageFootnote().padding(.horizontal, 4)
            }
            .animation(Motion.arrive, value: busy.map(\.id))
        }
        .task { await eyes.watch() }
    }
}

// MARK: Live pictures

/// Takes a small picture of each window an agent is working in, about once a second, only while the dashboard is open.
/// The pictures stay in memory and are dropped when the agent stops.
@MainActor
final class LiveEyes: ObservableObject {
    static let shared = LiveEyes()
    @Published private(set) var pictures: [String: NSImage] = [:]
    /// The part of the screen each picture shows.
    private(set) var areas: [String: CGRect] = [:]

    func watch() async {
        while !Task.isCancelled {
            let places = AgentCursors.shared.places
            for key in pictures.keys where places[key] == nil { pictures[key] = nil }
            if !places.isEmpty, ChatWindowController.shared.isOnScreen { await look(places) }
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        pictures = [:]; areas = [:]
    }

    private func look(_ places: [String: AgentCursors.Place]) async {
        let wanted = places.filter { !$0.value.ownBrowser && $0.value.windowID != nil }
        if !wanted.isEmpty, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
            for (key, p) in wanted {
                guard let w = content.windows.first(where: { $0.windowID == p.windowID }) else { continue }
                if let shot = try? await WindowPicture.take(w, in: content, maxEdge: 1400) {
                    areas[key] = shot.area
                    pictures[key] = NSImage(cgImage: shot.image, size: shot.area.size)
                }
            }
        }
        for (key, p) in places where p.ownBrowser {
            if let b64 = await AgentBrowser.shared.screenshot(fullPage: false).0, let d = Data(base64Encoded: b64), let img = NSImage(data: d) { areas[key] = nil; pictures[key] = img }
        }
    }

}

// MARK: A working agent

private struct StageCard: View {
    @ObservedObject var session: AgentSession
    let wide: Bool
    @ObservedObject private var cursors = AgentCursors.shared
    @ObservedObject private var eyes = LiveEyes.shared

    private var tint: Color { session.phase == .awaitingApproval ? DS.amber : session.agent.tint }
    private var step: Step? { session.steps.last { $0.kind != .text } }
    /// Its app is on the card. Without one the steps are, so the footer names the task instead of repeating them.
    private var watching: Bool { cursors.places[session.id.uuidString] != nil && eyes.pictures[session.id.uuidString] != nil }

    var body: some View {
        let key = session.id.uuidString
        let place = cursors.places[key]
        // The live view fills the card; who it is, what they're doing and Stop float over it.
        ZStack(alignment: .bottom) {
            ZStack {
                StageLight(tint: tint)
                if let place, let img = eyes.pictures[key] {
                    LiveWindow(image: img, area: eyes.areas[key] ?? place.frame, place: place, tint: session.agent.face, name: session.agent.name)
                        .padding(.top, 20).padding(.horizontal, 22).padding(.bottom, 58)
                        .transition(.opacity.combined(with: .offset(y: 10)))
                } else {
                    ThoughtStream(session: session, tint: tint).padding(.bottom, 58).transition(.opacity)
                }
            }
            .frame(height: wide ? 350 : 268)
            .clipped()
            footer.padding(8)
        }
        .background(DS.board)
        .clipShape(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous))
        .onTapGesture { ChatWindowController.shared.show(agent: session.agent, conversation: session.conversationID) }
        .animation(Motion.arrive, value: eyes.pictures[key] != nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(session.agent.name) is working: \(step?.title ?? "")")
    }

    private var footer: some View {
        HStack(spacing: 11) {
            AgentAvatar(agent: session.agent, phase: session.phase, size: 30, orbMotion: true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.agent.name).text(.headline)
                    if let app = cursors.places[session.id.uuidString]?.appName, !app.isEmpty { Text("in \(app)").text(.caption, DS.ink3) }
                }
                Text(session.phase == .awaitingApproval ? (session.approval?.title ?? "Waiting for your OK") : watching ? (step?.title ?? "Thinking") : session.title.isEmpty ? "Working" : session.title)
                    .text(.caption, session.phase == .awaitingApproval ? DS.amber : DS.ink2).lineLimit(1)
                    .contentTransition(.opacity).animation(Motion.soft, value: step?.title)
            }
            Spacer(minLength: 8)
            if session.phase == .awaitingApproval {
                Button("Review") { ChatWindowController.shared.show(agent: session.agent, conversation: session.conversationID) }.buttonStyle(.pill(.primary, small: true))
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(Self.clock(session.elapsed)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(DS.ink3)
                }
            }
            Button { session.cancel() } label: { Image(systemName: "stop.fill") }
                .buttonStyle(.icon(28)).help("Stop \(session.agent.name)").accessibilityLabel("Stop \(session.agent.name)")
        }
        .padding(.leading, 12).padding(.trailing, 9).frame(height: 54)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.tile).shadow(color: .black.opacity(0.12), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
    }

    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

/// A soft pool of the agent's colour that drifts while it works.
private struct StageLight: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                ZStack {
                    Ellipse().fill(tint.opacity(scheme == .dark ? 0.34 : 0.30)).frame(width: g.size.width * 0.75, height: g.size.height * 0.9)
                        .position(x: g.size.width * (0.32 + 0.10 * sin(t * 0.45)), y: g.size.height * (0.15 + 0.12 * cos(t * 0.38)))
                    Ellipse().fill(tint.opacity(scheme == .dark ? 0.18 : 0.18)).frame(width: g.size.width * 0.55, height: g.size.height * 0.8)
                        .position(x: g.size.width * (0.82 + 0.08 * cos(t * 0.33)), y: g.size.height * (0.85 + 0.10 * sin(t * 0.5)))
                }
                .blur(radius: 60)
            }
        }
        .drawingGroup()
    }
}

/// The window an agent is working in, as it looks now, with the agent's cursor where its hands are.
private struct LiveWindow: View {
    let image: NSImage
    let area: CGRect
    let place: AgentCursors.Place
    let tint: Color
    let name: String

    var body: some View {
        GeometryReader { g in
            // Fills the width; a tall window shows the part around the cursor.
            let ratio = image.size.height / max(image.size.width, 1)
            let w = min(g.size.width, max(g.size.height / max(ratio, 0.01), min(g.size.width * 0.8, image.size.width))), h = w * ratio
            let at = place.point.flatMap { p -> CGPoint? in
                guard area.width > 0, area.height > 0 else { return nil }
                let x = (p.x - area.minX) / area.width, y = (p.y - area.minY) / area.height
                return (0...1).contains(x) && (0...1).contains(y) ? CGPoint(x: x * w, y: y * h) : nil
            }
            let pan = h <= g.size.height ? 0 : min(h - g.size.height, max(0, (at?.y ?? 0) - g.size.height * 0.5))
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: w, height: h)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.lineStrong, lineWidth: 0.8))
                if let at {
                    ZStack(alignment: .topLeading) {
                        CursorArrow().fill(tint).overlay(CursorArrow().stroke(.white, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)))
                            .frame(width: 17, height: 19).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        if Date().timeIntervalSince(place.at) < 3, !place.text.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: place.action.symbol).font(.system(size: 8.5, weight: .bold))
                                Text(place.text).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(tint))
                            // Near the right edge the label sits on the other side of the pointer.
                            .fixedSize().frame(width: 0, alignment: at.x > w * 0.7 ? .trailing : .leading)
                            .offset(x: at.x > w * 0.7 ? 2 : 14, y: 20)
                        }
                    }
                    .offset(x: at.x, y: at.y)
                    .animation(.spring(response: 0.5, dampingFraction: 0.86), value: at)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .offset(x: (g.size.width - w) / 2, y: -pan)
            .animation(Motion.soft, value: pan)
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
        }
        .accessibilityHidden(true)
    }
}

/// When an agent isn't in an app (thinking, searching, working with files): its orb and its last few steps, newest brightest.
private struct ThoughtStream: View {
    @ObservedObject var session: AgentSession
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let recent = Array(session.steps.filter { $0.kind != .text }.suffix(3))
        VStack(spacing: 14) {
            ThinkingOrb(state: session.phase == .thinking ? .solving : .working, size: .px64, theme: scheme == .dark ? .dark : .light, displaySize: 84)
                // The orb draws in white or black; this gives it the agent's colour in both modes.
                .overlay { if scheme == .light { tint.blendMode(.screen) } }
                .compositingGroup()
                .colorMultiply(scheme == .dark ? tint : .white)
                .mask(ThinkingOrb(state: session.phase == .thinking ? .solving : .working, size: .px64, theme: scheme == .dark ? .dark : .light, displaySize: 84))
                .shadow(color: tint.opacity(0.5), radius: 16)
            VStack(spacing: 5) {
                if session.phase == .awaitingApproval { Text("Waiting for your OK").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink2) }
                else if recent.isEmpty { ShimmerText(text: "Thinking", font: .system(size: 13, weight: .medium)) }
                ForEach(Array(recent.enumerated()), id: \.element.id) { i, s in
                    let age = recent.count - 1 - i
                    HStack(spacing: 6) {
                        Image(systemName: s.icon).font(.system(size: 10.5, weight: .medium))
                        Text(s.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(DS.ink.opacity(age == 0 ? 0.95 : age == 1 ? 0.45 : 0.2))
                    .transition(.asymmetric(insertion: .offset(y: 12).combined(with: .opacity), removal: .offset(y: -8).combined(with: .opacity)))
                }
            }
            .frame(maxWidth: 380)
            .animation(Motion.arrive, value: recent.map(\.id))
        }
        .padding(.horizontal, 24)
    }
}

// MARK: Everyone else

private struct RestingAgent: View {
    let agent: AgentProfile
    @State private var hover = false
    var body: some View {
        Button { ChatWindowController.shared.show(agent: agent) } label: {
            HStack(spacing: 10) {
                AgentAvatar(agent: agent, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name).text(.headline).lineLimit(1)
                    Text(hover ? "Start something" : CrewLink.shared.lastDone(agent.id) ?? agent.role).text(.caption, DS.ink3).lineLimit(1).contentTransition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 56).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(hover ? DS.boardHover : DS.board))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.snap, value: hover)
        .help("Talk to \(agent.name)")
    }
}

/// What used to be three stat cards, as one quiet line. Says only what's worth knowing now.
private struct StageFootnote: View {
    @ObservedObject var hands = HandsStats.shared
    @ObservedObject var undo = UndoJournal.shared
    @ObservedObject var access = AccessModel.shared
    @ObservedObject var crew = Crew.shared
    @State private var note = ""

    var body: some View {
        let last = undo.groups.last { !$0.undone && !$0.ops.isEmpty }
        let missing = access.permissions.filter { $0.state != .granted }.map { $0.name.components(separatedBy: " &").first ?? $0.name }
        HStack(spacing: 14) {
            if hands.total > 0 {
                Label("\(Int((hands.share * 100).rounded()))% of app actions left your screen alone", systemImage: "macwindow.on.rectangle")
            }
            if !note.isEmpty { Label(note, systemImage: "arrow.uturn.backward").lineLimit(1) }
            else if let g = last {
                Button { note = undo.undo(g.id) } label: { Label("Undo \(g.title.isEmpty ? "\(g.agentName)'s last run" : "“\(g.title.prefix(30))”")", systemImage: "arrow.uturn.backward") }
                    .help("Undo \(g.agentName)'s last run (⌃⌥Z)")
            }
            if !missing.isEmpty {
                Button { ChatWindowController.shared.go(.settings, settingsTab: .permissions) } label: {
                    Label("\(missing.joined(separator: ", ")) off", systemImage: "lock.open").foregroundStyle(DS.amber)
                }
                .help("Open Permissions")
            }
            Spacer(minLength: 0)
            if crew.busySessions.count > 1 {
                Button { crew.busySessions.forEach { $0.cancel() } } label: { Label("Stop all", systemImage: "stop.fill") }.help("Stop every agent")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3)
        .onAppear { access.refreshPermissions(); access.refreshFootprint() }
    }
}
