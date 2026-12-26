import AppKit
import SwiftUI
import ThinkingOrbsKit

/// Restrained palette: one accent for interaction and live work, amber only for "needs you", red only for failure.
/// Agent colors are identity marks (dots, names) — never panel tints. `violet` is kept as a neutral highlight alias.
enum Palette {
    static let accent = DS.accent
    static let cyan = accent
    static let blue = accent
    static let violet = DS.ink2
    static let amber = DS.amber
    static let mint = DS.green
    static let red = DS.red

    static let page = DS.page
    static let pageNS = DS.pageNS
    static let well = DS.well
    static let card = DS.board
    static let cardHover = DS.boardHover
    /// Behind hover hints, over a material.
    static let tooltip = Color.adaptive(light: NSColor(white: 1, alpha: 0.7), dark: NSColor(white: 0.1, alpha: 0.7))
}

extension NSColor {
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
}

extension Color {
    static func adaptive(light: NSColor, dark: NSColor) -> Color { Color(nsColor: .adaptive(light: light, dark: dark)) }
}

// MARK: Glass surface

/// A sheet of glass over whatever is behind the window: see-through, with a lit edge and a short soft shadow.
/// `clear` lets much more through (the dock: icons only); `sheet` keeps enough body behind it for reading text.
/// With Reduce Transparency on, both are solid.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    enum Weight { case clear, sheet }
    var shape: S
    var weight = Weight.sheet
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let body = solid ? 0.98 : weight == .clear ? (dark ? 0.26 : 0.24) : (dark ? 0.55 : 0.60)
        let base = content.background(shape.fill((dark ? Color(white: 0.09) : .white).opacity(body)))
        // The shadow fits in the panel's own margin (16 pt); a longer one is cut off square.
        Group {
            if solid { base } else if #available(macOS 26.0, *) { base.glassEffect(.regular, in: shape) } else { base.background(.ultraThinMaterial, in: shape) }
        }
        .overlay(GlassRim(shape: shape))
        .shadow(color: .black.opacity(dark ? 0.42 : 0.16), radius: 8, y: 4)
    }
}

/// Light catching the edge of a piece of glass: bright at the top left, gone along the sides, back at the bottom right.
struct GlassRim<S: InsettableShape>: View {
    var shape: S
    var strength = 1.0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let light = { (o: Double) in Color.white.opacity(o * strength) }
        ZStack {
            shape.strokeBorder(Color.black.opacity(dark ? 0.35 : 0.10), lineWidth: 0.5)
            shape.inset(by: 0.5).strokeBorder(
                LinearGradient(stops: [.init(color: light(dark ? 0.55 : 1), location: 0), .init(color: light(dark ? 0.12 : 0.45), location: 0.3),
                                       .init(color: light(dark ? 0.08 : 0.35), location: 0.7), .init(color: light(dark ? 0.34 : 0.95), location: 1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// The lens over the item that is selected or under the pointer: a thicker, brighter spot in the glass.
struct GlassLens<S: InsettableShape>: View {
    var shape: S
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.20 : 0.85), .white.opacity(dark ? 0.08 : 0.50)], startPoint: .top, endPoint: .bottom))
            .overlay(GlassRim(shape: shape, strength: dark ? 0.8 : 1))
            .shadow(color: .black.opacity(dark ? 0.25 : 0.08), radius: 3, y: 1)
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S, tint: Color = Palette.accent) -> some View { modifier(GlassSurface(shape: shape)) }
    func clearGlass<S: InsettableShape>(_ shape: S) -> some View { modifier(GlassSurface(shape: shape, weight: .clear)) }
}

// MARK: Border beam: a comet of light orbiting the edge while SquadDive works

struct BorderBeam<S: InsettableShape>: View {
    var shape: S
    var colors: [Color] = [Palette.accent, .white, Palette.accent]
    var intensity: Double = 1      // 0 = off, 1 = full
    var speed: Double = 0.55       // revolutions per second
    var lineWidth: CGFloat = 1.2
    /// Adds a soft blurred halo around the comet (the dock while agents work).
    var glow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: intensity <= 0.01 || reduceMotion)) { ctx in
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
                if glow { shape.strokeBorder(grad, lineWidth: lineWidth * 2.5).blur(radius: 4).opacity(0.3) }
                shape.strokeBorder(grad, lineWidth: lineWidth)
            }
            .opacity(intensity * (glow ? 0.75 : 0.6))
        }
        .allowsHitTesting(false)
    }
}

// MARK: Shimmering text

struct ShimmerText: View {
    var text: String
    var font: Font = .system(size: 13, weight: .medium, design: .rounded)
    var active = true
    var base: Color = Color.primary.opacity(0.62)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !active || reduceMotion)) { ctx in
            let phase = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            Text(text)
                .font(font)
                .foregroundStyle(base)
                .overlay {
                    GeometryReader { geo in
                        let w = geo.size.width
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.9), .clear],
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !active || reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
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
struct SquadDiveOrb: View {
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
            Text(agent.name).font(.system(size: size, weight: .semibold, design: .rounded)).foregroundStyle(Color.primary.opacity(0.9))
        }
    }
}

// MARK: Keycap hint

struct Keycap: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(DS.ink2)
            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(DS.tile))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(DS.lineStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 0, y: 1)
    }
}

/// A hover hint drawn by SquadDive itself. AppKit tooltips (`.help`) are unreliable in windows that animate constantly:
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
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.tooltip))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6))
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
