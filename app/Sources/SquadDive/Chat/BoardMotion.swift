import SwiftUI

// How the board's drawings move: they draw themselves once as the board opens, and glide when what they show changes.

extension Motion {
    /// A bar, line or ring going to a new value. Nil when macOS is set to reduce motion.
    static var data: Animation? { allowed ? slide : nil }
    /// A drawing as it first shows.
    static let draw = curve(0.3, 0, 0.15, 1, 0.95)
}

/// Goes from 0 to 1 once, as its drawing first shows.
struct DrawsIn<Content: View>: View {
    var delay = 0.15
    @ViewBuilder var content: (Double) -> Content
    @State private var at = Motion.allowed ? 0.0 : 1.0
    var body: some View {
        content(at).onAppear { if at < 1 { withAnimation(Motion.draw.delay(delay)) { at = 1 } } }
    }
}

/// Several numbers that move together.
struct Levels: VectorArithmetic {
    var at: [Double]
    static let zero = Levels(at: [])
    static func + (a: Levels, b: Levels) -> Levels { join(a, b, +) }
    static func - (a: Levels, b: Levels) -> Levels { join(a, b, -) }
    mutating func scale(by k: Double) { at = at.map { $0 * k } }
    var magnitudeSquared: Double { at.reduce(0) { $0 + $1 * $1 } }
    private static func join(_ a: Levels, _ b: Levels, _ f: (Double, Double) -> Double) -> Levels {
        Levels(at: (0..<max(a.at.count, b.at.count)).map { f(a.at[safe: $0] ?? 0, b.at[safe: $0] ?? 0) })
    }

    /// `values` between 0 for `lo` and 1 for `hi`.
    init(at: [Double]) { self.at = at }
    init(_ values: [Double], lo: Double, hi: Double) { at = values.map { hi > lo ? ($0 - lo) / (hi - lo) : 0.5 } }

    /// The height of a line through the numbers, `part` of the way along it.
    func height(_ part: Double, stepped: Bool) -> Double {
        guard let last = at.last else { return 0 }
        if stepped { return at[safe: Int(part * Double(at.count))] ?? last }
        let p = part * Double(at.count - 1), i = Int(p)
        guard i >= 0, i < at.count - 1 else { return p <= 0 ? at[0] : last }
        return at[i] + (at[i + 1] - at[i]) * (p - Double(i))
    }
}

/// A line that draws itself with its dot at the front, and bends when its numbers change.
struct Trace: View, Animatable {
    var levels: Levels
    var drawn: Double
    var tint: Color
    var stepped = false
    var width: CGFloat = 2
    /// Where 1 and 0 are, and where the area under the line ends, as parts of the height. No `base`: no area.
    var top: CGFloat, bottom: CGFloat
    var base: CGFloat?
    var left: CGFloat, right: CGFloat

    var animatableData: AnimatablePair<Levels, Double> {
        get { AnimatablePair(levels, drawn) }
        set { levels = newValue.first; drawn = newValue.second }
    }

    var body: some View {
        GeometryReader { g in
            let n = levels.at.count, room = g.size.width - left - right, y = { (l: Double) in (bottom - (bottom - top) * CGFloat(l)) * g.size.height }
            let line = Path { p in
                for (i, l) in levels.at.enumerated() {
                    let x = left + room * CGFloat(i) / CGFloat(max(1, stepped ? n : n - 1)), q = CGPoint(x: x, y: y(l))
                    i == 0 ? p.move(to: q) : p.addLine(to: q)
                    if stepped { p.addLine(to: CGPoint(x: x + room / CGFloat(n), y: q.y)) }
                }
            }
            let front = left + room * CGFloat(drawn)
            ZStack(alignment: .topLeading) {
                if let base {
                    Path { p in p.addPath(line); p.addLine(to: CGPoint(x: left + room, y: base * g.size.height)); p.addLine(to: CGPoint(x: left, y: base * g.size.height)); p.closeSubpath() }
                        .fill(LinearGradient(colors: [tint.opacity(0.26), tint.opacity(0)], startPoint: UnitPoint(x: 0.5, y: top), endPoint: UnitPoint(x: 0.5, y: base)))
                }
                line.stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            .mask(alignment: .leading) { Rectangle().frame(width: drawn >= 1 ? g.size.width : max(0, front)) }
            ChartDot(tint: tint).position(x: front, y: y(levels.height(drawn, stepped: stepped))).opacity(min(1, drawn * 8))
        }
        .allowsHitTesting(false)
    }
}

// MARK: On its way

/// Something going from one place to another: how far it is, and how it says so.
struct Journey: Equatable {
    var from: String, to: String
    var part: Double
    var line: String?
    var symbol: String?
    /// It moves by itself, by the clock.
    var timed = false
    var done: Bool { part >= 1 }

    /// Nil unless both ends are named.
    init?(_ d: [String: Any], now: Date = Date()) {
        guard let from = BoardData.text(d, "from"), let to = BoardData.text(d, "to") else { return nil }
        self.from = from; self.to = to
        symbol = BoardData.text(d, "icon")
        let label = BoardData.text(d, "label")
        if let start = BoardData.date(d, "start"), let end = BoardData.date(d, "end"), end > start {
            timed = true
            part = min(1, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start)))
            line = now < start ? "Leaves \(BoardData.moment(start, now: now))" : now < end ? "\(Self.left(end.timeIntervalSince(now))) left" : label ?? "Arrived"
        } else {
            part = min(1, max(0, (BoardData.number(d, "value") ?? 0) / (BoardData.number(d, "of").flatMap { $0 > 0 ? $0 : nil } ?? 1)))
            line = label
        }
    }

    static func left(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded(.up)))
        return m >= 2880 ? "\(m / 1440) days" : m >= 60 ? "\(m / 60)h\(m % 60 > 0 ? " \(m % 60)m" : "")" : "\(m) min"
    }
}

/// The way between two places with what travels it: behind it a line, ahead of it dots.
private struct Arc: View, Animatable {
    var part: Double
    var symbol: String?
    var tint: Color
    var animatableData: Double { get { part } set { part = newValue } }

    /// Where the traveller is on the curve, and which way it is heading. Kept out of the view and spelled out in small typed
    /// steps: written as one expression, older Swift compilers give up on it.
    private static func spot(from a: CGPoint, over top: CGPoint, to b: CGPoint, at t: CGFloat) -> (at: CGPoint, lean: Double) {
        let s: CGFloat = 1 - t
        let first: CGFloat = s * s, middle: CGFloat = 2 * s * t, last: CGFloat = t * t
        let x: CGFloat = first * a.x + middle * top.x + last * b.x
        let y: CGFloat = first * a.y + middle * top.y + last * b.y
        let dx: CGFloat = s * (top.x - a.x) + t * (b.x - top.x)
        let dy: CGFloat = s * (top.y - a.y) + t * (b.y - top.y)
        return (CGPoint(x: x, y: y), Double(atan2(dy, dx)))
    }

    var body: some View {
        GeometryReader { g in
            let a = CGPoint(x: 12, y: g.size.height - 8), b = CGPoint(x: g.size.width - 12, y: g.size.height - 8), top = CGPoint(x: g.size.width / 2, y: 24 - g.size.height)
            let t = CGFloat(min(1, max(0, part)))
            let spot = Arc.spot(from: a, over: top, to: b, at: t)
            let at = spot.at, lean = spot.lean
            // The way so far is the first part of the same curve.
            let bend = CGPoint(x: a.x + (top.x - a.x) * t, y: a.y + (top.y - a.y) * t)
            Path { $0.move(to: a); $0.addQuadCurve(to: b, control: top) }.stroke(DS.ink3.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.5, 5]))
            Path { $0.move(to: a); $0.addQuadCurve(to: at, control: bend) }.stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            Circle().fill(tint).frame(width: 8, height: 8).position(a)
            if part >= 1 { DoneMark(size: 20).position(b) } else {
                Circle().fill(DS.tile).overlay(Circle().strokeBorder(DS.ink3, lineWidth: 1.5)).frame(width: 9, height: 9).position(b)
                Group {
                    if let symbol {
                        let plane = symbol.hasPrefix("airplane")
                        Image(systemName: symbol).font(.system(size: plane ? 20 : 15, weight: .medium)).foregroundStyle(tint).rotationEffect(plane ? .radians(lean) : .zero)
                            .padding(3).background(Circle().fill(DS.tile))
                    } else { Circle().fill(tint).frame(width: 14, height: 14).padding(3).background(Circle().fill(DS.tile)) }
                }
                .position(at)
            }
        }
        .accessibilityHidden(true)
    }
}

struct JourneyBody: View {
    let d: [String: Any]
    let tint: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { t in
            if let j = Journey(d, now: t.date) {
                VStack(spacing: 4) {
                    DrawsIn { at in Arc(part: j.part * at, symbol: j.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 }, tint: tint) }
                        .frame(minHeight: 40).animation(Motion.data, value: j.part)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { place(j.from); Spacer(minLength: 0); note(j).fixedSize(); Spacer(minLength: 0); place(j.to) }
                        VStack(spacing: 1) { HStack(spacing: 8) { place(j.from); Spacer(minLength: 0); place(j.to) }; note(j) }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(j.from) to \(j.to), \(j.line ?? "\(Int((j.part * 100).rounded())) percent")")
            }
        }
    }
    private func place(_ name: String) -> some View { Text(name).font(.system(size: 14, weight: .medium)).tracking(-0.2).foregroundStyle(DS.ink).lineLimit(1) }
    @ViewBuilder private func note(_ j: Journey) -> some View { if let l = j.line { BoardNote(l, lines: 1).contentTransition(.numericText()).animation(Motion.data, value: l) } }
}
