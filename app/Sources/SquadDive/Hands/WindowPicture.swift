import AppKit
import ScreenCaptureKit

/// A picture of one app window, with the exact area it shows, so a pixel in it always maps back to a point on screen.
///
/// ScreenCaptureKit's own single-window picture can't promise that: a pop-over, sheet or menu that sticks out of the
/// window shrinks everything to fit, and asking for more pixels than the display has leaves part of the picture empty.
enum WindowPicture {
    struct Shot { let image: CGImage; /* screen points, top-left origin */ let area: CGRect; var scale: CGFloat { CGFloat(image.width) / max(area.width, 1) } }

    static func take(_ w: SCWindow, in content: SCShareableContent, maxEdge: CGFloat) async throws -> Shot {
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = false
        func size(_ area: CGRect, _ f: SCContentFilter) {
            let s = min(CGFloat(f.pointPixelScale), maxEdge / max(area.width, area.height, 1))
            cfg.width = max(1, Int((area.width * s).rounded())); cfg.height = max(1, Int((area.height * s).rounded()))
        }
        // On screen: the window and whatever its app has open over it, cut out of the display (covered or not).
        if w.isOnScreen, let d = content.displays.first(where: { $0.frame.contains(w.frame) }), let pid = w.owningApplication?.processID {
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let over = attached(to: w.windowID, pid: pid, in: info)
            let windows = [w] + content.windows.filter { over.contains($0.windowID) }
            let area = windows.reduce(w.frame) { $0.union($1.frame) }.intersection(d.frame)
            let filter = SCContentFilter(display: d, including: windows)
            size(area, filter)
            cfg.sourceRect = area.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY)
            return Shot(image: try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg), area: area)
        }
        // On another Space, or partly off the display: the window alone.
        let filter = SCContentFilter(desktopIndependentWindow: w)
        size(w.frame, filter)
        if #available(macOS 14.2, *) { cfg.includeChildWindows = false }
        return Shot(image: try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg), area: w.frame)
    }

    /// The same app's windows lying over `window`: pop-overs, menus, sheets. Another titled window is its own document,
    /// not part of this one, unless it only borrows this one's title: some apps give a document's name to the small
    /// editors they open over it. `info` runs front to back.
    static func attached(to window: CGWindowID, pid: pid_t, in info: [[String: Any]]) -> Set<CGWindowID> {
        var front: [(id: CGWindowID, frame: CGRect, title: String)] = []
        for i in info {
            guard let id = i[kCGWindowNumber as String] as? CGWindowID, i[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let b = i[kCGWindowBounds as String] as? [String: CGFloat], (i[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            let title = i[kCGWindowName as String] as? String ?? "", titled = !title.isEmpty && i[kCGWindowLayer as String] as? Int ?? 0 == 0
            if id == window {
                return Set(front.filter { w in
                    w.frame.intersects(r) && (w.title.isEmpty || w.title == title && w.frame.width * w.frame.height < r.width * r.height / 2)
                }.map(\.id))
            }
            front.append((id, r, titled ? title : ""))
        }
        return []
    }
}
