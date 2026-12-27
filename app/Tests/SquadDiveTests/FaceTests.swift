import AppKit
import Foundation
import Testing
@testable import SquadDive

@Suite("Faces") @MainActor struct FaceTests {
    @Test func everyLetterIsItsOwn() {
        var seen = Set<[Int]>()
        for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            let b = PixelFace.bitmap(c)
            #expect(b.rows == 7 && b.on.allSatisfy { (0..<5).contains($0.x) && (0..<7).contains($0.y) })
            #expect(seen.insert(b.on.map { $0.y * 5 + $0.x }).inserted, "\(c) looks like another letter")
        }
        // Names in other alphabets get pixels too.
        for c in "ÉЖ中م" { #expect(PixelFace.bitmap(c).on.count > 5, "\(c)") }
    }

    @Test(arguments: [14.0, 20, 24, 34, 40, 48]) func dotsStayOnTheFace(_ size: Double) {
        let letter = PixelFace.dots(.letter("W"), size: size, at: 0), orb = PixelFace.dots(.orb(.solving), size: size, at: 1234.5)
        for p in stride(from: 0.0, through: 1, by: 0.1) {
            for d in PixelFace.between(letter, orb, p, size: size) where d.alpha > 0.05 {
                #expect(hypot(d.x - size / 2, d.y - size / 2) <= size * 0.62)
            }
        }
    }

    /// A flight starts at one face and lands on the other, so nothing jumps, even when it turns around halfway.
    @Test func flightsStartAndLandWithoutAJump() {
        let a = PixelFace.dots(.letter("M"), size: 40, at: 0), b = PixelFace.dots(.orb(.working), size: 40, at: 99)
        func seen(_ d: [FaceDot]) -> [FaceDot] { d.filter { $0.alpha > 0.03 }.sorted { ($0.y, $0.x) < ($1.y, $1.x) } }
        func near(_ x: [FaceDot], _ y: [FaceDot]) -> Bool {
            let x = seen(x), y = seen(y)
            return x.count == y.count && zip(x, y).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.6 && abs($0.r - $1.r) < 0.2 }
        }
        #expect(near(PixelFace.between(a, b, 0.0001, size: 40), a))
        #expect(near(PixelFace.between(a, b, 0.9999, size: 40), b))
        let half = PixelFace.between(a, b, 0.5, size: 40)
        #expect(near(PixelFace.between(half, a, 0.9999, size: 40), a))
    }

    /// Whatever colour someone picks, a lit letter can be read on its black disc, and a cursor's colour carries a white name.
    @Test func everyColourReads() {
        func light(_ c: NSColor) -> CGFloat {
            func l(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            let c = c.usingColorSpace(.sRGB)!
            return 0.2126 * l(c.redComponent) + 0.7152 * l(c.greenComponent) + 0.0722 * l(c.blueComponent)
        }
        for hex in ["#000000", "#0A1A6B", "#5B0000", "#559CFF", "#FF9F45", "#B57CFF", "#4BE3A0", "#FFFFFF"] {
            let a = AgentProfile(id: "x", name: "X", color: hex, icon: "", role: "")
            #expect((light(a.nsTint.glowingOnBlack) + 0.05) / 0.06 >= 4.9, "\(hex)")
        }
        // Colours that already read stay exactly as picked.
        let orange = AgentProfile(id: "x", name: "X", color: "#FF9F45", icon: "", role: "")
        #expect(abs(light(orange.nsTint.glowingOnBlack) - light(orange.nsTint)) < 0.001)
    }

    /// Colour means work: at rest nobody has one.
    @MainActor @Test func atRestEveryoneIsSilver() {
        let a = AgentProfile(id: "nobody-\(UUID().uuidString)", name: "Nobody", color: "#FF9F45", icon: "", role: "")
        #expect(a.glow == Silver.glass)
    }
}
