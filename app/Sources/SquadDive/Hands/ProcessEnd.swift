import Foundation

/// Waiting for a program to end. Foundation's `waitUntilExit` can miss the end when it's called off the main thread, and then
/// waits forever for a program that is already gone (8 of 300 short commands on macOS 27.3). Its termination handler doesn't.
extension Process {
    /// Call this before `run()`, then wait on the result after it.
    func ended() -> DispatchSemaphore {
        let done = DispatchSemaphore(value: 0)
        terminationHandler = { _ in done.signal() }
        return done
    }

    /// Runs the program and waits for its end. False when it couldn't be started.
    @discardableResult
    func runToEnd() -> Bool {
        let done = ended()
        guard (try? run()) != nil else { return false }
        done.wait()
        return true
    }
}
