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
}
