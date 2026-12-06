import AppKit

/// `Friday --run "<command>"`: runs one agent task without UI and prints a timed trace.
/// Approvals are declined automatically (safe default); use it for testing and scripting.
@MainActor
enum Headless {
    static func run(_ command: String) async {
        func out(_ s: String) { print(s); fflush(stdout) }
        let session = AgentSession()
        let t0 = Date()
        var printed = 0
        out("▶︎ \(command)   [model=\(Settings.shared.model) effort=\(Settings.shared.effort) trust=\(Settings.shared.trust.rawValue)]")
        let autoApprove = ProcessInfo.processInfo.environment["FRIDAY_HEADLESS_APPROVE"] == "1"
        session.run(command)
        while session.isBusy || session.phase == .idle {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if session.phase == .awaitingApproval, let a = session.approval {
                out(String(format: "%6.2fs  ⚠︎ approval requested: %@ — %@ → %@ (headless)", Date().timeIntervalSince(t0), a.title,
                           String(a.detail.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(160)), autoApprove ? "approved" : "declined"))
                session.resolveApproval(autoApprove)
            }
            while printed < session.steps.count, session.steps[printed].state != .running {
                let s = session.steps[printed]
                let mark = s.state == .ok ? "✓" : s.state == .failed ? "✗" : "⛔︎"
                out(String(format: "%6.2fs  %@ %@%@", Date().timeIntervalSince(t0), mark, s.title, s.ms.map { "  (\($0) ms)" } ?? ""))
                printed += 1
            }
            if Date().timeIntervalSince(t0) > 600 { session.cancel(); break }
        }
        while printed < session.steps.count {
            let s = session.steps[printed]; out("        · \(s.title)"); printed += 1
        }
        out(String(format: "%6.2fs  ■ %@ — %@", Date().timeIntervalSince(t0), session.phase == .done ? "DONE" : "FAILED", session.finalText))
        out(String(format: "cost ≈ $%.4f", session.costUSD))
    }
}
