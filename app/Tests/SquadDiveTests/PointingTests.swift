import Foundation
import Testing
@testable import SquadDive

@Suite("Pointing") @MainActor
struct PointingTests {
    @Test func theCircleGoesAroundTheWholeTarget() {
        for t in [CGSize(width: 60, height: 24), CGSize(width: 280, height: 24), CGSize(width: 18, height: 18), CGSize(width: 300, height: 200)] {
            let e = MarkLayout.ellipse(around: t)
            let corner = pow(t.width / e.width, 2) + pow(t.height / e.height, 2)
            #expect(corner <= 1.0001, "\(t)")
            #expect(e.height < t.height * 3, "\(t)")
        }
    }

    @Test func everythingFitsInThePanel() {
        for shape in [PointMarks.Shape.circle, .highlight, .arrow] {
            for side in [MarkLayout.Side.left, .right, .above, .below] {
                let l = MarkLayout(shape: shape, target: CGSize(width: 80, height: 24), side: side)
                let panel = CGRect(origin: .zero, size: l.size)
                #expect(panel.contains(l.target) && panel.contains(l.tip))
                if shape == .arrow { #expect(panel.contains(l.line.from) && panel.contains(l.line.to) && !l.target.contains(l.line.to)) }
            }
        }
    }

    @Test func theArrowComesFromWhereThereIsRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(MarkLayout.side(of: CGRect(x: 100, y: 300, width: 80, height: 24), in: screen) == .right)
        #expect(MarkLayout.side(of: CGRect(x: 1340, y: 300, width: 80, height: 24), in: screen) == .left)
        #expect(MarkLayout.side(of: CGRect(x: 60, y: 100, width: 1320, height: 24), in: screen) == .below)
        #expect(MarkLayout.side(of: CGRect(x: 60, y: 860, width: 1320, height: 24), in: screen) == .above)
    }

    @Test func pointingIsOfferedWithTheComputerToolsAndNeedsNoApproval() {
        #expect(Tools.family(of: "point_at") == "computer")
        for trust in [TrustMode.autonomous, .askFirst, .dryRun] {
            if case .allow = Policy.check(tool: "point_at", input: ["target": "Send"], trust: trust) {} else { Issue.record("\(trust)") }
        }
    }
}
