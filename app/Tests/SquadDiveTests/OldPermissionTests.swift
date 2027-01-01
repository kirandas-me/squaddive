import Foundation
import Testing
@testable import SquadDive

/// Nothing here touches the Mac's own permissions.
@MainActor @Suite struct OldPermissionTests {
    private let defaults = UserDefaults(suiteName: "squaddive.test.\(UUID().uuidString)")!

    private func clears(_ id: String, _ signature: String?, works: Bool = true) -> [String] {
        var out: [String] = []
        OldPermission.clear(id, signature: signature, app: "com.example.app", defaults: defaults) { out += ["\($0) \($1)"]; return works }
        return out
    }

    @Test func anUpdateClearsWhatTheOldVersionHad() {
        #expect(clears("ax", "build 1") == ["Accessibility com.example.app"])
        #expect(clears("screen", "build 1") == ["ScreenCapture com.example.app"])
        #expect(clears("fda", "build 1") == ["SystemPolicyAllFiles com.example.app"])
        #expect(clears("ax", "build 2") == ["Accessibility com.example.app"])
    }

    /// The user may have just allowed it, and macOS only says so after a restart.
    @Test func askingTwiceKeepsWhatWasAllowed() {
        #expect(clears("screen", "build 1").count == 1)
        #expect(clears("screen", "build 1").isEmpty)
        // Agents and the Access page use different names for the same permission.
        #expect(clears("full_disk", "build 1").count == 1 && clears("fda", "build 1").isEmpty)
    }

    @Test func whatThisVersionHadIsNeverCleared() {
        OldPermission.granted("ax", signature: "build 1", defaults: defaults)
        #expect(clears("accessibility", "build 1").isEmpty)
    }

    @Test func aFailedTryIsTriedAgain() {
        #expect(clears("ax", "build 1", works: false).count == 1)
        #expect(clears("ax", "build 1").count == 1)
    }

    @Test func leavesEverythingElseAlone() {
        #expect(clears("mic", "build 1").isEmpty && clears("contacts", "build 1").isEmpty)
        #expect(clears("ax", nil).isEmpty)
    }

    @Test func knowsItsOwnSignature() { #expect(OldPermission.requirement?.isEmpty == false) }
}
