import AppKit
import Carbon.HIToolbox

/// Synthetic keyboard + mouse via CGEvent (needs Accessibility). Coordinates are global points, origin top-left.
enum Input {
    /// Every event SquadDive posts carries this tag, so the user's own mouse and keys can be told apart (see `Takeover`).
    static let marker: Int64 = 0x4652_4459
    private static let src: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.userData = marker
        return s
    }()
    /// When SquadDive last posted an event (a second way to recognise its own input).
    nonisolated(unsafe) static var lastPost = Date.distantPast

    // MARK: Mouse

    /// What SquadDive has on the screen lets the pointer through (see `OwnWindows`).
    private static func clearTheWay() {
        if Thread.isMainThread { MainActor.assumeIsolated { OwnWindows.stepAside() } }
        else { DispatchQueue.main.sync { MainActor.assumeIsolated { OwnWindows.stepAside() } } }
    }

    static func move(to p: CGPoint) {
        clearTheWay()
        lastPost = Date()
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    static func click(at p: CGPoint, button: CGMouseButton = .left, count: Int = 1, flags: CGEventFlags = [], label: String = "") {
        let (down, up): (CGEventType, CGEventType) = switch button {
        case .right: (.rightMouseDown, .rightMouseUp)
        case .center: (.otherMouseDown, .otherMouseUp)
        default: (.leftMouseDown, .leftMouseUp)
        }
        move(to: p)
        AgentCursor.show(button == .right ? .rightClick : count > 1 ? .doubleClick : .click, at: p, label: label)
        for i in 1...max(1, count) {
            for type in [down, up] {
                let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    static func mouseButton(down: Bool, at p: CGPoint) {
        clearTheWay()
        CGEvent(mouseEventSource: src, mouseType: down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    static func drag(from a: CGPoint, to b: CGPoint, flags: CGEventFlags = []) {
        move(to: a)
        AgentCursor.show(.drag(from: a), at: b)
        let d = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)
        d?.flags = flags; d?.post(tap: .cghidEventTap)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            let e = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = flags; e?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        let u = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)
        u?.flags = flags; u?.post(tap: .cghidEventTap)
    }

    static func scroll(at p: CGPoint?, direction: String, amount: Int) {
        clearTheWay()
        lastPost = Date()
        if let p { move(to: p) }
        AgentCursor.show(.scroll(direction), at: p)
        let n = Int32(max(1, min(amount, 50)))
        let (dy, dx): (Int32, Int32) = switch direction {
        case "up": (n, 0)
        case "down": (-n, 0)
        case "left": (0, n)
        default: (0, -n)
        }
        CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?.post(tap: .cghidEventTap)
    }

    static var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    // MARK: Keyboard

    /// One piece of text as a key press to an app's process. No modifiers, whatever the user holds down.
    static func send(_ text: [UniChar], from source: CGEventSource?, toPid pid: pid_t) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            e?.flags = []
            e?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text)
            e?.setIntegerValueField(.eventSourceUserData, value: marker)
            e?.postToPid(pid)
        }
    }

    /// Types arbitrary Unicode text into whatever has keyboard focus.
    /// With `pid`, the keystrokes go straight to that app's process, so it needn't be in front.
    static func type(_ text: String, toPid pid: pid_t? = nil) {
        if pid == nil { lastPost = Date() }
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                if let pid { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) }
            }
            chunk.removeAll(); usleep(2_000)
        }
        for scalar in text.unicodeScalars {
            if scalar == "\n" { flush(); press(combo: "Return", toPid: pid); continue }
            if scalar == "\t" { flush(); press(combo: "Tab", toPid: pid); continue }
            chunk.append(contentsOf: Array(String(scalar).utf16))
            if chunk.count >= 18 { flush() }
        }
        flush()
    }

    /// When the last `key` tool call ended, and the minimum spacing between two of them.
    nonisolated(unsafe) static var lastKey = Date.distantPast
    /// Minimum spacing between key presses: about two screen frames, so a page redraws between moves.
    /// SQUADDIVE_KEY_GAP_MS overrides it for measurements.
    static let keyGap: TimeInterval = ProcessInfo.processInfo.environment["SQUADDIVE_KEY_GAP_MS"].flatMap(Double.init).map { $0 / 1000 } ?? 0.03

    /// Presses a `+`-joined combo, e.g. "cmd+shift+4", "super+space", "Return", "alt+Tab".
    @discardableResult
    static func press(combo: String, repeatCount: Int = 1, toPid pid: pid_t? = nil) -> Bool {
        if pid == nil { lastPost = Date() }
        let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let code = keyCode(keyName) else { return false }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m.lowercased() {
            case "cmd", "command", "super", "meta", "win": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return false
            }
        }
        for _ in 0..<max(1, min(repeatCount, 100)) {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
                e?.flags = flags
                if let pid { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) }
            }
            usleep(4_000)
        }
        return true
    }

    static func modifierFlags(_ text: String?) -> CGEventFlags {
        guard let text, !text.isEmpty else { return [] }
        var f: CGEventFlags = []
        for m in text.split(separator: "+") {
            switch m.lowercased() {
            case "cmd", "command", "super", "meta": f.insert(.maskCommand)
            case "ctrl", "control": f.insert(.maskControl)
            case "alt", "option": f.insert(.maskAlternate)
            case "shift": f.insert(.maskShift)
            default: break
            }
        }
        return f
    }

    static func keyCode(_ raw: String) -> CGKeyCode? {
        let k = raw.lowercased()
        let named: [String: Int] = [
            "return": kVK_Return, "enter": kVK_Return, "kp_enter": kVK_ANSI_KeypadEnter, "tab": kVK_Tab, "space": kVK_Space,
            "escape": kVK_Escape, "esc": kVK_Escape, "backspace": kVK_Delete, "delete": kVK_Delete,
            "forwarddelete": kVK_ForwardDelete, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow,
            "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "page_up": kVK_PageUp, "pageup": kVK_PageUp,
            "page_down": kVK_PageDown, "pagedown": kVK_PageDown, "minus": kVK_ANSI_Minus, "equal": kVK_ANSI_Equal,
            "comma": kVK_ANSI_Comma, "period": kVK_ANSI_Period, "slash": kVK_ANSI_Slash, "semicolon": kVK_ANSI_Semicolon,
            "quote": kVK_ANSI_Quote, "bracketleft": kVK_ANSI_LeftBracket, "bracketright": kVK_ANSI_RightBracket,
            "backslash": kVK_ANSI_Backslash, "grave": kVK_ANSI_Grave,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
            "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        if let c = named[k] { return CGKeyCode(c) }
        let letters: [Character: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        ]
        if k.count == 1, let c = letters[k.first!] { return CGKeyCode(c) }
        return nil
    }
}
