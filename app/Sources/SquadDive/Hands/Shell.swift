import Foundation

enum Shell {
    struct Result { let exitCode: Int32; let output: String; let ms: Int; let timedOut: Bool }

    /// Runs a command with the user's login shell environment. Output is capped so it can't flood the model's context.
    /// When whoever asked for it is stopped, or it takes too long, it ends together with everything it started.
    static func run(_ command: String, timeout: TimeInterval = 60, cwd: String? = nil,
                    env: [String: String] = [:], sandbox: Sandbox.Level = .off) async -> Result {
        // Widgets, watches and hooks run scripts too, not only the shell tool.
        if let why = PrivateApps.refusal(script: command) { return Result(exitCode: -1, output: "Not run: \(why).", ms: 0, timedOut: false) }
        let dir = cwd ?? NSHomeDirectory()
        guard let (exe, args) = Sandbox.command(command, level: sandbox, cwd: dir) else { return Result(exitCode: -1, output: Sandbox.unavailable, ms: 0, timedOut: false) }
        let leash = Leash()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    let t0 = Date()
                    let p = Process()
                    p.executableURL = exe
                    p.arguments = args
                    p.currentDirectoryURL = URL(fileURLWithPath: dir)
                    if !env.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
                    let pipe = Pipe()
                    p.standardOutput = pipe
                    p.standardError = pipe
                    p.standardInput = FileHandle.nullDevice
                    var data = Data()
                    var eof = false
                    let lock = NSLock()
                    pipe.fileHandleForReading.readabilityHandler = { h in
                        let chunk = h.availableData
                        lock.lock(); if chunk.isEmpty { eof = true } else if data.count < 2_000_000 { data.append(chunk) }; lock.unlock()
                    }
                    var timedOut = false
                    let ended = p.ended()
                    do { try leash.run(p) } catch {
                        cont.resume(returning: Result(exitCode: -1, output: leash.isCut ? "Stopped before it started." : "Failed to start: \(error)", ms: 0, timedOut: false))
                        return
                    }
                    if ended.wait(timeout: .now() + timeout) == .timedOut {
                        timedOut = true
                        p.endAll()
                        _ = ended.wait(timeout: .now() + 2)
                    }
                    // Wait briefly for the last output. A background child (`cmd &`) can keep the pipe open forever,
                    // so don't read to end-of-file: take what has arrived and move on.
                    let drainUntil = Date().addingTimeInterval(0.15)
                    while !lock.withLock({ eof }), Date() < drainUntil { usleep(5_000) }
                    pipe.fileHandleForReading.readabilityHandler = nil
                    var out = lock.withLock { String(decoding: data, as: UTF8.self) }
                    if out.count > 20_000 {
                        out = String(out.prefix(12_000)) + "\n…[\(out.count - 20_000) chars truncated]…\n" + String(out.suffix(8_000))
                    }
                    cont.resume(returning: Result(exitCode: timedOut ? -9 : p.terminationStatus, output: out,
                                                  ms: Int(Date().timeIntervalSince(t0) * 1000), timedOut: timedOut))
                }
            }
        } onCancel: { leash.end() }
    }
}
