import Foundation
import Testing
@testable import SquadDive

@Suite struct SetupTests {
    @Test func tellsTheProvidersKeysApart() {
        #expect(KeyCheck.provider(of: "sk-ant-api03-abc") == .anthropic)
        #expect(KeyCheck.provider(of: "  sk-proj-abc\n") == .openai)
        #expect(KeyCheck.provider(of: "hello") == nil)
    }

    @Test func textThatCannotBeAKeyIsNeverSent() async {
        #expect(await KeyCheck.run("sk-ant-abc def", for: .anthropic) == .rejected)
        #expect(await KeyCheck.run("sk-ключ", for: .openai) == .rejected)
        #expect(await KeyCheck.run("", for: .openai) == .rejected)
    }

    @Test func namesTheControlPermissionAsSystemSettingsDoes() {
        func v(_ major: Int, _ minor: Int) -> OperatingSystemVersion { .init(majorVersion: major, minorVersion: minor, patchVersion: 0) }
        #expect(ControlPermission.name(v(14, 0)) == "Accessibility")
        #expect(ControlPermission.name(v(26, 5)) == "Accessibility")
        #expect(ControlPermission.name(v(27, 2)) == "Device Control and Data Access")
        #expect(ControlPermission.name(v(27, 3)) == "System & App Protection Override")
        #expect(ControlPermission.name(v(28, 0)) == "System & App Protection Override")
        #expect(ControlPermission.steps(v(27, 2)) == nil)
        #expect(ControlPermission.steps(v(27, 3))?.contains("Override System Protections") == true)
    }
}
