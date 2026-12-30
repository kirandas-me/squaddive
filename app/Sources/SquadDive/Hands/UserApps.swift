import AppKit
import Carbon
import OSAKit

/// The user's apps, never SquadDive's hidden browser. That browser is a second copy of the user's Chrome with the same name
/// and bundle id, so looking Chrome up by either can land on it, and AppleScript always does.
@MainActor
enum UserApps {
    static var running: [NSRunningApplication] { NSWorkspace.shared.runningApplications.filter { !isAgentBrowser($0) && !isSetAside($0) } }

    static func running(bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !isAgentBrowser($0) && !isSetAside($0) }
    }

    /// A film opens a copy of an app for itself, by bundle identifier. While it is here, the user's own copy is left alone.
    static var filmCopies: [String: pid_t] = [:]
    private static func isSetAside(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier.flatMap { filmCopies[$0] }.map { $0 != app.processIdentifier } ?? false
    }

    /// Opening an app whose only running copy is the hidden browser has to start the user's own.
    static func opening(_ url: URL, activates: Bool) -> NSWorkspace.OpenConfiguration {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activates
        if let id = Bundle(url: url)?.bundleIdentifier, AgentBrowser.bundleIDs.contains(id), running(bundleID: id) == nil,
           !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { cfg.createsNewApplicationInstance = true }
        return cfg
    }

    private static var known: [String: Bool] = [:]

    static func isAgentBrowser(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier, AgentBrowser.bundleIDs.contains(id) else { return false }
        let key = "\(app.processIdentifier)-\(app.launchDate?.timeIntervalSince1970 ?? 0)"
        if let k = known[key] { return k }
        let own = isAgentBrowser(arguments: arguments(of: app.processIdentifier))
        known[key] = own
        return own
    }

    /// It outlives SquadDive, so it's recognised by how it was started, not by remembering its process.
    nonisolated static func isAgentBrowser(arguments: [String]) -> Bool {
        arguments.contains { $0.hasPrefix("--remote-debugging-port=") }
            && arguments.contains { $0.hasPrefix("--user-data-dir=") && $0.hasSuffix("/browser-profile") }
    }

    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        return buf[4..<size].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Sends scripts meant for the user's browser to the user's browser, whatever the script calls it, and keeps every script
/// away from private apps, however it found them.
@MainActor
enum ScriptRouting {
    nonisolated(unsafe) private static var original: OSASendUPP?
    nonisolated(unsafe) private static var originalRef: UnsafeMutableRawPointer?
    /// Why the script that just ran was kept from an app.
    static var refused: String?

    /// AppleScript whose events to the hidden browser are redirected.
    static let appleScript: OSALanguageInstance? = {
        guard let lang = OSALanguage(forName: "AppleScript") else { return nil }
        let inst = OSALanguageInstance(language: lang), c = inst.componentInstance
        guard OSAGetSendProc(c, &original, &originalRef) == noErr, original != nil else { return inst }
        var here = 0
        _ = withUnsafeMutablePointer(to: &here) { OSASetSendProc(c, send, UnsafeMutableRawPointer($0)) }
        return inst
    }()

    private static let send: OSASendUPP = { event, reply, mode, priority, timeout, idle, filter, _ in
        guard let original = ScriptRouting.original else { return OSErr(errAEEventNotHandled) }
        func pass(_ e: UnsafePointer<AppleEvent>) -> OSErr { original(e, reply, mode, priority, timeout, idle, filter, ScriptRouting.originalRef) }
        guard let event else { return OSErr(errAEEventNotHandled) }
        let keys = MainActor.assumeIsolated { () -> Bool in
            guard ScriptRouting.asksForKeys(event) else { return false }
            ScriptRouting.refused = Sandbox.keysError
            return true
        }
        if keys { return OSErr(errAEEventNotPermitted) }
        let target = MainActor.assumeIsolated { ScriptRouting.redirect(event) }
        switch target {
        case nil: return pass(event)
        case 0?: return OSErr(procNotFound)
        case var pid?:
            var copy = AppleEvent()
            guard AEDuplicateDesc(event, &copy) == noErr else { return pass(event) }
            defer { AEDisposeDesc(&copy) }
            AEPutAttributePtr(&copy, AEKeyword(keyAddressAttr), typeKernelProcessID, &pid, MemoryLayout<pid_t>.size)
            return pass(&copy)
        }
    }

    /// Whether a script asks another app for the user's SSH keys. The app isn't in the script's sandbox, so it would get them.
    private static func asksForKeys(_ event: UnsafePointer<AppleEvent>) -> Bool {
        var copy = AppleEvent()
        guard AEDuplicateDesc(event, &copy) == noErr else { return false }
        return holdsKeys(NSAppleEventDescriptor(aeDescNoCopy: &copy))
    }

    /// Looks through everything an event carries: file references, text that is a path, and names of folders as Finder
    /// has them (`file "key" of folder ".ssh" of home`).
    static func holdsKeys(_ d: NSAppleEventDescriptor, depth: Int = 0) -> Bool {
        guard depth < 24 else { return true }
        if let url = d.fileURLValue, Sandbox.holdsKeys(url.path) { return true }
        if d.numberOfItems == 0 || d.descriptorType == typeUnicodeText { return d.stringValue.map { $0.lowercased() == ".ssh" || $0.contains { "/:".contains($0) } && Sandbox.holdsKeys($0) } ?? false }
        let parts = d.coerce(toDescriptorType: typeAERecord) ?? d
        return parts.numberOfItems > 0 && (1...parts.numberOfItems).contains { parts.atIndex($0).map { holdsKeys($0, depth: depth + 1) } ?? false }
    }

    /// nil: leave the event alone. 0: don't send it (a private app, or the user's own copy isn't running). Otherwise the process to send it to.
    private static func redirect(_ event: UnsafePointer<AppleEvent>) -> pid_t? {
        var pid: pid_t = 0, type: DescType = 0, size = 0
        guard AEGetAttributePtr(event, AEKeyword(keyAddressAttr), typeKernelProcessID, &type, &pid, MemoryLayout<pid_t>.size, &size) == noErr,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        if let why = PrivateApps.refusal(app) { refused = why; return 0 }
        guard UserApps.isAgentBrowser(app), let id = app.bundleIdentifier else { return nil }
        return UserApps.running(bundleID: id)?.processIdentifier ?? 0
    }
}
