import Foundation

extension Probes {
    /// `--team-probe`: group chats end to end. Local checks of the room, mentions, claims, waiting, tools and
    /// persistence; then real agents working a real folder together, and SquadDive starting a group from a plain request
    /// (as typed or spoken). Run with SQUADDIVE_DATA_DIR pointing at a scratch folder.
    @MainActor static func team() async {
        print("— Group chats —")
        Crew.shared.load()
        let hub = GroupChats.shared
        hub.load()
        guard let maya = Crew.shared.agent(named: "maya"), let atlas = Crew.shared.agent(named: "atlas") else {
            check(false, "default crew has Maya and Atlas"); return
        }
        let chief = Crew.shared.chief
        let root = Brand.dataDir.appendingPathComponent("team-probe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. A room, its sessions and what each member sees.
        let unit = root.appendingPathComponent("unit").path
        try? fm.createDirectory(atPath: unit, withIntermediateDirectories: true)
        let g = hub.start(members: [maya, atlas], target: GroupTarget(named: unit), request: nil)
        check(g.memberIDs == ["maya", "atlas"] && g.leadID == "maya", "a group of Maya and Atlas; the first added leads when the chief isn't in it")
        check(g.target?.symbol == "folder.fill" && g.target?.context.contains(unit) == true, "a folder target named in words")
        guard let sm = hub.session(g, "maya"), let sa = hub.session(g, "atlas") else { check(false, "member sessions"); return }
        check(sm.groupID == g.id && Crew.shared.session(for: maya) !== sm, "a member's group seat is separate from its main chat")
        check(!sm.isBusy && !sa.isBusy, "no request yet: nobody starts working")

        let names = { (ctx: ToolContext) in Set(Tools.definitions(for: ctx, screenshots: false).compactMap { $0["name"] as? String }) }
        check(names(sm.tools).contains("team") && !names(sm.tools).contains("team_up"), "group members get the team tool")
        let chiefTools = names(Crew.shared.session(for: chief).tools)
        check(chiefTools.contains("team_up") && !chiefTools.contains("team"), "SquadDive's main chat gets team_up")
        check(names(Crew.shared.session(for: maya).tools).contains("team_up"), "so do other agents' main chats (\"Maya and Atlas, work on…\" reaches Maya)")

        check(hub.mentions(in: "@Maya and @atlas, check this", g: g, excluding: nil) == ["maya", "atlas"], "@mentions resolve")
        check(hub.mentions(in: "Atlas, take the code", g: g, excluding: nil) == ["atlas"], "a leading name addresses that member")
        check(hub.mentions(in: "maybe later, atlases aside", g: g, excluding: nil).isEmpty, "plain words aren't mentions")

        // 2. Claims keep two agents off the same file.
        let f = (unit as NSString).appendingPathComponent("shared.txt")
        let r1 = await Tools.run("str_replace_based_edit_tool", ["command": "create", "path": f, "file_text": "maya"], ctx: sm.tools)
        check(!r1.isError && g.claims[GroupChats.normalize(f, cwd: "/")] == "maya", "an edit claims the file for its author")
        let r2 = await Tools.run("str_replace_based_edit_tool", ["command": "create", "path": f, "file_text": "atlas"], ctx: sa.tools)
        check(r2.isError && (try? String(contentsOfFile: f, encoding: .utf8)) == "maya", "a teammate's edit of a claimed file is refused and the file is untouched")
        if !r2.isError { line("  claims=\(g.claims) f=\(f) result=\(r2.content)") }
        let r3 = await hub.run("team", ["action": "claim", "paths": [unit]], ctx: sa.tools)
        check(r3?.isError == true, "claiming a folder that holds a teammate's file is refused")
        check(hub.contextBlock(for: sa)?.contains("shared.txt (Maya)") == true, "teammates see what's being changed and by whom")
        _ = await hub.run("team", ["action": "release"], ctx: sm.tools)
        let r4 = await Tools.run("str_replace_based_edit_tool", ["command": "create", "path": f, "file_text": "atlas"], ctx: sa.tools)
        check(!r4.isError && (try? String(contentsOfFile: f, encoding: .utf8)) == "atlas", "after release the teammate can edit it")
        _ = await hub.run("team", ["action": "release"], ctx: sa.tools)

        // 3. Posting and waiting, without waking anyone who wasn't asked for.
        let before = g.messages.count
        _ = await hub.run("team", ["action": "post", "message": "Heads up: shared.txt is done."], ctx: sm.tools)
        check(g.messages.count == before + 1 && g.messages.last?.kind == .post && !sa.isBusy, "a post lands in the chat without waking an idle teammate")
        let t0 = Date()
        async let waited = hub.run("team", ["action": "wait", "timeout_seconds": 20], ctx: sa.tools)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        hub.agentSays("Second note for the group.", from: "maya", in: g, kind: .post)
        let w = await waited
        let wText = w?.content as? String ?? ""
        check(wText.contains("Second note") && !wText.contains("Heads up") && Date().timeIntervalSince(t0) < 6,
              String(format: "team wait returns the next message (%.1fs)", Date().timeIntervalSince(t0)))
        let block = hub.contextBlock(for: sm) ?? ""
        check(block.contains("Maya (you, lead)") && block.contains("- Atlas") && block.contains(unit), "the context names members, lead and target")

        let spoken = GroupChats.spokenSummary("**Done.** Both files are in `sales`. Atlas wrote stats.txt. Maya wrote README.md. " + String(repeating: "More detail here. ", count: 40))
        check(spoken.hasPrefix("The group's done.") && !spoken.contains("*") && !spoken.contains("`") && spoken.count < 420, "a voice-started group's answer is read out briefly, without markdown")

        let fresh = GroupChats()
        fresh.load()
        check(fresh.room(g.id)?.messages.count == g.messages.count && fresh.room(g.id)?.memberIDs == g.memberIDs, "the group is saved and reloads")
        hub.delete(g)
        check(hub.room(g.id) == nil, "deleting removes it")

        guard ProcessInfo.processInfo.environment["SQUADDIVE_TEAM_LOCAL"] == nil, Settings.shared.apiKey != nil else { line("· skipping the live group runs"); return }

        // 4. Real agents on a real folder.
        let work = root.appendingPathComponent("sales").path
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        let values = [120, 75, 310, 42, 253]
        try? (["region,value", "north,120", "south,75", "east,310", "west,42", "central,253"].joined(separator: "\n") + "\n")
            .write(toFile: (work as NSString).appendingPathComponent("data.csv"), atomically: true, encoding: .utf8)
        let sum = values.reduce(0, +), mean = Double(sum) / Double(values.count)
        let t1 = Date()
        let live = hub.start(members: [maya, atlas], target: GroupTarget(named: work),
                             request: "Work on this folder together. One of you writes stats.txt here with the sum and the mean of the value column in data.csv. The other writes README.md here describing what's in this folder, including stats.txt and its numbers once it exists. Don't both do the same file.")
        let settled = await settle(live, timeout: 600)
        check(settled, String(format: "the group finished on its own (%.0fs)", Date().timeIntervalSince(t1)))
        let stats = (try? String(contentsOfFile: (work as NSString).appendingPathComponent("stats.txt"), encoding: .utf8)) ?? ""
        let readme = (try? String(contentsOfFile: (work as NSString).appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
        let meanText = String(format: "%g", mean)
        let meanOK = stats.range(of: "\\b\(meanText)(\\.0+)?\\b", options: .regularExpression) != nil
        check(stats.contains("\(sum)") && meanOK, "stats.txt has the right sum (\(sum)) and mean (\(meanText))")
        check(readme.contains("stats.txt") && readme.contains("\(sum)"), "README.md describes the folder and quotes the stats")
        let replies = Set(live.messages.filter { $0.kind == .reply }.map(\.from))
        check(replies.contains("maya") && replies.contains("atlas"), "both agents took part")
        check(live.messages.contains { $0.kind == .post }, "they coordinated in the group (\(live.messages.filter { $0.kind == .post }.count) posts)")
        check(live.messages.last(where: { $0.kind == .reply })?.from == live.leadID, "the lead gave the last word")
        check(live.claims.isEmpty, "no claims left behind")
        line("  transcript:")
        for m in live.messages { line("  · \(live.name(m.from)) [\(m.kind.rawValue)]: \(m.text.replacingOccurrences(of: "\n", with: " ").prefix(220))") }

        // 5. Asking SquadDive for a group, in plain words (the same path voice uses).
        let ask = root.appendingPathComponent("hello").path
        try? fm.createDirectory(atPath: ask, withIntermediateDirectories: true)
        let roomsBefore = Set(hub.rooms.map(\.id))
        let main = Crew.shared.session(for: chief)
        let reply = await main.runAndWait("Drop Maya and Atlas on this as a group and let them do it, not you: in the folder \(ask), each of them creates a text file named after themselves (maya.txt and atlas.txt) with one sentence about what they're good at.", origin: "Probe")
        let made = hub.rooms.first { !roomsBefore.contains($0.id) }
        check(made.map { Set($0.memberIDs) == ["maya", "atlas"] } == true, "SquadDive started a group of Maya and Atlas (“\(reply.prefix(120))”)")
        if let made {
            check(await settle(made, timeout: 480), "that group finished")
            let m = (try? String(contentsOfFile: (ask as NSString).appendingPathComponent("maya.txt"), encoding: .utf8)) ?? ""
            let a = (try? String(contentsOfFile: (ask as NSString).appendingPathComponent("atlas.txt"), encoding: .utf8)) ?? ""
            check(!m.isEmpty && !a.isEmpty, "maya.txt and atlas.txt were written")
        }
    }

    /// Waits until no member has been working for a few seconds in a row.
    @MainActor static func settle(_ g: GroupChat, timeout: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        var quiet: Date?
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        while Date() < end {
            if g.busy { quiet = nil }
            else if let q = quiet { if Date().timeIntervalSince(q) > 6 { return true } }
            else { quiet = Date() }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }
}
