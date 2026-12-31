import SwiftUI
import AppKit

// Writing to a pipe whose reader has exited (an MCP server or CLI that crashed) must fail with an error,
// not kill the app with SIGPIPE.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.contains("--mcp") { MCPServer.run() }
if CommandLine.arguments.contains("--doctor") { Doctor.answerForItself() }
if CommandLine.arguments.dropFirst().first == ScriptRunner.flag { MainActor.assumeIsolated { ScriptRunner.serve(CommandLine.arguments.dropFirst(2).first) } }

// Letters as thin as they were drawn: on a normal-density display macOS otherwise thickens them, most of all light ones on dark.
if UserDefaults.standard.object(forKey: "AppleFontSmoothing") == nil { UserDefaults.standard.set(0, forKey: "AppleFontSmoothing") }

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
    if args.contains("--doctor") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in await Doctor.main(json: args.contains("--json")) }
        app.run()
    }
    if args.contains("--update-probe") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await Headless.updateProbe() }
        app.run()
    }
    if args.contains("--serve") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await Headless.serve() }
        app.run()
    }
    if args.contains("--browser-probe") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            guard let t = Browser.target(nil) else { print("no browser running"); exit(0) }
            print("browser: \(t.name)")
            print("tabs:\n" + (await Browser.tabs(t, action: "list", index: nil, url: nil)).0.split(separator: "\n").prefix(6).joined(separator: "\n"))
            let (title, ok) = await Browser.js(t, "return document.title + ' | ' + document.querySelectorAll('a').length + ' links'")
            print("js ok=\(ok): \(title.prefix(300))")
            if ok {
                let t0 = Date()
                let (page, _) = await Browser.read(t, maxChars: 600)
                print(String(format: "read in %.0f ms, %d elements:", Date().timeIntervalSince(t0) * 1000, Browser.lastLabels.count))
                print(page.components(separatedBy: "\n").prefix(14).joined(separator: "\n"))
                print("…\n" + page.components(separatedBy: "--- ELEMENTS ---").last!.split(separator: "\n").prefix(8).joined(separator: "\n"))
            }
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--worker-probe") {
        app.setActivationPolicy(.prohibited)
        let engine = i + 1 < args.count ? args[i + 1] : "claude"
        Task { @MainActor in
            print("available:", Workers.available)
            guard let e = Workers.find(engine) else { print("\(engine) not found"); exit(1) }
            let dir = NSTemporaryDirectory() + "squaddive-worker-probe"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? "def add(a, b):\n    return a - b\n".write(toFile: dir + "/calc.py", atomically: true, encoding: .utf8)
            let t0 = Date()
            let (out, ok) = await Workers.run(engine: e, task: "Read calc.py and say in one sentence what bug it has. Do not edit anything.",
                                              cwd: dir, edit: false, model: nil) { print("  ·", $0) }
            print(String(format: "ok=%@ in %.1fs:\n%@", ok ? "true" : "false", Date().timeIntervalSince(t0), String(out.prefix(600))))
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--catalog-probe") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            Extensions.shared.reload()
            let c = Catalog.shared
            let t0 = Date()
            await c.refreshPlugins(); print("plugins: \(c.plugins.count) in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s; kinds: \(Dictionary(grouping: c.plugins, by: { $0.source["kind"] ?? "" }).mapValues(\.count))")
            await c.searchMCP("weather"); print("registry 'weather': \(c.mcpResults.count) → " + c.mcpResults.prefix(4).map { "\($0.name) [\($0.config.command ?? $0.config.url ?? "")] inputs=\($0.inputs.map(\.key)) picture=\($0.icon != nil)" }.joined(separator: " | "))
            // Services that sign in from the browser: do they say how, and let an app register itself? (Reads their public description only.)
            await withTaskGroup(of: String?.self) { g in
                for k in Connector.all where k.auth == .browser {
                    guard let u = k.url.flatMap(URL.init) else { continue }
                    g.addTask {
                        do {
                            let p = try await MCPAuth.provider(for: u)
                            return p.registration == nil ? "\(k.id): no way to register an app" : p.issuer == nil ? "\(k.id): no sign-in description, guessing \(p.authorize)" : nil
                        } catch { return "\(k.id): \(error.localizedDescription)" }
                    }
                }
                var odd: [String] = []
                for await r in g { if let r { odd.append(r) } }
                print("browser sign-in: \(Connector.all.filter { $0.auth == .browser }.count) services, \(odd.count) odd" + odd.sorted().map { "\n  " + $0 }.joined())
            }
            // Services that need nothing: really connect.
            await withTaskGroup(of: String.self) { g in
                for k in Connector.all where k.auth == .open && k.url != nil {
                    g.addTask { @MainActor in
                        let failure = await Connections.shared.connect(k)
                        return "  \(k.id): " + (failure ?? "\(MCPHub.shared.clients[k.id]?.tools.count ?? 0) tools")
                    }
                }
                print("open services:"); for await r in g { print(r) }
            }
            await c.searchSkills("spreadsheet"); print("skills.sh 'spreadsheet': \(c.foundSkills.count) → " + c.foundSkills.prefix(4).map(\.id).joined(separator: ", "))
            for s in PopularSkill.all.filter({ ["xlsx", "grill-me"].contains($0.name) }) {
                let t1 = Date(), text = await c.preview(s.name, from: s.repo, path: s.path), (err, w) = await c.installSkill(s.name, from: s.repo, path: s.path)
                print("skill \(s.name): preview \(text?.count ?? 0) characters, install \(err ?? "ok") with \(w.count) warnings in \(String(format: "%.1f", Date().timeIntervalSince(t1)))s")
            }
            if let p = c.plugins.first(where: { $0.source["kind"] == "path" && $0.name == "agent-sdk-dev" }) {
                let tmpName = p.name
                let (err, w) = await c.install(p); print("install plugin \(tmpName): err=\(err ?? "none") warnings=\(w.count) skills now=\(Extensions.shared.skills.filter { $0.source == "plugin:\(tmpName)" }.map(\.name))")
                if let inst = Extensions.shared.plugins.first(where: { $0.name == tmpName }) { Extensions.shared.uninstallPlugin(inst); print("uninstalled") }
            }
            exit(0)
        }
        app.run()
    }
    if args.contains("--compaction-probe") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            guard let key = Settings.shared.apiKey else { print("no key"); exit(1) }
            // ~170K tokens of filler with one fact buried early, then a question about it.
            var lines: [String] = ["Remember this: the vault code is 4417-AZURE."]
            for i in 0..<9000 { lines.append("Log line \(i): sensor \(i % 37) reported value \(i * 7 % 1000) at tick \(i * 3).") }
            var messages: [[String: Any]] = [["role": "user", "content": lines.joined(separator: "\n") + "\n\nReply with just: noted."]]
            let client = AnthropicClient()
            for turn in 1...2 {
                let body: [String: Any] = ["model": "claude-haiku-5-5", "max_tokens": 4000, "messages": messages]
                do {
                    let t0 = Date()
                    let r = try await client.stream(body, apiKey: key) { ev in if case .compacting = ev { print("  · compaction block started") } }
                    let content = r["content"] as? [[String: Any]] ?? []
                    let types = content.map { $0["type"] as? String ?? "?" }
                    let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                    let u = r["usage"] as? [String: Any] ?? [:]
                    print(String(format: "turn %d (%.1fs): blocks=%@ stop=%@ in=%@ out=%@ compaction=%@", turn, Date().timeIntervalSince(t0),
                                 types.description, r["stop_reason"] as? String ?? "", "\(u["input_tokens"] ?? 0)", "\(u["output_tokens"] ?? 0)",
                                 client.useCompaction ? "on" : "OFF"))
                    print("  text:", text.prefix(200))
                    if let c = content.first(where: { $0["type"] as? String == "compaction" }) {
                        print("  compaction summary chars:", ((c["content"] as? String) ?? "").count)
                    }
                    messages.append(["role": "assistant", "content": content])
                    messages.append(["role": "user", "content": "What is the vault code? Answer with the code only."])
                } catch { print("error:", error.localizedDescription); break }
            }
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--resume-interrupted") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in await Headless.resumeInterrupted(); exit(0) }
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
            print("pdf:", await b.pdf(to: NSTemporaryDirectory() + "squaddive-probe.pdf"))
            print("act click [1]:", await b.act(id: 1, action: "click", value: nil))
            await b.waitForLoad()
            print("after click:", await b.js("return location.href"))
            print(await b.tabs(action: "list", index: nil, url: nil).0)
            // Another agent's page stays open when this one shows and hides the browser, and an address keeps its last part.
            let other = Hand(key: "probe-other", agentID: "other", name: "Other", color: "#fff")
            await Hand.$current.withValue(other) { print("other opens:", await b.tabs(action: "open", index: nil, url: "https://example.com/?q=a b#part")) }
            // Typing takes the place of what a line said, also where the page swaps the field for another one on a click.
            await Hand.$current.withValue(other) {
                _ = await b.js("document.body.innerHTML='<input id=a value=Edmonton><input id=c value=Edmonton><input id=d><textarea id=t>One.</textarea>'; var a=document.getElementById('a'); a.onclick=function(){ setTimeout(function(){ var n=document.createElement('input'); n.id='b'; n.value=a.value; a.after(n); n.focus(); }, 40); }; return 'ok'")
                _ = await b.read(maxChars: 400)
                for (id, text) in [("a", "Toronto"), ("c", "Toronto"), ("d", "Toronto"), ("t", " Two.")] {
                    let n = Int(await b.js("return document.getElementById('\(id)').getAttribute('data-squaddive-id')").0) ?? 0
                    _ = await b.act(id: n, action: "type", value: text)
                }
                print("typed:", await b.js("return ['b','c','d','t'].map(function(i){return document.getElementById(i).value}).join('|')"), "(Toronto|Toronto|Toronto|One. Two.)")
            }
            if args.contains("--press") { await Probes.pressInBrowser(b, other) }
            if args.contains("--show") {
                print("show:", await b.tabs(action: "show", index: nil, url: nil), "headless:", b.headless)
                await Hand.$current.withValue(other) { print("other is still at:", await b.js("return location.href")) }
                print("hide:", await b.tabs(action: "hide", index: nil, url: nil), "headless:", b.headless)
            }
            await Hand.$current.withValue(other) { print("other is still at:", await b.js("return location.href")) }
            if args.contains("--leave") { print("left running, hidden: \(b.headless)"); fflush(stdout); exit(0) }
            if args.contains("--quit") { b.quit(); try? await Task.sleep(nanoseconds: 2_000_000_000); print("still running after quit: \(await b.isRunning)"); fflush(stdout); exit(0) }
            await b.shutdown()
            print("still running: \(await b.isRunning)")
            fflush(stdout); exit(0)
        }
        app.run()
    }
    for (flag, probe) in [("--vault-probe", Probes.vault), ("--sandbox-probe", { print(await SelfTest.sandbox(apps: false) ? "sandbox holds" : "sandbox FAILED"); fflush(stdout) }), ("--gateway-probe", Probes.gateway), ("--prompt-check", Probes.prompts), ("--key-probe", Probes.keys), ("--personal-probe", Probes.personal), ("--live-personal-probe", Probes.livePersonal), ("--wake-probe", Probes.wake), ("--render-probe", Probes.render), ("--connect-probe", Probes.connect), ("--capture-probe", Probes.capture), ("--index-probe", Probes.personalIndex), ("--proactive-probe", Probes.proactive), ("--second-look-probe", Probes.secondLook), ("--away-probe", Probes.away), ("--teach-probe", Probes.demonstration), ("--local-probe", Probes.localModel), ("--audit-probe", Probes.audit), ("--api-probe", Probes.api), ("--personality-probe", Probes.personality), ("--briefing-probe", Probes.liveBriefing), ("--google-probe", Probes.google), ("--team-probe", Probes.team), ("--openai-probe", Probes.openAI), ("--codex-plan-probe", Probes.codexPlan), ("--models-probe", Probes.models), ("--files-probe", Probes.files), ("--files-backfill-probe", Probes.filesBackfill), ("--reference-probe", Probes.reference), ("--hands-probe", Probes.hands), ("--aside-probe", Probes.aside), ("--caret-probe", Probes.caret), ("--cursors-probe", Probes.cursors), ("--windows-probe", Probes.windows), ("--alongside-probe", Probes.alongside), ("--window-keys-probe", Probes.windowKeys), ("--together-probe", Probes.together), ("--showcase-probe", Probes.showcase), ("--drops-probe", Probes.drops), ("--learn-film", Probes.learnFilm), ("--web-film", Probes.webFilm), ("--this-run", Probes.thisRun), ("--same-tab", Probes.sameTab), ("--clipboard", Probes.clipboard), ("--steps-probe", Probes.steps), ("--parallel-probe", Probes.parallel), ("--group-probe", Probes.group), ("--squad-voice-probe", Probes.squadVoice), ("--widgets-probe", Probes.widgets), ("--canvas-probe", Probes.canvas), ("--stop-probe", Probes.stopping), ("--stream-probe", Probes.stream)] where args.contains(flag) {
        app.setActivationPolicy(flag == "--aside-probe" ? .accessory : .prohibited)
        Task { @MainActor in await probe(); exit(0) }
        app.run()
    }
    if let i = args.firstIndex(of: "--typing-desk"), i + 1 < args.count {
        app.setActivationPolicy(.regular)
        Probes.typingDesk(URL(fileURLWithPath: args[i + 1]))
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
        // --say "<text>" [--voice en_us_Zoey | kokoro:af_heart | system:] [--out file.wav]: render with the voice a reply would get and report timing.
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let voice = args.firstIndex(of: "--voice").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            let out = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
                ?? Brand.dataDir.appendingPathComponent("say.wav")
            print(await Speaker.shared.renderToFile(args[i + 1], url: out, voice: voice))
            print("wrote \(out.path)")
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--bench-live"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            print(await LiveListener.benchmark(URL(fileURLWithPath: args[i + 1])))
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if args.contains("--bench-instant") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            print(await LiveInstant.benchmark())
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {
        // --transcribe <file> [--language fr] [--engine parakeet|apple|qwen|gemini]
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                let t0 = Date()
                func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
                Crew.shared.load()
                let r = try await VoiceEngine.shared.transcribeFile(URL(fileURLWithPath: args[i + 1]), language: option("--language"), by: option("--engine").flatMap(HearingEngine.init) ?? .parakeet)
                print(String(format: "load+transcribe %.1fs, transcribe %d ms → %@", Date().timeIntervalSince(t0), r.ms, r.text))
                let (agent, rest) = Crew.shared.route(r.text)
                print("routed → \(agent.name): \(rest)")
                if agent.isChief, let c = LiveInstant.command(for: rest, spoken: true) { print("instant → \(c.steps)") }
            } catch { print("transcribe failed: \(error)") }
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--voices-probe"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in await SpeechProbe.voices(URL(fileURLWithPath: args[i + 1], isDirectory: true)); fflush(stdout); exit(0) }
        app.run()
    }
    if let i = args.firstIndex(of: "--gemma-get"), i + 1 < args.count {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await SpeechProbe.gemma(args[i + 1], cancelAt: args.firstIndex(of: "--cancel-at").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil })
            fflush(stdout); exit(0)
        }
        app.run()
    }
    for flag in ["--speech-get", "--speech-remove"] {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { continue }
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await SpeechProbe.run(args[i + 1], remove: flag == "--speech-remove", cancelAt: args.firstIndex(of: "--cancel-at").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil })
            fflush(stdout); exit(0)
        }
        app.run()
    }
    if let i = args.firstIndex(of: "--viewer-shots"), i + 1 < args.count {
        // Opens every file in a folder in the canvas and screenshots each viewer (ui-shots/viewer-*.png).
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let dir = URL(fileURLWithPath: args[i + 1])
            let out = Brand.dataDir.appendingPathComponent("ui-shots", isDirectory: true)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let win = NSWindow(contentRect: NSRect(x: 200, y: 120, width: 820, height: 620), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            win.titlebarAppearsTransparent = true
            win.contentView = NSHostingView(rootView: CanvasView(onClose: {}).background(.ultraThinMaterial))
            win.orderFrontRegardless()
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            for f in files where !f.lastPathComponent.hasPrefix(".") {
                CanvasModel.shared.items.removeAll()
                CanvasModel.shared.open(f.path)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                do { try await UIDemo.captureWindow(win.windowNumber, to: out.appendingPathComponent("viewer-\(f.lastPathComponent).png")); print("shot \(f.lastPathComponent)") }
                catch { print("capture failed: \(error.localizedDescription)") }
                fflush(stdout)
            }
            exit(0)
        }
        app.run()
    }
    if args.contains("--routine-probe") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await TeachProbe.run() ? 0 : 1) }
        app.run()
    }
    if args.contains("--demo-trust") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.trust(); exit(0) }
        app.run()
    }
    if args.contains("--demo-window") {
        app.setActivationPolicy(.regular)
        Task { @MainActor in await UIDemo.filming { await UIDemo.window() }; exit(0) }
        app.run()
    }
    if args.contains("--demo-tour") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.tour(); exit(0) }
        app.run()
    }
    if args.contains("--demo-welcome") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.filming { await UIDemo.welcome() }; exit(0) }
        app.run()
    }
    if args.contains("--demo-faces") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.faces(); exit(0) }
        app.run()
    }
    if args.contains("--demo-pour") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.filming { await UIDemo.pour() }; exit(0) }
        app.run()
    }
    if args.contains("--demo-desk") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.filming { await UIDemo.desk() }; exit(0) }
        app.run()
    }
    if args.contains("--demo-gallery") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.gallery(); exit(0) }
        app.run()
    }
    if args.contains("--demo-theme") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.themes(); exit(0) }
        app.run()
    }
    if args.contains("--demo-dash") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await UIDemo.dash(); exit(0) }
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
    if let i = args.firstIndex(of: "--watch"), i + 3 < args.count {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in await Tour.watch(args[i + 1], args[i + 2], Double(args[i + 3]) ?? 60); exit(0) }
        app.run()
    }
    if let i = args.firstIndex(of: "--press-probe"), i + 1 < args.count {
        Task { @MainActor in try? await Task.sleep(for: .seconds(3)); await PressProbe.run(args[i + 1]); exit(0) }
    }
    let tour = args.firstIndex(of: "--tour").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    if tour != nil {
        guard Bundle.main.bundleIdentifier != Brand.bundleID, ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] != nil else { print("needs a copy of the app with its own ID, and a scratch SQUADDIVE_DATA_DIR"); exit(2) }
        Tour.shared.prepare(tour!)
        Task { @MainActor in try? await Task.sleep(for: .seconds(4)); await Tour.shared.run(tour!); fflush(stdout); NSApp.terminate(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(3))
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(MainMenu.shared.inDock ? .regular : .accessory)
    app.run()
}
