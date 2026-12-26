import AppKit
import ScreenCaptureKit

/// The only place that asks macOS for pictures of the screen, so none can show what the user keeps private: private apps
/// and macOS's password and permission windows are never in one, and what's behind them shows instead.
///
/// Filters name the apps that may be seen, not the ones to leave out: an app that opens while a recording runs is
/// unknown to the filter, and has to be missing until it's been checked.
enum Sight {
    struct Content {
        let displays: [SCDisplay]
        /// Without private ones, so a window found here may be pictured.
        let windows: [SCWindow]
        let apps: [SCRunningApplication]
        fileprivate let hidden: [SCRunningApplication]
    }

    /// Only made here, and the only thing `picture` and `stream` take.
    struct Filter {
        fileprivate let raw: SCContentFilter
        fileprivate var screen: SCDisplay?
        fileprivate var owner: String?
        var scale: CGFloat { CGFloat(raw.pointPixelScale) }
    }

    static func content(desktop: Bool = true, onScreenOnly: Bool = true) async throws -> Content {
        let c = try await SCShareableContent.excludingDesktopWindows(!desktop, onScreenWindowsOnly: onScreenOnly)
        let hides = Set(c.applications.map(\.bundleIdentifier)).filter { PrivateApps.hides($0) }
        func hidden(_ a: SCRunningApplication?) -> Bool { a.map { hides.contains($0.bundleIdentifier) } ?? false }
        return Content(displays: c.displays, windows: c.windows.filter { !hidden($0.owningApplication) },
                       apps: c.applications.filter { !hidden($0) }, hidden: c.applications.filter { hidden($0) })
    }

    // MARK: Filters

    /// A whole display, without SquadDive's own windows.
    static func screen(_ d: SCDisplay, _ c: Content) -> Filter {
        let me = ProcessInfo.processInfo.processIdentifier
        guard #available(macOS 14.2, *) else {
            // Before this, naming the apps to show would lose the menu bar.
            return Filter(raw: SCContentFilter(display: d, excludingApplications: c.hidden + c.apps.filter { $0.processID == me }, exceptingWindows: []), screen: d)
        }
        let f = SCContentFilter(display: d, including: c.apps.filter { $0.processID != me }, exceptingWindows: [])
        f.includeMenuBar = true
        return Filter(raw: f, screen: d)
    }

    /// Every window of one app.
    static func app(_ a: SCRunningApplication, on d: SCDisplay) -> Filter {
        Filter(raw: SCContentFilter(display: d, including: [a], exceptingWindows: []), owner: a.bundleIdentifier)
    }

    /// Some windows, where they are on the display.
    static func windows(_ w: [SCWindow], on d: SCDisplay) -> Filter { Filter(raw: SCContentFilter(display: d, including: w)) }

    static func window(_ w: SCWindow) -> Filter {
        Filter(raw: SCContentFilter(desktopIndependentWindow: w), owner: w.owningApplication?.bundleIdentifier)
    }

    // MARK: Pictures

    static func picture(_ f: Filter, _ cfg: SCStreamConfiguration) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: f.raw, configuration: cfg)
    }

    static func stream(_ f: Filter, _ cfg: SCStreamConfiguration) -> SCStream { SCStream(filter: f.raw, configuration: cfg, delegate: nil) }

    /// Keeps a running stream to what may be seen: apps opened since are let in once they've been checked, and ones made
    /// private since are dropped. Returns when the stream shows a single app that has become private: stop it then.
    static func follow(_ st: SCStream, _ f: Filter) async {
        var shown: Set<pid_t> = []
        while !Task.isCancelled {
            if let id = f.owner, PrivateApps.hides(id) { return }
            if let d = f.screen, let c = try? await content(onScreenOnly: false) {
                let now = Set(c.apps.map(\.processID))
                if now != shown, (try? await st.updateContentFilter(screen(d, c).raw)) != nil { shown = now }
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }
}
