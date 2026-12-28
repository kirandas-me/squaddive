import SwiftUI

// The sky on the weather widget: its colour by the time of day there, where the sun is, and what is falling.

/// The sky over a place right now.
struct BoardSky: Equatable {
    enum Light { case night, low, day, grey }
    enum Falls { case rain, snow }
    /// Minutes after midnight, at the place.
    struct Sun: Equatable { var now: Double, rise: Double, set: Double; var up: Bool { now >= rise && now <= set } }

    var light = Light.low
    var falls: Falls?
    var clouds = false
    var sun: Sun?

    /// `data` is what `Dashboard.weather` returned.
    init(_ data: [String: Any], now: Date = Date()) {
        let cur = data["current"] as? [String: Any] ?? [:], code = (cur["weather_code"] as? NSNumber)?.intValue ?? 0, daily = data["daily"] as? [String: Any] ?? [:]
        falls = (71...77).contains(code) || [85, 86].contains(code) ? .snow : (51...67).contains(code) || (80...82).contains(code) || code >= 95 ? .rain : nil
        clouds = code >= 1
        // Without the place's own clock and sun there is only the evening sky every place has.
        guard let ahead = (data["offset"] as? NSNumber)?.doubleValue, let rise = Self.minutes((daily["sunrise"] as? [Any])?.first), var set = Self.minutes((daily["sunset"] as? [Any])?.first) else { return }
        if set < rise { set += 1440 }
        // Where the sun doesn't rise or doesn't set there is no path to draw.
        guard set - rise > 20, set - rise < 1420 else { return }
        let s = Sun(now: (now.timeIntervalSince1970 + ahead).truncatingRemainder(dividingBy: 86_400) / 60, rise: rise, set: set)
        sun = s
        light = min(abs(s.now - rise), abs(s.now - set)) < 45 ? .low : !s.up ? .night : code >= 3 ? .grey : .day
    }

    /// "2026-12-27T07:51" is 471.
    static func minutes(_ iso: Any?) -> Double? {
        guard let p = (iso as? String)?.split(separator: "T").last?.split(separator: ":"), p.count > 1, let h = Double(p[0]), let m = Double(p[1]) else { return nil }
        return h * 60 + m
    }

    /// Top to bottom, all dark enough for white words.
    var colours: [Color] {
        switch light {
        case .night: [Color(red: 0.04, green: 0.06, blue: 0.15), Color(red: 0.09, green: 0.12, blue: 0.26), Color(red: 0.16, green: 0.18, blue: 0.35)]
        case .low: [Color(red: 0.153, green: 0.271, blue: 0.498), Color(red: 0.333, green: 0.380, blue: 0.627), Color(red: 0.545, green: 0.392, blue: 0.533)]
        case .day: [Color(red: 0.07, green: 0.31, blue: 0.70), Color(red: 0.12, green: 0.38, blue: 0.75), Color(red: 0.19, green: 0.43, blue: 0.74)]
        case .grey: [Color(red: 0.20, green: 0.27, blue: 0.37), Color(red: 0.27, green: 0.35, blue: 0.46), Color(red: 0.35, green: 0.42, blue: 0.52)]
        }
    }
}

/// What moves in the sky: rain, snow, clouds or stars. Still when macOS is set to reduce motion.
struct SkyMotion: View {
    let sky: BoardSky
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !Motion.allowed)) { t in
            Canvas { c, size in Self.draw(sky, in: &c, size, t.date.timeIntervalSinceReferenceDate) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// The same scattered number for the same drop, every time.
    private static func chance(_ i: Int, _ salt: Int) -> Double { let x = sin(Double(i) * 127.1 + Double(salt) * 311.7) * 43_758.5453; return x - x.rounded(.down) }

    private static func draw(_ sky: BoardSky, in c: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        let area = size.width * size.height / 43_000
        if sky.light == .night, !sky.clouds {
            for i in 0..<Int(22 * area) {
                let r = 0.6 + chance(i, 3) * 0.8, glow = 0.35 + 0.35 * sin(t * (0.5 + chance(i, 4)) + Double(i))
                c.fill(Path(ellipseIn: CGRect(x: chance(i, 1) * size.width, y: chance(i, 2) * size.height * 0.75, width: r * 2, height: r * 2)), with: .color(.white.opacity(glow)))
            }
        }
        if sky.clouds {
            c.drawLayer { l in
                l.addFilter(.blur(radius: 16))
                for i in 0..<4 {
                    let w = size.width * (0.45 + 0.3 * chance(i, 6)), span = size.width + w * 2
                    let x = (chance(i, 5) * span + t * (3 + 3 * chance(i, 7))).truncatingRemainder(dividingBy: span) - w
                    l.fill(Path(ellipseIn: CGRect(x: x, y: size.height * (0.02 + 0.13 * Double(i)), width: w, height: 34)), with: .color(.white.opacity(0.13)))
                }
            }
        }
        guard let falls = sky.falls else { return }
        // Fainter on the left, where the words are.
        let clear = { (x: Double) in 0.25 + 0.75 * min(1, max(0, x / size.width * 2 - 0.4)) }
        for i in 0..<Int((falls == .rain ? 34 : 26) * area) {
            let near = 0.5 + chance(i, 9) * 0.5, speed = (falls == .rain ? 210 : 22) * near, h = size.height + 24
            let y = (chance(i, 8) * h + t * speed).truncatingRemainder(dividingBy: h) - 12
            if falls == .rain {
                let x = chance(i, 10) * (size.width + 30) - y * 0.12, long = 11 * near
                c.stroke(Path { $0.move(to: CGPoint(x: x, y: y)); $0.addLine(to: CGPoint(x: x - long * 0.12, y: y + long)) }, with: .color(.white.opacity(0.34 * near * clear(x))), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            } else {
                let x = chance(i, 10) * size.width + sin(t * 0.8 + Double(i)) * 6, r = 1.6 * near
                c.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.6 * near * clear(x))))
            }
        }
    }
}

/// The sun's way over the day, midday in the middle: above the line it shines, below it only its rim shows.
struct SunPath: View {
    let sun: BoardSky.Sun
    var body: some View {
        VStack(spacing: 1) {
            DrawsIn { at in SunArc(sun: sun, part: Self.part(sun) * at) }.animation(Motion.data, value: sun)
            HStack(spacing: 6) { Text("Sunrise \(Self.clock(sun.rise))"); Spacer(minLength: 0); Text("Sunset \(Self.clock(sun.set))") }
                .font(.system(size: 10)).monospacedDigit().foregroundStyle(.white.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    /// How far through the day drawn here it is, which starts twelve hours before the sun is highest.
    static func part(_ s: BoardSky.Sun) -> Double {
        let from = (s.rise + s.set) / 2 - 720, p = (s.now - from) / 1440
        return p - p.rounded(.down)
    }

    static func clock(_ minutes: Double) -> String {
        let m = Int(minutes) % 1440
        var c = DateComponents(); c.hour = m / 60; c.minute = m % 60
        return Calendar.current.date(from: c)?.formatted(date: .omitted, time: .shortened) ?? ""
    }
}

private struct SunArc: View, Animatable {
    let sun: BoardSky.Sun
    var part: Double
    var animatableData: Double { get { part } set { part = newValue } }

    var body: some View {
        GeometryReader { g in
            // How high the sun is, `p` of the way through the day; 0 at sunrise and sunset.
            let edge = cos(.pi * (sun.set - sun.rise) / 1440), high = { (p: Double) in -cos(2 * .pi * p) - edge }
            let top = 8.0, foot = Double(g.size.height) - 4, y = { (p: Double) in top + (1 - edge - high(p)) / 2 * (foot - top) }
            let way = { (upTo: Double) in Path { p in
                for i in 0...64 { let at = min(upTo, Double(i) / 64), q = CGPoint(x: at * g.size.width, y: y(at)); i == 0 ? p.move(to: q) : p.addLine(to: q) }
            } }
            let up = high(part) > 0, line = top + (1 - edge) / 2 * (foot - top), at = CGPoint(x: min(g.size.width - 7, max(7, part * g.size.width)), y: y(part)), gold = Color(red: 1, green: 0.85, blue: 0.45)
            Path { $0.move(to: CGPoint(x: 0, y: line)); $0.addLine(to: CGPoint(x: g.size.width, y: line)) }.stroke(.white.opacity(0.28), lineWidth: 1)
            way(1).stroke(.white.opacity(0.32), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            // Only the hours of light shine.
            way(part).stroke(gold, style: StrokeStyle(lineWidth: 2, lineCap: .round)).mask(alignment: .top) { Rectangle().frame(height: line) }
            if up {
                Circle().fill(gold.opacity(0.35)).frame(width: 24, height: 24).blur(radius: 5).position(at)
                Circle().fill(gold).frame(width: 12, height: 12).position(at)
            } else { Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5).frame(width: 11, height: 11).position(at) }
        }
    }
}
