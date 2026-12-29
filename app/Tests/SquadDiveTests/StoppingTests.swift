import Foundation
import Testing
@testable import SquadDive

@Suite("Stopping") struct StoppingTests {
    /// A length nothing else on this Mac sleeps for.
    private func alive(_ seconds: String) -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "command"]
        return p.output(limit: 10)?.split(separator: "\n").contains { $0 == "sleep \(seconds)" } ?? false
    }
    private func gone(_ seconds: String...) async -> Bool {
        for _ in 0..<100 { if !seconds.contains(where: alive) { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
        return false
    }

    @Test func aStoppedCommandEndsWithWhatItStarted() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("stopping-\(UUID().uuidString)")
        let t = Task { await Shell.run("sleep 381.11 & sleep 381.12; touch '\(file.path)'", timeout: 300) }
        for _ in 0..<200 where !(alive("381.11") && alive("381.12")) { try? await Task.sleep(nanoseconds: 50_000_000) }
        #expect(alive("381.11") && alive("381.12"))
        let t0 = Date(); t.cancel()
        let r = await t.value
        #expect(!r.timedOut && Date().timeIntervalSince(t0) < 10)
        #expect(await gone("381.11", "381.12"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aCommandThatIgnoresTheRequestIsKilled() async {
        let t = Task { await Shell.run("trap '' TERM; while true; do sleep 382.21; done", timeout: 300) }
        for _ in 0..<200 where !alive("382.21") { try? await Task.sleep(nanoseconds: 50_000_000) }
        t.cancel()
        #expect(await gone("382.21"))
        _ = await t.value
    }

    @Test func aCommandAtItsLimitTakesItsProgramsAlong() async {
        #expect(await Shell.run("sleep 383.31 & sleep 383.32", timeout: 1).timedOut)
        #expect(await gone("383.31", "383.32"))
    }

    @Test func whatWasStoppedBeforeItStartedNeverStarts() {
        let leash = Leash(), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        leash.end()
        #expect(throws: CancellationError.self) { try leash.run(p) }
        #expect(!p.isRunning && leash.isCut)
    }

    @Test func aProgramsOwnAreFoundAndNobodyElses() {
        func r(_ pid: pid_t, _ parent: pid_t, _ group: pid_t) -> Process.Running { .init(pid: pid, parent: parent, group: group, started: 1) }
        let all = [r(1, 0, 1), r(500, 1, 500), r(600, 500, 600), r(601, 600, 600), r(602, 601, 602), r(603, 1, 600), r(700, 1, 700)]
        #expect(Set(Process.Running.under(600, in: all, own: 500).map(\.pid)) == [600, 601, 602, 603])
        // In our own group, only what it started itself.
        #expect(Set(Process.Running.under(600, in: all, own: 600).map(\.pid)) == [600, 601, 602])
        #expect(Process.Running.under(999, in: all).isEmpty)
    }

    @Test @MainActor func aStepOnceBegunIsFinished() async {
        var done = false
        let t = Task { @MainActor in
            await whole { try? await Task.sleep(nanoseconds: 60_000_000); done = !Task.isCancelled }
        }
        await Task.yield(); t.cancel(); await t.value
        #expect(done)
    }

    @Test @MainActor func aStoppedRunMakesNoStep() async {
        let run = Act.Run(app: nil, appName: nil, window: nil)
        run.stopped = true
        #expect(run.halt.isSet)
        #expect(await Act.perform(["wait": 5000], run) == false && run.done == 0)
    }

    @Test @MainActor func aWaitEndsWithTheRun() async {
        let run = Act.Run(app: nil, appName: nil, window: nil)
        let t = Task { @MainActor in await Act.perform(["wait": 9000], run) }
        try? await Task.sleep(nanoseconds: 80_000_000)
        // Timed from the stop: on a busy machine the test process can take seconds to get going, and that is not the wait's doing.
        let stopped = Date(); t.cancel()
        _ = await t.value
        #expect(Date().timeIntervalSince(stopped) < 5)
    }
}

/// Routines do what an agent would do itself, so they are asked about in the same way.
@Suite("Routine checks", .serialized) @MainActor struct RoutineCheckTests {
    init() { TestEnv.loadCrew() }

    private func ask(_ steps: [Routine.Step], inputs: [String: String] = [:], trust: TrustMode = .askFirst) -> String? {
        var r = Routine(id: "check-me", name: "Check me"); r.steps = steps
        r.inputs = [.init(name: "what", label: "What", example: "say hello")]
        Routines.shared.save(r)
        defer { Routines.shared.delete("check-me") }
        switch Policy.check(tool: "routine", input: ["action": "run", "name": "Check me", "inputs": inputs], trust: trust) {
        case .allow: return nil
        case .ask(let w), .deny(let w), .dryRun(let w): return w
        }
    }
    private func click(_ title: String) -> Routine.Step { .init(kind: "click", app: "com.example", target: AXLocator(role: "AXButton", title: title)) }

    @Test func riskyStepsAskOnce() {
        #expect(ask([click("Next"), .init(kind: "type", text: "hi")]) == nil)
        #expect(ask([click("Next"), click("Send")]) == "Run “Check me”: Click “Send”")
        #expect(ask([click("Send"), .init(kind: "key", text: "cmd+delete"), .init(kind: "menu", path: ["File", "Delete"])])?.hasSuffix("and 2 more like it") == true)
        #expect(ask([.init(kind: "script", text: "do shell script \"{{what}}\"")]) != nil)
        #expect(ask([.init(kind: "script", text: "{{what}}")], inputs: ["what": "tell application \"Mail\" to send it"]) != nil)
    }

    @Test func fullAutonomyIsLeftAlone() { #expect(ask([click("Send")], trust: .autonomous) == nil) }

    @Test func aRunWritesOnlyHowItWent() {
        var r = Routine(id: "changed", name: "Changed"); r.steps = [click("Old")]
        Routines.shared.save(r)
        r.steps = [click("New")]; Routines.shared.save(r)
        Routines.shared.note("changed", "Done")
        let now = Routines.shared.all.first { $0.id == "changed" }
        #expect(now?.steps == [click("New")] && now?.runs == 1 && now?.lastResult == "Done")
        Routines.shared.delete("changed")
        Routines.shared.note("changed", "Done")
        #expect(!Routines.shared.all.contains { $0.id == "changed" })
    }
}
