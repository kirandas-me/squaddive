import AppKit
import Testing
@testable import SquadDive

@MainActor
@Suite("Look") struct LookTests {
    /// White initials and labels sit on the agent's own colour everywhere, so any colour a user picks has to carry them.
    @Test(arguments: ["#559CFF", "#FF9F45", "#B57CFF", "#4BE3A0", "#5CDBFF", "#FFE94D", "#FFFFFF", "#F2F2F2", "#101010"])
    func facesCarryWhite(_ hex: String) throws {
        let agent = AgentProfile(id: "t", name: "T", color: hex, icon: "circle", role: "")
        let c = try #require(agent.nsTint.carryingWhite.usingColorSpace(.sRGB))
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        #expect(1.05 / (l + 0.05) >= 2.95)
    }

    @Test func theDropBoxStaysClearOfTheDock() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900), box = NSRect(x: 990, y: 500, width: 440, height: 220)
        let right = NSRect(x: 1350, y: 200, width: 80, height: 560), bottom = NSRect(x: 400, y: 0, width: 640, height: 90)
        #expect(!DropBubbleController.clear(box, of: right, in: screen).intersects(right))
        #expect(!DropBubbleController.clear(box.offsetBy(dx: -400, dy: -480), of: bottom, in: screen).intersects(bottom))
        let away = box.offsetBy(dx: -600, dy: 0)
        #expect(DropBubbleController.clear(away, of: right, in: screen) == away)
    }

    @Test func closingTheVoicePillClearsAnError() {
        let voice = VoiceEngine.shared
        voice.state = .failed("Didn't catch that.")
        voice.cancel()
        #expect(voice.state == .idle)
    }
}
