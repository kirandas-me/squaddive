import AppKit
import os

/// Finds what someone means by "this", "the Invoices folder" or "the Notes window": the same `DropTarget` a drag would land on.
/// It answers only when one thing fits. Several that fit are all returned, so the user can be asked; it never picks one for them.
enum NamedTarget {
    enum Found: Equatable {
        case one(DropTarget)
        case several([DropTarget])
        case none
        /// The user keeps that app private, or it is a macOS prompt.
        case refused
    }

    /// An open window, tab or Finder folder, as macOS and the apps list them.
    struct Open: Equatable, Sendable {
        /// The folders Finder shows, front window first.
        var folders: [DropTarget] = []
        /// What is selected in Finder.
        var selection: [String] = []
        var windows: [DropTarget] = []
        var tabs: [DropTarget] = []
    }

    // MARK: This

    /// What "this" is: under the pointer, else what's selected in Finder, else the window in front.
    @MainActor static func here(_ kind: SquadSpeech.Kind?, pointer: CGPoint, front: NSRunningApplication?) async -> Found {
        let seen = await TargetDetector.look(at: pointer)
        switch seen.hit {
        case .hidden: return .refused
        case .nothing, .own: break
        default:
            // "This folder" with the pointer on something else is about what's selected or in front.
            if let t = seen.target, fits(t, kind) { return .one(t) }
        }
        guard let front, !PrivateApps.hides(front.bundleIdentifier) else { return front == nil ? .none : .refused }
        if front.bundleIdentifier == "com.apple.finder" {
            let o = await finder()
            let picked = o.selection.compactMap { file($0) }.filter { fits($0, kind) }
            if picked.count == 1 { return .one(picked[0]) }
            if picked.count > 1 {
                var t = DropTarget.dropped(picked.compactMap { $0.path.map(URL.init(fileURLWithPath:)) })
                t.frame = o.folders.first?.frame ?? .zero
                return .one(t)
            }
            if let f = o.folders.first, fits(f, kind) { return .one(f) }
        }
        let pid = front.processIdentifier
        guard let w = windows().first(where: { $0.pid == pid }) else { return .none }
        let c = CGPoint(x: w.target.frame.midX, y: w.target.frame.midY)
        // A browser's page comes from the browser; another app's window is known already.
        let t = WorldState.browsers.contains(w.target.bundleID) ? await TargetDetector.look(at: c).target.flatMap { $0.windowID == w.target.windowID ? $0 : nil } ?? w.target : w.target
        return fits(t, kind) ? .one(t) : .none
    }

    static func fits(_ t: DropTarget, _ kind: SquadSpeech.Kind?) -> Bool {
        switch kind {
        case nil: return true
        case .folder: return t.kind == .folder || t.kind == .desktop
        // The document in an app's window is that window, to an agent.
        case .file: return t.kind == .file || t.kind == .app || t.kind == .dropped
        case .window: return t.kind != .file
        case .tab: return t.kind == .web
        }
    }

    // MARK: By name

    /// How long a search of the whole home folder may take.
    static let patience: TimeInterval = 1.5

    /// `strict`: the name came without a word for what it is, in a sentence that also makes sense without a target.
    @MainActor static func named(_ name: String, _ kind: SquadSpeech.Kind?, strict: Bool = false) async -> Found {
        let wantsFinder = kind != .tab
        async let finder = wantsFinder ? finder() : Open()
        async let tabs = kind == .tab ? tabs() : []
        var open = await finder
        open.tabs = await tabs
        open.windows = windows().map(\.target)
        let near = await Task.detached(priority: .userInitiated) { [open] in choose(name, kind, among: open) }.value
        guard near == .none, wantsFinder, kind != .window else { return near }
        let words = InstantTarget.plain(name).split(separator: " ")
        let looksLikeFile = !(name as NSString).pathExtension.isEmpty
        guard kind != nil || looksLikeFile || (!strict && words.count > 1) else { return .none }
        return pick(await search(name).compactMap { file($0) }.filter { fits($0, kind) && $0.kind != .app })
    }

    /// The first place, nearest to the user, where something has exactly that name.
    static func choose(_ name: String, _ kind: SquadSpeech.Kind?, among open: Open, home: String = NSHomeDirectory(), children: (String) -> [String] = children) -> Found {
        func named(_ path: String) -> Bool { matches((path as NSString).lastPathComponent, name) }
        let shown = pick(open.folders.filter { fits($0, kind) && $0.path.map(named) == true })
        if kind == .window, shown != .none { return shown }
        if kind != .window, kind != .tab {
            let picked = pick(open.selection.filter(named).compactMap { file($0) }.filter { fits($0, kind) })
            if picked != .none { return picked }
            if shown != .none { return shown }
            let inside = pick(open.folders.flatMap { f in f.path.map(children) ?? [] }.filter(named).compactMap { p in file(p).map { t in
                var t = t; t.frame = open.folders.first { $0.path == (p as NSString).deletingLastPathComponent }?.frame ?? .zero; return t
            } }.filter { fits($0, kind) })
            if inside != .none { return inside }
            let standard = ["Downloads", "Documents", "Desktop", "Pictures", "Movies", "Music"]
            if kind != .file, let s = standard.first(where: { matches($0, name) }), let t = file(home + "/" + s) { return .one(t) }
        }
        if kind == .tab { return byWords(open.tabs, name) { [$0.title, $0.url.flatMap { URL(string: $0)?.host } ?? ""] } }
        if kind == .folder { return .none }
        // An app by its name, then a window by its title.
        let app = open.windows.filter { InstantTarget.plain($0.appName) == InstantTarget.plain(name) }
        // Its windows are listed front to back, and "the Notes window" is the one in front.
        if let w = app.first { return kind == .window || app.count == 1 ? .one(w) : pick(app) }
        let titled = pick(open.windows.filter { w in ([w.title] + w.title.components(separatedBy: " — ") + w.title.components(separatedBy: " - ")).contains { matches($0, name) } })
        if titled != .none || kind != .window { return titled }
        return byWords(open.windows, name) { [$0.title] }
    }

    /// The same words, with or without the file's extension.
    static func matches(_ file: String, _ said: String) -> Bool {
        let want = InstantTarget.plain(said)
        guard !want.isEmpty else { return false }
        return InstantTarget.plain(file) == want || InstantTarget.plain((file as NSString).deletingPathExtension) == want
    }

    private static func byWords(_ all: [DropTarget], _ name: String, _ texts: (DropTarget) -> [String]) -> Found {
        let exact = pick(all.filter { texts($0).contains { matches($0, name) } })
        if exact != .none { return exact }
        let want = Set(InstantTarget.plain(name).split(separator: " "))
        guard !want.isEmpty else { return .none }
        return pick(all.filter { want.isSubset(of: Set(InstantTarget.plain(texts($0).joined(separator: " ")).split(separator: " "))) })
    }

    private static func pick(_ all: [DropTarget]) -> Found {
        var seen = Set<String>()
        let one = all.filter { seen.insert($0.path ?? $0.url ?? "\($0.windowID)").inserted }
        return one.isEmpty ? .none : one.count == 1 ? .one(one[0]) : .several(one)
    }

    // MARK: Looking around

    private static let log = Logger(subsystem: Brand.bundleID, category: "targets")

    static func file(_ path: String) -> DropTarget? {
        var isDir: ObjCBool = false
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { return nil }
        // An app or a package is one thing to the user, whatever it is on disk.
        let folder = isDir.boolValue && !["app", "pages", "numbers", "key", "rtfd", "photoslibrary", "bundle"].contains((p as NSString).pathExtension.lowercased())
        return DropTarget(kind: folder ? .folder : .file, title: (p as NSString).lastPathComponent, appName: "Finder", bundleID: "com.apple.finder", path: p, frame: .zero)
    }

    static func children(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.map { (folder as NSString).appendingPathComponent($0) }
    }

    /// Ordinary windows on the screen, front to back. Private apps and SquadDive's own aren't there.
    static func windows() -> [(target: DropTarget, pid: pid_t)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me, w[kCGWindowLayer as String] as? Int == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], (b["Width"] ?? 0) > 40, (b["Height"] ?? 0) > 30,
                  let app = NSRunningApplication(processIdentifier: pid), !PrivateApps.hides(app.bundleIdentifier) else { return nil }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            return (DropTarget(kind: .app, title: w[kCGWindowName as String] as? String ?? "", appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "",
                               frame: frame, windowID: w[kCGWindowNumber as String] as? CGWindowID ?? 0), pid)
        }
    }

    /// What Finder shows and has selected, asked once.
    static func finder() async -> Open {
        let r = await ScriptRunner.runApart("""
        with timeout of 2 seconds
        tell application "Finder"
          set out to ""
          try
            repeat with f in (selection as alias list)
              set out to out & "s\\t" & POSIX path of f & "\\n"
            end repeat
          end try
          repeat with i from 1 to (count Finder windows)
            try
              set w to Finder window i
              set b to bounds of w
              set out to out & "w\\t" & (POSIX path of ((target of w) as alias)) & "\\t" & (item 1 of b) & "\\t" & (item 2 of b) & "\\t" & (item 3 of b) & "\\t" & (item 4 of b) & "\\n"
            end try
          end repeat
          return out
        end tell
        end timeout
        """, language: .appleScript, timeout: 2.5)
        if !r.ok { Self.log.error("finder: \(r.output, privacy: .public)") }
        return r.ok ? parse(finder: r.output) : Open()
    }

    static func parse(finder text: String) -> Open {
        var o = Open()
        for l in text.split(whereSeparator: \.isNewline) {
            let f = l.split(separator: "\t").map(String.init)
            if f.first == "s", f.count == 2 { o.selection.append(f[1].count > 1 && f[1].hasSuffix("/") ? String(f[1].dropLast()) : f[1]) }
            if f.first == "w", f.count == 6, var t = file(f[1]), let x = Double(f[2]), let y = Double(f[3]), let r = Double(f[4]), let b = Double(f[5]) {
                t.frame = CGRect(x: x, y: y, width: r - x, height: b - y)
                o.folders.append(t)
            }
        }
        return o
    }

    /// Every tab of the browsers that are open.
    @MainActor static func tabs() async -> [DropTarget] {
        let running = NSWorkspace.shared.runningApplications.filter { WorldState.browsers.contains($0.bundleIdentifier ?? "") && !PrivateApps.hides($0.bundleIdentifier) }
        return await withTaskGroup(of: [DropTarget].self) { group in
            for app in running {
                let id = app.bundleIdentifier!, name = app.localizedName ?? "", title = id == "com.apple.Safari" ? "name" : "title"
                group.addTask {
                    let r = await ScriptRunner.runApart("""
                    with timeout of 2 seconds
                    tell application id "\(id)"
                      set out to ""
                      repeat with w in windows
                        set b to bounds of w
                        repeat with t in tabs of w
                          set out to out & (URL of t) & "\\t" & (item 1 of b) & "\\t" & (item 2 of b) & "\\t" & (item 3 of b) & "\\t" & (item 4 of b) & "\\t" & (\(title) of t) & "\\n"
                        end repeat
                      end repeat
                      return out
                    end tell
                    end timeout
                    """, language: .appleScript, timeout: 2.5)
                    guard r.ok else { return [] }
                    return r.output.split(whereSeparator: \.isNewline).compactMap { l in
                        let f = l.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
                        guard f.count == 6, let x = Double(f[1]), let y = Double(f[2]), let rr = Double(f[3]), let b = Double(f[4]) else { return nil }
                        return DropTarget(kind: .web, title: f[5], appName: name, bundleID: id, url: f[0], frame: CGRect(x: x, y: y, width: rr - x, height: b - y))
                    }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    /// Spotlight, for things in the home folder with exactly this name. Too slow counts as not found.
    static func search(_ name: String) async -> [String] {
        let words = InstantTarget.plain(name).split(separator: " ")
        guard !words.isEmpty, words.contains(where: { $0.count > 2 }) else { return [] }
        let query = words.map { "kMDItemFSName == \"*\($0)*\"cd" }.joined(separator: " && ")
        let out = await Task.detached(priority: .userInitiated) { () -> String? in
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = ["-onlyin", NSHomeDirectory(), query]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: late)
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit(); late.cancel()
            // Cut short, what it had found so far could be one of several.
            return p.terminationReason == .exit && p.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil
        }.value
        return (out ?? "").split(separator: "\n").map(String.init).filter { matches(($0 as NSString).lastPathComponent, name) && isUsers($0) && !inProject($0) }
    }

    /// Inside a code project, where names like "invoices" are parts of a program. The project itself counts.
    static func inProject(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        var p = (path as NSString).deletingLastPathComponent
        while p.count > home.count, p.hasPrefix(home) {
            if FileManager.default.fileExists(atPath: p + "/.git") { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// The user's own things, not what apps and tools keep for themselves.
    static func isUsers(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let parts = path.dropFirst(path.hasPrefix(home) ? home.count : 0).split(separator: "/")
        return !parts.contains { $0.hasPrefix(".") || ["Library", "node_modules", "DerivedData"].contains($0) }
            && !parts.dropLast().contains { [".app", ".bundle", ".framework", ".photoslibrary"].contains(where: $0.hasSuffix) }
    }
}
