import SwiftUI

/// A face big enough to look at: the letter in pixels, or the globe of dots it turns into. It is the first thing a new user meets, and
/// it listens while somebody teaches it their voice.
struct HeroFace: View, Animatable {
    /// The agent's name. Empty is the globe.
    var name = ""
    /// Show the globe even with a name (listening).
    var globe = false
    /// Its colour, when it is lit.
    var tint: NSColor? = nil
    /// The colour of the ring around it while it learns.
    var ringTint: NSColor? = nil
    /// 0…1: how loud it is right now, which ripples through the globe.
    var level: Double = 0
    /// 0…3: how many of the three lines have been said.
    var taught: Double? = nil
    /// The arc around someone who works (turning) or who needs the user (resting).
    var arc: Arc? = nil
    enum Arc { case turning, resting }
    /// How much of its box the disc takes; the ring gets the rest.
    var disc = 0.80

    nonisolated var animatableData: Double {
        get { MainActor.assumeIsolated { taught ?? 0 } }
        set { MainActor.assumeIsolated { if taught != nil { taught = newValue } } }
    }

    @Environment(\.accessibilityReduceMotion) private var still
    @State private var from = 0.0
    @State private var turned = Date.distantPast
    @State private var last: Character = "O"
    @State private var flying = false
    @Environment(\.displayScale) private var scale

    private static let dots = 150
    private static let turn = 0.75
    private static let sphere: [(x: Double, y: Double, z: Double)] = (0..<dots).map { i in
        let y = 1 - 2 * (Double(i) + 0.5) / Double(dots), a = Double(i) * 2.39996, r = (1 - y * y).squareRoot()
        return (cos(a) * r, y, sin(a) * r)
    }

    private var goal: Double { globe || name.isEmpty ? 1 : 0 }

    /// 0 is the letter, 1 the globe.
    private func shape(_ now: Date) -> Double {
        if still { return goal }
        let gone = now.timeIntervalSince(turned) / Self.turn
        return goal > from ? min(goal, from + gone) : max(goal, from - gone)
    }

    /// A letter at rest is one picture. Everything else moves.
    private var moves: Bool { goal > 0 || flying || arc == .turning || taught != nil || name.isEmpty }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still || !moves)) { ctx in
            Canvas { c, size in draw(&c, size.width, ctx.date) }
        }
        .onAppear { from = goal; if let l = name.uppercased().first { last = l } }
        .onChange(of: goal) { old, _ in
            let gone = Date().timeIntervalSince(turned) / Self.turn
            from = old > from ? min(old, from + gone) : max(old, from - gone)
            turned = Date(); flying = true
        }
        .task(id: turned) {
            guard flying else { return }
            try? await Task.sleep(for: .seconds(Self.turn + 0.1))
            if !Task.isCancelled { flying = false }
        }
        .onChange(of: name) { _, n in if let l = n.uppercased().first { last = l } }
        .accessibilityHidden(true)
    }

    private func draw(_ c: inout GraphicsContext, _ w: Double, _ now: Date) {
        let h = w / 2, R = h * disc, big = w > 75, t = still ? 2600 : now.timeIntervalSinceReferenceDate * 1000
        let s = shape(now), q = s * s * (3 - 2 * s), mid = CGPoint(x: h, y: h)
        func ball(_ r: Double) -> Path { Path(ellipseIn: CGRect(x: h - r, y: h - r, width: r * 2, height: r * 2)) }
        let lit = tint?.usingColorSpace(.sRGB), rgb = lit.map { ($0.redComponent, $0.greenComponent, $0.blueComponent) }
        let glow = lit.map { Color(nsColor: $0) }

        if let glow {
            c.fill(ball(h), with: .radialGradient(Gradient(colors: [glow.opacity(0.6), glow.opacity(0)]), center: mid, startRadius: R * 0.8, endRadius: h))
        }
        c.fill(ball(R), with: .linearGradient(Gradient(colors: [Color(red: 0.212, green: 0.212, blue: 0.22), Color(red: 0.035, green: 0.035, blue: 0.039)]),
                                              startPoint: CGPoint(x: 0, y: h - R), endPoint: CGPoint(x: 0, y: h + R)))
        if let glow, q > 0 {
            c.fill(ball(R), with: .radialGradient(Gradient(colors: [glow.opacity(0.3 * q), glow.opacity(0)]), center: CGPoint(x: h, y: h * 1.1), startRadius: 0, endRadius: R))
        }
        var rim = c
        rim.opacity = 1 - q * 0.6
        rim.stroke(ball(R), with: .linearGradient(Gradient(colors: [Color(white: 0.925), Color(white: 0.427), Color(white: 0.706)]), startPoint: .zero, endPoint: CGPoint(x: w, y: w)),
                   lineWidth: w * (big ? 0.008 : 0.018))

        let letter = PixelFace.bitmap(name.uppercased().first ?? last), cells = letter.on
        var u = R * 0.176 * 7 / Double(max(7, letter.rows))
        // At rest a small letter sits on whole pixels, so its edges stay sharp.
        let px1 = 1 / Double(scale), sharp = q < 0.02 && !big
        if sharp { u = max(px1, (u / px1).rounded() * px1) }
        let a = t / 1500, left = Double(letter.columns - 1) / 2, top = Double(letter.rows - 1) / 2
        for i in 0..<Self.dots {
            if q < 0.02, i >= cells.count { break }
            let cell = cells[i % cells.count], lx = (Double(cell.x) - left) * u, ly = (Double(cell.y) - top) * u, p = Self.sphere[i]
            let px = p.x * cos(a) + p.z * sin(a), pz = p.z * cos(a) - p.x * sin(a), d = (pz + 1) / 2
            let ripple = still ? 1 : 1 + 0.20 * level * sin(t / 95 + p.y * 5) * abs(sin(t / 310)) + 0.03 * sin(t / 600 + Double(i))
            let ox = px * R * 0.74 * ripple, oy = p.y * R * 0.74 * ripple
            let x = h + lx + (ox - lx) * q, y = h + ly + (oy - ly) * q, r = u * 0.44 * (1 - q) + q * w * ((big ? 0.0045 : 0.008) + (big ? 0.008 : 0.017) * d * d)
            let color: Color
            if let rgb {
                let v = q * d * 0.45
                color = Color(red: rgb.0 + (1 - rgb.0) * v, green: rgb.1 + (1 - rgb.1) * v, blue: rgb.2 + (1 - rgb.2) * v)
            } else { color = Color(white: 0.88 - ly / (R * 1.3) * 0.22) }
            var box = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
            if sharp {
                let side = u > px1 * 2.5 ? u - px1 * 0.5 : u, x0 = ((h - Double(letter.columns) * u / 2) / px1).rounded() * px1, y0 = ((h - Double(letter.rows) * u / 2) / px1).rounded() * px1
                box = CGRect(x: x0 + Double(cell.x) * u, y: y0 + Double(cell.y) * u, width: side, height: side)
            }
            c.fill(q < 0.4 ? Path(box) : Path(ellipseIn: box), with: .color(color.opacity((1 - q) + q * (0.22 + 0.78 * d))))
        }

        if let arc {
            let at = arc == .resting || still ? -1.9 : t / 520
            let line = Path { $0.addArc(center: mid, radius: h * 0.95, startAngle: .radians(at), endAngle: .radians(at + 1.7), clockwise: false) }
            c.stroke(line, with: .color(Color(nsColor: ringTint ?? tint ?? .white)), style: StrokeStyle(lineWidth: max(1, w * 0.032), lineCap: .round))
        }

        if let taught {
            for i in 0..<3 {
                let start = -1.571 + Double(i) * 2.094 + 0.09, part = min(1, max(0, taught - Double(i)))
                func arc(_ share: Double) -> Path {
                    Path { $0.addArc(center: mid, radius: h * 0.94, startAngle: .radians(start), endAngle: .radians(start + 1.914 * share), clockwise: false) }
                }
                let line = StrokeStyle(lineWidth: w * 0.018, lineCap: .round)
                c.stroke(arc(1), with: .color(.white.opacity(0.28)), style: line)
                if part > 0 { c.stroke(arc(part), with: .color(Color(nsColor: ringTint ?? tint ?? .white)), style: line) }
            }
        }
    }
}
