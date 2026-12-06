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
    if let i = args.firstIndex(of: "--run"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        _ = WorldState.shared
        Task { @MainActor in
            await Headless.run(args[(i + 1)...].joined(separator: " "))
            exit(0)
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
