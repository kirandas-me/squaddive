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

    @Test func workspaceSelection() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let previous = home.appendingPathComponent(".friday", isDirectory: true)
        let current = home.appendingPathComponent(".squaddive", isDirectory: true)
        #expect(Brand.workspace(in: home) == current)
        try fm.createDirectory(at: previous, withIntermediateDirectories: true)
        #expect(Brand.workspace(in: home) == previous)
        try fm.createDirectory(at: current, withIntermediateDirectories: true)
        #expect(Brand.workspace(in: home) == current)
        #expect(fm.fileExists(atPath: previous.path))
    }

    @Test func preservesAgentIDsAndPersonalEdits() {
        var chief = AgentProfile(id: "friday", name: "Friday", color: "#123456", icon: "person",
                                 role: "Custom", isChief: true, soul: "# Friday \u{2014} Chief of Staff\nKeep my notes.")
        var custom = chief
        custom.name = "Desk"
        let original = custom
        custom.adoptCurrentBrand()
        #expect(custom == original)
        chief.adoptCurrentBrand()
        #expect(chief.id == "friday")
        #expect(chief.name == "SquadDive")
        #expect(chief.soul == "# SquadDive, Chief of Staff\nKeep my notes.")
        #expect(chief.color == "#123456")
    }
}
