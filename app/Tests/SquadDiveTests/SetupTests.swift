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
}
