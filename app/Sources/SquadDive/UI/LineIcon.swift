import SwiftUI

/// The app's own line icons: 16 by 16, a 1.5 stroke with round ends.
struct LineIcon: View {
    enum Name { case pin, fold, board, send, doc, close, down, right, check, plus, talk, wave, live, learn, connectors, tasks, settings, search, folder, chart, copy, click, type }
    let name: Name
    var size: CGFloat = 17
    var weight: CGFloat = 1.5

    init(_ name: Name, size: CGFloat = 17, weight: CGFloat = 1.5) { self.name = name; self.size = size; self.weight = weight }

    var body: some View {
        let k = size / 16
        ZStack {
            Shapes(parts: Self.drawing(name).filter { !$0.hasPrefix("o") }).stroke(style: StrokeStyle(lineWidth: weight * k, lineCap: .round, lineJoin: .round))
            Shapes(parts: Self.drawing(name).filter { $0.hasPrefix("o") }).fill()
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private struct Shapes: Shape {
        let parts: [String]
        func path(in r: CGRect) -> Path {
            var p = Path()
            for s in parts { p.addPath(LineIcon.path(s)) }
            return p.applying(CGAffineTransform(scaleX: r.width / 16, y: r.height / 16))
        }
    }

    /// Path data as in SVG, plus "R x y w h radius" and "O x y radius" (a small "o" is filled).
    private static func drawing(_ n: Name) -> [String] {
        switch n {
        case .pin: return ["M8 14.300S3.3 10 3.3 6.500a4.7 4.7 0 0 1 9.4 0C12.7 10 8 14.3 8 14.300z", "O8 6.5 1.6"]
        case .fold: return ["m4.5 2.500 3.500 3.500 3.500-3.500M4.5 13.500 8 10l3.500 3.500"]
        case .board: return ["R2 2 5 7 1.5", "R9 2 5 4 1.5", "R9 8 5 6 1.5", "R2 11 5 3 1.5"]
        case .send: return ["M8 13V3.500M4 7.300l4-4 4 4"]
        case .doc: return ["M4 2h5l3 3v9H4zM9 2v3h3"]
        case .close: return ["m4.5 4.5 7 7m0-7-7 7"]
        case .down: return ["m4 6 4 4 4-4"]
        case .right: return ["m6 4 4 4-4 4"]
        case .check: return ["m4 8.3 2.7 2.700L12 5.5"]
        case .plus: return ["M8 3v10M3 8h10"]
        case .talk: return ["R6 1.8 4 7.4 2", "M3.5 7.500a4.5 4.5 0 0 0 9 0M8 12v2.2"]
        case .wave: return ["M2.5 7v2M5.25 4.500v7M8 2.500v11M10.75 5v6M13.5 7v2"]
        case .live: return ["o8 8 1.3", "M5.3 10.700a3.8 3.8 0 0 1 0-5.400M10.7 5.300a3.8 3.8 0 0 1 0 5.400M3.2 12.800a6.8 6.8 0 0 1 0-9.600M12.8 3.200a6.8 6.8 0 0 1 0 9.6"]
        case .learn: return ["M1.5 8s2.4-4.3 6.5-4.300S14.5 8 14.5 8 12.1 12.3 8 12.3 1.5 8 1.5 8z", "O8 8 1.9"]
        case .connectors: return ["M5.5 1.800v3M10.5 1.800v3M3.8 4.800h8.400v2.700a4.2 4.2 0 0 1-8.4 0zM8 11.700v2.5"]
        case .tasks: return ["m2 4.3 1.2 1.2 2-2.200M2 10.8 3.2 12l2-2.200M8 4.800h6M8 11.200h6"]
        case .settings: return ["M2 5h6.300M12.3 5H14M2 11h1.700M7.7 11H14", "O10.3 5 1.9", "O5.7 11 1.9"]
        case .search: return ["O7 7 4.3", "m10.3 10.3 3 3"]
        case .folder: return ["M1.8 4.300a1 1 0 0 1 1-1h3.400l1.5 1.700h5.500a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H2.800a1 1 0 0 1-1-1z"]
        case .chart: return ["M4 13V8M8 13V3.500M12 13V6"]
        case .copy: return ["R5.5 5.5 8 8 1.5", "M10.5 3.500v-1h-8v8h1"]
        case .type: return ["R1.5 4 13 8 2", "M4.5 7v.01M8 7v.01M11.5 7v.01M5.5 9.600h5"]
        case .click: return ["m5 5 8 3-3.5 1.500L8 13zM3 1.500V3M1.5 3H3M6 2 5 3M2 6l1-1"]
        }
    }

    static func path(_ d: String) -> Path {
        var p = Path(), at = CGPoint.zero, bend = CGPoint.zero, start = CGPoint.zero
        // Letters, and the numbers after each.
        var parts: [(Character, [CGFloat])] = [], number = ""
        func end() { if let v = Double(number), !parts.isEmpty { parts[parts.count - 1].1.append(v) }; number = "" }
        for c in d {
            if c.isLetter { end(); parts.append((c, [])) }
            else if c == "-" { end(); number = "-" }
            else if c == ".", number.contains(".") { end(); number = "." }
            else if c.isNumber || c == "." { number.append(c) }
            else { end() }
        }
        end()
        for (c, v) in parts {
            let rel = c.isLowercase, o: () -> CGPoint = { rel ? at : .zero }
            func pt(_ i: Int) -> CGPoint { CGPoint(x: v[i] + o().x, y: v[i + 1] + o().y) }
            switch c {
            case "O", "o": p.addEllipse(in: CGRect(x: v[0] - v[2], y: v[1] - v[2], width: v[2] * 2, height: v[2] * 2))
            case "R": p.addRoundedRect(in: CGRect(x: v[0], y: v[1], width: v[2], height: v[3]), cornerSize: CGSize(width: v[4], height: v[4]))
            case "M", "m":
                for i in stride(from: 0, to: v.count - 1, by: 2) { at = pt(i); if i == 0 { p.move(to: at); start = at } else { p.addLine(to: at) } }
            case "L", "l": for i in stride(from: 0, to: v.count - 1, by: 2) { at = pt(i); p.addLine(to: at) }
            case "H", "h": for x in v { at.x = x + o().x; p.addLine(to: at) }
            case "V", "v": for y in v { at.y = y + o().y; p.addLine(to: at) }
            case "C", "c":
                for i in stride(from: 0, to: v.count - 5, by: 6) { let a = pt(i), b = pt(i + 2), e = pt(i + 4); p.addCurve(to: e, control1: a, control2: b); bend = b; at = e }
            case "S", "s":
                for i in stride(from: 0, to: v.count - 3, by: 4) {
                    let b = pt(i), e = pt(i + 2)
                    p.addCurve(to: e, control1: CGPoint(x: 2 * at.x - bend.x, y: 2 * at.y - bend.y), control2: b); bend = b; at = e
                }
            case "A", "a":
                for i in stride(from: 0, to: v.count - 6, by: 7) { let e = pt(i + 5); arc(&p, from: at, to: e, r: v[i], large: v[i + 3] == 1, sweep: v[i + 4] == 1); at = e }
            default: p.closeSubpath(); at = start
            }
            if !"CcSs".contains(c) { bend = at }
        }
        return p
    }

    /// A circular arc between two points, as SVG means it.
    private static func arc(_ p: inout Path, from a: CGPoint, to b: CGPoint, r: CGFloat, large: Bool, sweep: Bool) {
        let dx = (b.x - a.x) / 2, dy = (b.y - a.y) / 2, half = hypot(dx, dy)
        guard half > 0.0001 else { return }
        let r = max(r, half), h = sqrt(max(0, r * r - half * half)) * (large == sweep ? -1 : 1)
        let c = CGPoint(x: (a.x + b.x) / 2 - dy / half * h, y: (a.y + b.y) / 2 + dx / half * h)
        p.addArc(center: c, radius: r, startAngle: .radians(atan2(a.y - c.y, a.x - c.x)), endAngle: .radians(atan2(b.y - c.y, b.x - c.x)), clockwise: !sweep)
    }
}
