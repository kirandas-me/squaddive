import AppKit
import SwiftUI

/// Three trails form the S. The outside trails are rotational copies of each other.
/// Coordinates use the same 100-point artboard as docs/brand/SquadDive-Mark-Black.svg.
enum SquadDiveMark {
    static func trails(in rect: CGRect, small: Bool = false) -> [Path] {
        let scale = min(rect.width, rect.height) / 100
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 50) * scale, y: rect.midY + (y - 50) * scale)
        }
        let gap: CGFloat = small ? 2 : 0
        var top = Path()
        top.move(to: point(10, 42 - gap))
        top.addCurve(to: point(52, 9 - gap), control1: point(16, 19 - gap), control2: point(30, 9 - gap))
        top.addLine(to: point(98, 9 - gap))
        top.addLine(to: point(87, 24 - gap))
        top.addQuadCurve(to: point(73, 31 - gap), control: point(82, 31 - gap))
        top.addLine(to: point(38, 31 - gap))
        top.addQuadCurve(to: point(10, 42 - gap), control: point(22, 31 - gap))
        top.closeSubpath()

        var middle = Path()
        middle.move(to: point(10, 50))
        middle.addQuadCurve(to: point(38, 37), control: point(21, 36))
        middle.addLine(to: point(70, 41))
        middle.addQuadCurve(to: point(90, 50), control: point(85, 43))
        middle.addQuadCurve(to: point(62, 63), control: point(79, 64))
        middle.addLine(to: point(30, 59))
        middle.addQuadCurve(to: point(10, 50), control: point(15, 57))
        middle.closeSubpath()
        let bottom = top.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: rect.midX * 2, ty: rect.midY * 2))
        return [top, middle, bottom]
    }

    static func menuBar(working: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            for (index, path) in trails(in: rect, small: true).enumerated() {
                let color: NSColor = working ? (index == 1 ? .systemBlue : .labelColor) : .black
                context.setFillColor(color.cgColor)
                context.addPath(path.cgPath)
                context.fillPath()
            }
            return true
        }
        image.isTemplate = !working
        image.accessibilityDescription = working ? "\(Brand.appName), working" : Brand.appName
        return image
    }

    /// Self-contained mark for the browser's sign-in completion page.
    static let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 100 100" role="img" aria-label="SquadDive" fill="#82BCFF"><path d="M10 42 C16 19 30 9 52 9 H98 L87 24 Q82 31 73 31 H38 Q22 31 10 42 Z M10 50 Q21 36 38 37 L70 41 Q85 43 90 50 Q79 64 62 63 L30 59 Q15 57 10 50 Z M90 58 C84 81 70 91 48 91 H2 L13 76 Q18 69 27 69 H62 Q78 69 90 58 Z"/></svg>
    """
}

struct SquadDiveMarkView: View {
    var size: CGFloat = 20
    var flat: Color? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = flat ?? (scheme == .dark
            ? Color(.sRGB, red: 0.51, green: 0.737, blue: 1)
            : Color(.sRGB, red: 0.078, green: 0.345, blue: 0.937))
        Canvas { context, bounds in
            for path in SquadDiveMark.trails(in: CGRect(origin: .zero, size: bounds), small: size < 24) {
                context.fill(path, with: .color(ink))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Brand.appName)
    }
}
