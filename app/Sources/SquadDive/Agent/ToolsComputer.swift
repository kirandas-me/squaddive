import AppKit

extension Tools {
    // MARK: Computer toolset (vision fallback + raw keyboard)

    @MainActor
    static func runComputer(_ name: String, _ input: [String: Any]) async -> Outcome {
        func pt(_ key: String = "coordinate") -> CGPoint? {
            guard let c = input[key] as? [Double], c.count == 2 else {
                if let ci = input[key] as? [Int], ci.count == 2 { return Screen.toScreenPoint([Double(ci[0]), Double(ci[1])]) }
                return nil
            }
            return Screen.toScreenPoint(c)
        }
        func stolen(_ why: String) -> Outcome {
            Outcome(content: "Error: \(why). Take a new screenshot first.", isError: true, summary: "Another window took the keyboard")
        }
        let flags = Input.modifierFlags(input["text"] as? String)
        // The first action after a look has to find things where they were; what changes after that may be its own doing.
        let aims = ["left_click", "right_click", "middle_click", "double_click", "triple_click", "scroll", "left_click_drag"].contains(name)
        let types = ["type", "key", "press_keys"].contains(name)
        if aims || types {
            let p = aims ? (pt(name == "left_click_drag" ? "start_coordinate" : "coordinate") ?? Input.cursor) : nil
            if let why = SeenScreen.changed(at: p) {
                SeenScreen.acted()
                return Outcome(content: "Error: \(why). Take a new screenshot first.", isError: true, summary: "Screen changed, looking again")
            }
            SeenScreen.acted()
        }
        let presses = aims && name != "scroll" || name == "left_mouse_down"
        if presses || name == "scroll", let why = OffLimits.pointError(at: pt(name == "left_click_drag" ? "start_coordinate" : "coordinate") ?? Input.cursor) {
            return Outcome(content: "Error: \(why).", isError: true, summary: why == OffLimits.promptError ? "Left a macOS prompt to you" : "Left a private window alone")
        }
        if types, let why = OffLimits.keyboardError(text: name == "type" || (input["keys"] as? [String])?.contains { $0.count == 1 } == true) {
            return Outcome(content: "Error: \(why).", isError: true, summary: why == OffLimits.promptError ? "Left a macOS prompt to you" : why == OffLimits.passwordError ? "Left a password field to you" : "Left a private app alone")
        }
        if aims || ["mouse_move", "left_mouse_down", "left_mouse_up"].contains(name) { await OwnWindows.clear() }
        switch name {
        case "screenshot", "zoom":
            do {
                var region: CGRect? = nil
                if name == "zoom", let r = input["region"] as? [Double], r.count == 4 {
                    let a = Screen.toScreenPoint([r[0], r[1]]), b = Screen.toScreenPoint([r[2], r[3]])
                    region = CGRect(x: a.x - Screen.lastOrigin.x, y: a.y - Screen.lastOrigin.y, width: b.x - a.x, height: b.y - a.y)
                }
                var shot: Screen.Shot, changed: Bool?
                if name == "screenshot" {
                    let look: StillGuard.Look
                    (shot, look) = try await Screen.captureWithLook()
                    changed = Act.noteChange(0, look)
                } else { shot = try await Screen.capture(region: region) }
                if name == "screenshot" { Screen.lastScale = shot.scale; Screen.lastOrigin = shot.origin; SeenScreen.looked() }
                return Outcome(content: [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpegBase64]]],
                               summary: "\(name == "zoom" ? "Zoom" : "Look") · \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) · \(shot.ms) ms", changed: changed)
            } catch {
                return Outcome(content: "Error: screenshot failed — \(error.localizedDescription). Screen Recording permission may be missing.", isError: true, summary: "Screenshot failed")
            }
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let p = pt() ?? Input.cursor
            let button: CGMouseButton = name == "right_click" ? .right : name == "middle_click" ? .center : .left
            let count = name == "double_click" ? 2 : name == "triple_click" ? 3 : 1
            KeyboardGuard.clicked(at: p)
            Input.click(at: p, button: button, count: count, flags: flags, label: input["_label"] as? String ?? "")
            return Outcome(content: "OK", summary: "\(name.replacingOccurrences(of: "_", with: " ")) \((input["_label"] as? String).map { "“\($0.prefix(30))”" } ?? "")")
        case "left_click_drag":
            guard let a = pt("start_coordinate"), let b = pt() else { return Outcome(content: "Error: need start_coordinate and coordinate", isError: true, summary: "Drag failed") }
            KeyboardGuard.clicked(at: a)
            Input.drag(from: a, to: b, flags: flags)
            return Outcome(content: "OK", summary: "Drag")
        case "mouse_move":
            if let p = pt() { Input.move(to: p); AgentCursor.show(.point, at: p) }
            return Outcome(content: "OK", summary: "Move pointer")
        case "left_mouse_down", "left_mouse_up":
            if name == "left_mouse_down" { KeyboardGuard.clicked(at: Input.cursor) }
            Input.mouseButton(down: name == "left_mouse_down", at: Input.cursor)
            return Outcome(content: "OK", summary: name.replacingOccurrences(of: "_", with: " "))
        case "cursor_position":
            let c = Input.cursor
            let x = Int((c.x - Screen.lastOrigin.x) * Screen.lastScale), y = Int((c.y - Screen.lastOrigin.y) * Screen.lastScale)
            return Outcome(content: "X=\(x), Y=\(y)", summary: "Cursor position")
        case "scroll":
            Input.scroll(at: pt(), direction: input["scroll_direction"] as? String ?? "down", amount: input["scroll_amount"] as? Int ?? 3)
            return Outcome(content: "OK", summary: "Scroll \(input["scroll_direction"] as? String ?? "")")
        case "type":
            let text = input["text"] as? String ?? ""
            AgentCursor.show(.type)
            if let e = await KeyboardGuard.type(text) { return stolen(e) }
            return Outcome(content: "OK", summary: "Type “\(text.prefix(40))\(text.count > 40 ? "…" : "")”")
        case "key":
            let combo = input["text"] as? String ?? ""
            AgentCursor.show(.key(combo))
            // Back-to-back key calls get a short gap: apps that animate after each keystroke drop ones that arrive mid-animation.
            let since = Date().timeIntervalSince(Input.lastKey)
            if since < Input.keyGap { try? await Task.sleep(nanoseconds: UInt64((Input.keyGap - since) * 1_000_000_000)) }
            defer { Input.lastKey = Date() }
            let times = max(1, min(input["repeat"] as? Int ?? 1, 100))
            var ok = true
            for i in 0..<times where ok && !Task.isCancelled {
                if let e = await KeyboardGuard.check() { return stolen("\(e), so \(i == 0 ? "nothing was pressed" : "it stopped after \(i) of \(times) presses")") }
                ok = await AgentClipboard.press(combo).ok
                KeyboardGuard.pressed(combo)
            }
            return Outcome(content: ok ? "OK" : "Error: unknown key '\(combo)'", isError: !ok, summary: "Key \(combo)")
        case "press_keys":
            let keys = (input["keys"] as? [Any] ?? []).compactMap { $0 as? String }.prefix(200)
            guard !keys.isEmpty else { return Outcome(content: "Error: keys is empty", isError: true, summary: "Keys") }
            AgentCursor.show(.key(keys.count == 1 ? keys[keys.startIndex] : "keys"))
            let gap = Input.keyGap
            var done = 0
            for k in keys {
                let since = Date().timeIntervalSince(Input.lastKey)
                if since < gap { try? await Task.sleep(nanoseconds: UInt64((gap - since) * 1_000_000_000)) }
                if Task.isCancelled { break }
                if let e = await KeyboardGuard.check() { return stolen("\(e), so \(done == 0 ? "nothing was pressed" : "it stopped after \(done) of \(keys.count) keys")") }
                if k.count == 1, Input.keyCode(k) == nil { Input.type(k) }
                else if !(await AgentClipboard.press(k).ok) {
                    return Outcome(content: "Error: unknown key '\(k)' after \(done) presses", isError: true, summary: "Keys · stopped at \(k)")
                }
                KeyboardGuard.pressed(k)
                Input.lastKey = Date(); done += 1
            }
            let shown = keys.prefix(6).joined(separator: " ") + (keys.count > 6 ? " …" : "")
            return Outcome(content: "OK, pressed \(done)", summary: "Keys \(shown) (\(done))")
        case "wait":
            let s = min(input["duration"] as? Double ?? Double(input["duration"] as? Int ?? 1), 30)
            try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
            return Outcome(content: "OK", summary: "Wait \(s)s")
        default:
            return Outcome(content: "Error: \(name) is not supported", isError: true, summary: name)
        }
    }
}
