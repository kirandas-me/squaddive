import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let args = CommandLine.arguments
    if args.contains("--selftest") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await SelfTest.run()
            exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(where: { $0 == "--run" || $0 == "--goal" }), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        _ = WorldState.shared
        let goal = args[i] == "--goal"
        Task { @MainActor in
            await Headless.run(args[(i + 1)...].joined(separator: " "), goal: goal)
            exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                let t0 = Date()
                VoiceEngine.shared.preload()
                let r = try await VoiceEngine.shared.transcribeFile(URL(fileURLWithPath: args[i + 1]))
                print(String(format: "load+transcribe %.1fs, transcribe %d ms → %@", Date().timeIntervalSince(t0), r.ms, r.text))
                let (agent, rest) = Crew.shared.agents.isEmpty ? ({ Crew.shared.load(); return Crew.shared.route(r.text) }()) : Crew.shared.route(r.text)
                print("routed → \(agent.name): \(rest)")
            } catch { print("transcribe failed: \(error)") }
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--demo-ui") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await UIDemo.run()
            exit(0)
        }
        app.run()
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
    app.run()
}
