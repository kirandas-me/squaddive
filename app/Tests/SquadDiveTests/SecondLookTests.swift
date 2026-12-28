import Foundation
import Testing
@testable import SquadDive

@MainActor
@Suite("Second look and follow-ups")
struct SecondLookTests {
    private func step(_ tool: String, _ input: [String: Any], _ state: Step.State = .ok) -> Step {
        Step(icon: "", title: tool, state: state, kind: .tool, tool: tool, input: Step.pretty(input, cap: 4000), output: "out")
    }

    @Test func onlyWorkThatChangedSomethingIsChecked() {
        #expect(!SecondLook.didSomething([step("bash", ["command": "ls ~/Desktop"]), step("recall", ["query": "x"])]))
        #expect(SecondLook.didSomething([step("bash", ["command": "ls"]), step("bash", ["command": "mv a b"])]))
        #expect(!SecondLook.didSomething([step("bash", ["command": "mv a b"], .blocked)]))
        #expect(!SecondLook.didSomething([]))
    }

    @Test func aFindingIsReadAndItsTimeKeptInBounds() {
        #expect(SecondLook.parse(#"{"problem":" x ","follow_up":"","hours":0}"#) == .init(problem: "x", followUp: "", hours: 24))
        #expect(SecondLook.parse(#"{"problem":"","follow_up":"y","hours":9000}"#)?.hours == 720)
        #expect(SecondLook.parse("nothing") == nil)
    }

    @Test func onlyAProblemWithTheResultBringsAnAgentBack() {
        #expect(SecondLook.parse(#"{"problem":"wrong total","problem_in":"result","follow_up":"","hours":0}"#)?.problem == "wrong total")
        #expect(SecondLook.parse(#"{"problem":"not proven","problem_in":"report","follow_up":"y","hours":1}"#) == .init(problem: "", followUp: "y", hours: 1))
    }

    @Test func theReviewerSeesWhatWasPutIn() {
        #expect(SecondLook.record([step("act", ["type": "Lunch is on us"])]).contains("Lunch is on us"))
    }

    @Test func tasksSavedBeforeFollowUpsStillLoad() throws {
        let old = #"{"id":"t-1","title":"A","notes":"","priority":"normal","status":"todo","enabled":true,"createdAt":0,"updatedAt":0,"history":[]}"#
        #expect(try JSONDecoder().decode(TaskItem.self, from: Data(old.utf8)).followUp == nil)
    }

    @Test func aFollowUpWaitsForTheMorning() {
        let beat = Heartbeat.shared, was = beat.quiet
        defer { beat.quiet = was }
        beat.quiet = [23, 7]
        let cal = Calendar.current, night = cal.date(bySettingHour: 2, minute: 30, second: 0, of: Date())!, noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        #expect(cal.component(.hour, from: beat.awake(night)) == 7)
        #expect(beat.awake(noon) == noon)
    }
}
