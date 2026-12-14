import SwiftUI
import ThinkingOrbsKit

/// Restrained palette: one accent for interaction and live work, amber only for "needs you", red only for failure.
/// Agent colors are identity marks (dots, names) — never panel tints. `violet` is kept as a neutral highlight alias.
enum Palette {
    static let accent = Color(red: 0.40, green: 0.78, blue: 0.98)
    static let cyan = accent
    static let blue = accent
    static let violet = Color.white.opacity(0.85)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.34)
    static let mint = Color(red: 0.45, green: 0.85, blue: 0.62)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.42)
}

// MARK: Glass surface

struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color = Palette.accent     // accepted for API compatibility; surfaces stay neutral

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                // A soft dark underlay keeps text legible over busy windows while the glass still refracts.
                .background(shape.fill(Color.black.opacity(0.36)))
                .glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.13), lineWidth: 0.7))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(shape.fill(Color.black.opacity(0.30)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.13), lineWidth: 0.7))
        }
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S, tint: Color = Palette.accent) -> some View { modifier(GlassSurface(shape: shape, tint: tint)) }
    /// The one shadow style used by floating panels: neutral, soft, no colored halo.
    func panelShadow() -> some View { shadow(color: .black.opacity(0.35), radius: 16, y: 8) }
}

// MARK: Border beam: a comet of light orbiting the edge while Friday works

struct BorderBeam<S: InsettableShape>: View {
    var shape: S
    var colors: [Color] = [Palette.accent, .white, Palette.accent]
    var intensity: Double = 1      // 0 = off, 1 = full
    var speed: Double = 0.55       // revolutions per second
    var lineWidth: CGFloat = 1.2

    var body: some View {
        TimelineView(.animation(paused: intensity <= 0.01)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((t * speed * 360).truncatingRemainder(dividingBy: 360))
            let grad = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: .clear, location: 0.55),
                    .init(color: colors[0].opacity(0.8), location: 0.80),
                    .init(color: colors[1].opacity(0.9), location: 0.90),
                    .init(color: colors[0].opacity(0.8), location: 0.96),
                    .init(color: .clear, location: 1.00),
                ]),
                center: .center, angle: angle)
            ZStack {
                shape.strokeBorder(grad, lineWidth: lineWidth * 2.5).blur(radius: 4).opacity(0.3)
                shape.strokeBorder(grad, lineWidth: lineWidth)
            }
            .opacity(intensity * 0.75)
        }
        .allowsHitTesting(false)
    }
}

// MARK: Shimmering text

struct ShimmerText: View {
    var text: String
    var font: Font = .system(size: 13, weight: .medium, design: .rounded)
    var active = true
    var base: Color = .white.opacity(0.62)

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let phase = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            Text(text)
                .font(font)
                .foregroundStyle(base)
                .overlay {
                    GeometryReader { geo in
                        let w = geo.size.width
                        LinearGradient(colors: [.clear, .white.opacity(0.9), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(60, w * 0.35))
                            .offset(x: -w * 0.4 + (w * 1.8) * phase)
                    }
                    .mask(Text(text).font(font))
                    .opacity(active ? 1 : 0)
                }
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: HUD rings around the orb (rotating, dashed: the "JARVIS reticle")

struct HUDRings: View {
    var size: CGFloat
    var active: Bool
    var tint: Color = Palette.accent

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
                    .rotationEffect(.degrees(t * 70))
                Circle()
                    .trim(from: 0.1, to: 0.36)
                    .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                    .padding(-3)
                    .rotationEffect(.degrees(-t * 120))
            }
            .frame(width: size, height: size)
            .opacity(active ? 1 : 0)
        }
        .allowsHitTesting(false)
    }
}

/// The agent's face: the libraries.dev Thinking Orb inside HUD rings, glowing with the current state.
struct FridayOrb: View {
    var phase: AgentSession.Phase
    var size: CGFloat = 30
    var tint: Color? = nil
    /// Show the agent's color in the orb itself (the dock). Elsewhere the orb is neutral and only lights up while working.
    var colored: Bool = false

    private var orbState: OrbState {
        switch phase {
        case .thinking: return .solving
        case .acting: return .working
        case .awaitingApproval: return .connecting
        case .done, .failed, .idle: return .breathing
        }
    }
    private var busy: Bool { phase == .thinking || phase == .acting || phase == .awaitingApproval }
    private var accent: Color {
        if phase == .awaitingApproval { return Palette.amber }
        return colored ? (tint ?? Palette.accent) : Palette.accent
    }

    var body: some View {
        ZStack {
            if busy || colored {
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(colored ? 0.35 : 0.22), .clear], center: .center, startRadius: 0, endRadius: size * 0.7))
                    .frame(width: size * 1.4, height: size * 1.4)
                    .blur(radius: 3)
            }
            ThinkingOrb(state: orbState, size: .px64, theme: .dark, displaySize: Double(size * 0.82))
                .frame(width: size * 0.82, height: size * 0.82)
                .colorMultiply(colored ? (tint ?? .white) : .white)
                .opacity(busy || colored ? 1 : 0.75)
            HUDRings(size: size, active: busy, tint: accent)
        }
        .frame(width: size * 1.2, height: size * 1.2)
        .animation(.easeInOut(duration: 0.4), value: phase)
    }
}

/// A small identity mark for an agent: colored dot + name.
struct AgentMark: View {
    let agent: AgentProfile
    var size: CGFloat = 11
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(agent.tint).frame(width: 6, height: 6)
            Text(agent.name).font(.system(size: size, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
        }
    }
}

// MARK: Keycap hint

struct Keycap: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
    }
}

/// A hover hint drawn by Friday itself. AppKit tooltips (`.help`) are unreliable in windows that animate constantly:
/// every redraw restarts their timer, so they often never appear. This one shows after a short rest on the control.
struct HoverHint: ViewModifier {
    let text: String
    var edge: Edge = .bottom
    @State private var shown = false
    @State private var showing: Task<Void, Never>?
    @State private var hiding: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .accessibilityHint(Text(text))
            .onHover { inside in
                // Hover can flicker off and on while the window redraws; ride over short gaps instead of restarting.
                if inside {
                    hiding?.cancel(); hiding = nil
                    guard !shown, showing == nil else { return }
                    showing = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        showing = nil
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.12)) { shown = true }
                    }
                } else {
                    hiding?.cancel()
                    hiding = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        guard !Task.isCancelled else { return }
                        showing?.cancel(); showing = nil; hiding = nil
                        if shown { withAnimation(.easeOut(duration: 0.1)) { shown = false } }
                    }
                }
            }
            .overlay(alignment: alignment) {
                if shown {
                    Text(text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.ultraThinMaterial))
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.55)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        // A zero-size frame pinned to the control's edge, with the label hanging off its far side.
                        .frame(width: horizontal ? 0 : nil, height: horizontal ? nil : 0, alignment: hang)
                        .offset(x: edge == .leading ? -6 : edge == .trailing ? 6 : 0, y: edge == .top ? -6 : edge == .bottom ? 6 : 0)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .zIndex(shown ? 10 : 0)
    }

    private var horizontal: Bool { edge == .leading || edge == .trailing }
    private var hang: Alignment {
        switch edge {
        case .leading: .trailing
        case .trailing: .leading
        case .top: .bottom
        case .bottom: .top
        }
    }
    private var alignment: Alignment {
        switch edge {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }
}

extension View {
    /// Makes a small icon easy to point at: a fixed square that reacts to clicks and hover across its whole area.
    func iconHitArea(_ side: CGFloat = 24) -> some View { frame(width: side, height: side).contentShape(Rectangle()) }

    /// Shows `text` beside the view while the pointer rests on it. `edge` is the side it appears on.
    func hint(_ text: String, edge: Edge = .bottom) -> some View { modifier(HoverHint(text: text, edge: edge)) }
}
