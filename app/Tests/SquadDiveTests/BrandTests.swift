import Foundation
import Testing
@testable import SquadDive

@Suite struct BrandTests {
    @Test(arguments: ["Hey SquadDive, open Notes", "Hey Squad Dive, open Notes", "Squad Dive, open Notes", "SquadDive, open Notes"])
    func hearsTheSameCommand(_ text: String) throws {
        let hit = try #require(WakeWord.findWake(in: text, names: ["squaddive"]))
        #expect(hit.key == "squaddive")
        #expect(text[hit.end...].trimmingCharacters(in: .whitespaces) == "open Notes")
    }

    @Test @MainActor func liveCommands() {
        #expect(WakeWord.findWake(in: "Ask the squad about the dive", names: ["squaddive"]) == nil)
        #expect(LiveMode.isSignOff("Bye Squad Dive."))
        #expect(LiveMode.isSignOff("Goodbye SquadDive"))
        #expect(LiveInstant.steps(for: "Squad Dive, next tab")?.first?["key"] as? String == "ctrl+tab")
    }

    @Test func workspaceFolder() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        #expect(Brand.workspace(in: home).path == "/Users/someone/.squaddive")
    }
}
