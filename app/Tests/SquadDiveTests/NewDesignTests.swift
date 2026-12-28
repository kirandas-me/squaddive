import AppKit
import Foundation
import Testing
@testable import SquadDive

@Suite("One chat per agent", .serialized) @MainActor
struct OneChatTests {
    init() { TestEnv.loadCrew() }

    // MARK: Adding an agent

    @Test func aNewAgentGetsTheUsersNameAndWords() throws {
        let crew = Crew.shared, a = crew.add("Rhea", call: "Hello Rhea")
        defer { crew.remove(a.id) }
        #expect(a.name == "Rhea" && a.spokenCall == "Hello Rhea" && !a.isChief)
        #expect(crew.agents.last?.id == a.id)
        #expect(crew.agents.filter { $0.color == a.color }.count == 1)
        crew.setCall(a.id, "Rhea")
        #expect(crew.agent(named: "Rhea")?.spokenCall == "Rhea")
    }

    @Test func itsOwnWordsReachIt() throws {
        let crew = Crew.shared, a = crew.add("Rhea", call: "Computer")
        defer { crew.remove(a.id) }
        #expect(crew.route("Computer, open the site") == (a, "open the site"))
        #expect(crew.route("hello Rhea, open the site") == (a, "open the site"))
        #expect(crew.route("the computer is slow").0.isChief)
    }

    // MARK: Who is teaching

    @Test func newWordsKeepTheVoice() {
        let v = VoiceID.shared
        #expect(v.people.first { $0.id == VoiceID.me }?.calls["nobody"] == nil)
        v.rephrase("Hello", for: "nobody")          // nothing was taught, so nothing is made up
        #expect(v.whoTaught("nobody").isEmpty)
    }

    // MARK: In the background

    @Test func timesReadTheWayPeopleSayThem() throws {
        let cal = Calendar.current
        let nine = try #require(cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())), half = try #require(cal.date(bySettingHour: 9, minute: 30, second: 0, of: Date()))
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ") }
        #expect(plain(Background.clock(nine, locale: Locale(identifier: "en_US"))) == "9 AM")
        #expect(plain(Background.clock(half, locale: Locale(identifier: "en_US"))) == "9:30 AM")
        #expect(Background.clock(nine, locale: Locale(identifier: "de_DE")) .hasSuffix("9:00"))
    }

    @Test func schedulesReadAsWords() {
        func when(_ r: TaskItem.Recurrence) -> String { var t = TaskItem(title: "t"); t.recurrence = r; return Background.when(t) }
        #expect(when(.init(dailyAt: "09:00", weekdays: [2, 3, 4, 5, 6])).hasPrefix("Weekdays at "))
        #expect(when(.init(dailyAt: "08:00")).hasPrefix("Every day at "))
        #expect(when(.init(everyMinutes: 60)) == "Every hour" && when(.init(everyMinutes: 180)) == "Every 3 hours" && when(.init(everyMinutes: 20)) == "Every 20 minutes")
    }

    @Test func nothingRunsWhenNobodyWorks() {
        #expect(Background.shared.pill(for: Crew.shared.agent(named: "Maya")!) == "")
        #expect(Background.shared.phase(of: "maya") == .idle)
    }

    // MARK: Talk between agents

    @Test func whatAgentsAskEachOtherIsShown() {
        let step = ChatItem.StepRecord(icon: "person.2", title: "Asked Atlas", ok: true, tool: "crew", input: #"{"action":"tell","agent":"Atlas","message":"Is it safe to send?"}"#,
                                       output: "<crew_reply from=\"Atlas\">\nYes, since 8:55.\n</crew_reply>")
        let notes = SquadNote.of([step], me: "Juno")
        #expect(notes.map(\.from) == ["Juno", "Atlas"] && notes.map(\.to) == ["Atlas", "Juno"])
        #expect(notes.last?.text == "Yes, since 8:55.")
    }

    // MARK: Settings

    @Test func everySettingsPageLeadsBack() {
        for t in SettingsTab.allCases where t != .general {
            var up: SettingsTab? = t, steps = 0
            while let u = up, u != .general, steps < 4 { up = u.parent; steps += 1 }
            #expect(up == .general, "\(t.rawValue) has no way back")
        }
    }

    @Test func followingUpHasALimit() {
        #expect(Heartbeat.shared.limit > 0)
        #expect(Heartbeat.money(1) == "$1" && Heartbeat.money(1.5) == "$1.50")
    }
}
