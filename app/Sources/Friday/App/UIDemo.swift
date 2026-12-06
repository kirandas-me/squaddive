import AppKit
import ScreenCaptureKit

/// `Friday --demo-ui`: puts each surface on screen in each state with sample data and saves crisp PNGs of
/// just those panels to ~/.friday/ui-shots/. Used to review the visual design without driving the UI by hand.
@MainActor
enum UIDemo {
    static func run() async {
        let dir = Brand.dataDir.appendingPathComponent("ui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let session = AgentSession()
        let bar = CommandBarController(session: session)
        let pill = StatusPillController(session: session)
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func shot(_ rect: NSRect, _ name: String) async {
            do { try await capture(rect, to: dir.appendingPathComponent(name)); print("saved \(name)") }
            catch { print("capture \(name) failed: \(error.localizedDescription)") }
            fflush(stdout)
        }

        bar.show(); await wait(1.0)
        await shot(bar.frame, "1-command-bar.png")
        bar.text = "Book a table for 4 at Nopa, Friday 7pm"; await wait(0.5)
        await shot(bar.frame, "2-command-bar-typed.png")
        bar.hide(); await wait(0.4)

        session.lastCommand = "Pull the Q4 numbers from Numbers and email Jake a summary"
        session.steps = [
            Step(icon: "applescript", title: "AppleScript · tell application \"Numbers\" · 84 ms", state: .ok, ms: 84),
            Step(icon: "eye", title: "Read UI · Mail — window — 41 elements in 38 ms", state: .ok, ms: 38),
            Step(icon: "hand.tap", title: "Drafting email to Jake Moreno…", state: .running),
        ]
        session.phase = .acting; pill.phaseChanged(.acting); await wait(1.3)
        await shot(pill.frame, "3-hud-working.png")
        pill.hovering = true; await wait(0.7)
        await shot(pill.frame, "4-hud-hover.png")
        pill.hovering = false

        session.approval = Approval(title: "Send email to Jake Moreno",
                                    detail: "To: jake@example.com\nSubject: Q4 numbers\n\nHi Jake, Q4 revenue closed at $1.42M (+18% QoQ). Deck attached.")
        session.phase = .awaitingApproval; pill.phaseChanged(.awaitingApproval); await wait(1.0)
        await shot(pill.frame, "5-hud-approval.png")

        session.approval = nil
        session.steps[2].state = .ok; session.steps[2].ms = 412; session.steps[2].title = "Sent email to Jake Moreno"
        session.finalText = "Sent Jake the Q4 summary with Q4_Deck.pdf attached. Revenue $1.42M, up 18% QoQ."
        session.costUSD = 0.021
        session.phase = .done; pill.phaseChanged(.done); await wait(1.0)
        await shot(pill.frame, "6-hud-done.png")
        pill.hide()

        let settings = SettingsWindowController()
        settings.show(); await wait(1.2)
        if let f = settings.frame { await shot(f, "7-settings.png") }
        settings.close()
        print("dir \(dir.path)")
    }

    private static func capture(_ rect: NSRect, to url: URL) async throws {
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main!
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let r = rect.insetBy(dx: -12, dy: -12).intersection(screen.frame)
        let local = CGRect(x: r.minX - screen.frame.minX, y: screen.frame.maxY - r.maxY, width: r.width, height: r.height)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = local
        cfg.width = Int(local.width * screen.backingScaleFactor)
        cfg.height = Int(local.height * screen.backingScaleFactor)
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
        try png?.write(to: url)
    }
}
