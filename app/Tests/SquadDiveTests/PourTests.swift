import SwiftUI
import Testing
@testable import SquadDive

@Suite("Pouring glass") struct PourTests {
    /// The talk box, a pill, the main window and a box right next to the dock, from a dock on the right, the left and the bottom.
    static let forms = [
        PourForm(source: CGPoint(x: 1880, y: 400), radius: 16, target: CGRect(x: 600, y: 260, width: 720, height: 62), corner: 26),
        PourForm(source: CGPoint(x: 40, y: 700), radius: 16, target: CGRect(x: 730, y: 30, width: 460, height: 56), corner: 24),
        PourForm(source: CGPoint(x: 960, y: 1050), radius: 16, target: CGRect(x: 320, y: 60, width: 1280, height: 820), corner: 16),
        PourForm(source: CGPoint(x: 900, y: 600), radius: 13, target: CGRect(x: 880, y: 624, width: 440, height: 220), corner: 20),
    ]

    @Test(arguments: forms) func startsInItsPlaceAndEndsAsThePanel(_ f: PourForm) {
        let start = f.path(0).boundingRect, end = f.path(1).boundingRect
        #expect(hypot(start.midX - f.source.x, start.midY - f.source.y) < 1 && start.width < f.radius * 2.2)
        #expect(abs(end.minX - f.target.minX) < 0.5 && abs(end.maxX - f.target.maxX) < 0.5 && abs(end.minY - f.target.minY) < 0.5 && abs(end.maxY - f.target.maxY) < 0.5)
    }

    /// No frame leaves the panel that draws it, and nothing jumps between two frames at 60 a second.
    @Test(arguments: forms) func movesSmoothlyInsideItsPanel(_ f: PourForm) {
        let room = f.target.union(CGRect(x: f.source.x - 16, y: f.source.y - 16, width: 32, height: 32)).insetBy(dx: -40, dy: -40)
        let steps = 35, front = { (b: CGRect) in max(abs(b.minX - f.source.x), abs(b.maxX - f.source.x)) + max(abs(b.minY - f.source.y), abs(b.maxY - f.source.y)) }
        let far = front(f.target)
        var last = front(f.path(0).boundingRect)
        for i in 1...steps {
            let b = f.path(Double(i) / Double(steps)).boundingRect
            #expect(room.contains(b), "frame \(i): \(b)")
            // The front of it, seen from the dock. What is left behind there vanishes on its own.
            #expect(abs(front(b) - last) < far * 0.075 + 4, "frame \(i) moved \(front(b) - last)")
            last = front(b)
        }
    }

    /// Early on it still hangs on to the dock; later the neck has broken.
    @Test func stretchesThenBreaksOff() {
        let f = Self.forms[0]
        func joined(_ g: Double) -> Bool {
            let p = f.path(g), b = p.boundingRect
            return stride(from: b.minX + 3, to: f.source.x, by: 2).allSatisfy { x in
                stride(from: b.minY, through: b.maxY, by: 0.25).contains { p.contains(CGPoint(x: x, y: $0)) }
            }
        }
        #expect(joined(0.18))
        #expect(!joined(0.55))
    }
}
