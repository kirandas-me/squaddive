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

    /// A lookup on the main thread must come back even when the program never answers or prints more than a pipe holds.
    @Test func aLookupNeverWaitsForever() {
        func zsh(_ script: String, limit: Double) -> (String?, Process) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-fc", script]
            return (p.output(limit: limit), p)
        }
        #expect(zsh("echo found", limit: 20).0 == "found\n")
        #expect(zsh("printf 'x%.0s' {1..200000}", limit: 20).0?.count == 200_000)
        let t0 = Date(), stuck = zsh("exec sleep 30", limit: 0.5)
        #expect(stuck.0 == nil && Date().timeIntervalSince(t0) < 10)
        for _ in 0..<200 where stuck.1.isRunning { usleep(20_000) }
        #expect(!stuck.1.isRunning)
    }

    @Test func aLongCommandIsStoppedAtItsLimit() async {
        let r = await Shell.run("sleep 30", timeout: 1)
        #expect(r.timedOut && r.ms < 5_000)
    }
}
