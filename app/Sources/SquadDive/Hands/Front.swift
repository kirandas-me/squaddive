import AppKit

/// The front of the screen is the user's. Agents work behind it; the few things macOS only does for the app in front
/// borrow it for a moment, one agent at a time, in a pause of the user's or between two of their keys, and give it back to
/// the app they are in. Keys pressed in that moment are kept and go where they were meant to.
@MainActor
enum Front {
    /// When the user last asked for what is running now. Nobody waits for work that wasn't asked for just now.
    @TaskLocal static var asked: Date?
    /// A function of its own for the same reason as `Hand.with`.
    @inline(never) static func since<T>(_ asked: Date?, _ body: () -> T) -> T { $asked.withValue(asked) { body() } }

    /// The user went on working after asking, so what opens stays behind what they are in. While they only wait for it,
    /// it comes to the front.
    static var isTheirs: Bool { asked.map { Takeover.shared.lastWork > $0.addingTimeInterval(1.5) } ?? false }

    static func isMe(_ app: NSRunningApplication) -> Bool { app.processIdentifier == ProcessInfo.processInfo.processIdentifier }

    /// Somebody's turn, which begins with waiting for the user; and whether another app than theirs is in front now.
    private static var taken = false
    private(set) static var isLent = false
    /// How often an agent needed it so far.
    private(set) static var times = 0
    private(set) static var last = ""
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// Runs `body` with the app in front. Returns false, without running it, when macOS wouldn't bring the app forward.
    @discardableResult
    static func borrow(_ app: NSRunningApplication, by: String = #function, _ body: () async -> Void) async -> Bool {
        if taken { await withCheckedContinuation { waiting.append($0) } } else { taken = true }
        defer { if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() } }
        await Takeover.shared.opening()
        // A stopped task doesn't sleep, and must still let the others go on.
        while isLent { await whole { try? await Task.sleep(nanoseconds: 10_000_000) } }
        let user = NSWorkspace.shared.frontmostApplication
        guard !app.isActive else { await body(); return true }
        isLent = true; times += 1; last = "\(app.localizedName ?? "?") in \(by)"
        let held = user.flatMap { focus(of: $0) }, last = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        KeyHold.shared.begin()
        defer { KeyHold.shared.end(); isLent = false }
        let t0 = Date(); func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        // The key pressed last has to be written before the app loses the keyboard, or it goes nowhere.
        _ = await wait(20) { !KeyHold.shared.isPassingOn }
        if last < 0.07 { try? await Task.sleep(nanoseconds: UInt64((0.08 - last) * 1e9)) }
        let came = await bring(app), there = ms()
        var ran = there
        actLog.info("front: \(app.localizedName ?? "", privacy: .public) \(came ? "forward" : "stayed back", privacy: .public)")
        if came {
            await body()
            // Long enough for the app to take the press while it's in front.
            try? await Task.sleep(nanoseconds: 60_000_000)
            ran = ms()
        }
        // Unless the user went somewhere else meanwhile.
        if let user, user.processIdentifier != app.processIdentifier, !user.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier || !came { await bring(user); await settled(in: user, held) }
        actLog.info("front: lent for \(ms()) ms, there after \(there), done after \(ran)")
        return came
    }

    /// macOS may turn down a request from an app that isn't in front itself; accessibility is allowed to insist.
    @discardableResult
    static func bring(_ app: NSRunningApplication) async -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { NSApp.activate(ignoringOtherApps: true) } else { app.activate() }
        // Every moment here is one the user's keys wait.
        if await wait(4, { app.isActive }) { return true }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return await wait(38, { app.isActive })
    }

    /// An app counts as active a little before the keyboard is really with it.
    /// The app answers for itself, so by then it has also noticed that it is back; `held` is where the user was typing.
    private static func settled(in app: NSRunningApplication, _ held: AXUIElement?) async {
        _ = await wait(16) { focus(of: app).map { f in held.map { CFEqual(f, $0) } ?? true } ?? false }
        try? await Task.sleep(nanoseconds: 16_000_000)
    }

    private static func focus(of app: NSRunningApplication) -> AXUIElement? {
        guard !isMe(app) else { return nil }
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.05)
        return AX.attr(e, kAXFocusedUIElementAttribute)
    }

    private static func wait(_ tries: Int, _ done: () -> Bool) async -> Bool {
        for _ in 0..<tries where !done() { try? await Task.sleep(nanoseconds: 8_000_000) }
        return done()
    }

    // MARK: Apps that come forward by themselves

    private struct Watch { var id = UUID(); var brings: (NSRunningApplication) -> Bool; var user: NSRunningApplication?; var until = Date.distantFuture }
    private static var watches: [Watch] = []
    private static var observer: Any?

    /// Opening something, or a script, can bring an app forward whatever it was asked. While the user is working, theirs is
    /// put back at once. `brings` says whether an app is one this may have brought: any other is the user's own doing.
    static func keep(for tail: TimeInterval = 1.5, _ brings: @escaping (NSRunningApplication) -> Bool, while body: () async -> Void) async {
        guard isTheirs else { await body(); return }
        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { if let app { Front.cameForward(app) } }
            }
        }
        let w = Watch(brings: brings, user: NSWorkspace.shared.frontmostApplication)
        watches.append(w)
        await body()
        if let i = watches.firstIndex(where: { $0.id == w.id }) { watches[i].until = Date().addingTimeInterval(tail) }
    }

    private static func cameForward(_ app: NSRunningApplication) {
        watches.removeAll { $0.until < Date() }
        guard !isLent, !watches.isEmpty else { return }
        let byUser = Takeover.shared.lastSwitch.timeIntervalSinceNow > -0.6
        guard !byUser, let w = watches.first(where: { $0.brings(app) && $0.user?.processIdentifier != app.processIdentifier }), let user = w.user, !user.isTerminated else {
            for i in watches.indices { watches[i].user = app }
            return
        }
        actLog.info("front: \(app.localizedName ?? "", privacy: .public) came forward by itself, back to the user's app")
        isLent = true
        KeyHold.shared.begin()
        Task { @MainActor in
            await bring(user); await settled(in: user, nil)
            KeyHold.shared.end(); isLent = false
        }
    }

    /// The apps a script or a shell command may bring forward: the ones it names, and any for a plain `open`.
    static func named(in script: String, shell: Bool) -> (NSRunningApplication) -> Bool {
        let text = script.lowercased()
        let opens = shell ? text.range(of: #"(^|[\s;&|(])open\s"#, options: .regularExpression) != nil : text.contains("open location") || text.contains("open file") || text.contains("posix file")
        return { app in
            if opens { return true }
            return [app.localizedName, app.bundleIdentifier, app.bundleURL?.deletingPathExtension().lastPathComponent].contains { $0.map { !$0.isEmpty && text.contains($0.lowercased()) } ?? false }
        }
    }
}

/// Holds the user's keys back while another app is in front for a moment, and passes them on, in order, once theirs is back.
/// Nothing is kept past that, and never for longer than a second and a half.
final class KeyHold: @unchecked Sendable {
    static let shared = KeyHold()
    /// Keys passed on carry this, so they aren't held again.
    private static let passedOn: Int64 = 0x4652_4B45
    private static let longest: TimeInterval = 1.5

    private let lock = NSLock()
    private var depth = 0
    private var since = Date.distantPast
    /// When the first of the keys that are kept now was pressed.
    private var first = Date.distantPast
    private var kept: [CGEvent] = []
    /// Keys passed on that haven't come by yet: nothing may overtake them.
    private var underway = 0, sent = Date.distantPast
    var isPassingOn: Bool { lock.withLock { behind } }
    /// One that never comes by must not hold up the rest for good.
    private var behind: Bool { underway > 0 && Date().timeIntervalSince(sent) < 0.3 }
    private var tap: CFMachPort?
    /// How many keys have been held and passed on, for the checks.
    private(set) var count = 0
    /// The longest a key had to wait, for the checks.
    private(set) var worst: TimeInterval = 0

    /// Whether keys can be held at all.
    @MainActor var works: Bool { if tap == nil, AXIsProcessTrusted() { start() }; return tap != nil }

    @MainActor func begin() {
        guard AXIsProcessTrusted() else { return }
        if tap == nil { start() }
        lock.withLock { depth += 1; if depth == 1 { since = Date() } }
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    @MainActor func end() {
        let (last, some) = lock.withLock { if !kept.isEmpty { worst = max(worst, Date().timeIntervalSince(first)) }; return (depth <= 1, !kept.isEmpty) }
        // They typed on: whoever wants the front next waits for them, though the keys haven't been seen going by yet.
        if some { Takeover.shared.typed() }
        guard last else { lock.withLock { depth -= 1 }; return }
        // What is pressed meanwhile lines up behind the rest.
        flush(closing: true)
        // The keys passed on still go through the tap.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let tap = self.tap, self.lock.withLock({ self.depth == 0 }) else { return }
            // Whatever still waits for one that never came by.
            self.flush()
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    private func flush(closing: Bool = false) {
        while true {
            let next: CGEvent? = lock.withLock {
                if kept.isEmpty { if closing { depth = 0 }; return nil }
                underway = behind ? underway + 1 : 1; sent = Date()
                return kept.removeFirst()
            }
            guard let next else { return }
            next.setIntegerValueField(.eventSourceUserData, value: Self.passedOn)
            next.post(tap: .cgSessionEventTap)
        }
    }

    /// The tap has a thread of its own: keys must never wait for the app's drawing.
    private func start() {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1.rawValue) }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, me in
            Unmanaged<KeyHold>.fromOpaque(me!).takeUnretainedValue().take(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        CGEvent.tapEnable(tap: t, enable: false)
        tap = t
        let source = CFMachPortCreateRunLoopSource(nil, t, 0)
        let thread = Thread { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes); CFRunLoopRun() }
        thread.name = "keys held"; thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// One of them came by. What was pressed behind the last one follows.
    private func passed() {
        if lock.withLock({ underway = max(0, underway - 1); return underway == 0 && depth == 0 && !kept.isEmpty }) { flush() }
    }

    /// Whether the event is held back.
    private func take(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap, lock.withLock({ depth > 0 }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let from = e.getIntegerValueField(.eventSourceUserData)
        if from == Self.passedOn { passed(); return false }
        guard from != Input.marker else { return false }
        let late: Bool? = lock.withLock {
            guard depth > 0 || behind, let copy = e.copy() else { return nil }
            if kept.isEmpty { first = Date() }
            kept.append(copy); count += 1
            return depth > 0 && Date().timeIntervalSince(since) > Self.longest
        }
        guard let late else { return false }
        if late { flush() }
        return true
    }
}
