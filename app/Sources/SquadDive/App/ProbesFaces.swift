import AppKit
import ScreenCaptureKit
import SwiftUI

/// `--demo-faces` (scratch SQUADDIVE_DATA_DIR only): four agents start and stop working in a small window, which is filmed into
/// ui-shots/faces, one picture per moment, named after its milliseconds. Shows the letters turning into the orb and back.
extension UIDemo {
    @MainActor final class FacesModel: ObservableObject {
        @Published var phases: [String: AgentSession.Phase] = [:]
    }

    struct FacesStage: View {
        @ObservedObject var model: FacesModel
        let agents: [AgentProfile]
        var body: some View {
            VStack(spacing: 26) {
                ForEach([56, 40, 24] as [CGFloat], id: \.self) { size in
                    HStack(spacing: 0) {
                        ForEach(agents) { a in
                            AgentAvatar(agent: a, phase: model.phases[a.id] ?? .idle, size: size, orbMotion: size >= 40).frame(width: 96)
                        }
                    }
                }
            }
            .frame(width: 420, height: 250)
            .background(DS.page)
        }
    }

    static func faces() async {
        guard ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("faces needs a scratch SQUADDIVE_DATA_DIR"); return }
        let dark = ProcessInfo.processInfo.environment["SQUADDIVE_DEMO_MODES"] == "dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let dir = Brand.dataDir.appendingPathComponent("ui-shots/faces-\(dark ? "dark" : "light")", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let agents = [("SquadDive", "#559CFF"), ("Atlas", "#4BE3A0"), ("Iris", "#FF9F45"), ("Maya", "#B57CFF")].map {
            AgentProfile(id: $0.0, name: $0.0, color: $0.1, icon: "circle", role: "")
        }
        let model = FacesModel()
        let w = NSWindow(contentRect: NSRect(x: 200, y: 300, width: 420, height: 250), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.contentView = NSHostingView(rootView: FacesStage(model: model, agents: agents))
        w.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(0.5))
        let steps: [(Double, String, AgentSession.Phase)] = [
            (0.4, "Maya", .thinking), (0.7, "Iris", .acting), (1.0, "Atlas", .thinking), (1.4, "SquadDive", .acting), (2.3, "Maya", .acting),
            (3.2, "Iris", .awaitingApproval), (3.4, "Atlas", .done), (3.8, "SquadDive", .done), (4.1, "Maya", .done),
            (4.4, "Iris", .acting), (4.7, "Iris", .done),   // turns around in the air
        ]
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let target = content.windows.first(where: { $0.windowID == CGWindowID(w.windowNumber) }) else { print("window not found"); return }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(420 * w.backingScaleFactor); cfg.height = Int(250 * w.backingScaleFactor); cfg.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: target), t0 = Date()
        var next = 0, shots: [(Int, CGImage)] = []
        while Date().timeIntervalSince(t0) < 6 {
            let t = Date().timeIntervalSince(t0)
            while next < steps.count, steps[next].0 <= t { model.phases[steps[next].1] = steps[next].2; next += 1 }
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { shots.append((Int(t * 1000), img)) }
            try? await Task.sleep(for: .milliseconds(8))
        }
        for (ms, img) in shots {
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(String(format: "f%05d.png", ms)))
        }
        w.close()
        // The same faces as a Retina display shows them, at rest and at work.
        for (name, phases) in [("rest", [:]), ("work", ["SquadDive": .acting, "Atlas": .thinking, "Iris": .awaitingApproval, "Maya": .thinking])] as [(String, [String: AgentSession.Phase])] {
            let still = FacesModel(); still.phases = phases
            let r = ImageRenderer(content: FacesStage(model: still, agents: agents).environment(\.displayScale, 2).environment(\.colorScheme, dark ? .dark : .light))
            r.scale = 2
            if let img = r.cgImage { try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("retina-\(name).png")) }
        }
        print("dir \(dir.path)\n\(shots.count) pictures in 6 s")
    }
}
