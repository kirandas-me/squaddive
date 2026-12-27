import Foundation
import Testing
@testable import SquadDive

@Suite("Programs") struct ProcessEndTests {
    /// Foundation's own wait misses the end of about one command in forty; this must not.
    @Test func shortCommandsAlwaysEnd() async {
        await withTaskGroup(of: Shell.Result.self) { group in
            for i in 0..<120 { group.addTask { await Shell.run("echo \(i)", timeout: 20) } }
            for await r in group { #expect(!r.timedOut && r.exitCode == 0 && !r.output.isEmpty) }
        }
    }

    @Test func aProgramThatCannotStartDoesNotWait() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/nonexistent/program")
        #expect(!p.runToEnd())
    }

    @Test func aLongCommandIsStoppedAtItsLimit() async {
        let r = await Shell.run("sleep 30", timeout: 1)
        #expect(r.timedOut && r.ms < 5_000)
    }
}
