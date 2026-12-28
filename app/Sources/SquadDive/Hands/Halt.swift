import Foundation

/// "Stop now", for work on another thread or in the middle of a step, where the task that was stopped can't be asked.
final class Halt: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isSet: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

/// Runs something to its end even when the run around it is stopped. A stopped task's waits return at once, and a press without
/// its release, or a front that isn't handed back, is worse than the moment this takes.
@MainActor
func whole<T>(_ body: @escaping @MainActor () async -> T) async -> T { await Task { @MainActor in await body() }.value }

/// Holds one program for whoever may be stopped while it runs. Stopped before it started, it never starts.
final class Leash: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Process?, cut = false
    var isCut: Bool { lock.withLock { cut } }

    func run(_ p: Process) throws {
        try lock.withLock {
            if cut { throw CancellationError() }
            try p.run()
            held = p
        }
    }

    func end() { lock.withLock { cut = true; return held }?.endAll() }
}
