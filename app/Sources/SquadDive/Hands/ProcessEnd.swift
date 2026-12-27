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

    /// Ends the program and whatever it started: a shell that is told to stop leaves its commands running. Foundation gives a
    /// program a process group of its own, so what it started and left behind is found too. What doesn't listen is killed.
    func endAll() {
        guard isRunning else { return }
        let root = processIdentifier, ours = Running.under(root, in: Running.all())
        // The program itself first: a script must not go on with its next line when the one it is at has ended.
        for r in ours { kill(r.pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            let now = Running.all()
            let left = Set(ours.filter(now.contains)).union(now.filter { r in r.group == root && ours.contains { $0.group == root } })
            for r in left { kill(r.pid, SIGKILL) }
        }
    }

    /// A program as the system lists it. With its start time, so a number that has been given to another one isn't mistaken for it.
    struct Running: Hashable {
        let pid: pid_t, parent: pid_t, group: pid_t, started: Int64

        static func all() -> [Running] {
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL], size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
            // Some may start between the two calls.
            var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
            size = list.count * MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [] }
            return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map { p in
                let t = p.kp_proc.p_un.__p_starttime
                return Running(pid: p.kp_proc.p_pid, parent: p.kp_eproc.e_ppid, group: p.kp_eproc.e_pgid, started: Int64(t.tv_sec) * 1_000_000 + Int64(t.tv_usec))
            }
        }

        /// The program, what it started, what those started, and the rest of its group. Never anything of our own group.
        static func under(_ root: pid_t, in all: [Running], own: pid_t = getpgrp()) -> [Running] {
            guard let first = all.first(where: { $0.pid == root }) else { return [] }
            var out = [first], next = 0
            while next < out.count {
                let at = out[next]; next += 1
                out += all.filter { r in r.parent == at.pid && !out.contains { $0.pid == r.pid } }
            }
            if first.group == root, root != own { out += all.filter { r in r.group == root && !out.contains { $0.pid == r.pid } } }
            return out.filter { $0.pid > 1 && $0.pid != getpid() }
        }
    }
}
