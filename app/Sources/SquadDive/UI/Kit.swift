import SwiftUI

// The pieces the chat, the group chat, the board, the desktop panels and the first run are made of.

// MARK: Progress marks

/// How far a job is: a thin ring that fills, or one that turns when nobody can say.
struct JobRing: View {
    var progress: Double? = nil
    var tint: Color = DS.accent
    var size: CGFloat = 20

    var body: some View {
        let w = size * 0.125
        ZStack {
            Circle().inset(by: w / 2).stroke(DS.accentSoft, lineWidth: w)
            if let progress {
                Circle().inset(by: w / 2).trim(from: 0, to: max(0.02, min(1, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: w, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(Motion.soft, value: progress)
            } else {
                Turning(period: 1) {
                    Circle().inset(by: w / 2).stroke(AngularGradient(stops: [.init(color: .clear, location: 0.3), .init(color: tint, location: 1)], center: .center), lineWidth: w)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Turns its content round and round, and stands still with Reduce Motion.
struct Turning<Content: View>: View {
    var period: Double
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: still)) { t in
            content().rotationEffect(.degrees((t.date.timeIntervalSinceReferenceDate / period * 360).truncatingRemainder(dividingBy: 360)))
        }
    }
}

struct DoneMark: View {
    var size: CGFloat = 20
    var tint: Color = DS.green
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold))
            .foregroundStyle(scheme == .dark && tint == DS.green ? Color(red: 0.03, green: 0.13, blue: 0.06) : .white)
            .frame(width: size, height: size).background(Circle().fill(tint))
            .accessibilityLabel("Done")
    }
}

/// Waiting for someone else's part.
struct WaitMark: View {
    var body: some View {
        Circle().strokeBorder(DS.ink3, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).frame(width: 18, height: 18).accessibilityLabel("Waiting")
    }
}

// MARK: Jobs

/// One thing an agent is doing, has done or will do.
struct JobRow<Lead: View, Trail: View>: View {
    var title: String
    var detail: String = ""
    /// On a board it is a tile of its own; in a popover it is flat.
    var tiled = true
    @ViewBuilder var lead: () -> Lead
    @ViewBuilder var trail: () -> Trail
    @State private var hover = false

    var body: some View {
        HStack(spacing: 13) {
            lead()
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .medium)).leaded(13).foregroundStyle(DS.ink).lineLimit(tiled ? 2 : 1)
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).leaded(12).foregroundStyle(DS.ink2).lineLimit(1).truncationMode(.tail).contentTransition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trail()
        }
        .padding(.leading, tiled ? 14 : 8).padding(.trailing, tiled ? 8 : 4).padding(.vertical, tiled ? 10 : 7)
        .frame(minHeight: tiled ? 50 : 44)
        .background {
            let shape = RoundedRectangle(cornerRadius: tiled ? 15 : 13, style: .continuous)
            if tiled { shape.fill(DS.tile).overlay(shape.strokeBorder(DS.line, lineWidth: 0.5)) } else if hover { shape.fill(DS.well) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(Motion.snap, value: detail)
    }
}

extension JobRow where Trail == EmptyView {
    init(title: String, detail: String = "", tiled: Bool = true, @ViewBuilder lead: @escaping () -> Lead) {
        self.init(title: title, detail: detail, tiled: tiled, lead: lead) { EmptyView() }
    }
}

/// The board jobs (or anything else an agent shows in a reply) sit on.
struct JobBoard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 4) { content() }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(DS.board))
    }
}

/// A small round button with one symbol: stop, close, open.
struct RoundButton: View {
    var symbol: String
    var label: String
    var size: CGFloat = 30
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(hover ? DS.ink : DS.ink2)
                .frame(width: size, height: size).background(Circle().fill(hover ? DS.well : .clear)).contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label)
    }
}

// MARK: Surfaces

/// A soft light in the agent's colour at the top of its page, while it works.
struct Aura: View {
    var tint: Color
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { g in
            RadialGradient(colors: [tint, tint.opacity(0)], center: .top, startRadius: 0, endRadius: 300 * 0.72)
                .scaleEffect(x: max(1, g.size.width * 0.6 / 300), y: 1, anchor: .top)
        }
        .frame(height: 300).clipped()
        .opacity(scheme == .dark ? 0.24 : 0.17)
        .allowsHitTesting(false).accessibilityHidden(true)
        .transition(.opacity)
    }
}

/// What a message is written in: a white rounded box with a soft shadow, and light running round it while the agent works.
struct ComposerBox: ViewModifier {
    var working = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        content
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(shape.fill(DS.tile).shadow(color: .black.opacity(0.07), radius: 14, y: 8))
            .overlay(shape.strokeBorder(DS.lineStrong, lineWidth: 0.5))
            .overlay(BorderBeam(shape: shape, colors: [Color(red: 0.21, green: 0.79, blue: 1), Color(red: 0.56, green: 0.48, blue: 1), DS.accent], intensity: working ? 1 : 0))
            .frame(maxWidth: 760)
    }
}

extension View { func composerBox(working: Bool = false) -> some View { modifier(ComposerBox(working: working)) } }

/// The black pill that starts Live, next to where a message is written.
struct LiveButton: View {
    @ObservedObject private var live = LiveMode.shared
    var body: some View {
        Button { live.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "waveform").font(.system(size: 13, weight: .semibold))
                Text("Live").font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(live.isOn ? .white : DS.page)
            .padding(.leading, 12).padding(.trailing, 15).frame(height: 36)
            .background(Capsule().fill(live.isOn ? DS.red : DS.ink)).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(live.isOn ? "Stop listening (⌃⌥L)" : "Keep listening, and act as you speak (⌃⌥L)")
        .accessibilityLabel(live.isOn ? "Stop Live" : "Live")
    }
}

/// Rows of settings on one board, with a hairline between them.
struct SetCard<Content: View>: View {
    var fill: Color = DS.board
    @ViewBuilder var content: () -> Content
    var body: some View {
        _VariadicView.Tree(SetRows()) { content() }
            .padding(.horizontal, 14).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(fill))
    }
}

private struct SetRows: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        VStack(spacing: 0) {
            ForEach(children) { c in
                c.frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
                if c.id != children.last?.id { Hairline() }
            }
        }
    }
}

/// One line of a `SetCard`: what it is, and what it is set to.
struct SetRow<Trail: View>: View {
    var title: String
    @ViewBuilder var trail: () -> Trail
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(DS.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trail().layoutPriority(1)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

extension SetRow where Trail == AnyView {
    init(_ title: String, value: String = "", symbol: String? = nil) {
        self.init(title: title) {
            AnyView(HStack(spacing: 7) {
                if !value.isEmpty { Text(value).font(.system(size: 13)).foregroundStyle(DS.ink2).lineLimit(1).truncationMode(.tail) }
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.ink3) }
            })
        }
    }
}

/// Seven bars that move with a voice. Without a level they breathe.
struct VoiceBars: View {
    /// 0 to 1, or nil to breathe.
    var level: Double? = nil
    var tint: Color = DS.red
    var height: CGFloat = 30
    var idle = false
    @Environment(\.accessibilityReduceMotion) private var still
    private static let peaks: [Double] = [0.5, 0.9, 0.6, 1, 0.7, 0.95, 0.5]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { t in
            let now = t.date.timeIntervalSinceReferenceDate, period = idle ? 2.4 : 0.9
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { i in
                    let wave = (sin((now / period + Double(i) * 0.19) * .pi) + 1) / 2
                    let loud = level.map { min(1, 0.25 + $0 * 1.4) } ?? 1
                    Capsule().fill(tint).frame(width: 3.5, height: max(4, height * (0.22 + (Self.peaks[i] - 0.22) * wave * loud)))
                }
            }
            .frame(height: height)
        }
        .opacity(idle ? 0.5 : 1)
        .accessibilityHidden(true)
    }
}

/// Three dots while someone writes.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { t in
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let p = (sin((t.date.timeIntervalSinceReferenceDate / 0.6 - Double(i) / 3) * .pi) + 1) / 2
                    Circle().fill(DS.ink3).frame(width: 5, height: 5).opacity(1 - p * 0.65)
                }
            }
        }
        .frame(height: 20).accessibilityLabel("Writing")
    }
}

// MARK: Who gets what

/// One part of a request and who does it. A click hands it to the next person.
struct PartRow: View {
    let agent: AgentProfile
    var text: String
    var next: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: next) {
            HStack(spacing: 11) {
                AgentAvatar(agent: agent, size: 26).id(agent.id).transition(.scale(scale: 0.6).combined(with: .opacity))
                Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Text(agent.name).font(.system(size: 12)).foregroundStyle(DS.ink2)
            }
            .padding(.leading, 7).padding(.trailing, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(hover ? DS.well : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help("Give it to someone else")
        .accessibilityLabel("\(agent.name): \(text)").accessibilityHint("Gives it to someone else")
        .animation(Motion.snap, value: agent.id)
        .transition(.riseUp)
    }
}

/// Lines of text as tall as the design's: one and a half times the letters, with half of what is spare above the first and below the last.
enum Leading {
    static func spare(_ size: CGFloat, _ times: CGFloat = 1.5) -> CGFloat {
        max(0, size * times - NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size)))
    }
}

extension View {
    func leaded(_ size: CGFloat, _ times: CGFloat = 1.5) -> some View {
        let s = Leading.spare(size, times)
        return lineSpacing(s).padding(.vertical, s / 2)
    }
}
