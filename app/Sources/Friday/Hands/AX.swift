import AppKit
import ApplicationServices

/// Accessibility-tree hand: read any native app's UI as compact text, then act on elements by id.
/// Much faster and more precise than screenshots + clicks, and works on hidden or background windows.
@MainActor
enum AX {
    /// Element refs from the most recent snapshot, addressed by the ids printed in it.
    private static var registry: [Int: AXUIElement] = [:]
    private static var nextID = 1

    // MARK: Lookup

    static func app(named query: String?) -> NSRunningApplication? {
        guard let q = query?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return WorldState.shared.lastUserApp }
        let apps = UserApps.running.filter { $0.activationPolicy != .prohibited }
        return apps.first { $0.bundleIdentifier?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { $0.localizedName?.caseInsensitiveCompare(q) == .orderedSame }
            ?? apps.first { ($0.localizedName ?? "").localizedCaseInsensitiveContains(q) }
    }

    static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let win: AXUIElement = attr(app, kAXFocusedWindowAttribute) else { return nil }
        return attr(win, kAXTitleAttribute)
    }

    /// What the user is looking at in an app: selected text, the open document, and the window's visible text.
    struct Focus { var selection: String?; var document: String?; var visibleText: String? }

    static func focus(pid: pid_t, maxText: Int = 1500) -> Focus {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var f = Focus()
        if let el: AXUIElement = attr(app, kAXFocusedUIElementAttribute) {
            let role: String? = attr(el, kAXRoleAttribute)
            let subrole: String? = attr(el, kAXSubroleAttribute)
            if role != "AXSecureTextField", subrole != "AXSecureTextField",
               let sel: String = attr(el, kAXSelectedTextAttribute), !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                f.selection = String(sel.prefix(4000))
            }
        }
        guard let win: AXUIElement = attr(app, kAXFocusedWindowAttribute) else { return f }
        if let doc: String = attr(win, kAXDocumentAttribute), let u = URL(string: doc) {
            f.document = u.isFileURL ? u.path : doc
        }
        // Visible text: static text and text-area values in reading order, skipping secure fields.
        var out: [String] = [], total = 0, seen = 0
        func walk(_ el: AXUIElement, depth: Int) {
            guard total < maxText, seen < 400, depth < 40 else { return }
            seen += 1
            let role: String? = attr(el, kAXRoleAttribute)
            if role == "AXSecureTextField" { return }
            if role == "AXStaticText" || role == "AXTextArea" || role == "AXHeading" || role == "AXLink" {
                let v: String? = attr(el, kAXValueAttribute) ?? attr(el, kAXTitleAttribute) ?? attr(el, kAXDescriptionAttribute)
                if let v, case let t = v.trimmingCharacters(in: .whitespacesAndNewlines), t.count > 1, out.last != t {
                    let piece = String(t.prefix(400)); out.append(piece); total += piece.count
                }
            }
            if let kids: [AXUIElement] = attr(el, kAXChildrenAttribute) { for k in kids { walk(k, depth: depth + 1) } }
        }
        walk(win, depth: 0)
        if !out.isEmpty { f.visibleText = String(out.joined(separator: " · ").prefix(maxText)) }
        return f
    }

    // MARK: Snapshot

    struct SnapshotOptions {
        var scope: String = "window"      // window | app | menubar
        var maxNodes: Int = 350
        var maxDepth: Int = 28
        var query: String? = nil          // keep only branches whose text matches
    }

    static func snapshot(appQuery: String?, options o: SnapshotOptions) -> String {
        guard AXIsProcessTrusted() else { return "Error: Accessibility permission not granted to Friday." }
        guard let running = app(named: appQuery) else { return "Error: no running app matches '\(appQuery ?? "")'." }
        let t0 = Date()
        let appEl = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 1.0)
        if enableWebAccessibility(pid: running.processIdentifier) {
            // First contact with a Chromium/Electron app: give it a beat to build its accessibility tree.
            Thread.sleep(forTimeInterval: 0.35)
        }
        registry.removeAll(); nextID = 1

        var roots: [AXUIElement] = []
        switch o.scope {
        case "menubar":
            if let mb: AXUIElement = attr(appEl, kAXMenuBarAttribute) { roots = [mb] }
        case "app":
            roots = attr(appEl, kAXWindowsAttribute) ?? []
        default:
            if let w: AXUIElement = attr(appEl, kAXFocusedWindowAttribute) ?? attr(appEl, kAXMainWindowAttribute) { roots = [w] }
            else { roots = attr(appEl, kAXWindowsAttribute) ?? [] }
        }
        if roots.isEmpty { return "\(running.localizedName ?? "App") has no accessible windows (it may be minimized or have none open)." }

        var lines: [String] = []
        var count = 0
        var truncated = false
        let q = o.query?.lowercased()

        func walk(_ el: AXUIElement, depth: Int) -> Bool { // returns whether anything was emitted
            if count >= o.maxNodes { truncated = true; return false }
            if depth > o.maxDepth { return false }
            let role: String = attr(el, kAXRoleAttribute) ?? "?"
            let sub: String? = attr(el, kAXSubroleAttribute)
            let title: String? = attr(el, kAXTitleAttribute)
            let desc: String? = attr(el, kAXDescriptionAttribute)
            let help: String? = role == "AXButton" ? attr(el, kAXHelpAttribute) : nil
            let value = valueString(el)
            let placeholder: String? = attr(el, kAXPlaceholderValueAttribute)
            let enabled: Bool = attr(el, kAXEnabledAttribute) ?? true
            let focused: Bool = attr(el, kAXFocusedAttribute) ?? false
            let children: [AXUIElement] = (attr(el, kAXChildrenAttribute) ?? [])

            let text = [title, desc, value, placeholder, help].compactMap { $0 }.filter { !$0.isEmpty }
            let interesting = !text.isEmpty || actionable(role)
            // Collapse anonymous wrappers to keep the tree short.
            let skipSelf = !interesting && (role == "AXGroup" || role == "AXUnknown" || role == "AXSplitGroup" || role == "AXLayoutArea")

            var line = ""
            var myID = 0
            if !skipSelf {
                myID = nextID; nextID += 1
                registry[myID] = el
                var parts = ["[\(myID)] \(role.replacingOccurrences(of: "AX", with: ""))"]
                if let sub, sub != role { parts.append("(\(sub.replacingOccurrences(of: "AX", with: "")))") }
                if let title, !title.isEmpty { parts.append("\"\(clip(title))\"") }
                if let desc, !desc.isEmpty, desc != title { parts.append("desc=\"\(clip(desc))\"") }
                if let value, !value.isEmpty { parts.append("value=\"\(clip(value))\"") }
                if let placeholder, !placeholder.isEmpty { parts.append("placeholder=\"\(clip(placeholder))\"") }
                if let help, !help.isEmpty { parts.append("help=\"\(clip(help))\"") }
                if !enabled { parts.append("disabled") }
                if focused { parts.append("focused") }
                line = String(repeating: "  ", count: min(depth, 14)) + parts.joined(separator: " ")
            }
            let mark = lines.count
            if !skipSelf { lines.append(line); count += 1 }
            var emittedChild = false
            for c in children { if walk(c, depth: skipSelf ? depth : depth + 1) { emittedChild = true } }
            if let q, !skipSelf {
                let selfMatches = text.joined(separator: " ").lowercased().contains(q)
                if !selfMatches && !emittedChild { lines.removeSubrange(mark..<lines.count); count = max(0, count - 1); return false }
            }
            return !skipSelf || emittedChild
        }
        for r in roots { _ = walk(r, depth: 0) }

        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        var header = "\(running.localizedName ?? "App") — \(o.scope) — \(count) elements in \(ms) ms"
        if truncated { header += " (truncated at \(o.maxNodes); pass query= to narrow)" }
        return header + "\n" + lines.joined(separator: "\n")
    }

    /// Human label of a registered element (for approval prompts and the activity feed).
    static func label(id: Int) -> String {
        guard let el = registry[id] else { return "" }
        let parts: [String?] = [attr(el, kAXTitleAttribute), attr(el, kAXDescriptionAttribute), attr(el, kAXHelpAttribute)]
        return parts.compactMap { $0 }.first { !$0.isEmpty } ?? (attr(el, kAXRoleAttribute) ?? "")
    }

    private static var webAXEnabled: Set<pid_t> = []

    /// Chromium and Electron apps only expose their web content tree when an assistive client asks for it.
    /// Returns true the first time it is switched on for a process (the tree then needs a moment to build).
    @discardableResult
    static func enableWebAccessibility(pid: pid_t) -> Bool {
        guard !webAXEnabled.contains(pid) else { return false }
        webAXEnabled.insert(pid)
        let app = AXUIElementCreateApplication(pid)
        // Only AXManualAccessibility: AXEnhancedUserInterface is known to make window animations janky.
        return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }

    // MARK: Actions

    static func element(id: Int) -> AXUIElement? { registry[id] }
    /// The id the latest snapshot gave an element, if it listed it.
    static func registryID(of el: AXUIElement) -> Int? { registry.first { CFEqual($0.value, el) }?.key }

    static func act(id: Int, action: String, value: String?) -> String {
        guard let el = registry[id] else { return "Error: element [\(id)] not found — take a fresh ax_snapshot (ids change each snapshot)." }
        let role: String = attr(el, kAXRoleAttribute) ?? ""
        let shown: HandAction = switch action {
        case "set_value", "insert_text": .type
        case "show_menu": .rightClick
        case "keys": .key(value ?? "")
        case "raise", "focus": .point
        default: .click
        }
        AgentCursor.show(shown, at: center(of: el), pid: pid(of: el), label: AXCursorLabel.of(el))
        let err: AXError
        switch action {
        case "press": err = AXUIElementPerformAction(el, kAXPressAction as CFString)
        case "show_menu": err = AXUIElementPerformAction(el, kAXShowMenuAction as CFString)
        case "confirm": err = AXUIElementPerformAction(el, kAXConfirmAction as CFString)
        case "raise": err = AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        case "increment": err = AXUIElementPerformAction(el, kAXIncrementAction as CFString)
        case "decrement": err = AXUIElementPerformAction(el, kAXDecrementAction as CFString)
        case "focus": err = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case "set_value":
            if role == "AXSecureTextField" { return "Denied: Friday never types into password fields. Ask the user to enter it." }
            err = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, (value ?? "") as CFString)
        case "select":
            err = AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        case "insert_text":
            // Types at the cursor (or over the selection) without replacing the rest — and without the app in front.
            if role == "AXSecureTextField" { return "Denied: Friday never types into password fields. Ask the user to enter it." }
            _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            err = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, (value ?? "") as CFString)
            if err != .success, let pid = pid(of: el) {
                Input.type(value ?? "", toPid: pid)
                return "OK (typed into the app directly)"
            }
        case "keys":
            // A key combo delivered to the element's app even when it's behind other windows: its menu item when the
            // combo has one, otherwise the keystroke posted to that app's process.
            guard let combo = value, !combo.isEmpty, let pid = pid(of: el) else { return "Error: keys needs value, e.g. \"cmd+s\" or \"return\"." }
            // Menu commands and keystrokes go to the app's main window: make it the element's window first.
            makeMain(el)
            _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            let key = parts.last ?? "", mods = Set(parts.dropLast().map { $0 == "command" ? "cmd" : $0 == "option" || $0 == "opt" ? "alt" : $0 == "control" ? "ctrl" : $0 })
            // Select all in a text element, directly.
            if mods == ["cmd"], key == "a", let text: String = attr(el, kAXValueAttribute),
               let range = AXValueCreate(.cfRange, [CFRange(location: 0, length: (text as NSString).length)]),
               AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, range) == .success {
                return "OK — selected all text"
            }
            if mods.isEmpty, key == "return" || key == "enter", AXUIElementPerformAction(el, kAXConfirmAction as CFString) == .success { return "OK" }
            // Anything else: an app in the background ignores keystrokes and most menu commands, so bring it forward
            // for the keystroke and hand the screen straight back.
            guard let app = NSRunningApplication(processIdentifier: pid) else { return "Error: the app quit." }
            if app.isActive {
                return Input.press(combo: combo) ? "OK" : "Error: unknown key combo '\(combo)'."
            }
            let user = NSWorkspace.shared.frontmostApplication
            app.activate()
            for _ in 0..<20 where !app.isActive { usleep(25_000) }
            makeMain(el)
            _ = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(80_000)
            let ok = Input.press(combo: combo)
            usleep(120_000)
            if let user, user.processIdentifier != pid { user.activate() }
            return ok ? "OK (brought \(app.localizedName ?? "the app") forward for a moment)" : "Error: unknown key combo '\(combo)'."
        default:
            return "Error: unknown action '\(action)'."
        }
        if err == .success { return "OK" }
        // Some controls ignore AXPress but respond to a real click at their center.
        if action == "press", let center = center(of: el) {
            // A real click lands on whatever is on top, so the app has to be in front for it.
            if let pid = pid(of: el), let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
                app.activate()
                usleep(250_000)
            }
            Input.click(at: center)
            return "AXPress unsupported (\(err.rawValue)); clicked element center instead."
        }
        return "Error: AX action failed (\(err.rawValue))."
    }

    /// Makes the element's window its app's main window (the one menu commands act on) without activating the app.
    static func makeMain(_ el: AXUIElement) {
        guard let win: AXUIElement = attr(el, kAXWindowAttribute) else { return }
        if (attr(win, kAXMainAttribute) as Bool?) != true {
            _ = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
            usleep(60_000)
        }
    }

    static func pid(of el: AXUIElement) -> pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(el, &p) == .success ? p : nil
    }

    /// Picks a menu bar item by its title path, e.g. ["File", "Export…"]. Fast and exact.
    static func pickMenu(appQuery: String?, path: [String]) -> String {
        guard AXIsProcessTrusted() else { return "Error: Accessibility permission not granted to Friday." }
        guard let running = app(named: appQuery) else { return "Error: no running app matches '\(appQuery ?? "")'." }
        AgentCursor.show(.menu(path.joined(separator: " › ")), pid: running.processIdentifier)
        let appEl = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 1.0)
        // Menu commands act on the app's key window, and an app in the background has none: bring it forward for the
        // pick and hand the screen back afterwards.
        let user = NSWorkspace.shared.frontmostApplication
        var borrowed = false
        if !running.isActive, running.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            running.activate()
            for _ in 0..<20 where !running.isActive { usleep(25_000) }
            usleep(60_000)
            borrowed = true
        }
        defer {
            if borrowed, let user, user.processIdentifier != running.processIdentifier {
                usleep(150_000); user.activate()
            }
        }
        guard var current: AXUIElement = attr(appEl, kAXMenuBarAttribute) else { return "Error: app has no menu bar." }
        for (i, wanted) in path.enumerated() {
            var kids: [AXUIElement] = attr(current, kAXChildrenAttribute) ?? []
            // Menu bar items and menu items hold their entries inside a child AXMenu.
            if kids.count == 1, (attr(kids[0], kAXRoleAttribute) as String?) == "AXMenu" { kids = attr(kids[0], kAXChildrenAttribute) ?? [] }
            let norm = { (s: String) in s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
            guard let match = kids.first(where: { norm(attr($0, kAXTitleAttribute) ?? "") == norm(wanted) })
                ?? kids.first(where: { norm(attr($0, kAXTitleAttribute) ?? "").hasPrefix(norm(wanted)) }) else {
                let options = kids.compactMap { attr($0, kAXTitleAttribute) as String? }.filter { !$0.isEmpty }
                return "Error: no menu item '\(wanted)'. Options here: \(options.prefix(40).joined(separator: " | "))"
            }
            if i == path.count - 1 {
                let enabled: Bool = attr(match, kAXEnabledAttribute) ?? true
                if !enabled { return "Error: menu item '\(wanted)' is disabled right now." }
                let e = AXUIElementPerformAction(match, kAXPressAction as CFString)
                return e == .success ? (borrowed ? "OK (brought \(running.localizedName ?? "the app") forward for a moment)" : "OK") : "Error: could not press menu item (\(e.rawValue))."
            }
            current = match
        }
        return "Error: empty path."
    }

    // MARK: Helpers

    static func center(of el: AXUIElement) -> CGPoint? {
        guard let posV: AXValue = attr(el, kAXPositionAttribute), let sizeV: AXValue = attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(posV, .cgPoint, &p); AXValueGetValue(sizeV, .cgSize, &s)
        return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
    }

    private static func actionable(_ role: String) -> Bool {
        ["AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
         "AXComboBox", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXSlider", "AXTab", "AXSearchField", "AXCell",
         "AXRow", "AXDisclosureTriangle", "AXIncrementor", "AXSecureTextField", "AXStaticText", "AXImage", "AXWebArea"]
            .contains(role)
    }

    private static func valueString(_ el: AXUIElement) -> String? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &raw) == .success, let raw else { return nil }
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func clip(_ s: String, _ n: Int = 90) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ⏎ ")
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
}

/// A short visible name for an element: its title or description, never what's typed in it.
enum AXCursorLabel {
    @MainActor
    static func of(_ el: AXUIElement) -> String {
        for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            if let s: String = AX.attr(el, a), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        }
        return ""
    }
}
