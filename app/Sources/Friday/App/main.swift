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
    if args.contains("--browser-probe") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            guard let t = Browser.target(nil) else { print("no browser running"); exit(0) }
            print("browser: \(t.name)")
            print("tabs:\n" + Browser.tabs(t, action: "list", index: nil, url: nil).0.split(separator: "\n").prefix(6).joined(separator: "\n"))
            let (title, ok) = Browser.js(t, "return document.title + ' | ' + document.querySelectorAll('a').length + ' links'")
            print("js ok=\(ok): \(title.prefix(300))")
            if ok {
                let t0 = Date()
                let (page, _) = Browser.read(t, maxChars: 600)
                print(String(format: "read in %.0f ms, %d elements:", Date().timeIntervalSince(t0) * 1000, Browser.lastLabels.count))
                print(page.components(separatedBy: "\n").prefix(14).joined(separator: "\n"))
                print("…\n" + page.components(separatedBy: "--- ELEMENTS ---").last!.split(separator: "\n").prefix(8).joined(separator: "\n"))
            }
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--agent-browser-probe") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let b = AgentBrowser.shared
            var t0 = Date()
            print("navigate:", await b.navigate("https://example.com"), String(format: "%.0f ms", Date().timeIntervalSince(t0) * 1000))
            t0 = Date()
            let (page, ok) = await b.read(maxChars: 400)
            print("read ok=\(ok) \(String(format: "%.0f ms", Date().timeIntervalSince(t0) * 1000)):\n" + page.prefix(700))
            print("js:", await b.js("return await Promise.resolve(document.links.length + ' links')"))
            let (shot, err) = await b.screenshot(fullPage: false)
            print("screenshot:", shot.map { "\($0.count) b64 chars" } ?? err)
            print("pdf:", await b.pdf(to: NSTemporaryDirectory() + "friday-probe.pdf"))
            print("act click [1]:", await b.act(id: 1, action: "click", value: nil))
            await b.waitForLoad()
            print("after click:", await b.js("return location.href"))
            print(await b.tabs(action: "list", index: nil, url: nil).0)
            await b.shutdown()
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--dream") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            Extensions.shared.reload(); Crew.shared.load(); MemoryStore.shared.start()
            print(await MemoryStore.shared.dream())
            print("core memory:\n" + MemoryStore.shared.coreMemory)
            print("graph: \(MemoryStore.shared.nodes.count) nodes, \(MemoryStore.shared.edges.count) edges")
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--say"), i + 1 < args.count {
        // --say "<text>" [--voice en_us_Zoey] [--out file.wav]: render with the neural voice and report timing.
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            if let v = args.firstIndex(of: "--voice"), v + 1 < args.count { Settings.shared.ttsVoice = args[v + 1] }
            let out = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
                ?? Brand.dataDir.appendingPathComponent("say.wav")
            Speaker.shared.preload()
            print(await Speaker.shared.renderToFile(args[i + 1], url: out))
            print("wrote \(out.path)")
            fflush(stdout); exit(0)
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
