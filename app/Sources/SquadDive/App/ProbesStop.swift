import AppKit

extension Probes {
    /// `--stream-probe`: many `act` calls on the screen that run while they are still being written, with steps that only wait.
    /// Free, and needs no permission. `smoke.sh` runs it on every finished download: what went wrong here only went wrong in an
    /// optimized build.
    @MainActor static func stream() async {
        Crew.shared.load()
        let s = Crew.shared.session(for: Crew.shared.chief)
        var done = 0
        for n in 0..<40 {
            let r = await s.replayActStream(#"{"app":"screen","steps":[{"wait":5},{"wait":5},{"wait":\#(n + 1)}],"look":false}"#, chunk: 3 + n % 9)
            if r["is_error"] == nil { done += 1 } else if n - done == 0 { line("  refused: \(String(describing: r["content"] ?? "").prefix(300))") }
        }
        check(done == 40, "\(done) of 40 calls ran while they were written")
    }

    /// `--stop-probe`: Stop in the middle of a command, with more in line, with helpers, in a group, and everything at once, against
    /// the stand-in model. Free: no model, no key. Run with a scratch SQUADDIVE_DATA_DIR.
    static func stopping() async {
        line("— Stopping (stand-in model on this Mac) —")
        let model = StandInModel()
        guard await model.install() else { check(false, "every model call goes to the stand-in"); return }
        defer { model.stop() }
        let crew = Crew.shared
        crew.load()
        for a in [Crew.sampleChief] + Crew.samples { crew.save(a) }
        crew.load()
        guard var juno = crew.agent(named: "Juno"), let iris = crew.agent(named: "Iris"), let atlas = crew.agent(named: "Atlas") else { check(false, "the sample crew"); return }
        // Lengths nothing else on this Mac sleeps for, so the programs can be told apart.
        func alive(_ seconds: String) -> Bool {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "command"]
            return p.output(limit: 10)?.split(separator: "\n").contains { $0 == "sleep \(seconds)" } ?? false
        }
        func until(_ limit: Double = 8, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(limit)
            while Date() < end, !done() { try? await Task.sleep(nanoseconds: 30_000_000) }
            return done()
        }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let dir = Brand.dataDir

        // A command with a program of its own beside it, and a second call in line behind it.
        let late = dir.appendingPathComponent("late.txt"), next = dir.appendingPathComponent("next.txt")
        model.calls = 2
        model.tool = { _, n in n % 2 == 0 ? ("bash", ["command": "sleep 471.31 & sleep 471.32; echo x > '\(late.path)'"]) : ("bash", ["command": "echo x > '\(next.path)'"]) }
        let s = crew.session(for: juno)
        s.run("work", keepThread: true)
        check(await until { alive("471.31") && alive("471.32") }, "the command runs, with a program beside it")
        var asked = model.requests.count
        s.cancel()
        check(!s.isBusy, "the agent is free at once")
        check(await until(3) { !alive("471.31") && !alive("471.32") }, "the command and what it started end")
        await pause(0.8)
        check(!FileManager.default.fileExists(atPath: late.path) && !FileManager.default.fileExists(atPath: next.path), "neither the rest of it nor the call in line runs")
        check(!s.isBusy && model.requests.count == asked, "the agent stays free and asks the model nothing more")

        // The next run starts while nothing of the stopped one writes into it.
        model.calls = 1; model.toolTurns = 0
        let again = await s.runAndWait("say it", keepThread: true)
        check(again.contains("Finished") && s.steps.allSatisfy { $0.state != .running }, "the next run works as usual")

        // In ask-first mode: the second call would need the user's OK.
        model.toolTurns = 3; model.calls = 2
        juno.trust = "askFirst"; crew.save(juno)
        model.tool = { _, n in n % 2 == 0 ? ("bash", ["command": "ping -c 60 127.0.0.1"]) : ("bash", ["command": "touch '\(next.path)'"]) }
        let careful = crew.subtaskSession(for: juno)
        careful.run("look, then change")
        _ = await until { careful.steps.contains { $0.state == .running && $0.kind == .tool } }
        await pause(0.4)
        careful.cancel()
        var card = false
        for _ in 0..<40 { if careful.approval != nil || careful.phase == .awaitingApproval { card = true }; await pause(0.03) }
        check(!card && !careful.isBusy, "no card asks for the call that was in line")
        juno.trust = nil; crew.save(juno)

        // Work it started on purpose goes on.
        model.calls = 1
        model.tool = { _, n in n == 0 ? ("start_job", ["command": "sleep 472.41"]) : ("bash", ["command": "sleep 472.42"]) }
        let worker = crew.subtaskSession(for: atlas)
        worker.run("start a job")
        _ = await until { alive("472.42") }
        worker.cancel()
        _ = await until(3) { !alive("472.42") }
        check(!alive("472.42") && alive("472.41"), "a background job outlives the run")
        Tools.jobs.values.forEach { $0.process.endAll() }

        // Helpers.
        func lead(_ wait: Bool) -> @Sendable (String, Int) -> (String, [String: Any]) {
            { user, turn in
                if user.contains("the helper's part") { return ("bash", ["command": "sleep 473.51"]) }
                return turn == 0 ? ("delegate", ["agent": "Iris", "task": "Do the helper's part", "wait": wait]) : ("bash", ["command": "true"])
            }
        }
        model.tool = lead(false); model.toolTurns = 2
        let boss = crew.session(for: atlas)
        boss.run("hand it over", keepThread: true)
        _ = await until { alive("473.51") && !boss.isBusy }
        let helper = SubagentHub.shared.children(of: boss).last
        asked = model.requests.count
        helper?.session.cancel()
        _ = await until(3) { !alive("473.51") }
        await pause(1)
        check(helper?.status == "stopped" && !boss.isBusy && model.requests.count == asked, "a stopped helper wakes nobody into a new run")

        model.tool = lead(true)
        boss.run("hand it over and wait", keepThread: true)
        _ = await until { alive("473.51") }
        asked = model.requests.count
        boss.cancel()
        check(await until(3) { !alive("473.51") } && SubagentHub.shared.children(of: boss).allSatisfy { $0.status != "running" }, "stopping the lead stops its helpers")
        await pause(1)
        check(!boss.isBusy && model.requests.count == asked, "and nothing begins again")

        // Everything at once: a group, a task before its agent has begun, a run from outside and one waiting its turn.
        model.toolTurns = 3
        model.tool = { _, _ in ("bash", ["command": "sleep 474.61"]) }
        let chats = GroupChats.shared, room = chats.start(members: [juno, atlas, iris], target: nil, request: nil)
        defer { chats.delete(room) }
        chats.post("Write it. Send it.", to: room, shares: [.init(agentID: juno.id, text: "Write it."), .init(agentID: iris.id, text: "Send it.")])
        let task = TaskItem(title: "Check it", agentID: iris.id, checkScript: "sleep 475.71")
        TaskBoard.shared.add(task); TaskBoard.shared.run(task.id)
        let outside = crew.subtaskSession(for: juno)
        Task { _ = await outside.runAndWait("from outside", origin: "Another app") }
        _ = await until { room.busy && outside.isBusy && alive("474.61") && alive("475.71") }
        var waited: String?
        Task { waited = await outside.runAndWait("and then this", origin: "Another app") }
        await pause(0.4)
        asked = model.requests.count
        check(crew.anythingToStop, "Esc Esc has something to stop")
        let stop = Int64(Date().timeIntervalSince1970 * 1_000_000), before = Process.Running.all()
        crew.stopEverything()
        check(await until(4) { !alive("474.61") && !alive("475.71") }, "every command and check ends")
        await pause(1.5)
        for r in model.requests.dropFirst(asked) { line("asked after the stop: \(r.agent) · \(r.user.suffix(160).replacingOccurrences(of: "\n", with: " ⏎ "))") }
        for r in Process.Running.all() where UserApps.arguments(of: r.pid).contains("474.61") {
            line("left: started \((r.started - stop) / 1000) ms after the stop, parent \(r.parent == 1 ? "gone" : "there"), own group \(r.group == r.pid), known before \(before.contains(r))")
        }
        line("in line: \(waited ?? "still waiting") · left: \(alive("474.61") ? "a command" : "") \(alive("475.71") ? "a check" : "")")
        check(!crew.anythingToStop && !room.busy, "nobody is at work any more")
        check(model.requests.count == asked && waited == "Stopped.", "no round-up, no task and nothing in line starts")
        check(TaskBoard.shared.task(task.id)?.status != .running, "the task isn't shown as running")
    }
}

extension Probes {
    /// `--agent-browser-probe --press`: the agents' own browser, shown, with one window over another. Every press of a run has to reach
    /// its page once: a click, a wait and a click again are two.
    static func pressInBrowser(_ b: AgentBrowser, _ other: Hand) async {
        let front = NSWorkspace.shared.frontmostApplication
        print("show:", await b.tabs(action: "show", index: nil, url: nil), "headless:", b.headless)
        try? await Task.sleep(nanoseconds: 2_500_000_000)      // its pages load again
        let page = """
            window.n = {click: 0, down: 0};
            document.body.innerHTML = '<button style="position:fixed;left:40px;top:40px;width:220px;height:70px">Send it</button><div style="position:fixed;left:40px;top:160px;width:220px;height:120px;background:#8cf">plain</div><canvas style="position:fixed;left:40px;top:320px;background:#fc8" width="220" height="120"></canvas>';
            addEventListener('mousedown', () => n.down++, true); addEventListener('click', () => n.click++, true);
            """
        _ = await b.js(page + "document.title = 'Under'; return 1")
        await Hand.$current.withValue(other) { _ = await b.js(page + "document.title = 'Over'; return 1") }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        front?.activate(); try? await Task.sleep(nanoseconds: 800_000_000)
        let first = Hand.current
        for (title, hand) in [("Over", other), ("Under", first)] {
            await Hand.$current.withValue(hand) {
                guard let w = await b.window(), let app = NSRunningApplication(processIdentifier: w.pid),
                      let id = AppWindows.list(pid: w.pid).first(where: { $0.onScreen && $0.title.hasPrefix(title) })?.id else { print("✗ FAILED \(title): no window"); return }
                print("\(title): in front: \(app.isActive), front to back: \(AppWindows.list(pid: w.pid).filter(\.onScreen).map(\.title))")
                for (what, y) in [("button", 75.0), ("plain", 220), ("canvas", 380)] {
                    _ = await b.js("n.click = 0; n.down = 0; return 1")
                    let run = Act.Run(app: app, appName: app.localizedName), at = CGPoint(x: w.page.x + 150, y: w.page.y + y)
                    run.window = id
                    for s in [["click": at], ["wait": 200], ["click": at]] as [[String: Any]] { if !(await Act.perform(s, run)) { break } }
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    let n = await b.js("return n.click + ' ' + n.down").0
                    print("\(n == "2 2" ? "✓" : "✗ FAILED") \(title), \(what): two clicks arrived as “\(n)” \(run.failed ?? "") \(run.notes)")
                }
            }
        }
    }
}
