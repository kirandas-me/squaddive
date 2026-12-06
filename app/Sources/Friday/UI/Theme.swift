import SwiftUI
import ThinkingOrbsKit

enum Palette {
    static let cyan = Color(red: 0.36, green: 0.86, blue: 1.0)
    static let blue = Color(red: 0.27, green: 0.52, blue: 1.0)
    static let violet = Color(red: 0.62, green: 0.45, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.30)
    static let mint = Color(red: 0.40, green: 0.95, blue: 0.75)
    static let red = Color(red: 1.0, green: 0.38, blue: 0.40)
}

// MARK: Glass surface

struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color = Palette.cyan

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                // A soft dark underlay keeps text legible over busy windows while the glass still refracts.
                .background(shape.fill(LinearGradient(colors: [.black.opacity(0.30), .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)))
                .glassEffect(.regular.tint(tint.opacity(0.10)), in: shape)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.04)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(shape.fill(LinearGradient(colors: [tint.opacity(0.10), .black.opacity(0.25)], startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
        }
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S, tint: Color = Palette.cyan) -> some View { modifier(GlassSurface(shape: shape, tint: tint)) }
}

// MARK: Border beam: a comet of light orbiting the edge while Friday works

struct BorderBeam<S: InsettableShape>: View {
    var shape: S
    var colors: [Color] = [Palette.cyan, .white, Palette.violet]
    var intensity: Double = 1      // 0 = off, 1 = full
    var speed: Double = 0.55       // revolutions per second
    var lineWidth: CGFloat = 1.6

    var body: some View {
        TimelineView(.animation(paused: intensity <= 0.01)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((t * speed * 360).truncatingRemainder(dividingBy: 360))
            let grad = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: .clear, location: 0.55),
                    .init(color: colors[0].opacity(0.9), location: 0.80),
                    .init(color: colors[1], location: 0.90),
                    .init(color: colors[2].opacity(0.9), location: 0.96),
                    .init(color: .clear, location: 1.00),
                ]),
                center: .center, angle: angle)
            ZStack {
                shape.strokeBorder(grad, lineWidth: lineWidth * 4).blur(radius: 7).opacity(0.75)
                shape.strokeBorder(grad, lineWidth: lineWidth)
            }
            .opacity(intensity)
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
                        LinearGradient(colors: [.clear, .white, Palette.cyan.opacity(0.9), .clear],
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
    var tint: Color = Palette.cyan

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
                    .rotationEffect(.degrees(t * 70))
                Circle()
                    .trim(from: 0.1, to: 0.38)
                    .stroke(LinearGradient(colors: [tint, .white], startPoint: .top, endPoint: .bottom),
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .padding(-4)
                    .rotationEffect(.degrees(-t * 120))
                Circle()
                    .trim(from: 0.55, to: 0.68)
                    .stroke(Palette.violet.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                    .padding(-4)
                    .rotationEffect(.degrees(-t * 120))
            }
            .frame(width: size, height: size)
            .opacity(active ? 1 : 0.35)
            .shadow(color: tint.opacity(active ? 0.7 : 0), radius: 6)
        }
        .allowsHitTesting(false)
    }
}

/// The agent's face: the libraries.dev Thinking Orb inside HUD rings, glowing with the current state.
struct FridayOrb: View {
    var phase: AgentSession.Phase
    var size: CGFloat = 30
    var tint: Color? = nil

    private var orbState: OrbState {
        switch phase {
        case .thinking: return .solving
        case .acting: return .working
        case .awaitingApproval: return .connecting
        case .done: return .breathing
        case .failed: return .breathing
        case .idle: return .breathing
        }
    }
    private var glow: Color {
        switch phase {
        case .awaitingApproval: return Palette.amber
        case .failed: return Palette.red
        case .done: return Palette.mint
        default: return tint ?? Palette.cyan
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [glow.opacity(0.45), glow.opacity(0.0)], center: .center, startRadius: 0, endRadius: size * 0.75))
                .frame(width: size * 1.5, height: size * 1.5)
                .blur(radius: 4)
            ThinkingOrb(state: orbState, size: .px64, theme: .dark, displaySize: Double(size * 0.82))
                .frame(width: size * 0.82, height: size * 0.82)
                .colorMultiply(glow == Palette.cyan ? .white : glow.opacity(0.95))
            HUDRings(size: size, active: phase == .thinking || phase == .acting || phase == .awaitingApproval, tint: glow)
        }
        .frame(width: size * 1.2, height: size * 1.2)
        .animation(.easeInOut(duration: 0.4), value: phase)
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
