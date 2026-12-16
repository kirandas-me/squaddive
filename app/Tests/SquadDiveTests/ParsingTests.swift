import Foundation
import Testing
@testable import SquadDive

/// Pure parsers: no permissions, network or model calls.
@Suite("Parsing") @MainActor
struct ParsingTests {

    // MARK: Intervals and times

    @Test("Command intervals in minutes", arguments: [
        ("30m", 30), ("2h", 120), ("45min", 45), ("15", 15), ("1H", 60),
    ])
    func interval(_ input: String, _ minutes: Int) {
        #expect(CommandRouter.parseInterval(input) == minutes)
    }

    @Test func intervalRejectsGarbage() {
        #expect(CommandRouter.parseInterval("soon") == nil)
        #expect(CommandRouter.parseInterval("") == nil)
    }

    @Test func alarmRelativeTimes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Alarms.parseWhen("in 20m", now: now) == now.addingTimeInterval(20 * 60))
        #expect(Alarms.parseWhen("in 2h", now: now) == now.addingTimeInterval(2 * 3600))
        #expect(Alarms.parseWhen("in 3d", now: now) == now.addingTimeInterval(3 * 86_400))
        #expect(Alarms.parseWhen("in 0m", now: now) == nil)
    }

    @Test func alarmClockTimesAreInTheFuture() throws {
        let now = Date()
        let cal = Calendar.current
        let sevenPM = try #require(Alarms.parseWhen("7pm", now: now))
        #expect(cal.component(.hour, from: sevenPM) == 19)
        #expect(sevenPM > now)
        let tomorrow = try #require(Alarms.parseWhen("tomorrow 9am", now: now))
        #expect(cal.component(.hour, from: tomorrow) == 9)
        #expect(tomorrow > now)
        #expect(Alarms.parseWhen("noonish", now: now) == nil)
        #expect(Alarms.parseWhen("25:00", now: now) == nil)
    }

    @Test func alarmAbsoluteDates() throws {
        let d = try #require(Alarms.parseWhen("2030-01-02 03:04"))
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        #expect([c.year, c.month, c.day, c.hour, c.minute] == [2030, 1, 2, 3, 4])
    }

    @Test func taskRunAt() throws {
        let inHalfAnHour = try #require(TaskBoard.parseWhen("in 30 minutes"))
        #expect(abs(inHalfAnHour.timeIntervalSinceNow - 1800) < 5)
        #expect(TaskBoard.parseWhen("2030-05-06") != nil)
        #expect(TaskBoard.parseWhen("whenever") == nil)
    }

    // MARK: Tables

    @Test func csvHandlesQuotesAndNewlines() {
        let rows = TableLoader.parseDelimited("name,note\n\"Smith, J\",\"said \"\"hi\"\"\"\nA,\"two\nlines\"\n", sep: ",")
        #expect(rows.count == 3)
        #expect(rows[1] == ["Smith, J", "said \"hi\""])
        #expect(rows[2] == ["A", "two\nlines"])
    }

    @Test func tsv() {
        #expect(TableLoader.parseDelimited("a\tb\n1\t2", sep: "\t") == [["a", "b"], ["1", "2"]])
    }

    // MARK: Markdown

    @Test func markdownBlocks() {
        let blocks = MD.parse("""
        # Title
        Some text.

        - one
        - [x] done

        ```swift
        let x = 1
        ```
        | a | b |
        |---|--:|
        | 1 | 2 |
        """)
        #expect(blocks.first == .heading(1, "Title"))
        #expect(blocks.contains(.paragraph("Some text.")))
        #expect(blocks.contains { if case .list(let items) = $0 { return items.count == 2 && items[1].task == true }; return false })
        #expect(blocks.contains(.code(lang: "swift", text: "let x = 1", closed: true)))
        #expect(blocks.contains { if case .table(let h, let rows, let align) = $0 { return h == ["a", "b"] && rows == [["1", "2"]] && align.last == .trailing }; return false })
    }

    @Test func unclosedCodeFenceWhileStreaming() {
        let blocks = MD.parse("```\npartial")
        #expect(blocks == [.code(lang: "", text: "partial", closed: false)])
    }

    // MARK: Gateway

    @Test func queryStrings() {
        #expect(HTTPServer.parseQuery("a=1&b=hello+world&c=%2F") == ["a": "1", "b": "hello world", "c": "/"])
        #expect(HTTPServer.parseQuery("flag") == ["flag": ""])
    }

    @Test("Malformed query strings don't crash", arguments: ["=", "&&", "=x", "a=&=", ""])
    func malformedQuery(_ q: String) {
        _ = HTTPServer.parseQuery(q)
    }

    // MARK: Names

    @Test func routineSlugs() {
        #expect(Routine.slug("Export Q3 Report!") == "export-q3-report")
        #expect(Routine.slug("***").hasPrefix("routine-"))
        #expect(Routine.slug(String(repeating: "a", count: 200)).count == 60)
    }
}
