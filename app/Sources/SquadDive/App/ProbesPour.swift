import AppKit
import ScreenCaptureKit
import SwiftUI

/// `--demo-pour` (scratch SQUADDIVE_DATA_DIR only): opens and closes the talk box, a voice pill that becomes an agent's pill, and the
/// main window from the dock, over a backdrop, and films it into ui-shots/pour-light or -dark. No model runs and no microphone.
extension UIDemo {
    static func pour() async {
        let env = ProcessInfo.processInfo.environment
        guard env["SQUADDIVE_DATA_DIR"] != nil, let screen = NSScreen.main else { print("pour needs a scratch SQUADDIVE_DATA_DIR"); return }
        let dark = env["SQUADDIVE_DEMO_MODES"] == "dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/pour-\(dark ? "dark" : "light")", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The dock remembers where it is; put that back afterwards.
        let keys = ["dock.edge", "dock.vertical", "dock.anchorX", "dock.anchorY", "dock.hidden"], before = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, before) { UserDefaults.standard.set(v, forKey: k) } }

        let backdrop = showBackdrop()
        defer { backdrop.close() }
        Extensions.importsClaudeSkills = false
        DashboardGreeting.nameOverride = "Alex"
        Crew.shared.load(); Dashboard.shared.load()
        let crew = Crew.shared, maya = crew.agent(named: "maya") ?? crew.chief, session = crew.session(for: maya)
        let dock = DockController(), bar = CommandBarController(), hud = HUDController(), chat = ChatWindowController.shared
        Pour.shared.spout = { dock.spout($0) }
        Pour.shared.dockWindow = { dock.panel.windowNumber }
        dock.snap(to: .right); dock.show()
        try? await Task.sleep(for: .seconds(1.2))

        let steps: [(Double, () -> Void)] = [
            (0.3, { bar.show(target: maya) }), (1.5, { bar.hide() }),
            (2.3, { VoiceEngine.shared.state = .listening }),
            (3.5, {
                VoiceEngine.shared.state = .idle
                session.steps = [Step(icon: "doc.text", title: "Read Order_Form.pdf · p.2", state: .running)]
                session.phase = .acting; session.hudVisible = true
            }),
            (4.9, { session.phase = .idle; session.steps = []; session.hudVisible = false }),
            (5.8, { chat.pour(from: "tool.tasks") { $0.go(.tasks) } }), (7.2, { chat.close() }),
            (8.1, { bar.show() }), (8.4, { bar.hide() }),       // turns around on its way
        ]
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
              let app = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) else { print("screen not found"); return }
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = 1280; cfg.height = Int(1280 * screen.frame.height / screen.frame.width); cfg.showsCursor = false
        let t0 = Date()
        var next = 0, count = 0, slow: [String] = [], last = Date()
        // How long the main thread is ever held up: a hitch the eye would see.
        let beat = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in MainActor.assumeIsolated {
            let held = Date().timeIntervalSince(last)
            if held > 0.03 { slow.append(String(format: "%.2f s: %.0f ms", last.timeIntervalSince(t0), held * 1000)) }
            last = Date()
        } }
        RunLoop.main.add(beat, forMode: .common)
        while Date().timeIntervalSince(t0) < 9.2 {
            let t = Date().timeIntervalSince(t0)
            while next < steps.count, steps[next].0 <= t { steps[next].1(); next += 1 }
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                count += 1
                let url = dir.appendingPathComponent(String(format: "f%05d.jpg", Int(t * 1000)))
                Task.detached { try? NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.92])?.write(to: url) }
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        beat.invalidate()
        withExtendedLifetime(hud) {}
        dock.hide()
        try? await Task.sleep(for: .seconds(0.6))
        print("dir \(dir.path)\n\(count) pictures in 9.2 s, held up: \(slow.isEmpty ? "never" : slow.joined(separator: ", "))")
    }
}
