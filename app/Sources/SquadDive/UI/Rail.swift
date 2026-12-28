import SwiftUI

// The rail: the squad and its tools on capsules of glass. The window has it on its left, and the desktop keeps it when the window
// is away. Both are made of these pieces.

/// One agent, or a small cluster of faces for a group: 54 across, swelling a little under the pointer.
struct RailFace: View {
    var members: [AgentProfile]
    var phase: (AgentProfile) -> AgentSession.Phase = { _ in .idle }
    /// The chat that is open.
    var on = false
    var hover = false
    var unread = false
    var needsYou = false
    /// Something is held over it that it can take.
    var over = false

    var body: some View {
        ZStack {
            if on { GlassLens(shape: Circle()).frame(width: 54, height: 54).transition(.opacity) }
            if over { Circle().fill(DS.accentSoft).overlay(Circle().strokeBorder(DS.accent, lineWidth: 2.5)) }
            if members.count == 1 { AgentAvatar(agent: members[0], phase: phase(members[0]), size: 42, orbMotion: true) }
            else { FaceCluster(members: members, phase: phase) }
        }
        .frame(width: 54, height: 54)
        .overlay(alignment: .topTrailing) {
            if needsYou || unread {
                Circle().fill(needsYou ? Self.needs : DS.accent).frame(width: 7, height: 7).padding(2)
                    .background(Circle().fill(Self.ring)).padding(5)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .scaleEffect(over ? 1.12 : hover ? 1.08 : 1)
        .animation(Motion.hover, value: hover)
        .animation(Motion.hover, value: over)
        .animation(Motion.snap, value: on)
        .animation(Motion.bump, value: needsYou || unread)
        .contentShape(Circle())
    }

    /// The colour of "needs you" on the rail.
    static let needs = Color(red: 1, green: 0.608, blue: 0.239)
    private static let ring = Color.adaptive(light: .white, dark: NSColor(srgbRed: 0.173, green: 0.173, blue: 0.2, alpha: 1))
}

/// Two faces corner to corner, or three in a triangle.
struct FaceCluster: View {
    var members: [AgentProfile]
    var phase: (AgentProfile) -> AgentSession.Phase = { _ in .idle }
    var body: some View {
        let three = members.count > 2, size: CGFloat = three ? 22 : 28, side: CGFloat = three ? 44 : 42
        let at = three ? [CGPoint(x: 11, y: 0), CGPoint(x: 0, y: 19), CGPoint(x: 22, y: 19)] : [.zero, CGPoint(x: 14, y: 14)]
        ZStack(alignment: .topLeading) {
            ForEach(Array(members.prefix(3).enumerated()), id: \.element.id) { i, a in
                AgentAvatar(agent: a, phase: phase(a), size: size).offset(x: at[i].x, y: at[i].y)
            }
        }
        .frame(width: side, height: three ? 41 : 42, alignment: .topLeading)
    }
}

/// One tool on a capsule.
struct RailTool: View {
    var icon: LineIcon.Name
    var on = false
    /// Running now, in this colour.
    var running: Color? = nil
    var hover = false

    var body: some View {
        let shape = Capsule(style: .continuous)
        LineIcon(icon).foregroundStyle(running != nil ? .white : on || hover ? DS.ink : RailTool.ink)
            .frame(width: 44, height: 38)
            .background { if let running { shape.fill(running) } else if on || hover { GlassLens(shape: shape) } }
            .contentShape(shape)
            .animation(Motion.snap, value: running == nil)
    }

    static let ink = Color.adaptive(light: NSColor(srgbRed: 0.055, green: 0.055, blue: 0.1, alpha: 0.74), dark: NSColor(srgbRed: 0.98, green: 0.98, blue: 1, alpha: 0.82))
}

/// A round drop of glass with one symbol: the board, and "+".
struct RailDrop: View {
    var icon: LineIcon.Name
    var on = false
    var body: some View {
        LineIcon(icon).foregroundStyle(on ? DS.ink : RailTool.ink)
            .frame(width: 46, height: 46)
            .background { if on { GlassLens(shape: Circle()) } }
            .clearGlass(Circle())
            .contentShape(Circle())
    }
}

/// The whole dock as one small circle: SquadDive's mark, lit while somebody works.
struct RailBadge: View {
    var working = false
    var needsYou = false
    var hover = false
    var body: some View {
        SquadDiveMarkView(size: 21, flat: DS.ink)
            .frame(width: 44, height: 44)
            .clearGlass(Circle())
            .overlay(BorderBeam(shape: Circle(), intensity: working ? 1 : 0))
            .overlay(alignment: .topTrailing) {
                if needsYou { Circle().fill(RailFace.needs).frame(width: 9, height: 9).padding(2).transition(.scale(scale: 0.4).combined(with: .opacity)) }
            }
            .scaleEffect(hover ? 1.08 : 1)
            .animation(Motion.hover, value: hover)
            .animation(.easeInOut(duration: 0.3), value: working)
            .animation(Motion.bump, value: needsYou)
            .contentShape(Circle())
    }
}

/// The small button at the dock's end that shrinks it.
struct RailFold: View {
    var vertical = true
    var hover = false
    var body: some View {
        LineIcon(.fold, size: 13).foregroundStyle(hover ? DS.ink : RailTool.ink)
            .rotationEffect(.degrees(vertical ? 0 : 90))
            .frame(width: 28, height: 28)
            .clearGlass(Circle())
            .scaleEffect(hover ? 1.1 : 1)
            .animation(Motion.hover, value: hover)
            .contentShape(Circle())
    }
}

/// The capsule itself. Light runs round it while somebody on it works.
struct RailCapsule: ViewModifier {
    var working = false
    var vertical = true
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        content.padding(vertical ? .vertical : .horizontal, 8).frame(width: vertical ? 64 : nil, height: vertical ? nil : 64)
            .clearGlass(shape)
            .overlay(BorderBeam(shape: shape, intensity: working ? 1 : 0))
            .animation(.easeInOut(duration: 0.3), value: working)
    }
}

extension View { func railCapsule(working: Bool = false, vertical: Bool = true) -> some View { modifier(RailCapsule(working: working, vertical: vertical)) } }

/// What something on the rail is, next to it after a moment under the pointer.
struct RailTip: View {
    var title: String
    var detail: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink).frame(height: 17)
            if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(DS.ink2).frame(height: 15) }
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 13).padding(.top, 7).padding(.bottom, 8)
        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
    }

    static let delay = 0.55
    static let arrival = AnyTransition.scale(scale: 0.92, anchor: .leading).combined(with: .opacity)
    static let animation = Animation.easeOut(duration: 0.18)
}
