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

    /// Friday is a day too, and the microphone is always on.
    @Test func fridayNeedsToBeCalled() {
        func hit(_ s: String) -> String? { WakeWord.findWake(in: s, names: ["squaddive", "friday", "mary", "maryann"]).map { "\($0.key)|" + s[$0.end...].trimmingCharacters(in: CharacterSet(charactersIn: " ,")) } }
        #expect(hit("Hey Friday, open Notes") == "friday|open Notes")
        #expect(hit("Hi Friday open Notes") == "friday|open Notes")
        for said in ["Friday works for me", "Okay, Friday it is", "OK Friday at noon", "Hey, Fridays are busy", "Let's meet on Friday, hey"] { #expect(hit(said) == nil, "\(said)") }
        #expect(hit("Hey Mary Ann, open Notes") == "maryann|open Notes")
        #expect(hit("Hey Mary, open Notes") == "mary|open Notes")
    }

    @Test @MainActor func liveCommands() {
        // The first agent's name, whatever the user chose, works like the app's.
        let before = LiveInstant.names.withLock { n in let b = n; n = ["friday"]; return b }
        defer { LiveInstant.names.withLock { $0 = before } }
        #expect(LiveMode.isSignOff("Goodbye Friday."))
        #expect(LiveInstant.steps(for: "Friday, next tab")?.first?["key"] as? String == "ctrl+tab")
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
