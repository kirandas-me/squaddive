import Foundation

enum Shell {
    struct Result { let exitCode: Int32; let output: String; let ms: Int; let timedOut: Bool }

    /// Runs a command with the user's login shell environment. Output is capped so it can't flood the model's context.
    static func run(_ command: String, timeout: TimeInterval = 60, cwd: String? = nil,
                    env: [String: String] = [:], sandbox: Sandbox.Level = .off) async -> Result {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let t0 = Date()
                let p = Process()
                let dir = cwd ?? NSHomeDirectory()
                let (exe, args) = Sandbox.command(command, level: sandbox, cwd: dir)
                p.executableURL = exe
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: dir)
                if !env.isEmpty { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                var data = Data()
                let lock = NSLock()
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let chunk = h.availableData
                    lock.lock(); if data.count < 2_000_000 { data.append(chunk) }; lock.unlock()
                }
                var timedOut = false
                do { try p.run() } catch {
                    cont.resume(returning: Result(exitCode: -1, output: "Failed to start: \(error)", ms: 0, timedOut: false))
                    return
                }
                let deadline = DispatchTime.now() + timeout
                let group = DispatchGroup(); group.enter()
                DispatchQueue.global().async { p.waitUntilExit(); group.leave() }
                if group.wait(timeout: deadline) == .timedOut {
                    timedOut = true
                    p.terminate()
                    _ = group.wait(timeout: .now() + 2)
                }
                pipe.fileHandleForReading.readabilityHandler = nil
                lock.lock()
                data.append(pipe.fileHandleForReading.readDataToEndOfFile())
                var out = String(decoding: data, as: UTF8.self)
                lock.unlock()
                if out.count > 20_000 {
                    out = String(out.prefix(12_000)) + "\n…[\(out.count - 20_000) chars truncated]…\n" + String(out.suffix(8_000))
                }
                cont.resume(returning: Result(exitCode: timedOut ? -9 : p.terminationStatus, output: out,
                                              ms: Int(Date().timeIntervalSince(t0) * 1000), timedOut: timedOut))
            }
        }
    }
}
