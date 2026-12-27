import AppKit
import CoreImage
import SwiftUI

// What the first run is painted on: the user's own wallpaper with a soft shade over it, and cards of clear glass that blur it.

/// The desktop picture, sharp and blurred, at the size of the screen.
struct Backdrop: @unchecked Sendable {
    var sharp: CGImage?
    var soft: CGImage?

    /// Folders macOS asks about before an app may look inside: a wallpaper from there isn't worth a question.
    private static func isPrivate(_ u: URL) -> Bool {
        let home = NSHomeDirectory()
        return ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].contains { u.path.hasPrefix("\(home)/\($0)/") } || u.path.hasPrefix("/Volumes/")
    }

    @MainActor static func ofDesktop(_ screen: NSScreen?) async -> Backdrop {
        let url = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }.flatMap { isPrivate($0) ? nil : $0 }
        let size = screen?.frame.size ?? CGSize(width: 1920, height: 1080)
        return await Task.detached(priority: .userInitiated) { make(url, size) }.value
    }

    nonisolated static func make(_ url: URL?, _ size: CGSize) -> Backdrop {
        var picture: CGImage?
        if let url, let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let most = Int(max(size.width, size.height) * 1.5)
            picture = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: most] as CFDictionary)
        }
        let sharp = picture.flatMap { fill($0, size) } ?? hills(size)
        guard let sharp else { return Backdrop() }
        // A quarter of the size is plenty for something this blurred.
        let small = CIImage(cgImage: sharp).transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25)), box = small.extent
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 7.5)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6]).cropped(to: box)
        return Backdrop(sharp: sharp, soft: CIContext().createCGImage(soft, from: box))
    }

    /// Covers `size`, cut off evenly where the shapes differ.
    private nonisolated static func fill(_ i: CGImage, _ size: CGSize) -> CGImage? {
        guard let c = context(size) else { return nil }
        let k = max(size.width / Double(i.width), size.height / Double(i.height)), w = Double(i.width) * k, h = Double(i.height) * k
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        return c.makeImage()
    }

    private nonisolated static func context(_ s: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(s.width), height: Int(s.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Hills at dusk, for a desktop whose picture can't be read.
    nonisolated static func hills(_ s: CGSize) -> CGImage? {
        guard let c = context(s) else { return nil }
        let W = s.width, H = s.height
        func color(_ hex: UInt32) -> CGColor { CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1) }
        c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1)
        let sky = CGGradient(colorsSpace: nil, colors: [0x2f4a7c, 0x8c8fb3, 0xf5b287, 0xfad6a2].map { color($0) } as CFArray, locations: [0, 0.24, 0.5, 0.68])!
        c.drawLinearGradient(sky, start: CGPoint(x: W * 0.2, y: 0), end: CGPoint(x: W * 0.7, y: H), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let rows: [(Double, Double, UInt32)] = [(0.60, 0.055, 0x9e8094), (0.70, 0.07, 0x5c5e85), (0.81, 0.06, 0x304269), (0.92, 0.045, 0x172645)]
        for (i, row) in rows.enumerated() {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: H))
            for x in stride(from: 0.0, through: W + 6, by: 6) {
                let t = x / W * 6.3 * (1 + Double(i) * 0.3) + Double(i) * 1.7
                p.addLine(to: CGPoint(x: x, y: H * (row.0 - row.1 * (sin(t) * 0.6 + sin(t * 2.3 + 1) * 0.3 + sin(t * 5.1) * 0.1))))
            }
            p.addLine(to: CGPoint(x: W, y: H)); p.closeSubpath()
            c.addPath(p); c.setFillColor(color(row.2)); c.fillPath()
        }
        return c.makeImage()
    }
}

private struct SoftWall: EnvironmentKey { static let defaultValue: (image: CGImage?, size: CGSize) = (nil, .zero) }
extension EnvironmentValues { var softWall: (image: CGImage?, size: CGSize) { get { self[SoftWall.self] } set { self[SoftWall.self] = newValue } } }

/// The shade over the wallpaper, darkest behind the words.
struct Veil: View {
    var body: some View {
        let ink = { (o: Double) in Color(red: 16 / 255, green: 20 / 255, blue: 44 / 255).opacity(o) }
        EllipticalGradient(stops: [.init(color: ink(0.66), location: 0), .init(color: ink(0.30), location: 0.6), .init(color: ink(0.12), location: 1)],
                           center: UnitPoint(x: 0.5, y: 0.52), startRadiusFraction: 0, endRadiusFraction: 0.61)
    }
}

/// Clear glass on the wallpaper: blurred behind, a breath of white over it, and a thin lit edge.
struct Frosted<S: InsettableShape>: ViewModifier {
    var shape: S
    var white: Double
    var edge: Double
    var line: CGFloat
    @Environment(\.softWall) private var wall

    func body(content: Content) -> some View {
        content
            .background(shape.fill(.white.opacity(white)))
            .background {
                GeometryReader { g in
                    let at = g.frame(in: .named(WelcomeView.space))
                    if let i = wall.image {
                        Image(decorative: i, scale: 1).resizable().overlay(Veil())
                            .frame(width: wall.size.width, height: wall.size.height).offset(x: -at.minX, y: -at.minY)
                    }
                }
                .clipShape(shape)
            }
            .overlay(shape.strokeBorder(.white.opacity(edge), lineWidth: line).allowsHitTesting(false))
    }
}

extension View {
    func frosted<S: InsettableShape>(_ shape: S, white: Double, edge: Double, line: CGFloat = 0.5) -> some View { modifier(Frosted(shape: shape, white: white, edge: edge, line: line)) }
}
