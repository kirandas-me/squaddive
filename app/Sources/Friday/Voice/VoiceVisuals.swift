import SwiftUI

/// Concentric light rings that breathe and swell with the speaker's voice.
struct VoiceRing: View {
    var level: Double
    var size: CGFloat = 30
    var active: Bool = true

    var body: some View {
        TimelineView(.animation(paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let l = active ? level : 0
            ZStack {
                ForEach(0..<3, id: \.self) { i in RingLayer(index: i, t: t, level: l) }
                Circle()
                    .fill(RadialGradient(colors: [Palette.cyan.opacity(0.55 + l * 0.4), Palette.violet.opacity(0.15), .clear],
                                         center: .center, startRadius: 0, endRadius: size * 0.6))
                    .scaleEffect(0.7 + CGFloat(l) * 0.5)
                    .blur(radius: 3)
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .symbolEffect(.variableColor.iterative, isActive: active)
            }
            .frame(width: size, height: size)
            .shadow(color: Palette.cyan.opacity(0.5 + l * 0.5), radius: 6 + CGFloat(l) * 10)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: l)
        }
    }
}

/// Live input waveform: mirrored capsules colored from cyan to violet.
struct Waveform: View {
    var levels: [Double]
    var height: CGFloat = 22

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { i, l in
                Capsule()
                    .fill(LinearGradient(colors: [Palette.cyan, Palette.violet], startPoint: .bottom, endPoint: .top))
                    .frame(width: 2.5, height: max(2.5, CGFloat(min(1, l * 1.6)) * height))
                    .opacity(0.35 + Double(i) / Double(max(levels.count, 1)) * 0.65)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.08), value: levels)
    }
}

private struct RingLayer: View {
    let index: Int
    let t: Double
    let level: Double

    var body: some View {
        let i = Double(index)
        let phase: Double = t * (0.6 + i * 0.25) + i
        let gradient = AngularGradient(colors: [Palette.cyan, Palette.violet, .white, Palette.cyan],
                                       center: .center, angle: .degrees(phase * 90))
        let grow: CGFloat = 1 + CGFloat(level) * (0.30 + CGFloat(i) * 0.22) + CGFloat(sin(phase * 2)) * 0.03
        return Circle()
            .stroke(gradient, lineWidth: 1.4 - CGFloat(i) * 0.3)
            .scaleEffect(grow)
            .opacity(0.9 - i * 0.25)
            .blur(radius: CGFloat(i) * 0.6)
    }
}
