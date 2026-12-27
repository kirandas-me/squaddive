import AppKit
import SwiftUI
import ThinkingOrbsKit

/// One dot of an agent's face: a square pixel of its letter, or a round dot of the orb.
struct FaceDot: Equatable {
    var x: Double, y: Double
    /// Half its width.
    var r: Double
    var alpha: Double
    /// 1 is a circle, 0 a square.
    var round: Double
}

/// What an agent's face shows: its letter at rest, the orb while it works.
enum FaceForm: Equatable {
    case letter(Character)
    case orb(OrbState)
}

/// The letters, and how their pixels become the orb's dots and come back.
enum PixelFace {
    static let flight: TimeInterval = 0.75

    // MARK: Letters

    /// Five by seven, one number per row, the leftmost pixel in the highest bit.
    private static let glyphs: [Character: [UInt16]] = [
        "A": [14, 17, 17, 31, 17, 17, 17], "B": [30, 17, 17, 30, 17, 17, 30], "C": [14, 17, 16, 16, 16, 17, 14],
        "D": [30, 17, 17, 17, 17, 17, 30], "E": [31, 16, 16, 30, 16, 16, 31], "F": [31, 16, 16, 30, 16, 16, 16],
        "G": [14, 17, 16, 23, 17, 17, 14], "H": [17, 17, 17, 31, 17, 17, 17], "I": [31, 4, 4, 4, 4, 4, 31],
        "J": [7, 2, 2, 2, 2, 18, 12], "K": [17, 18, 20, 24, 20, 18, 17], "L": [16, 16, 16, 16, 16, 16, 31],
        "M": [17, 27, 21, 21, 17, 17, 17], "N": [17, 25, 21, 19, 17, 17, 17], "O": [14, 17, 17, 17, 17, 17, 14],
        "P": [30, 17, 17, 30, 16, 16, 16], "Q": [14, 17, 17, 17, 21, 18, 13], "R": [30, 17, 17, 30, 20, 18, 17],
        "S": [15, 16, 16, 14, 1, 1, 30], "T": [31, 4, 4, 4, 4, 4, 4], "U": [17, 17, 17, 17, 17, 17, 14],
        "V": [17, 17, 17, 17, 17, 10, 4], "W": [17, 17, 17, 21, 21, 27, 17], "X": [17, 17, 10, 4, 10, 17, 17],
        "Y": [17, 17, 10, 4, 4, 4, 4], "Z": [31, 1, 2, 4, 8, 16, 31],
        "0": [14, 17, 19, 21, 25, 17, 14], "1": [4, 12, 4, 4, 4, 4, 14], "2": [14, 17, 1, 6, 8, 16, 31],
        "3": [30, 1, 1, 14, 1, 1, 30], "4": [2, 6, 10, 18, 31, 2, 2], "5": [31, 16, 30, 1, 1, 17, 14],
        "6": [6, 8, 16, 30, 17, 17, 14], "7": [31, 1, 2, 4, 8, 8, 8], "8": [14, 17, 17, 14, 17, 17, 14],
        "9": [14, 17, 17, 15, 1, 2, 12],
    ]

    struct Bitmap { let columns: Int, rows: Int, on: [(x: Int, y: Int)] }
    @MainActor private static var drawn: [Character: Bitmap] = [:]

    /// The first character of a name as pixels. Letters that aren't in the alphabet above are drawn small from the system font.
    @MainActor static func bitmap(_ c: Character) -> Bitmap {
        if let hit = drawn[c] { return hit }
        let made: Bitmap
        if let rows = glyphs[c] {
            made = Bitmap(columns: 5, rows: 7, on: rows.enumerated().flatMap { y, row in (0..<5).filter { row >> (4 - $0) & 1 == 1 }.map { ($0, y) } })
        } else { made = fromFont(c) }
        drawn[c] = made
        return made
    }

    @MainActor private static func fromFont(_ c: Character) -> Bitmap {
        let side = 11, blank = Bitmap(columns: 5, rows: 7, on: [(2, 3)])
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return blank }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let text = NSAttributedString(string: String(c), attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white])
        let box = text.size()
        text.draw(at: NSPoint(x: (Double(side) - box.width) / 2, y: (Double(side) - box.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        var on: [(x: Int, y: Int)] = []
        for y in 0..<side { for x in 0..<side where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.42 { on.append((x, y)) } }
        guard let left = on.map(\.x).min(), let right = on.map(\.x).max(), let top = on.map(\.y).min(), let bottom = on.map(\.y).max() else { return blank }
        return Bitmap(columns: right - left + 1, rows: bottom - top + 1, on: on.map { ($0.x - left, $0.y - top) })
    }

    // MARK: Dots

    /// The face at one moment. `t` only matters to the orb, which never stands still. `scale` is the display's pixels per point:
    /// letters sit exactly on them, so every pixel of a letter is as wide and as bright as the next.
    @MainActor static func dots(_ form: FaceForm, size: Double, scale: Double = 2, at t: TimeInterval) -> [FaceDot] {
        switch form {
        case .letter(let c):
            let b = bitmap(c)
            func snap(_ v: Double) -> Double { (v * scale).rounded() / scale }
            let cell = max(1 / scale, snap(size * 0.55 / Double(max(b.rows, 7)))), gap = cell * scale >= 3 ? 0.5 : 0, r = (cell - gap) / 2
            let x0 = snap((size - cell * Double(b.columns)) / 2), y0 = snap((size - cell * Double(b.rows)) / 2)
            return b.on.map { FaceDot(x: x0 + Double($0.x) * cell + r, y: y0 + Double($0.y) * cell + r, r: r, alpha: 1, round: 0) }
        case .orb(let state):
            let small = size <= 28, preset = resolvePreset(state, small ? .px20 : .px64), base = small ? 20.0 : 64.0
            // The working orbits use less of their square than the other orbs do.
            let side = size * (state == .working && !small ? 1.15 : 0.94), zoom = side / base, inset = (size - side) / 2
            return orbFrame(preset, size: base, t: t * preset.speed).dots.map {
                FaceDot(x: inset + $0.x * zoom, y: inset + $0.y * zoom, r: max(0.55, $0.r * zoom * 1.3), alpha: $0.a * (1 - 0.55 * min(1, max(0, $0.white))), round: 1)
            }
        }
    }

    /// Dots on their way from one face to another; `p` runs from 0 to 1. Each one takes its own path, a little apart from its
    /// neighbours, and swings around the middle. At 0 and 1 this looks exactly like the two faces.
    static func between(_ a: [FaceDot], _ b: [FaceDot], _ p: Double, size: Double) -> [FaceDot] {
        if p <= 0 || b.isEmpty { return a }
        if p >= 1 || a.isEmpty { return b }
        // Neighbours stay neighbours: both faces are read in the same order.
        func reading(_ d: [FaceDot]) -> [FaceDot] { d.sorted { ($0.y, $0.x) < ($1.y, $1.x) } }
        let from = reading(a), to = reading(b), n = max(from.count, to.count), mid = size / 2
        return (0..<n).map { i in
            let fi = i * from.count / n, ti = i * to.count / n
            var f = from[fi], g = to[ti]
            // Several dots can share a place. Only the first is seen there.
            if i > 0, (i - 1) * from.count / n == fi { f.alpha = 0 }
            if i > 0, (i - 1) * to.count / n == ti { g.alpha = 0 }
            let late = 0.3 * noise(i), q = min(1, max(0, (p - late) / 0.7)), e = q * q * (3 - 2 * q), out = sin(.pi * e)
            let x = f.x + (g.x - f.x) * e - mid, y = f.y + (g.y - f.y) * e - mid
            let turn = out * 0.55, grow = 1 + out * (0.12 + 0.2 * noise(i + 71))
            return FaceDot(x: mid + (x * cos(turn) - y * sin(turn)) * grow, y: mid + (x * sin(turn) + y * cos(turn)) * grow,
                           r: f.r + (g.r - f.r) * e, alpha: f.alpha + (g.alpha - f.alpha) * e, round: f.round + (g.round - f.round) * e)
        }
    }

    /// A hop that runs through the letter from the left: `p` runs from 0 to 1.
    static func wave(_ d: [FaceDot], _ p: Double, size: Double) -> [FaceDot] {
        guard p > 0, p < 1 else { return d }
        return d.map { dot in
            let near = 1 - min(1, abs((dot.x + dot.y * 0.35) / size - (p * 1.7 - 0.2)) / 0.2), lift = near * near * (3 - 2 * near)
            var o = dot
            o.y -= lift * size * 0.05
            return o
        }
    }

    private static func noise(_ i: Int) -> Double { let h = sin(Double(i) * 12.9898 + 4.1) * 43758.5453; return h - h.rounded(.down) }

    static func paint(_ dots: [FaceDot], in context: inout GraphicsContext, color: Color = .white) {
        for d in dots where d.alpha > 0.02 {
            let box = CGRect(x: d.x - d.r, y: d.y - d.r, width: d.r * 2, height: d.r * 2)
            let path = d.round < 0.02 ? Path(box) : Path(roundedRect: box, cornerRadius: d.r * d.round)
            context.fill(path, with: .color(color.opacity(d.alpha)))
        }
    }
}

/// Draws a face, and flies its pixels to the next one when it changes. It only redraws while something moves.
struct PixelFaceView: View {
    let form: FaceForm
    var size: CGFloat
    /// Let a small wave run through the letter now and then (the dock).
    var lively = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.displayScale) private var scale
    @State private var from: [FaceDot] = []
    @State private var start = Date.distantPast
    @State private var flying = false
    @State private var waveStart = Date.distantPast
    @State private var waving = false

    private var isOrb: Bool { if case .orb = form { return true }; return false }

    @MainActor private func dots(_ form: FaceForm, at now: Date) -> [FaceDot] {
        let landing = start.addingTimeInterval(PixelFace.flight), side = Double(size), scale = Double(scale)
        // With Reduce Motion the orb is one still picture, and faces change without a flight.
        if still { return PixelFace.dots(form, size: side, scale: scale, at: 0.6) }
        // Fly to where the orb's dots will be on landing, so it carries on from there without a jump.
        if now < landing {
            let goal = PixelFace.dots(form, size: side, scale: scale, at: landing.timeIntervalSinceReferenceDate)
            return PixelFace.between(from, goal, now.timeIntervalSince(start) / PixelFace.flight, size: side)
        }
        let rest = PixelFace.dots(form, size: side, scale: scale, at: now.timeIntervalSinceReferenceDate)
        return isOrb ? rest : PixelFace.wave(rest, now.timeIntervalSince(waveStart) / 0.9, size: side)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still || !(flying || waving || isOrb))) { ctx in
            Canvas { context, _ in PixelFace.paint(dots(form, at: ctx.date), in: &context) }
        }
        .frame(width: size, height: size)
        .onChange(of: form) { old, _ in
            guard !still else { return }
            let now = Date()
            from = dots(old, at: now)   // also right halfway through a flight
            start = now
            flying = true
        }
        .task(id: start) {
            guard flying else { return }
            try? await Task.sleep(for: .seconds(PixelFace.flight + 0.1))
            if !Task.isCancelled { flying = false }
        }
        .task(id: lively && !isOrb && !still) {
            guard lively, !isOrb, !still else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 7...12)))
                if Task.isCancelled { break }
                waveStart = Date(); waving = true
                try? await Task.sleep(for: .seconds(1))
                waving = false
            }
        }
        .accessibilityHidden(true)
    }
}
