import AppKit
import SwiftUI

/// Friday's mark: an F with an agent orb tucked under its arm. Drawn from the same outline as docs/brand/Friday-Mark-*.svg,
/// so it stays sharp at any size. `small` is the menu bar cut: the orb is a little bigger and lower, to stay clear of the F.
enum FridayMark {
    static func letter(in r: CGRect, small: Bool = false) -> Path {
        let at = placer(r, small)
        var p = Path()
        p.move(to: at(191, 1014))
        p.addCurve(to: at(316, 488), control1: at(191, 976), control2: at(255, 729))
        p.addCurve(to: at(606, 252), control1: at(355, 333), control2: at(452, 252))
        p.addLine(to: at(942, 252))
        p.addCurve(to: at(1063, 237), control1: at(983, 252), control2: at(1024, 248))
        p.addCurve(to: at(863, 403), control1: at(1035, 335), control2: at(978, 403))
        p.addLine(to: at(603, 403))
        p.addCurve(to: at(482, 507), control1: at(534, 403), control2: at(498, 440))
        p.addLine(to: at(473, 542))
        p.addCurve(to: at(538, 535), control1: at(492, 537), control2: at(511, 535))
        p.addLine(to: at(817, 535))
        p.addQuadCurve(to: at(840, 564), control: at(846, 535))
        p.addCurve(to: at(713, 670), control1: at(826, 633), control2: at(780, 670))
        p.addLine(to: at(540, 670))
        p.addCurve(to: at(428, 748), control1: at(476, 670), control2: at(443, 693))
        p.addLine(to: at(396, 870))
        p.addCurve(to: at(205, 1024), control1: at(371, 965), control2: at(318, 1009))
        p.addQuadCurve(to: at(191, 1014), control: at(191, 1026))
        p.closeSubpath()
        return p
    }

    static func orb(in r: CGRect, small: Bool = false) -> Path {
        let at = placer(r, small), d: CGFloat = small ? 103 : 99, y: CGFloat = small ? 845 : 803
        let a = at(756 - d, y - d), b = at(756 + d, y + d)
        return Path(ellipseIn: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
    }

    /// From the artwork's own coordinates into `r`.
    private static func placer(_ r: CGRect, _ small: Bool) -> (CGFloat, CGFloat) -> CGPoint {
        let box = small ? CGRect(x: 57, y: 61, width: 1140, height: 1140) : CGRect(x: 115, y: 119, width: 1024, height: 1024)
        let s = min(r.width, r.height) / box.width
        return { x, y in CGPoint(x: r.midX + (x - box.midX) * s, y: r.midY + (y - box.midY) * s) }
    }

    // MARK: Menu bar

    /// The menu bar image. While agents work the orb lights up; otherwise it is a plain template that macOS colours.
    static func menuBar(working: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor((working ? NSColor.labelColor : .black).cgColor)
            c.addPath(letter(in: r, small: true).cgPath); c.fillPath()
            if working { c.setFillColor(NSColor.systemBlue.cgColor) }
            c.addPath(orb(in: r, small: true).cgPath); c.fillPath()
            return true
        }
        img.isTemplate = !working
        img.accessibilityDescription = working ? "\(Brand.appName), working" : Brand.appName
        return img
    }

    // MARK: Web pages

    /// For the small pages Friday shows in the browser (dark background).
    static let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="115 119 1024 1024" role="img" aria-label="Friday"><defs><linearGradient id="f" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#B8F3FF"/><stop offset=".18" stop-color="#85DFFF"/><stop offset=".44" stop-color="#54CBFE"/><stop offset=".65" stop-color="#41BFFF"/><stop offset="1" stop-color="#008AF9"/></linearGradient><linearGradient id="o" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#87E1FF"/><stop offset=".48" stop-color="#37BFFF"/><stop offset="1" stop-color="#008BF8"/></linearGradient></defs><path fill="url(#f)" d="M191 1014 C191 976 255 729 316 488 C355 333 452 252 606 252 H942 C983 252 1024 248 1063 237 C1035 335 978 403 863 403 H603 C534 403 498 440 482 507 L473 542 C492 537 511 535 538 535 H817 Q846 535 840 564 C826 633 780 670 713 670 H540 C476 670 443 693 428 748 L396 870 C371 965 318 1009 205 1024 Q191 1026 191 1014 Z"/><circle fill="url(#o)" cx="756" cy="803" r="99"/></svg>
    """
}

/// The mark in its own blues (a deeper set on light backgrounds), or in one flat colour.
struct FridayMarkView: View {
    var size: CGFloat = 20
    var flat: Color? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { c, s in
            let r = CGRect(origin: .zero, size: s), small = size < 24
            let f = FridayMark.letter(in: r, small: small), o = FridayMark.orb(in: r, small: small)
            c.fill(f, with: flat.map { .color($0) } ?? Self.shade(letter, f.boundingRect))
            c.fill(o, with: flat.map { .color($0) } ?? Self.shade(orb, o.boundingRect))
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Brand.appName)
    }

    private static func shade(_ g: Gradient, _ r: CGRect) -> GraphicsContext.Shading {
        .linearGradient(g, startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY))
    }

    private var letter: Gradient {
        let c: [UInt32] = scheme == .dark ? [0xB8F3FF, 0x85DFFF, 0x54CBFE, 0x41BFFF, 0x008AF9] : [0x21ACEA, 0x149CE7, 0x0885DA, 0x096ED0, 0x1254BF]
        return Gradient(stops: zip(c, [0, 0.18, 0.44, 0.65, 1]).map { .init(color: Self.rgb($0), location: $1) })
    }
    private var orb: Gradient {
        let c: [UInt32] = scheme == .dark ? [0x87E1FF, 0x37BFFF, 0x008BF8] : [0x37BCEF, 0x0C8BE2, 0x1254BF]
        return Gradient(stops: zip(c, [0, 0.48, 1]).map { .init(color: Self.rgb($0), location: $1) })
    }
    private static func rgb(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}
