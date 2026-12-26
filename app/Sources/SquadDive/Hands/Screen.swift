import AppKit
import ScreenCaptureKit

/// Screenshots for the vision fallback. SquadDive's own windows are excluded so the model never sees its HUD.
/// Images are captured at (≤) point resolution, so model pixel coordinates map to screen points by one scale factor.
enum Screen {
    struct Shot { let jpegBase64: String; let pixelSize: CGSize; let scale: CGFloat; let origin: CGPoint; let ms: Int }

    /// Pixel→point conversion for the most recent full screenshot.
    @MainActor static var lastScale: CGFloat = 1
    @MainActor static var lastOrigin: CGPoint = .zero

    static let fullLongEdge: CGFloat = 1456
    /// Long edge of screenshots sent to the model. Live mode lowers it: smaller images upload and read faster.
    nonisolated(unsafe) static var maxLongEdge: CGFloat = fullLongEdge

    @MainActor
    static func toScreenPoint(_ px: [Double]) -> CGPoint {
        CGPoint(x: lastOrigin.x + CGFloat(px[0]) / lastScale, y: lastOrigin.y + CGFloat(px[1]) / lastScale)
    }

    static func capture(region: CGRect? = nil) async throws -> Shot { try await captureImage(region: region).0 }

    /// A screenshot plus a tiny grayscale grid of it, for telling whether the screen changed (see `Act`).
    static func captureWithLook() async throws -> (Shot, StillGuard.Look) {
        let (shot, cg) = try await captureImage(region: nil)
        let p = Input.cursor, size = CGSize(width: shot.pixelSize.width / shot.scale, height: shot.pixelSize.height / shot.scale)
        return (shot, StillGuard.look(cg, pointer: CGPoint(x: (p.x - shot.origin.x) / size.width, y: (p.y - shot.origin.y) / size.height)))
    }

    private static func captureImage(region: CGRect?) async throws -> (Shot, CGImage) {
        let t0 = Date()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw NSError(domain: "SquadDive", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found"])
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let pointSize = CGSize(width: display.width, height: display.height)
        let src = region ?? CGRect(origin: .zero, size: pointSize)
        let scale = min(1, maxLongEdge / max(src.width, src.height))
        cfg.sourceRect = src
        cfg.width = Int((src.width * scale).rounded())
        cfg.height = Int((src.height * scale).rounded())
        cfg.showsCursor = true
        cfg.capturesAudio = false
        let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            throw NSError(domain: "SquadDive", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG encode failed"])
        }
        let origin = CGPoint(x: display.frame.origin.x + src.origin.x, y: display.frame.origin.y + src.origin.y)
        return (Shot(jpegBase64: jpeg.base64EncodedString(), pixelSize: CGSize(width: cg.width, height: cg.height),
                     scale: scale, origin: origin, ms: Int(Date().timeIntervalSince(t0) * 1000)), cg)
    }
}
