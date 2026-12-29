import Foundation
import Testing
@testable import SquadDive

@Suite("The tour") struct TourTests {
    @Test func pagesComeInOrderAndTheLastOneEndsIt() {
        var d = TourDeck.standard
        #expect(d.pages.map(\.film) == ["talk", "drop", "group", "board", "learn"])
        #expect(d.at == 0 && !d.isLast)
        for i in 1..<d.pages.count { #expect(d.next() && d.at == i) }
        #expect(d.isLast)
        #expect(!d.next() && d.at == d.pages.count - 1)
    }

    @Test func goingBackStopsAtTheFirstPage() {
        var d = TourDeck.standard
        d.back()
        #expect(d.at == 0)
        _ = d.next(); d.back()
        #expect(d.at == 0)
    }

    @Test func aPageOutsideTheDeckIsTheNearestOne() {
        var d = TourDeck.standard
        d.go(to: 99)
        #expect(d.isLast)
        d.go(to: -3)
        #expect(d.at == 0)
    }

    @Test func everyPageSaysWhatToDoAndWhatComesNext() {
        for p in TourDeck.standard.pages {
            #expect(p.line.contains { if case .words(let w) = $0 { !w.isEmpty } else { false } })
            #expect(p.then.hasPrefix("Then "))
        }
    }

    @Test func groupingNamesTheKeyAndHoldsIt() {
        let p = TourDeck.standard.pages[2]
        #expect(p.line.contains(.key("⇧")))
        #expect(p.held != nil)
    }

    @Test func talkingSaysWhereToClick() {
        let p = TourDeck.standard.pages[0]
        #expect(p.line.contains(.button(.live)) && p.line.contains(.key("right ⌥")))
        #expect(p.spot != nil)
    }

    @Test func learningSaysWhereToClickAndWhichKeys() {
        let p = TourDeck.standard.pages[4]
        #expect(p.line.contains(.button(.learn)) && p.line.contains(.key("⌃⌥W")))
        #expect(p.spot != nil)
    }

    @Test func droppingNamesWindowsAndAppsToo() {
        let d = TourDeck.standard.pages
        #expect(d[1].line.contains(.words("Drag an agent off the dock onto a file, folder, window or app")))
        #expect(d[2].then.contains("window or app"))
    }

    @Test func aRecordingIsShownWholeInItsOwnShape() {
        let box = CGSize(width: 772, height: 515)
        for p in TourDeck.standard.pages {
            let s = p.fitted(in: box)
            #expect(s.width <= box.width + 0.01 && s.height <= box.height + 0.01)
            #expect(abs(s.width / s.height - p.wide) < 0.001)
            #expect(abs(s.width - box.width) < 0.01 || abs(s.height - box.height) < 0.01)
        }
    }
}
