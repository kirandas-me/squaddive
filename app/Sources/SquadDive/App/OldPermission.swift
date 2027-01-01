import Foundation
import Security

/// macOS ties a permission to the app's signature, and without a Developer ID every version has another one. After an update
/// System Settings still shows the switch on, for the version that is gone, and turning it off and on doesn't help: the entry has to
/// go before macOS takes the new version. This removes it, for SquadDive only, when the user asks for the permission.
@MainActor
enum OldPermission {
    /// What `tccutil` calls the permissions that are tied to the signature, by the names used in the app.
    static let services = ["ax": "Accessibility", "accessibility": "Accessibility", "screen": "ScreenCapture",
                           "fda": "SystemPolicyAllFiles", "full_disk": "SystemPolicyAllFiles"]

    /// Once for each signature. What the user allows after that is this version's own, and macOS can take a restart to report it.
    @discardableResult
    static func clear(_ id: String, signature: String? = requirement, app: String? = Bundle.main.bundleIdentifier, defaults: UserDefaults = .standard,
                      reset: (_ service: String, _ app: String) -> Bool = reset) -> Bool {
        guard let service = services[id], let signature, let app else { return false }
        let key = "permission.signature.\(service)"
        guard defaults.string(forKey: key) != signature, reset(service, app) else { return false }
        defaults.set(signature, forKey: key)
        return true
    }

    /// Notes that this version has the permission, so it's never taken away again.
    static func granted(_ id: String, signature: String? = requirement, defaults: UserDefaults = .standard) {
        guard let service = services[id], let signature else { return }
        let key = "permission.signature.\(service)"
        if defaults.string(forKey: key) != signature { defaults.set(signature, forKey: key) }
    }

    /// What macOS checks the running app against: its exact build when it's signed ad hoc, its signer otherwise.
    static let requirement: String? = {
        var me: SecCode?, still: SecStaticCode?, r: SecRequirement?, text: CFString?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopyDesignatedRequirement(still, [], &r) == errSecSuccess, let r,
              SecRequirementCopyString(r, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }()

    nonisolated static func reset(_ service: String, _ app: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil"); p.arguments = ["reset", service, app]
        p.standardError = FileHandle.nullDevice
        guard p.output(limit: 3) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
