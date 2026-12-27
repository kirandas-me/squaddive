import AppKit
import Carbon

/// A keyboard for one window. macOS gives keys to one app, and that app to one of its windows; what an agent types carries its
/// window with it, and the window is told that it is the active one, while the front and the keyboard stay with the user.
enum WindowKeys {
    private typealias ForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
    // Neither is a public function, so do without them if they are ever gone.
    private static let forPID: ForPID? = dlsym(everywhere, "GetProcessForPID").map { unsafeBitCast($0, to: ForPID.self) }
    private static let postRecord: PostRecord? = (dlsym(skyLight, "SLPSPostEventRecordTo") ?? dlsym(everywhere, "SLPSPostEventRecordTo")).map { unsafeBitCast($0, to: PostRecord.self) }
    /// Which window an event is for.
    private static let windowNumber = CGEventField(rawValue: 51)!

    /// Tells an app, and nobody else, that one of its windows became the active one, or no longer is.
    @discardableResult
    static func tell(_ pid: pid_t, window: CGWindowID, active: Bool) -> Bool {
        guard let forPID, let postRecord else { return false }
        var psn = ProcessSerialNumber()
        guard forPID(pid, &psn) == noErr else { return false }
        var record = [UInt8](repeating: 0, count: 0xF8)
        record[0x04] = 0xF8     // its length
        record[0x08] = 0x0D     // an app is told about its state
        record[0x8A] = active ? 1 : 2
        withUnsafeBytes(of: window.littleEndian) { for (i, b) in $0.enumerated() { record[0x3C + i] = b } }
        return postRecord(&psn, &record) == .success
    }

    /// Makes a window the one its app gives keys to, as a press beside everything in it would, without raising it.
    @discardableResult
    static func pick(_ pid: pid_t, window: CGWindowID) -> Bool {
        guard let forPID, let postRecord else { return false }
        var psn = ProcessSerialNumber()
        guard forPID(pid, &psn) == noErr else { return false }
        var ok = true
        for kind: UInt8 in [1, 2] {
            var record = [UInt8](repeating: 0, count: 0xF8)
            record[0x04] = 0xF8; record[0x08] = kind; record[0x3A] = 0x10
            for i in 0x20..<0x30 { record[i] = 0xFF }
            withUnsafeBytes(of: window.littleEndian) { for (i, b) in $0.enumerated() { record[0x3C + i] = b } }
            ok = postRecord(&psn, &record) == .success && ok
        }
        return ok
    }

    private typealias PostToPID = @convention(c) (pid_t, CGEvent) -> Void
    private static let slPost: PostToPID? = dlsym(skyLight, "SLEventPostToPid").map { unsafeBitCast($0, to: PostToPID.self) }
    static func post(_ e: CGEvent, _ pid: pid_t) { if let slPost { slPost(pid, e) } else { e.postToPid(pid) } }

    static func address(_ e: CGEvent?, to window: CGWindowID) { e?.setIntegerValueField(windowNumber, value: Int64(window)) }

    // MARK: Awake windows

    /// The window of each app that was told it is the active one, and until when it stays so without being used.
    @MainActor private static var awake: [pid_t: (window: CGWindowID, until: Date)] = [:]
    @MainActor private static var resting: Task<Void, Never>?

    /// Makes an app that is behind take keys and presses in one of its windows, while the front stays the user's.
    /// False when it's in front anyway, or doesn't take part.
    @MainActor @discardableResult
    static func wake(_ app: NSRunningApplication, _ window: CGWindowID) async -> Bool {
        let pid = app.processIdentifier
        guard !app.isActive, !Front.isMe(app) else { awake[pid] = nil; return false }
        let was = awake[pid]?.window
        if was != window {
            if let was { tell(pid, window: was, active: false) }
            guard tell(pid, window: window, active: true), pick(pid, window: window) else { return false }
            for _ in 0..<8 where AppWindows.focused(pid: pid) != window { try? await Task.sleep(nanoseconds: 15_000_000) }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        awake[pid] = (window, Date().addingTimeInterval(12))
        if resting == nil { resting = Task { @MainActor in await rest() } }
        return true
    }

    @MainActor static func isAwake(_ pid: pid_t, _ window: CGWindowID?) -> Bool { window != nil && awake[pid]?.window == window }

    /// Windows nobody works in any more go back to looking like any other behind the user's.
    @MainActor private static func rest() async {
        while !awake.isEmpty {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            for (pid, a) in awake where a.until < Date() { sleep(pid, a.window) }
        }
        resting = nil
    }

    @MainActor static func restAll() { for (pid, a) in awake { sleep(pid, a.window) } }

    @MainActor private static func sleep(_ pid: pid_t, _ window: CGWindowID) {
        awake[pid] = nil
        if NSRunningApplication(processIdentifier: pid)?.isActive == false { tell(pid, window: window, active: false) }
    }

    // MARK: Each window's own field

    /// Where an agent writes in a window. An app has one keyboard for all its windows; a field takes text whichever of them
    /// has it, so agents (and the user) can write in several windows of one app at the same moment.
    nonisolated(unsafe) private static var fields: [CGWindowID: AXUIElement] = [:]
    private static let lock = NSLock()

    static func writes(in window: CGWindowID?, _ field: AXUIElement?) {
        guard let window else { return }
        lock.withLock {
            if fields.count > 200 { fields = [:] }
            fields[window] = field
        }
    }

    /// With one text area in a window there is no doubt where its text goes.
    @MainActor static func learn(_ window: CGWindowID, pid: pid_t) async {
        guard known(in: window) == nil, let w = AppWindows.element(window, pid: pid) else { return }
        let el = OwnHands.Carry(it: w)
        await OwnHands.aside { search(el.it, window) }
    }

    private static func search(_ w: AXUIElement, _ window: CGWindowID) {
        AXUIElementSetMessagingTimeout(w, 0.3)
        var areas: [AXUIElement] = [], seen = 0
        func look(_ e: AXUIElement, _ depth: Int) {
            seen += 1
            guard seen < 120, areas.count < 2 else { return }
            let role: String = AX.attr(e, kAXRoleAttribute) ?? ""
            if role == kAXTextAreaRole { areas.append(e); return }
            // Fields and pages of other kinds: then it isn't for sure.
            if ["AXTextField", "AXSearchField", "AXComboBox", "AXWebArea", "AXSheet", "AXLayoutArea"].contains(role) { areas = []; seen = 1000; return }
            if depth < 6 { for k in (AX.attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] where role != "AXToolbar" { look(k, depth + 1) } }
        }
        look(w, 0)
        if seen < 120, areas.count == 1 { writes(in: window, areas[0]) }
    }

    static func known(in window: CGWindowID?) -> AXUIElement? { window.flatMap { w in lock.withLock { fields[w] } } }

    /// Keys that leave a field, or may: what comes after them goes wherever they led.
    static func leaves(_ combo: String) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        return ["tab", "escape", "esc"].contains(parts.last ?? "") || parts.dropLast().contains { !["shift", "alt", "option", "opt", "fn"].contains($0) }
    }

    @MainActor static func field(in window: CGWindowID) -> AXUIElement? {
        guard let el = known(in: window), let role: String = AX.attr(el, kAXRoleAttribute), ["AXTextField", "AXTextArea", "AXSearchField"].contains(role),
              !OffLimits.isPassword(el), AppWindows.id(of: el) == window else { return nil }
        var can = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &can) == .success && can.boolValue ? el : nil
    }
}
