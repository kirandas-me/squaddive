import AppKit
import ApplicationServices

/// What lies under a point on screen: a Finder item or folder, a browser tab, the Desktop, or any app window.
struct DropTarget: Equatable {
    enum Kind: String { case folder, file, web, app, desktop, dropped }
    var kind: Kind
    var title: String
    var appName: String
    var bundleID: String
    var path: String? = nil
    var url: String? = nil
    var frame: CGRect          // global screen coords, top-left origin (CG space)
    var windowID: CGWindowID = 0
    /// Files/folders dragged onto an agent (kind .dropped). They're attached to the run.
    var paths: [String] = []

    static func dropped(_ urls: [URL]) -> DropTarget {
        let paths = urls.map(\.path)
        let title = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count) items"
        return DropTarget(kind: .dropped, title: title, appName: "Finder", bundleID: "", frame: .zero, paths: paths)
    }

    /// One-line description passed to the agent as context.
    var contextLine: String {
        switch kind {
        case .folder: return "The user dropped you on the folder \(path ?? title)."
        case .file: return "The user dropped you on the file \(path ?? title)."
        case .desktop: return "The user dropped you on the Desktop (\(path ?? "~/Desktop"))."
        case .web: return "The user dropped you on a \(appName) tab: \"\(title)\" — \(url ?? "")."
        case .app: return "The user dropped you on the \(appName) window \"\(title)\"."
        case .dropped: return "The user dragged these onto you:\n" + paths.map { "- \($0)" }.joined(separator: "\n")
        }
    }

    /// Where it is, in full, for the squad's shared record.
    var place: String { path ?? url.map { "\(title) — \($0)" } ?? (paths.isEmpty ? "\(appName) window \"\(title)\"" : paths.joined(separator: ", ")) }

    var shortLabel: String {
        switch kind {
        case .folder, .file, .desktop: return ((path ?? title) as NSString).lastPathComponent
        case .web: return url.flatMap { URL(string: $0)?.host } ?? title
        case .app: return title.isEmpty ? appName : "\(appName) · \(title)"
        case .dropped: return title
        }
    }

    var symbol: String {
        switch kind {
        case .folder: return "folder.fill"
        case .file: return "doc.fill"
        case .desktop: return "menubar.dock.rectangle"
        case .web: return "globe"
        case .app: return "macwindow"
        case .dropped:
            var isDir: ObjCBool = false
            if paths.count == 1, FileManager.default.fileExists(atPath: paths[0], isDirectory: &isDir), isDir.boolValue { return "folder.fill" }
            return paths.count == 1 ? "doc.fill" : "doc.on.doc.fill"
        }
    }

    /// Suggestions tuned to the target, shown as chips on the drop bubble.
    func suggestions(for agent: AgentProfile) -> [String] {
        switch kind {
        case .folder, .desktop:
            return ["Summarize what's in here", "Find prices, dates and deadlines", "Organize these files by type", "Watch this folder and process new files"]
        case .file:
            return ["Summarize this", "Extract the key facts", "Turn this into a clean table", "Rename it sensibly"]
        case .web:
            return ["Extract this page into a CSV on my Desktop", "Summarize this page", "Find contact details here", "Monitor this page for changes daily"]
        case .app:
            return ["What can you do for me here?", "Summarize what's on screen", "Automate what I'm doing here"]
        case .dropped:
            let exts = Set(paths.map { ($0 as NSString).pathExtension.lowercased() })
            var isDir: ObjCBool = false
            let hasFolder = paths.contains { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }
            if hasFolder { return ["Summarize what's in here", "Organize these files by type", "Find prices, dates and deadlines", "Show me in the canvas"] }
            if exts.isSubset(of: ["png", "jpg", "jpeg", "heic", "gif", "webp"]) { return ["Describe these images", "Rename them by content", "Convert to JPG and resize to 1600px", "Show in the canvas"] }
            if exts.isSubset(of: ["csv", "xlsx", "numbers", "tsv"]) { return ["Analyze this data and chart it", "Clean it up", "Summarize the key numbers"] }
            if exts.isSubset(of: ["pdf", "docx", "pages", "txt", "md", "rtf"]) { return ["Summarize this", "Extract the key facts into a table", "Draft a reply based on this", "Open it in the canvas"] }
            return ["Summarize these", "What can you do with these?", "Organize them"]
        }
    }
}

enum TargetDetector {
    private static let browsers: [String: String] = [
        "com.google.Chrome": "chrome", "com.brave.Browser": "chrome", "com.microsoft.edgemac": "chrome",
        "company.thebrowser.Browser": "chrome", "com.apple.Safari": "safari",
    ]
    @MainActor private static var cache: (windowID: CGWindowID, target: DropTarget, at: Date)?

    /// What macOS says is under a point, before the app is asked for the rest.
    enum Hit {
        case nothing
        /// One of SquadDive's own windows.
        case own
        /// An app the user keeps private, or a macOS prompt.
        case hidden
        case found(DropTarget)
        /// A Finder window: which folder it shows is Finder's to say.
        case finder(DropTarget)
        /// A browser window: which page is its front tab's.
        case browser(DropTarget, kind: String)
    }

    /// What something is being dragged over. `p` is in global CG coordinates (top-left origin). Which window that is, is known at
    /// once; its app is asked for the rest beside the main thread, so a slow one doesn't hold up what's being carried.
    @MainActor static func under(_ p: CGPoint) async -> DropTarget? {
        let h = hit(at: p) { _, _ in nil }, w: DropTarget
        switch h {
        case .nothing, .own, .hidden: return nil
        case .found(let t): w = t
        case .finder(let t), .browser(let t, _): w = t
        }
        if w.bundleID == "com.apple.finder" {
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: w.bundleID).first?.processIdentifier
            if let pid, let item = await OwnHands.aside({ finderItem(at: p, pid: pid) }) { return item }
        }
        if case .found = h { return w }
        if let c = cache, c.windowID == w.windowID, Date().timeIntervalSince(c.at) < 1.5 { return c.target }
        let t = await rest(h, at: p)
        cache = t.map { (w.windowID, $0, Date()) }
        return t
    }

    /// The same, away from the main thread, for words instead of a drag: nothing waits for the app to answer.
    static func look(at p: CGPoint) async -> (hit: Hit, target: DropTarget?) {
        let h = await Task.detached(priority: .userInitiated) { hit(at: p) }.value
        return (h, await rest(h, at: p))
    }

    private static func rest(_ h: Hit, at p: CGPoint) async -> DropTarget? {
        switch h {
        case .nothing, .own, .hidden: return nil
        case .found(let t): return t
        case .finder(let w): return withFolder(w, await ScriptRunner.runApart(folderScript(at: p), language: .appleScript, timeout: 2))
        case .browser(let w, let kind):
            let url = await OwnHands.aside { address(of: w) }
            return withPage(w, await ScriptRunner.runApart(pageScript(bundle: w.bundleID, kind: kind, window: w.windowID, rect: w.frame, url: url), language: .appleScript, timeout: 2), url: url)
        }
    }

    /// The page a window shows, by the window's own id. Safari doesn't say.
    /// A browser can be running twice, the agents' own beside the user's: the window is looked for in each.
    private static func address(of w: DropTarget) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        for pid in NSRunningApplication.runningApplications(withBundleIdentifier: w.bundleID).map(\.processIdentifier) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
                  let win = (v as? [AXUIElement])?.first(where: { AppWindows.id(of: $0) == w.windowID }) else { continue }
            var d: CFTypeRef?
            AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &d)
            return (d as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        return nil
    }

    /// `item` asks Finder for the icon under the point.
    static func hit(at p: CGPoint, excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier, item: (CGPoint, pid_t) -> DropTarget? = { finderItem(at: $0, pid: $1) }) -> Hit {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return .nothing }
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let layer = w[kCGWindowLayer as String] as? Int else { continue }
            let rect = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard rect.contains(p), rect.width > 40, rect.height > 30 else { continue }
            let alpha = w[kCGWindowAlpha as String] as? CGFloat ?? 1
            if alpha < 0.05 { continue }
            // SquadDive's floating panels are see-through to a drop. One of its windows isn't: what's behind it can't be meant.
            if pid == excludingPID { if layer <= 0 { return .own } else { continue } }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let wid = w[kCGWindowNumber as String] as? CGWindowID ?? 0
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = app?.bundleIdentifier ?? ""
            if PrivateApps.hides(bundle) { return .hidden }

            // Finder's desktop lives on a negative layer; normal windows are layer 0. Skip menus, HUDs, the Dock.
            if bundle == "com.apple.finder", layer < 0 {
                return .found(item(p, pid) ?? DropTarget(kind: .desktop, title: "Desktop", appName: "Finder", bundleID: bundle,
                                                                        path: NSHomeDirectory() + "/Desktop", frame: rect, windowID: wid))
            }
            guard layer == 0 else { continue }
            let title = w[kCGWindowName as String] as? String ?? ""
            let t = DropTarget(kind: .app, title: title, appName: app?.localizedName ?? owner, bundleID: bundle, frame: rect, windowID: wid)
            if bundle == "com.apple.finder" { return item(p, pid).map(Hit.found) ?? .finder(t) }
            if let kind = browsers[bundle] { return .browser(t, kind: kind) }
            return .found(t)
        }
        return .nothing
    }

    /// A window with no real folder behind it (Recents, search results) is the app, not some folder.
    private static func withFolder(_ w: DropTarget, _ r: ScriptRunner.Result) -> DropTarget {
        guard r.ok, !r.output.isEmpty else { return w }
        var t = w
        t.kind = .folder; t.title = (r.output as NSString).lastPathComponent; t.path = r.output
        return t
    }

    /// Without an answer about this very window it is still the browser's window, but no page is made up for it.
    static func withPage(_ w: DropTarget, _ r: ScriptRunner.Result, url: String?) -> DropTarget {
        let parts = r.ok ? r.output.components(separatedBy: "\n") : []
        var t = w
        t.kind = .web; t.url = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? url
        if parts.count > 1, !parts[1].isEmpty { t.title = parts[1] }
        return t
    }

    /// A Finder icon or row under the point, via the app's own accessibility hit-test (ignores SquadDive's windows).
    private static func finderItem(at p: CGPoint, pid: pid_t) -> DropTarget? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
        for _ in 0..<6 {
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &v) == .success, let v {
                let url: URL? = (v as? URL) ?? (v as? NSURL).map { $0 as URL } ?? (v as? String).flatMap(URL.init(string:))
                if let url, url.isFileURL {
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    let frame = elementFrame(el) ?? CGRect(origin: p, size: CGSize(width: 1, height: 1))
                    return DropTarget(kind: isDir.boolValue ? .folder : .file, title: url.lastPathComponent, appName: "Finder",
                                      bundleID: "com.apple.finder", path: url.path, frame: frame.insetBy(dx: -4, dy: -4))
                }
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let parent else { break }
            el = parent as! AXUIElement
        }
        return nil
    }

    private static func elementFrame(_ el: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &pt); AXValueGetValue(sv as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// The folder shown by the Finder window under the point (AppleScript bounds are global, top-left origin).
    private static func folderScript(at p: CGPoint) -> String {
        """
        with timeout of 2 seconds
        tell application "Finder"
          repeat with i from 1 to (count Finder windows)
            set w to Finder window i
            set b to bounds of w
            if (\(Int(p.x)) ≥ item 1 of b) and (\(Int(p.x)) ≤ item 3 of b) and (\(Int(p.y)) ≥ item 2 of b) and (\(Int(p.y)) ≤ item 4 of b) then
              try
                return POSIX path of (target of w as alias)
              on error
                return ""
              end try
            end if
          end repeat
        end tell
        end timeout
        return ""
        """
    }

    /// Safari's ids are the window server's. The others' aren't: there it is the window at this place, and where several lie
    /// on top of each other, the one that shows `url`, else the frontmost of them.
    static func pageScript(bundle: String, kind: String, window: CGWindowID, rect: CGRect, url: String?) -> String {
        if kind == "safari" {
            return """
            with timeout of 2 seconds
            tell application id "\(bundle)" to return (URL of current tab of window id \(window)) & "\\n" & (name of current tab of window id \(window))
            end timeout
            """
        }
        let wanted = (url ?? "").replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        with timeout of 2 seconds
        tell application id "\(bundle)"
          set found to ""
          repeat with w in every window
            try
              set b to bounds of w
              if (item 1 of b) = \(Int(rect.minX)) and (item 2 of b) = \(Int(rect.minY)) then
                set u to URL of active tab of w
                set s to u & "\\n" & (title of active tab of w)
                if u = "\(wanted)" then return s
                if found = "" and "\(wanted)" = "" then set found to s
              end if
            end try
          end repeat
          return found
        end tell
        end timeout
        """
    }
}

extension CGRect {
    /// CG (top-left origin) → Cocoa (bottom-left origin) using the primary display height.
    var cocoaRect: NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: minX, y: h - maxY, width: width, height: height)
    }
}

extension NSPoint {
    /// Cocoa global point → CG global point (top-left origin).
    var cgPoint: CGPoint {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: x, y: h - y)
    }
}
