import AppKit

extension Probes {
    /// `--second-look-probe`: an agent leaves something out and is brought back to put it right, comes back and finds nothing, plans
    /// a follow-up and keeps it, and isn't checked when it only looked. Against the stand-in model: free, no key.
    /// Run with a scratch SQUADDIVE_DATA_DIR.
    static func secondLook() async {
        line("— An agent that checks itself and follows up (stand-in model on this Mac) —")
        let model = StandInModel()
        guard await model.install() else { check(false, "every model call goes to the stand-in"); return }
        defer { model.stop() }
        var on = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        on["heartbeat"] = true; on["heartbeatLimit"] = 100.0; on["heartbeatSpent"] = 0.0
        UserDefaults.standard.setVolatileDomain(on, forName: UserDefaults.argumentDomain)
        guard Heartbeat.shared.mayAct else { check(false, "following up is on"); return }
        let crew = Crew.shared
        crew.load(); crew.save(Crew.sampleChief); crew.load()
        let who = crew.chief, s = crew.session(for: who), folder = Brand.dataDir.path
        model.toolTurns = 1; model.delay = 0.02
        model.tool = { user, _ in ("bash", ["command": user.hasSuffix("which files are there") ? "ls \(folder)" : "echo x >> '\(folder)/made.txt'"]) }
        let find: @Sendable (String, String) -> String = { problem, followUp in #"{"problem":"\#(problem)","follow_up":"\#(followUp)","hours":2}"# }
        model.reply = { all in
            // What was said just now, without the context that comes before it.
            let user = all.components(separatedBy: "</context>").last ?? all
            if user.contains("You check the work") {
                return user.contains("two files") ? find("Only one of the two files was made.", "") : user.contains("tidy") ? find("The name looks odd.", "")
                    : user.contains("ask Sam") ? find("", "See whether Sam has answered") : find("", "")
            }
            if user.contains("Only one of the two") { return "I had made only one file. The second is there now." }
            if user.contains("The name looks odd") { return "[SILENT]" }
            if user.contains(SecondLook.later) { return "Sam has answered: Thursday works." }
            return "Done."
        }
        func settle() async {
            var calm = 0
            for _ in 0..<400 where calm < 12 { try? await Task.sleep(nanoseconds: 50_000_000); calm = s.isBusy ? 0 : calm + 1 }
        }
        func checks() -> Int { model.requests.filter { $0.user.contains("You check the work") }.count }

        s.run("make two files", keepThread: true); await settle()
        check(s.transcript.last?.text == "I had made only one file. The second is there now.", "what was left out is put right and said, in the same chat")
        check(!s.asked.contains("<"), "and what only the agent reads isn't shown (“\(s.asked)”)")
        check(checks() == 1, "the correction isn't checked again")
        let said = s.transcript.count
        s.run("tidy the names", keepThread: true); await settle()
        check(s.transcript.count == said + 2 && s.transcript.last?.text == "Done.", "a second look with nothing to correct leaves no trace")
        check(s.asked == "tidy the names" && s.finalText == "Done.", "the command bar shows what was asked and answered (“\(s.asked)”, “\(s.finalText)”)")
        let before = checks()
        s.run("which files are there", keepThread: true); await settle()
        check(checks() == before, "a run that only looked isn't checked")
        s.run("ask Sam about Thursday", keepThread: true); await settle()
        let t = TaskBoard.shared.tasks.first { $0.followUp == true }
        check(t?.title == "See whether Sam has answered" && t?.agentID == who.id && (t?.nextRun ?? .distantPast) > Date().addingTimeInterval(3600), "an open end becomes a follow-up, listed under what is to come")
        if let t { TaskBoard.shared.run(t.id); await settle() }
        check(s.transcript.last?.text == "Sam has answered: Thursday works.", "when it is due the agent comes back to its chat with it")
        check(!TaskBoard.shared.tasks.contains { $0.id == t?.id }, "and it is off the list")
    }
}
