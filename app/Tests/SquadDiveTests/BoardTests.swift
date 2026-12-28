import Foundation
import Testing
@testable import SquadDive

@Suite struct BoardTests {
    typealias Span = BoardPacker.Span
    typealias Cell = BoardPacker.Cell

    // MARK: Places

    @Test func smallWidgetsFillTheGapsWideOnesLeave() {
        // A wide one that doesn't fit beside three small ones goes below, and the next small one goes up into the gap.
        let r = BoardPacker.place([Span(), Span(), Span(), Span(cols: 2), Span()], columns: 4)
        #expect(r.cells == [Cell(col: 0, row: 0), Cell(col: 1, row: 0), Cell(col: 2, row: 0), Cell(col: 0, row: 1), Cell(col: 3, row: 0)])
        #expect(r.rows == 2)
    }

    @Test func tallWidgetsKeepTheirSecondRow() {
        let r = BoardPacker.place([Span(cols: 2), Span(rows: 2), Span(), Span(cols: 2), Span()], columns: 4)
        #expect(r.cells == [Cell(col: 0, row: 0), Cell(col: 2, row: 0), Cell(col: 3, row: 0), Cell(col: 0, row: 1), Cell(col: 3, row: 1)])
        #expect(r.rows == 2)
    }

    @Test func aNarrowBoardClampsWidths() {
        let r = BoardPacker.place([Span(cols: 4), Span(), Span()], columns: 2)
        #expect(r.cells == [Cell(col: 0, row: 0), Cell(col: 0, row: 1), Cell(col: 1, row: 1)])
        #expect(BoardPacker.place([], columns: 4).rows == 0)
        #expect(BoardGrid.columns(1060) == 4)
        #expect(BoardGrid.columns(500) == 2)
    }

    @Test func nothingOverlaps() {
        var seed = UInt64(7)
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n + 1 }
        for _ in 0..<40 {
            let spans = (0..<12).map { _ in Span(cols: next(4), rows: next(3)) }
            var taken = Set<Int>()
            for (s, c) in zip(spans, BoardPacker.place(spans, columns: 4).cells) {
                #expect(c.col + s.cols <= 4)
                for r in c.row..<c.row + s.rows { for k in c.col..<c.col + s.cols { #expect(taken.insert(r * 4 + k).inserted) } }
            }
        }
    }

    @Test func sizesFollowTheKindUnlessSet() {
        func span(_ kind: String, _ size: String, _ change: (inout DashWidget) -> Void = { _ in }) -> Span {
            var w = DashWidget(id: "w", title: "W", kind: kind, size: size); change(&w); return w.span
        }
        #expect(span("metric", "m") == Span())
        #expect(span("list", "m") == Span(cols: 2))
        #expect(span("events", "l") { $0.data = #"{"items": [1]}"# } == Span(rows: 2))
        #expect(span("html", "l") { $0.data = #"{"html": "x"}"# } == Span(cols: 2, rows: 2))
        // One number never gets a tall, empty tile, and a list never a narrow one, unless the user makes it so.
        #expect(span("metric", "l") == Span(cols: 2) && span("progress", "m") { $0.rows = 3 } == Span())
        #expect(span("metric", "m") { $0.rows = 3; $0.sized = true } == Span(rows: 3))
        #expect(span("list", "l") { $0.data = #"{"items": [1, 2, 3, 4]}"# } == Span(cols: 2, rows: 2))
        #expect(span("list", "l") { $0.data = #"{"items": [1, 2, 3]}"# } == Span(cols: 2) && span("list", "l") == Span(cols: 2))
        #expect(HTMLWidget.rows(for: 90) == 1 && HTMLWidget.rows(for: 116) == 1 && HTMLWidget.rows(for: 200) == 2 && HTMLWidget.rows(for: 2000) == 3)
        #expect(span("list", "wide") == Span(cols: 4))
        #expect(span("metric", "m") { $0.cols = 2 } == Span(cols: 2))
        #expect(span("list", "s") { $0.rows = 9; $0.sized = true } == Span(rows: 4))
    }

    // MARK: Weather

    private func sky(now: String, rain: [Int], code: Int = 3, feels: Double = 18) -> [String: Any] {
        ["current": ["temperature_2m": 18.4, "apparent_temperature": feels, "weather_code": code, "time": now],
         "hourly": ["time": rain.indices.map { String(format: "2026-01-01T%02d:00", $0 + 10) }, "precipitation_probability": rain, "temperature_2m": rain.map { _ in 17.0 }]]
    }

    @Test func weatherSaysWhenTheRainComes() throws {
        let dry = [0, 5, 10, 10, 10, 10, 60, 90, 90, 20, 10]
        let w = try #require(BoardWeather(sky(now: "2026-01-01T12:45", rain: dry), twelveHour: true))
        #expect(w.temperature == "18°")
        #expect(w.line == "Rain from 4")
        #expect(w.hours.count == 8)
        #expect(w.hours.first?.label == "12")
        #expect(w.rains)
        #expect(BoardWeather(sky(now: "2026-01-01T12:45", rain: dry), twelveHour: false)?.line == "Rain from 16")
        #expect(BoardWeather(sky(now: "2026-01-01T16:10", rain: dry), twelveHour: true)?.line == "Rain until 7")
    }

    @Test func dryWeatherSaysHowItIs() {
        #expect(BoardWeather(sky(now: "2026-01-01T10:00", rain: [0, 0, 0]), twelveHour: true)?.line == "Overcast")
        #expect(BoardWeather(sky(now: "2026-01-01T10:00", rain: [0, 0, 0], feels: 12), twelveHour: true)?.line == "Overcast, feels like 12°")
        #expect(BoardWeather(["location": "Lisbon"]) == nil)
        // Data from before the hours were kept still shows.
        #expect(BoardWeather(["current": ["temperature_2m": -0.6, "weather_code": 0]])?.temperature == "-1°")
    }

    private func here(_ at: String, code: Int = 0) throws -> BoardSky {
        let data: [String: Any] = ["offset": 3600, "current": ["weather_code": code], "daily": ["sunrise": ["2026-12-27T07:50"], "sunset": ["2026-12-27T17:20"]]]
        return BoardSky(data, now: try #require(ISO8601DateFormatter().date(from: "2026-12-27T\(at):00Z")))
    }

    @Test func theSkyFollowsTheClockOfThePlace() throws {
        // An hour ahead of UTC, so 11:30 is 12:30 there.
        #expect(try here("11:30").light == .day)
        #expect(try here("11:30").sun?.now == 750)
        #expect(try here("11:30", code: 3).light == .grey)
        #expect(try here("16:10").light == .low)
        #expect(try here("06:40").light == .low)
        #expect(try here("22:00").light == .night)
        #expect(try here("22:00").sun?.up == false)
        #expect(try here("11:30", code: 63).falls == .rain)
        #expect(try here("11:30", code: 75).falls == .snow)
        #expect(try here("11:30").falls == nil)
    }

    @Test func withoutTheSunTheSkyStillShows() {
        #expect(BoardSky(sky(now: "2026-01-01T12:45", rain: [0])).sun == nil)
        #expect(BoardSky([:]).light == .low)
        // A place where the sun doesn't come up.
        #expect(BoardSky(["offset": 0, "daily": ["sunrise": ["2026-12-27T00:00"], "sunset": ["2026-12-27T00:00"]]]).sun == nil)
    }

    @Test func theSunIsHighestInTheMiddle() {
        #expect(SunPath.part(.init(now: 755, rise: 470, set: 1040)) == 0.5)
        #expect(SunPath.part(.init(now: 1430, rise: 470, set: 1040)) > 0.96)
        // Past midnight it starts over.
        #expect(SunPath.part(.init(now: 60, rise: 470, set: 1040)) < 0.05)
    }

    // MARK: On its way

    @Test func aFlightMovesByTheClock() throws {
        let f = ISO8601DateFormatter(), start = try #require(f.date(from: "2026-12-27T10:00:00Z"))
        let d: [String: Any] = ["from": "LIS", "to": "BER", "start": "2026-12-27T10:00:00Z", "end": "2026-12-27T14:00:00Z", "value": 0.9]
        let half = try #require(Journey(d, now: start.addingTimeInterval(7200)))
        #expect(half.part == 0.5 && half.line == "2h left" && !half.done)
        #expect(Journey(d, now: start.addingTimeInterval(-60))?.part == 0)
        #expect(Journey(d, now: start.addingTimeInterval(-60))?.line?.hasPrefix("Leaves ") == true)
        #expect(Journey(d, now: start.addingTimeInterval(20_000))?.line == "Arrived")
        #expect(Dashboard.shows(["from": "LIS", "to": "BER", "start": "2026-12-27T10:00:00Z", "end": "2026-12-27T14:00:00Z"], kind: "progress"))
    }

    @Test func aParcelGoesAsFarAsItIs() {
        #expect(Journey(["from": "Porto", "to": "Home", "value": 0.4, "label": "In transit"])?.part == 0.4)
        #expect(Journey(["from": "Porto", "to": "Home", "value": 3, "of": 4])?.part == 0.75)
        #expect(Journey(["from": "Porto", "to": "Home", "value": 7])?.done == true)
        #expect(Journey(["value": 0.4]) == nil)
        #expect(!Dashboard.shows(["from": "Porto", "to": "Home"], kind: "progress"))
        #expect([Journey.left(30), Journey.left(3600), Journey.left(5400), Journey.left(260_000)] == ["1 min", "1h", "1h 30m", "3 days"])
    }

    // MARK: Drawing

    @Test func linesMoveBetweenTheirNumbers() {
        let a = Levels([0, 10], lo: 0, hi: 10)
        #expect(a.at == [0, 1] && Levels([4, 4], lo: 4, hi: 4).at == [0.5, 0.5])
        #expect(a.height(0.5, stepped: false) == 0.5 && a.height(1, stepped: false) == 1 && a.height(0, stepped: false) == 0)
        #expect(a.height(0.4, stepped: true) == 0 && a.height(1, stepped: true) == 1)
        #expect((a + Levels(at: [1, 1, 1])).at == [1, 2, 1] && (a - .zero).at == [0, 1])
        #expect(Levels.zero.height(0.5, stepped: false) == 0)
    }

    // MARK: Numbers

    @Test func numbersReadAsAPersonWritesThem() {
        #expect(BoardNumber.text(620, unit: "$") == "$620")
        #expect(BoardNumber.text(-5, unit: "€") == "−€5")
        #expect(BoardNumber.text(12, unit: "%") == "12%")
        #expect(BoardNumber.text(3, unit: "km") == "3 km")
        #expect(BoardNumber.change([560, 620], ["Oct", "Nov"], unit: "$") == "November, $60 more than October")
        #expect(BoardNumber.change([7, 7], ["Oct", "Nov"], unit: nil) == "November, the same as October")
        #expect(BoardNumber.change([7], ["Nov"], unit: nil) == "Nov")
        #expect(BoardNumber.change([1.0691, 1.0695], ["Oct", "Nov"], unit: nil) == "November, 0.0004 more than October")
        for moments in [["Oct", "Nov"], ["Monday", "Tuesday"], ["Q1", "Q2"], ["09:00", "10:00"], ["M", "T", "W"], ["12 Dec", "Today"], ["Sept", "October"], []] { #expect(BoardNumber.overTime(moments)) }
        for things in [["Northwind", "Harbor Print"], ["Marketing", "Sales", "Mayfield"], ["Rent", "Food"]] { #expect(!BoardNumber.overTime(things)) }
    }

    @Test func valuesTakeTheirUnitOnTheRightSide() {
        #expect(BoardData.value(["value": 418, "unit": "$"]).big == "$418")
        #expect(BoardData.value(["value": "$418", "unit": "$"]).big == "$418")
        #expect(BoardData.value(["value": 212, "unit": "passing"]).small == "passing")
        #expect(BoardData.value(["value": "18", "unit": "%"]).big == "18%")
        #expect(BoardData.caption(["label": "Fares", "delta": "Down $64", "note": "since Monday"], title: "fares") == "Down $64, since Monday")
        #expect(BoardData.caption(["label": "BTC in euros", "delta": "-0.27%", "note": "Change since midnight · Kraken"], title: "Bitcoin", room: 30) == "-0.27%, BTC in euros")
        let many = (0..<48).map(Double.init), few = BoardNumber.fewer(many, 8)
        #expect(few.count == 8 && few.last == 47 && few == few.sorted() && BoardNumber.fewer([1, 2, 3], 8) == [1, 2, 3])
        #expect(BoardData.caption([:], title: "x") == nil)
    }

    // MARK: Asking and deciding

    @MainActor @Test func aNewWidgetTakesThePlaceOfItsRequest() {
        let desk = BoardDesk(), old = DashWidget(id: "old", title: "Old", kind: "metric", owner: "a")
        let ask = BoardDesk.Ask(agentID: "a", text: "Watch fares")
        desk.sample(ask)
        desk.take(new: [old], since: ["old"], for: ask.id)
        #expect(desk.open.count == 1)
        // Something the user added by hand is not the answer.
        desk.take(new: [DashWidget(id: "mine", title: "Notes", kind: "notes"), old], since: ["old"], for: ask.id)
        #expect(desk.open.count == 1)
        desk.take(new: [DashWidget(id: "fares", title: "Fares", kind: "metric", owner: "b"), old], since: ["old"], for: ask.id)
        #expect(desk.open.isEmpty)
        #expect(desk.place("fares") == ask.id)
        #expect(desk.place("old") == "old")
        // Its words afterwards change nothing.
        desk.finish(ask.id, answer: "Done")
        #expect(desk.asks[0].answer == nil)
    }

    @MainActor @Test func aRequestWithoutAWidgetKeepsTheAnswer() {
        let desk = BoardDesk(), ask = BoardDesk.Ask(agentID: "a", text: "Watch fares")
        desk.sample(ask)
        desk.finish(ask.id, answer: "Which dates?")
        #expect(desk.open.first?.answer == "Which dates?")
        desk.dismiss(ask.id)
        #expect(desk.asks.isEmpty)
    }

    @MainActor @Test func outcomesAreOneLine() {
        #expect(BoardDesk.firstSentence("Sent to Jake. I offered $84.") == "Sent to Jake")
        #expect(BoardDesk.firstSentence("") == nil)
        var w = DashWidget(id: "w", title: "W", kind: "markdown", data: #"{"needsYou": true, "text": "Send it?"}"#)
        #expect(w.needsYou && w.outcome == nil)
        w.data = #"{"needsYou": false, "outcome": "Sent"}"#
        #expect(!w.needsYou && w.outcome == "Sent")
    }

    @MainActor @Test func ideasAreOnlyWhatWorks() {
        #expect(BoardIdeas.ideas(calendar: false, mail: false, on: [], titles: []).map(\.id) == ["weather", "todo", "reminders", "notes"])
        #expect(BoardIdeas.ideas(calendar: true, mail: true, on: ["weather"], titles: []).map(\.id) == ["meetings", "inbox", "todo", "reminders"])
        #expect(BoardIdeas.ideas(calendar: true, mail: false, on: ["weather", "checklist", "notes", "reminders"], titles: ["Upcoming meetings"]).isEmpty)
    }

    @Test func aWidgetSaysWhetherItHasAnythingToShow() {
        #expect(DashWidget(id: "w", title: "W", kind: "metric").blank)
        #expect(!DashWidget(id: "w", title: "W", kind: "notes").blank)
        #expect(DashWidget(id: "w", title: "Weather", kind: "weather", data: #"{"location": "Lisbon"}"#).blank)
        #expect(DashWidget(id: "w", title: "Weather", kind: "weather", data: #"{"place": "Lisbon, PT"}"#).heading == "Lisbon")
        #expect(DashWidget(id: "w", title: "Sailing", kind: "weather", data: #"{"place": "Lisbon, PT"}"#).heading == "Sailing")
    }
}
