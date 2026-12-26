import ApplicationServices
import Foundation

/// The macOS permission that lets SquadDive read and operate other apps. macOS 27 renamed its page twice and, from
/// 27.3, lets people allow only chosen apps, no longer shows a prompt for it, and answers `AXIsProcessTrusted()` with
/// yes as soon as a single app is allowed.
enum ControlPermission {
    enum Scope { case all, someApps, none }

    /// What the page is called under Privacy & Security on macOS `v`.
    static func name(_ v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        guard v.majorVersion >= 27 else { return "Accessibility" }
        return isOverride(v) ? "System & App Protection Override" : "Device Control and Data Access"
    }

    /// How to allow it, where macOS doesn't walk the user through it.
    static func steps(_ v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        guard isOverride(v) else { return nil }
        return "In System Settings, click +, choose \(Brand.appName), then Override System Protections."
    }

    static func isOverride(_ v: OperatingSystemVersion) -> Bool { v.majorVersion > 27 || (v.majorVersion == 27 && v.minorVersion >= 3) }

    static var scope: Scope {
        guard AXIsProcessTrusted() else { return .none }
        return trustedForAllApps == false ? .someApps : .all
    }

    /// Asks macOS for the permission: a prompt before 27.3, an entry in the page's + menu after.
    static func request() {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if let t = target { options[t.key] = t.all }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// nil before macOS 27.3, where the permission always covers every app.
    private static var trustedForAllApps: Bool? {
        guard let t = target else { return nil }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false, t.key: t.all] as CFDictionary)
    }

    /// The 27.3 constants, looked up while running so the app still builds with older SDKs and runs on older systems.
    private static let target: (key: String, all: String)? = {
        func constant(_ name: String) -> String? {
            guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }   // RTLD_DEFAULT
            return p.assumingMemoryBound(to: CFString?.self).pointee as String?
        }
        guard let key = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let all = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (key, all)
    }()
}
