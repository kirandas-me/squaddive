import SwiftUI

// The board's charts: one accent, no axes, a dot on the latest value.

/// A soft area under a line, with a label under each point. The point under the pointer shows its value.
struct AreaChart: View {
    var values: [Double]
    var labels: [String] = []
    var tint: Color = DS.accent
    var format: (Double) -> String = BoardNumber.text
    @State private var hot: Int?

    var body: some View {
        GeometryReader { g in
            let k = g.size.height / 84, base = 66 * k, x = { (i: Int) in 10 + CGFloat(i) * (g.size.width - 20) / CGFloat(max(1, values.count - 1)) }
            // The lowest point sits a little under the middle, however small the moves are.
            let hi = values.max() ?? 1, least = values.min() ?? 0, lo = hi > least ? least - (hi - least) * 0.85 : least - 1
            let y = { (v: Double) in (62 - CGFloat((v - lo) / max(hi - lo, 0.0001)) * 46) * k }
            let line = Path { p in for (i, v) in values.enumerated() { let q = CGPoint(x: x(i), y: y(v)); i == 0 ? p.move(to: q) : p.addLine(to: q) } }
            let last = values.count - 1
            ZStack(alignment: .topLeading) {
                Path { p in p.addPath(line); p.addLine(to: CGPoint(x: x(last), y: base)); p.addLine(to: CGPoint(x: x(0), y: base)); p.closeSubpath() }
                    .fill(LinearGradient(colors: [tint.opacity(0.26), tint.opacity(0)], startPoint: UnitPoint(x: 0.5, y: y(hi) / g.size.height), endPoint: UnitPoint(x: 0.5, y: base / g.size.height)))
                line.stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                ForEach(Array(Set([hot, last].compactMap { $0 })).sorted(), id: \.self) { i in
                    ChartDot(tint: tint).position(x: x(i), y: y(values[i])).transition(.opacity)
                }
                if let hot, hot != last || values.count == 1 {
                    Text(format(values[hot])).font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(DS.ink).fixedSize()
                        .modifier(ChartLabel(x: x(hot), y: y(values[hot]) - 13, index: hot, last: last))
                }
                ForEach(shown(g.size.width), id: \.self) { i in
                    Text(labels[i]).font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(DS.ink3).fixedSize()
                        .modifier(ChartLabel(x: x(i), y: base + 11, index: i, last: last))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var at: Int?
                if case .active(let p) = phase, values.count > 1 { at = min(last, max(0, Int(((p.x - 10) / (g.size.width - 20) * CGFloat(last)).rounded()))) }
                if at != hot { withAnimation(.easeOut(duration: 0.12)) { hot = at } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(values.enumerated().map { "\(labels[safe: $0] ?? "") \(format($1))" }.joined(separator: ", "))
    }

    /// As many labels as fit, always with the last.
    private func shown(_ width: CGFloat) -> [Int] {
        let n = min(labels.count, values.count)
        guard n > 0 else { return [] }
        let widest = CGFloat(labels.map(\.count).max() ?? 1) * 6.6 + 10
        let step = max(1, Int((widest / max(1, (width - 20) / CGFloat(max(1, n - 1)))).rounded(.up)))
        return stride(from: n - 1, through: 0, by: -step).reversed()
    }
}

private struct ChartDot: View {
    var tint: Color
    var body: some View { Circle().fill(tint).frame(width: 8, height: 8).padding(1).background(Circle().fill(DS.tile)).allowsHitTesting(false) }
}

/// Centres a label on its point, and keeps the first and last inside the chart.
private struct ChartLabel: ViewModifier {
    var x: CGFloat, y: CGFloat, index: Int, last: Int
    func body(content: Content) -> some View {
        let edge: HorizontalAlignment = index == 0 ? .leading : index == last ? .trailing : .center
        Color.clear.frame(width: 0, height: 0).overlay(alignment: Alignment(horizontal: edge, vertical: .center)) { content }.offset(x: x, y: y).allowsHitTesting(false)
    }
}

/// Plain bars, the latest one in colour (or `lit`).
struct BarStrip: View {
    var values: [Double]
    var tint: Color = DS.accent
    var lit: Int?
    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 1, 0.0001), step = g.size.width / CGFloat(max(1, values.count)), gap = min(4, step * 0.3)
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                let h = max(2, g.size.height * CGFloat(max(0, v) / top))
                RoundedRectangle(cornerRadius: min(3, (step - gap) / 2), style: .continuous).fill(i == lit ?? values.count - 1 ? tint : DS.lineStrong)
                    .frame(width: max(1, step - gap), height: h).offset(x: CGFloat(i) * step, y: g.size.height - h)
            }
        }
        .accessibilityHidden(true)
    }
}

/// How a value went, in steps, with a dot on where it is now.
struct SteppedLine: View {
    var values: [Double]
    var tint: Color = DS.accent
    var body: some View {
        GeometryReader { g in
            let lo = values.min() ?? 0, hi = values.max() ?? 1, w = g.size.width - 6, h = g.size.height
            let y = { (v: Double) in hi == lo ? h / 2 : h * 0.18 + CGFloat((hi - v) / (hi - lo)) * h * 0.60 }
            let step = w / CGFloat(max(1, values.count))
            Path { p in
                for (i, v) in values.enumerated() {
                    let a = CGPoint(x: 2 + CGFloat(i) * step, y: y(v))
                    if i == 0 { p.move(to: a) } else { p.addLine(to: a) }
                    p.addLine(to: CGPoint(x: a.x + step, y: a.y))
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            if let v = values.last { ChartDot(tint: tint).position(x: 2 + w, y: y(v)) }
        }
        .accessibilityHidden(true)
    }
}

/// Part of a whole: 84 across.
struct BoardRing: View {
    var fraction: Double
    var tint: Color = DS.accent
    var body: some View {
        ZStack {
            Circle().inset(by: 7).stroke(DS.accentSoft, lineWidth: 9)
            Circle().inset(by: 7).trim(from: 0, to: min(1, max(0, fraction))).stroke(tint, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(-90))
                .opacity(fraction > 0 ? 1 : 0)
        }
        .frame(width: 84, height: 84)
        .animation(Motion.soft, value: fraction)
        .accessibilityHidden(true)
    }
}

/// One small square per run, oldest first: fine, slow or failed.
struct MarkGrid: View {
    var marks: [String]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 14), spacing: 4) {
            ForEach(Array(marks.suffix(28).enumerated()), id: \.offset) { _, m in
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Self.colour(m)).aspectRatio(1, contentMode: .fit)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(marks.filter { $0 == "ok" }.count) of \(marks.count) fine")
    }
    static func colour(_ m: String) -> Color { m == "ok" ? DS.green.opacity(0.85) : m == "bad" ? DS.red : m == "none" ? DS.lineStrong : RailFace.needs }
}

/// The hours ahead on the weather widget: bars for the chance of rain, or a line for the temperature when it stays dry.
struct HoursAhead: View {
    var hours: [BoardWeather.Hour]
    var wet: Bool

    var body: some View {
        GeometryReader { g in
            let k = g.size.width / CGFloat(max(1, hours.count)), room = g.size.height - 12
            let lo = hours.map(\.temperature).min() ?? 0, hi = hours.map(\.temperature).max() ?? 1
            let y = { (t: Double) in hi - lo < 0.5 ? room / 2 : 4 + CGFloat((hi - t) / (hi - lo)) * (room - 8) }
            let x = { (i: Int) in CGFloat(i) * k + k * 0.33 }
            if wet {
                ForEach(Array(hours.enumerated()), id: \.offset) { i, h in
                    let tall = max(2, room * CGFloat(h.rain) / 100)
                    RoundedRectangle(cornerRadius: min(3, tall / 2), style: .continuous).fill(.white.opacity(h.rain >= BoardWeather.wet ? 1 : 0.45))
                        .frame(width: k * 0.65, height: tall).offset(x: CGFloat(i) * k, y: room - tall)
                }
            } else {
                Path { p in for (i, h) in hours.enumerated() { let q = CGPoint(x: x(i), y: y(h.temperature)); i == 0 ? p.move(to: q) : p.addLine(to: q) } }
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            ForEach(marks, id: \.self) { i in
                Text(hours[i].label).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white.opacity(0.95)).fixedSize().offset(x: CGFloat(i) * k, y: room + 2)
            }
        }
        .accessibilityHidden(true)
    }

    /// The first hour, the hour the rain starts (or the middle), and the last.
    private var marks: [Int] {
        let n = hours.count
        guard n > 2 else { return Array(hours.indices) }
        let mid = wet ? hours.firstIndex { $0.rain >= BoardWeather.wet } ?? n / 2 : n / 2
        return [0] + (mid > 1 && mid < n - 2 ? [mid] : []) + [n - 1]
    }
}

enum BoardNumber {
    /// How a value went in at most `n` steps, each the middle of a stretch, ending on where it is now.
    static func fewer(_ v: [Double], _ n: Int) -> [Double] {
        guard v.count > n, n > 1, let last = v.last else { return v }
        return (0..<n - 1).map { i in
            let part = v[(i * (v.count - 1) / (n - 1))..<((i + 1) * (v.count - 1) / (n - 1))]
            return part.reduce(0, +) / Double(part.count)
        } + [last]
    }

    /// 7940 as "7,940", and 3.1415 as "3.14".
    static func text(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...(abs(v) < 100 ? 2 : 0)))) }

    /// A currency sign goes in front of its number; any other unit comes after it.
    static func text(_ v: Double, unit: String?) -> String {
        guard let unit, !unit.isEmpty else { return text(v) }
        if isSign(unit) { return (v < 0 ? "−" : "") + unit + text(abs(v)) }
        return text(v) + (unit == "%" ? unit : " " + unit)
    }

    static func isSign(_ unit: String) -> Bool { unit.count <= 2 && unit.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol } }

    /// Whether labels are moments, one after the other (months, days, hours, years), and not names of things side by side.
    static func overTime(_ labels: [String]) -> Bool {
        let c = Calendar.current, en = Calendar(identifier: .gregorian)
        let words = Set((c.shortMonthSymbols + c.shortWeekdaySymbols + en.shortMonthSymbols + en.shortWeekdaySymbols + ["today", "yest", "now", "last", "this", "week"]).map { $0.lowercased().prefix(3) })
        let whole = Set((c.monthSymbols + c.weekdaySymbols + c.shortMonthSymbols + c.shortWeekdaySymbols + c.veryShortWeekdaySymbols + ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
                         "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Sept", "Tues", "Thur", "Thurs", "Today", "Yesterday", "Now", "Last week", "This week"]).map { $0.lowercased() })
        let moments = labels.filter { l in
            let t = l.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            return t.contains(where: \.isNumber) || whole.contains(t) || t.count == 3 && words.contains(t.prefix(3))
        }
        return labels.isEmpty || moments.count * 2 > labels.count
    }

    /// A short month or day in full: "Nov" is "November".
    private static func full(_ label: String) -> String {
        let c = Calendar.current
        for (short, long) in [(c.shortMonthSymbols, c.monthSymbols), (c.shortWeekdaySymbols, c.weekdaySymbols)] {
            if let i = short.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) { return long[i] }
        }
        return label
    }

    /// "November, $60 more than October".
    static func change(_ v: [Double], _ labels: [String], unit: String?) -> String? {
        guard v.count > 1, labels.count == v.count, let latest = labels.last else { return labels.last }
        let d = v[v.count - 1] - v[v.count - 2], before = full(labels[labels.count - 2]), now = full(latest)
        return d == 0 ? "\(now), the same as \(before)" : "\(now), \(text(abs(d), unit: unit)) \(d > 0 ? "more" : "less") than \(before)"
    }
}
