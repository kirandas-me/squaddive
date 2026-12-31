import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

// MARK: - Locating UI elements again later

/// Enough about a UI element to find it again on a later run: its role, labels, developer identifier, the labels of
/// the containers around it, and where it sat inside its window (the last resort).
struct AXLocator: Codable, Equatable {
    var role: String
    var subrole: String? = nil
    var title: String? = nil
    var desc: String? = nil
    var identifier: String? = nil
    var placeholder: String? = nil
    var help: String? = nil
    var context: [String] = []          // nearest labelled ancestors, innermost first
    var window: String? = nil           // window title when recorded
    var rel: [Double]? = nil            // point inside the window (points from its top-left)

    var label: String { [title, desc, placeholder, help].compactMap { $0 }.first { !$0.isEmpty } ?? "" }
    var isText: Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) || subrole == "AXSearchField" }
    var summary: String {
        let name = label.isEmpty ? (identifier.map { "#\($0)" } ?? "") : "“\(label)”"
        return "\(role.replacingOccurrences(of: "AX", with: ""))\(name.isEmpty ? "" : " \(name)")\(context.first.map { " in “\($0)”" } ?? "")"
    }

    @MainActor
    static func capture(_ el: AXUIElement, at point: CGPoint?) -> AXLocator {
        func s(_ a: String) -> String? {
            guard let v: String = AX.attr(el, a), case let t = v.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.prefix(120))
        }
        var loc = AXLocator(role: AX.attr(el, kAXRoleAttribute) ?? "AXUnknown")
        loc.subrole = s(kAXSubroleAttribute); loc.title = s(kAXTitleAttribute); loc.desc = s(kAXDescriptionAttribute)
        loc.identifier = s(kAXIdentifierAttribute); loc.placeholder = s(kAXPlaceholderValueAttribute); loc.help = s(kAXHelpAttribute)
        // Buttons with no label of their own are often named by a static text child.
        if loc.label.isEmpty, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) {
            for k in kids.prefix(6) where (AX.attr(k, kAXRoleAttribute) as String?) == "AXStaticText" {
                if let v: String = AX.attr(k, kAXValueAttribute), !v.isEmpty { loc.title = String(v.prefix(120)); break }
            }
        }
        var cur: AXUIElement? = AX.attr(el, kAXParentAttribute)
        var depth = 0
        while let c = cur, depth < 12, loc.context.count < 3 {
            let r: String = AX.attr(c, kAXRoleAttribute) ?? ""
            if r == "AXWindow" || r == "AXApplication" { break }
            for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute] {
                if let v: String = AX.attr(c, a), !v.isEmpty { loc.context.append(String(v.prefix(80))); break }
            }
            cur = AX.attr(c, kAXParentAttribute); depth += 1
        }
        if let win: AXUIElement = AX.attr(el, kAXWindowAttribute) {
            loc.window = AX.attr(win, kAXTitleAttribute)
            if let point, let f = AXFinder.frame(win) { loc.rel = [Double(point.x - f.minX), Double(point.y - f.minY)] }
        }
        return loc
    }
}

/// Finds a recorded element in a running app's accessibility tree, scoring candidates by how much of the locator they
/// match. Works on background and covered windows.
@MainActor
enum AXFinder {
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let pv: AXValue = AX.attr(el, kAXPositionAttribute), let sv: AXValue = AX.attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    private static func norm(_ s: String?) -> String {
        (s ?? "").lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func windows(pid: pid_t, prefer title: String?) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var wins: [AXUIElement] = AX.attr(app, kAXWindowsAttribute) ?? []
        if let focused: AXUIElement = AX.attr(app, kAXFocusedWindowAttribute) { wins.removeAll { CFEqual($0, focused) }; wins.insert(focused, at: 0) }
        if let t = title, !t.isEmpty, let i = wins.firstIndex(where: { norm(AX.attr($0, kAXTitleAttribute)) == norm(t) }), i > 0 {
            wins.insert(wins.remove(at: i), at: 0)
        }
        return wins
    }

    static func find(_ loc: AXLocator, pid: pid_t) -> AXUIElement? {
        let label = norm(loc.label)
        var best: (el: AXUIElement, score: Int)?
        var seen = 0
        for (wi, win) in windows(pid: pid, prefer: loc.window).prefix(6).enumerated() {
            var queue: [(AXUIElement, Int)] = [(win, 0)]
            while !queue.isEmpty, seen < 6000 {
                let (el, depth) = queue.removeFirst()
                seen += 1
                let role: String = AX.attr(el, kAXRoleAttribute) ?? ""
                var score = 0
                if let id = loc.identifier, let other: String = AX.attr(el, kAXIdentifierAttribute), other == id { score += 120 }
                if role == loc.role { score += 12 } else if score < 120 { score -= 40 }
                if !label.isEmpty {
                    let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
                        .compactMap { AX.attr(el, $0) as String? }.map { norm($0) }
                    if names.contains(label) { score += 40 } else if names.contains(where: { !$0.isEmpty && ($0.contains(label) || label.contains($0)) }) { score += 14 }
                    else if score < 120 { score -= 10 }
                }
                if let sub = loc.subrole, (AX.attr(el, kAXSubroleAttribute) as String?) == sub { score += 3 }
                if wi == 0 { score += 2 }
                if score >= 40, !loc.context.isEmpty {
                    let ctx = Set(loc.context.map { norm($0) })
                    var cur: AXUIElement? = AX.attr(el, kAXParentAttribute); var d = 0
                    while let c = cur, d < 12 {
                        for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute] {
                            if let v: String = AX.attr(c, a), ctx.contains(norm(v)) { score += 6 }
                        }
                        cur = AX.attr(c, kAXParentAttribute); d += 1
                    }
                }
                if score > (best?.score ?? 39) { best = (el, score) }
                if depth < 45, let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) { queue.append(contentsOf: kids.map { ($0, depth + 1) }) }
            }
            if let b = best, b.score >= 120 || (b.score >= 52 && wi == 0) { return b.el }
        }
        if let b = best { return b.el }
        // Nothing by name: whatever sits at the recorded spot in the recorded window.
        if let rel = loc.rel, let win = windows(pid: pid, prefer: loc.window).first, let f = frame(win) {
            var el: AXUIElement?
            let app = AXUIElementCreateApplication(pid)
            if AXUIElementCopyElementAtPosition(app, Float(f.minX + rel[0]), Float(f.minY + rel[1]), &el) == .success, let el,
               (AX.attr(el, kAXRoleAttribute) as String?) == loc.role { return el }
        }
        return nil
    }

    /// Waits for the element to appear (the previous step may still be opening a sheet or loading a page).
    static func await(_ loc: AXLocator, pid: pid_t, timeout: Double = 4) async -> AXUIElement? {
        let end = Date().addingTimeInterval(timeout)
        var delay: UInt64 = 120_000_000
        repeat {
            if let el = find(loc, pid: pid) { return el }
            try? await Task.sleep(nanoseconds: delay); delay = min(delay * 2, 800_000_000)
        } while Date() < end && !Task.isCancelled
        return nil
    }

    /// The menu item an app binds to a ⌘-shortcut, so the shortcut can be "pressed" without the app being in front.
    /// Apps in the background often leave menu items marked disabled until their menu is next opened;
    /// `includeDisabled` also returns those (AppKit re-checks when the item is pressed).
    static func menuItem(pid: pid_t, key: String, modifiers: Set<String>, includeDisabled: Bool = false) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar: AXUIElement = AX.attr(app, kAXMenuBarAttribute) else { return nil }
        // AXMenuItemCmdModifiers: bit 0 shift, 1 option, 2 control, 3 = no command.
        var want = 0
        if modifiers.contains("shift") { want |= 1 }
        if modifiers.contains("alt") { want |= 2 }
        if modifiers.contains("ctrl") { want |= 4 }
        if !modifiers.contains("cmd") { want |= 8 }
        var stack: [AXUIElement] = [bar], seen = 0
        while let el = stack.popLast(), seen < 3000 {
            seen += 1
            if let ch: String = AX.attr(el, "AXMenuItemCmdChar"), ch.lowercased() == key.lowercased() {
                let mods: Int = (AX.attr(el, "AXMenuItemCmdModifiers") as NSNumber?)?.intValue ?? 0
                let enabled: Bool = AX.attr(el, kAXEnabledAttribute) ?? true
                if mods == want, enabled || includeDisabled { return el }
            }
            if let kids: [AXUIElement] = AX.attr(el, kAXChildrenAttribute) { stack.append(contentsOf: kids) }
        }
        return nil
    }
}

// MARK: - Routines

/// A taught task compiled into exact steps that replay without a model: fast, free, offline, and mostly without
/// taking the screen. Typed values become inputs. When a step can't be found, the run stops there and says why, so
/// an agent can finish the job and fix the step.
struct Routine: Codable, Identifiable, Equatable {
    struct Step: Codable, Equatable {
        /// app | open | click | right_click | type | key | menu | script | wait | scroll
        var kind: String
        var app: String? = nil              // bundle id
        var appName: String? = nil
        var target: AXLocator? = nil
        var text: String? = nil             // type: template with {{input}}; key: combo "cmd+s"; script: AppleScript; open: URL or path
        var path: [String]? = nil           // menu
        var seconds: Double? = nil          // wait
        var note: String? = nil

        var summary: String {
            switch kind {
            case "app": return "Use \(appName ?? app ?? "app")"
            case "open": return "Open \(text ?? "")"
            case "click", "right_click": return "\(kind == "click" ? "Click" : "Right-click") \(target?.summary ?? "?")"
            case "type": return "Type \(text ?? "") into \(target?.summary ?? "the focused field")"
            case "key": return "Press \(text ?? "")"
            case "menu": return "Menu \((path ?? []).joined(separator: " › "))"
            case "script": return "Run script"
            case "wait": return "Wait \(seconds ?? 1)s"
            default: return kind
            }
        }
    }
    struct Input: Codable, Equatable { var name: String; var label: String; var example: String }

    var id: String                      // slug
    var name: String
    var goal: String = ""
    var inputs: [Input] = []
    var steps: [Step] = []
    var created = Date()
    var updated = Date()
    var runs = 0
    var lastRun: Date? = nil
    var lastResult: String? = nil
    var recording: String? = nil        // folder with the original screenshots

    static func slug(_ s: String) -> String {
        let base = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        return base.isEmpty ? "routine-\(UUID().uuidString.prefix(6).lowercased())" : String(base.prefix(60))
    }
}

extension Routine: Kept {
    static var blank: Self { .init(id: "", name: "") }
    static var needs: [String] { ["id", "name", "steps"] }
}

@MainActor
final class Routines: ObservableObject {
    static let shared = Routines()
    @Published private(set) var all: [Routine] = []
    @Published private(set) var running: String?
    @Published var progress: (index: Int, of: Int, title: String)?

    var dir: URL { Brand.dataDir.appendingPathComponent("routines", isDirectory: true) }

    func load() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { SafeStore.load($0) { $0.record() } }
            .sorted { $0.updated > $1.updated }
    }

    func save(_ r: Routine) {
        var r = r; r.updated = Date()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        SafeStore.write(try? enc.encode(r), to: dir.appendingPathComponent("\(r.id).json"))
        all.removeAll { $0.id == r.id }; all.insert(r, at: 0)
    }

    func delete(_ id: String) {
        try? FileManager.default.trashItem(at: dir.appendingPathComponent("\(id).json"), resultingItemURL: nil)
        all.removeAll { $0.id == id }
    }

    func find(_ q: String) -> Routine? {
        let s = Routine.slug(q)
        return all.first { $0.id == s } ?? all.first { $0.name.caseInsensitiveCompare(q) == .orderedSame }
            ?? all.first { $0.name.localizedCaseInsensitiveContains(q) || $0.id.contains(s) }
    }

    // MARK: Compiling a demonstration

    func compile(_ steps: [Demonstration.Step], name: String, goal: String, folder: URL?) -> Routine {
        var r = Routine(id: Routine.slug(name), name: name, goal: goal, recording: folder?.path)
        var used: [String: Int] = [:]
        var lastApp: String?
        for s in steps {
            if let b = s.bundle, b != lastApp, s.kind != "scroll" {
                // Opening a page is part of using a browser: keep the URL with the first step in it.
                r.steps.append(.init(kind: "app", app: b, appName: s.app, text: s.kind == "app" ? s.url : nil))
                lastApp = b
            }
            switch s.kind {
            case "click", "right-click":
                guard let t = s.target else { continue }
                r.steps.append(.init(kind: s.kind == "click" ? "click" : "right_click", app: s.bundle, appName: s.app, target: t))
            case "type":
                guard !s.text.hasPrefix("[") && s.text != "•••" else { continue }     // never secrets or redactions
                let base = Self.inputName(s.target?.label ?? "")
                let n = (used[base] ?? 0) + 1; used[base] = n
                let key = n == 1 ? base : "\(base)_\(n)"
                r.inputs.append(.init(name: key, label: s.target?.label.isEmpty == false ? s.target!.label : "Text \(r.inputs.count + 1)", example: s.text))
                r.steps.append(.init(kind: "type", app: s.bundle, appName: s.app, target: s.target, text: "{{\(key)}}"))
            case "key":
                guard let combo = s.combo else { continue }
                r.steps.append(.init(kind: "key", app: s.bundle, appName: s.app, text: combo))
            default: break
            }
        }
        // Drop an app step that's immediately followed by another app step (just passing through).
        r.steps = r.steps.enumerated().filter { i, st in !(st.kind == "app" && st.text == nil && i + 1 < r.steps.count && r.steps[i + 1].kind == "app") }.map(\.1)
        return r
    }

    private static func inputName(_ label: String) -> String {
        let w = label.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.prefix(3).joined(separator: "_")
        return w.isEmpty ? "text" : w
    }

    // MARK: Running

    struct RunResult { var ok: Bool; var log: [String]; var failedAt: Int?; var usedScreen: Int; var background: Int; var stopped = false }

    /// A step's text with the run's own words in it.
    static func fill(_ text: String, _ r: Routine, _ inputs: [String: String]) -> String {
        r.inputs.reduce(text) { $0.replacingOccurrences(of: "{{\($1.name)}}", with: inputs[$1.name] ?? inputs[$1.label] ?? $1.example) }
    }

    /// `careful`: the user wants to be asked before risky clicks, so a spot where something else is now isn't clicked blindly.
    func run(_ r: Routine, inputs: [String: String] = [:], careful: Bool = false, sandbox: Sandbox.Level? = nil) async -> RunResult {
        guard AXIsProcessTrusted() else { return .init(ok: false, log: ["\(Brand.appName) needs the \(ControlPermission.name()) permission to run routines."], failedAt: 0, usedScreen: 0, background: 0) }
        running = r.id
        let sandbox = sandbox ?? Settings.shared.sandbox
        defer { running = nil; progress = nil }
        let userFront = NSWorkspace.shared.frontmostApplication
        var log: [String] = [], usedScreen = 0, bg = 0
        var pid: pid_t?
        var brought: pid_t?

        func fill(_ t: String) -> String { Self.fill(t, r, inputs) }
        func app(_ bundle: String?) -> NSRunningApplication? {
            guard let bundle else { return pid.flatMap { NSRunningApplication(processIdentifier: $0) } }
            return UserApps.running(bundleID: bundle)
        }
        func isFront(_ a: NSRunningApplication) -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == a.processIdentifier }
        /// Clicks and keys go to whatever is in front, so without the app there the step isn't made.
        func bringForward(_ a: NSRunningApplication) async -> Bool {
            while Front.isLent, !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
            if Task.isCancelled { return false }
            if isFront(a) { return true }
            brought = a.processIdentifier
            await Front.bring(a)
            try? await Task.sleep(nanoseconds: 150_000_000)
            return !Task.isCancelled && isFront(a)
        }
        func behind(_ s: Routine.Step) -> String { "\(s.appName ?? "The app") didn't come to the front, so nothing was clicked or typed." }
        // However it ends, the user gets back the app they were in, unless they went somewhere else meanwhile.
        defer {
            if let brought, NSWorkspace.shared.frontmostApplication?.processIdentifier == brought,
               let u = userFront, u.processIdentifier != brought, u.processIdentifier != ProcessInfo.processInfo.processIdentifier { u.activate() }
        }
        func fail(_ i: Int, _ why: String) -> RunResult {
            log.append("✗ \(i + 1). \(Task.isCancelled ? "Stopped." : why)")
            return .init(ok: false, log: log, failedAt: i, usedScreen: usedScreen, background: bg, stopped: Task.isCancelled)
        }

        var lastTarget: AXUIElement?   // the element the previous step worked on; shortcuts go to its window
        for (i, s) in r.steps.enumerated() {
            if Task.isCancelled { return fail(i, "Stopped.") }
            progress = (i + 1, r.steps.count, s.summary)
            if let why = PrivateApps.refusal(app(s.app)) ?? s.app.flatMap(PrivateApps.named).map({ PrivateApps.error($0.name) }) ?? (s.kind == "open" ? s.text.map(fill).flatMap(PrivateApps.opening) : nil) {
                return fail(i, why)
            }
            switch s.kind {
            case "app":
                guard let b = s.app else { continue }
                var a = app(b)
                if a == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) {
                    if let why = Launch.refusal(app: url, level: sandbox) { return fail(i, "Not opened: \(why).") }
                    a = try? await NSWorkspace.shared.openApplication(at: url, configuration: UserApps.opening(url, activates: false))
                    for _ in 0..<30 where (AXFinder.windows(pid: a?.processIdentifier ?? 0, prefer: nil)).isEmpty && !Task.isCancelled { try? await Task.sleep(nanoseconds: 250_000_000) }
                }
                guard let a else { return fail(i, "\(s.appName ?? b) isn't installed.") }
                pid = a.processIdentifier
                AX.enableWebAccessibility(pid: a.processIdentifier)
                if let t = s.text, let u = URL(string: t), u.scheme?.hasPrefix("http") == true, let appURL = a.bundleURL {
                    let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                    _ = try? await NSWorkspace.shared.open([u], withApplicationAt: appURL, configuration: cfg)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
                log.append("✓ \(i + 1). \(s.summary)"); bg += 1
            case "open":
                guard let t = s.text.map(fill) else { continue }
                if let why = Sandbox.holdsKeys(t) ? Sandbox.keysError : Launch.refusal(t, with: nil, level: sandbox) { return fail(i, "Not opened: \(why).") }
                let u = t.hasPrefix("/") || t.hasPrefix("~") ? URL(fileURLWithPath: (t as NSString).expandingTildeInPath) : URL(string: t)
                guard let u else { return fail(i, "Not a URL or path: \(t)") }
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                _ = try? await NSWorkspace.shared.open(u, configuration: cfg)
                log.append("✓ \(i + 1). Opened \(t)"); bg += 1
            case "click", "right_click":
                guard let a = app(s.app), let loc = s.target else { return fail(i, "No app or target for \(s.summary).") }
                pid = a.processIdentifier
                if let el = await AXFinder.await(loc, pid: a.processIdentifier) {
                    lastTarget = el
                    let action = s.kind == "right_click" ? kAXShowMenuAction : (loc.isText ? nil : kAXPressAction)
                    var ok = false
                    // Clicked as well only when the press can't have arrived: one step presses once.
                    if let action { ok = await AX.trying(el, action) != .no }
                    else { ok = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success }
                    if ok { log.append("✓ \(i + 1). \(s.summary)"); bg += 1; HandsStats.shared.record(background: true); break }
                    if let c = AX.center(of: el) {
                        guard await bringForward(a) else { return fail(i, behind(s)) }
                        await OwnWindows.clear()
                        Input.click(at: c, button: s.kind == "right_click" ? .right : .left)
                        log.append("✓ \(i + 1). \(s.summary) (clicked)"); usedScreen += 1; HandsStats.shared.record(background: false); break
                    }
                }
                // Last resort: the same spot in the same window.
                if let rel = loc.rel, let win = AXFinder.windows(pid: a.processIdentifier, prefer: loc.window).first, let f = AXFinder.frame(win) {
                    guard await bringForward(a) else { return fail(i, behind(s)) }
                    let p = CGPoint(x: f.minX + rel[0], y: f.minY + rel[1]), there = careful ? Policy.labelAt(p) : ""
                    if careful, Policy.isRisky(there) { return fail(i, "Couldn't find \(loc.summary); “\(there)” is at its place now, so it wasn't clicked.") }
                    await OwnWindows.clear()
                    Input.click(at: p, button: s.kind == "right_click" ? .right : .left)
                    log.append("~ \(i + 1). \(s.summary) — not found by name, clicked where it was"); usedScreen += 1; HandsStats.shared.record(background: false)
                    break
                }
                return fail(i, "Couldn't find \(loc.summary) in \(s.appName ?? "the app").")
            case "type":
                guard let a = app(s.app) else { return fail(i, "\(s.appName ?? "The app") isn't running.") }
                pid = a.processIdentifier
                let text = fill(s.text ?? "")
                var el: AXUIElement? = nil
                if let loc = s.target { el = await AXFinder.await(loc, pid: a.processIdentifier, timeout: 3) }
                if el == nil { el = AX.attr(AXUIElementCreateApplication(a.processIdentifier), kAXFocusedUIElementAttribute) }
                if let el {
                    lastTarget = el
                    let role: String = AX.attr(el, kAXRoleAttribute) ?? "", sub: String = AX.attr(el, kAXSubroleAttribute) ?? ""
                    if OffLimits.isPassword(role: role, subrole: sub) { return fail(i, "That's a password field — \(Brand.appName) never types passwords.") }
                    AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    let before: String = AX.attr(el, kAXValueAttribute) ?? ""
                    // Some apps show it a little later: typed again too soon, it would be there twice.
                    var taken = false
                    if !text.isEmpty, AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                        for _ in 0..<8 where !taken {
                            taken = (AX.attr(el, kAXValueAttribute) as String?).map { $0 != before } ?? false
                            if !taken { try? await Task.sleep(nanoseconds: 80_000_000) }
                        }
                    }
                    if taken {
                        log.append("✓ \(i + 1). Typed “\(text.prefix(40))”"); bg += 1; HandsStats.shared.record(background: true); break
                    }
                }
                guard await bringForward(a) else { return fail(i, behind(s)) }
                for piece in KeyboardGuard.pieces(text) {
                    guard !Task.isCancelled, isFront(a) else { return fail(i, "\(s.appName ?? "The app") didn't stay in front, so typing stopped.") }
                    Input.type(piece)
                    await Task.yield()
                }
                log.append("✓ \(i + 1). Typed “\(text.prefix(40))” (keyboard)"); usedScreen += 1; HandsStats.shared.record(background: false)
            case "key":
                guard let combo = s.text, let a = app(s.app) else { continue }
                pid = a.processIdentifier
                let parts = combo.lowercased().split(separator: "+").map(String.init)
                let key = parts.last ?? "", mods = Set(parts.dropLast())
                // Menu commands and keystrokes only reach an app that's in front; select-all and return have direct actions.
                if mods == ["cmd"], key == "a", let t = lastTarget, let text: String = AX.attr(t, kAXValueAttribute),
                   let range = AXValueCreate(.cfRange, [CFRange(location: 0, length: (text as NSString).length)]),
                   AXUIElementSetAttributeValue(t, kAXSelectedTextRangeAttribute as CFString, range) == .success {
                    log.append("✓ \(i + 1). Select all"); bg += 1; HandsStats.shared.record(background: true); break
                }
                if mods.isEmpty, ["return", "enter"].contains(key),
                   let f: AXUIElement = AX.attr(AXUIElementCreateApplication(a.processIdentifier), kAXFocusedUIElementAttribute),
                   await AX.trying(f, kAXConfirmAction) != .no {
                    log.append("✓ \(i + 1). Return"); bg += 1; HandsStats.shared.record(background: true); break
                }
                guard await bringForward(a) else { return fail(i, behind(s)) }
                if let lastTarget { await AX.makeMain(lastTarget); AXUIElementSetAttributeValue(lastTarget, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
                // What a routine copies and never pastes, or reads with a script, is meant for the user's clipboard.
                let rest = r.steps.dropFirst(i + 1).first { $0.kind == "script" || $0.kind == "key" && AgentClipboard.move(of: $0.text ?? "") != nil }
                let forUser = AgentClipboard.move(of: combo) == .copy && !(rest?.kind == "key" && AgentClipboard.move(of: rest?.text ?? "") == .paste)
                if forUser { AgentClipboard.drop() }
                guard forUser ? Input.press(combo: combo) : await AgentClipboard.press(combo).ok else { return fail(i, "Unknown key \(combo).") }
                log.append("✓ \(i + 1). Pressed \(combo)"); usedScreen += 1; HandsStats.shared.record(background: false)
            case "menu":
                let r = await whole { await AX.pickMenu(appQuery: s.app ?? s.appName, path: s.path ?? []) }
                guard r.hasPrefix("OK") else { return fail(i, r) }
                log.append("✓ \(i + 1). \(s.summary)"); bg += 1; HandsStats.shared.record(background: true)
            case "script":
                let res = await ScriptRunner.runApart(fill(s.text ?? ""), language: .appleScript, level: sandbox)
                guard res.ok else { return fail(i, "Script failed: \(res.output.prefix(200))") }
                log.append("✓ \(i + 1). Script\(res.output.isEmpty ? "" : " → \(res.output.prefix(80))")"); bg += 1
            case "wait":
                try? await Task.sleep(nanoseconds: UInt64(min(s.seconds ?? 1, 60) * 1_000_000_000))
                log.append("✓ \(i + 1). Waited")
            default:
                log.append("· \(i + 1). Skipped \(s.kind)")
            }
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        return .init(ok: true, log: log, failedAt: nil, usedScreen: usedScreen, background: bg)
    }

    /// Runs a routine and records the outcome on it.
    @discardableResult
    func runAndRecord(_ id: String, inputs: [String: String] = [:], careful: Bool = false, sandbox: Sandbox.Level? = nil) async -> RunResult {
        guard let r = all.first(where: { $0.id == id }) else { return .init(ok: false, log: ["No routine \(id)."], failedAt: nil, usedScreen: 0, background: 0) }
        let t0 = Date()
        let res = await run(r, inputs: inputs, careful: careful, sandbox: sandbox)
        note(id, res.ok ? "Done in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s, \(res.background) of \(res.background + res.usedScreen) steps in the background"
            : "Stopped at step \((res.failedAt ?? 0) + 1): \(res.log.last ?? "")")
        return res
    }

    /// Writes how a run went on the routine as it is now: it may have been changed or deleted while it ran.
    func note(_ id: String, _ result: String) {
        guard var r = all.first(where: { $0.id == id }) else { return }
        r.runs += 1; r.lastRun = Date(); r.lastResult = result
        save(r)
    }

    // MARK: Tool

    var toolDefinition: [String: Any] {
        let names = all.prefix(40).map { "\($0.name) (\($0.id))\($0.inputs.isEmpty ? "" : " inputs: " + $0.inputs.map(\.name).joined(separator: ", "))" }
        return [
            "name": "routine",
            "description": """
            Routines are tasks compiled into exact UI steps (from a demonstration or written by you) that replay without a model — \
            in seconds, mostly in the background without taking the user's screen. list; show (steps and inputs); run (with inputs; \
            if a step can't be found the run stops there and says why — finish the task yourself, then fix that step with update_step \
            or rewrite the routine with save); save (name, goal, inputs, steps as JSON: kinds app {app: bundle id, text: optional URL}, \
            open {text}, click/right_click {app, target locator}, type {app, target?, text with {{input}}}, key {app, text: "cmd+s"}, \
            menu {app, path}, script {text: AppleScript}, wait {seconds}); update_step (index from 1, step JSON); delete.\
            \(names.isEmpty ? "" : "\nSaved: " + names.joined(separator: "; "))
            """,
            "input_schema": ["type": "object", "properties": [
                "action": ["type": "string", "enum": ["list", "show", "run", "save", "update_step", "delete"]],
                "name": ["type": "string", "description": "routine name or id"],
                "inputs": ["type": "object", "description": "values for the routine's inputs, by name"],
                "routine": ["type": "object", "description": "save: {name, goal, inputs: [{name,label,example}], steps: [...]}"],
                "index": ["type": "integer"], "step": ["type": "object"],
            ], "required": ["action"]],
        ]
    }

    func runTool(_ input: [String: Any], trust: TrustMode = .autonomous, sandbox: Sandbox.Level? = nil) async -> Tools.Outcome {
        let action = input["action"] as? String ?? "list"
        let name = input["name"] as? String ?? ""
        func out(_ s: String, _ summary: String, error: Bool = false) -> Tools.Outcome { Tools.Outcome(content: s, isError: error, summary: summary) }
        func describe(_ r: Routine) -> String {
            var t = "\(r.name) [\(r.id)] — \(r.goal.isEmpty ? "no description" : r.goal)\nRuns: \(r.runs)\(r.lastResult.map { " · last: \($0)" } ?? "")\n"
            if !r.inputs.isEmpty { t += "Inputs: " + r.inputs.map { "\($0.name) (\($0.label), e.g. “\($0.example.prefix(40))”)" }.joined(separator: "; ") + "\n" }
            for (i, s) in r.steps.enumerated() { t += "\(i + 1). \(s.summary)\n" }
            return t
        }
        switch action {
        case "list":
            return out(all.isEmpty ? "No routines yet." : all.map { "- \($0.name) [\($0.id)] \($0.steps.count) steps\($0.goal.isEmpty ? "" : " — \($0.goal)")" }.joined(separator: "\n"), "Routines")
        case "show":
            guard let r = find(name) else { return out("No routine matches “\(name)”.", "Routine not found", error: true) }
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
            let json = (try? enc.encode(r.steps)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return out(describe(r) + "\nSteps JSON:\n" + json.prefix(12_000), "Routine · \(r.name)")
        case "run":
            guard let r = find(name) else { return out("No routine matches “\(name)”.", "Routine not found", error: true) }
            let vals = (input["inputs"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
            let res = await runAndRecord(r.id, inputs: vals, careful: trust != .autonomous, sandbox: sandbox)
            let head = res.ok ? "Ran “\(r.name)”: \(res.background) step(s) in the background, \(res.usedScreen) needed the screen."
                : "“\(r.name)” stopped at step \((res.failedAt ?? 0) + 1). Finish the task another way, then fix the step with update_step."
            return out(head + "\n" + res.log.joined(separator: "\n"), res.ok ? "Ran \(r.name)" : "Routine stopped", error: !res.ok)
        case "save":
            guard let obj = input["routine"] as? [String: Any], let rName = obj["name"] as? String, !rName.isEmpty else { return out("Error: routine.name is required.", "Routine not saved", error: true) }
            var r = find(rName) ?? Routine(id: Routine.slug(rName), name: rName)
            r.name = rName
            if let g = obj["goal"] as? String { r.goal = g }
            if let ins = obj["inputs"], let d = try? JSONSerialization.data(withJSONObject: ins), let v = try? JSONDecoder().decode([Routine.Input].self, from: d) { r.inputs = v }
            if let st = obj["steps"] {
                guard let d = try? JSONSerialization.data(withJSONObject: st), let v = try? JSONDecoder().decode([Routine.Step].self, from: d) else {
                    return out("Error: steps didn't parse. Each needs `kind`; click/type targets are locators {role, title?, desc?, identifier?, context?}.", "Routine not saved", error: true)
                }
                r.steps = v
            }
            save(r)
            return out("Saved “\(r.name)” [\(r.id)] with \(r.steps.count) steps.", "Saved routine \(r.name)")
        case "update_step":
            guard var r = find(name) else { return out("No routine matches “\(name)”.", "Routine not found", error: true) }
            guard let i = input["index"] as? Int, i >= 1, i <= r.steps.count + 1, let st = input["step"],
                  let d = try? JSONSerialization.data(withJSONObject: st), let step = try? JSONDecoder().decode(Routine.Step.self, from: d) else {
                return out("Error: need index (1…\(r.steps.count + 1)) and a step with `kind`.", "Step not updated", error: true)
            }
            if i == r.steps.count + 1 { r.steps.append(step) } else { r.steps[i - 1] = step }
            save(r)
            return out("Step \(i) of “\(r.name)” is now: \(step.summary)", "Fixed step \(i)")
        case "delete":
            guard let r = find(name) else { return out("No routine matches “\(name)”.", "Routine not found", error: true) }
            delete(r.id)
            return out("Deleted “\(r.name)” (moved to the Trash).", "Deleted routine")
        default:
            return out("Unknown action \(action).", "Routine", error: true)
        }
    }
}

// MARK: - Background hands accounting

/// Counts how often SquadDive acted on an app without taking the user's screen (accessibility, menus, scripts) versus
/// needing to bring the app forward and use the pointer or keyboard.
@MainActor
final class HandsStats: ObservableObject {
    static let shared = HandsStats()
    @Published private(set) var background = UserDefaults.standard.integer(forKey: "hands.background")
    @Published private(set) var foreground = UserDefaults.standard.integer(forKey: "hands.foreground")

    func record(background bg: Bool) {
        if bg { background += 1; UserDefaults.standard.set(background, forKey: "hands.background") }
        else { foreground += 1; UserDefaults.standard.set(foreground, forKey: "hands.foreground") }
    }
    var total: Int { background + foreground }
    var share: Double { total == 0 ? 1 : Double(background) / Double(total) }
}
