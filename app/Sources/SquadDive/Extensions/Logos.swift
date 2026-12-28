import AppKit
import SwiftUI

/// Pictures of services and publishers: the ones that ship with the app, else fetched once and kept in memory.
@MainActor
enum Logos {
    private static let folder: URL? = {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Logos"), FileManager.default.fileExists(atPath: r.path) { return r }
        // Running outside the app bundle (tests).
        return (Bundle.main.object(forInfoDictionaryKey: "SquadDiveProjectDir") as? String).map { URL(fileURLWithPath: $0).appendingPathComponent("Resources/Logos") }
    }()
    private static var local: [String: Picture?] = [:]
    private static var fetched: [URL: Picture] = [:]

    struct Picture {
        let image: NSImage
        /// Drawn to its edges (an app icon); otherwise it's a mark that needs some room around it.
        let full: Bool
        init(_ image: NSImage) { self.image = image; full = Logos.fillsCorners(image) }
    }

    static func named(_ id: String) -> Picture? {
        if let known = local[id] { return known }
        let p = folder.flatMap { NSImage(contentsOf: $0.appendingPathComponent("\(id).png")) }.map(Picture.init)
        local[id] = .some(p)
        return p
    }

    static func kept(_ url: URL) -> Picture? { fetched[url] }

    static func fetch(_ url: URL) async -> Picture? {
        if let p = fetched[url] { return p }
        guard url.scheme == "https", let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              d.count < 3_000_000, let image = NSImage(data: d), image.size.width > 0 else { return nil }
        let p = Picture(image)
        fetched[url] = p
        return p
    }

    /// Whether a picture reaches into the corners, judged a little way in so rounded icons count as full.
    nonisolated static func fillsCorners(_ image: NSImage) -> Bool {
        let n = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        return [(3, 3), (n - 4, 3), (3, n - 4), (n - 4, n - 4)].allSatisfy { (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) > 0.9 }
    }
}

/// A service's logo on a rounded tile, the same shape for every service in light and dark. Falls back to its first letter.
struct Logo: View {
    var name: String
    var id: String? = nil
    var url: URL? = nil
    var size: CGFloat = 32
    @State private var remote: Logos.Picture?

    init(_ c: Connector, size: CGFloat = 32) { name = c.name; id = c.id; self.size = size }
    init(name: String, id: String? = nil, url: URL? = nil, size: CGFloat = 32) { self.name = name; self.id = id; self.url = url; self.size = size }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.24, style: .continuous) }
    private var picture: Logos.Picture? { id.flatMap(Logos.named) ?? remote ?? url.flatMap(Logos.kept) }

    var body: some View {
        ZStack {
            if let p = picture {
                Color.white
                Image(nsImage: p.image).resizable().interpolation(.high).scaledToFit().padding(p.full ? 0 : size * 0.16)
                    .transition(.opacity)
            } else {
                DS.tile
                Text(name.prefix(1).uppercased()).font(.system(size: size * 0.44, weight: .medium)).foregroundStyle(DS.ink2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(DS.line, lineWidth: 1))
        .accessibilityHidden(true)
        .task(id: url) {
            guard id.flatMap(Logos.named) == nil, let url, let p = await Logos.fetch(url) else { return }
            withAnimation(.easeOut(duration: 0.2)) { remote = p }
        }
    }
}

/// A skill: its symbol, with its publisher's picture on the corner.
struct SkillIcon: View {
    var symbol: String
    var repo: String?
    var size: CGFloat = 32

    var body: some View {
        IconTile(symbol: symbol, size: size)
            .overlay(alignment: .bottomTrailing) {
                if let owner = repo?.split(separator: "/").first.map(String.init) {
                    Logo(name: owner, id: ["anthropics": "anthropic", "vercel-labs": "vercel", "supabase": "supabase"][owner] ?? owner, url: Catalog.picture(owner), size: size * 0.46)
                        .overlay(RoundedRectangle(cornerRadius: size * 0.11, style: .continuous).strokeBorder(DS.page, lineWidth: 1.5).padding(-1.5))
                        .offset(x: size * 0.12, y: size * 0.12)
                }
            }
    }
}
