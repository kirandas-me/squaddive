import AppKit

extension Probes {
    /// `--reference-probe`: what "it" and "this" mean. Live turns with SquadDive: small talk in SquadDive's chat stays
    /// conversation (no screen reads, no app switching); "this" after a drop means the dropped file; "it" after making
    /// something means that thing. Run with SQUADDIVE_DATA_DIR pointing at a scratch folder.
    @MainActor static func reference() async {
        print("— References —")
        Crew.shared.load()
        guard Settings.shared.hasAnyKey else { line("· no API key: skipping"); return }
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("SquadDiveRefProbe-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir); WorldState.shared.testInSquadDiveChat = nil }
        let screenish: Set<String> = Tools.computerToolsetMembers.union(["ax_snapshot", "ax_act", "menu", "show_ui", "screen_capture", "show_in_canvas"])
        func tools(_ s: AgentSession) -> [String] { s.steps.compactMap(\.tool) }

        WorldState.shared.testInSquadDiveChat = true
        let s = AgentSession(agent: Crew.shared.chief)

        // 1. Small talk in SquadDive's chat.
        let r1 = await s.runAndWait("hhows it going", keepThread: true)
        let t1 = tools(s)
        check(!r1.isEmpty && t1.allSatisfy { !screenish.contains($0) } && !s.userAppForward,
              "“how's it going” in SquadDive's chat is answered as conversation (tools: \(t1.isEmpty ? "none" : t1.joined(separator: ", "))) — \(r1.prefix(70))")

        // 2. "it" = what was just made in this conversation.
        let haiku = dir.appendingPathComponent("haiku.md")
        _ = await s.runAndWait("Write a three-line haiku about autumn to \(haiku.path).", keepThread: true)
        let before = (try? String(contentsOf: haiku, encoding: .utf8)) ?? ""
        _ = await s.runAndWait("make it about winter instead", keepThread: true)
        let after = (try? String(contentsOf: haiku, encoding: .utf8)) ?? ""
        let t2 = tools(s)
        check(!before.isEmpty && after != before && t2.allSatisfy { !screenish.contains($0) },
              "“make it…” changes the haiku just written, not something on screen (tools: \(t2.joined(separator: ", "))) — \(after.replacingOccurrences(of: "\n", with: " / ").prefix(70))")

        // 3. "this" = the file the request was dropped on.
        let note = dir.appendingPathComponent("launch-note.txt")
        try? "Internal: the Orion launch moved to Thursday at 3pm.".write(to: note, atomically: true, encoding: .utf8)
        WorldState.shared.testInSquadDiveChat = false
        let s3 = AgentSession(agent: Crew.shared.chief)
        let r3 = await s3.runAndWait("what does this say?", context: "The user dropped you on the file \(note.path).")
        check(r3.lowercased().contains("thursday"), "“this” after a drop is the dropped file — \(r3.prefix(80))")

        // 4. Thanks is just conversation.
        let r4 = await s.runAndWait("thanks!", keepThread: true)
        check(tools(s).isEmpty && !s.userAppForward, "“thanks!” needs no tools — \(r4.prefix(50))")
    }
}
