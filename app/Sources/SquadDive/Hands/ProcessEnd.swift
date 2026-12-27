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

    /// Runs the program and returns what it printed, or nil when it couldn't be started or took longer than `limit` seconds,
    /// and then it's stopped. For short lookups on the main thread: a service that doesn't answer must not freeze the app.
    /// The output is read while the program runs, because a full pipe would keep it from ever ending.
    func output(limit: TimeInterval) -> String? {
        final class Box: @unchecked Sendable { var data = Data() }   // read only after `read` was signalled
        let pipe = Pipe(), box = Box(), read = DispatchSemaphore(value: 0)
        standardOutput = pipe
        guard (try? run()) != nil else { return nil }
        // A thread of its own, so it also gets its turn when every shared one is busy.
        Thread.detachNewThread {
            box.data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            read.signal()
        }
        guard read.wait(timeout: .now() + limit) == .success else { terminate(); return nil }
        return String(decoding: box.data, as: UTF8.self)
    }
}
