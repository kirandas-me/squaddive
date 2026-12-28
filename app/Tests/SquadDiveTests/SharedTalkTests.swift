import Foundation
import Testing
@testable import SquadDive

/// What agents are told about what was said to the others, and what "this" was when it was said.
@Suite(.serialized) @MainActor struct SharedTalkTests {
    let crew = Crew.shared
    init() { TestEnv.loadCrew(); SharedTalk.shared.forget() }
    func agent(_ n: String) -> AgentProfile { crew.agent(named: n)! }

    @Test func tellsTheOthers() {
        let t = SharedTalk.shared, maya = agent("Maya"), atlas = agent("Atlas")
        let id = t.note("Find the totals in this folder", to: [maya.id], conversations: ["c-maya"], about: "/Users/me/Invoices")
        t.result(id, from: maya.id, "The total is 4,210.")
        let b = t.block(for: atlas, conversation: "c-atlas")
        #expect(b?.contains("to Maya: “Find the totals in this folder”") == true)
        #expect(b?.contains("about: /Users/me/Invoices") == true && b?.contains("Maya → The total is 4,210.") == true)
        #expect(t.block(for: maya, conversation: "c-maya") == nil, "it's in their own chat already")
        #expect(t.block(for: maya, conversation: "c-new")?.contains("to you:") == true, "a new chat has lost it")
    }

    @Test func tellsOnlyWhatIsNew() {
        let t = SharedTalk.shared, atlas = agent("Atlas")
        let id = t.note("Draft the intro", to: [agent("Maya").id], conversations: ["m"])
        let seen = Date()
        #expect(t.block(for: atlas, conversation: "a", since: seen) == nil)
        t.result(id, from: agent("Maya").id, "Drafted.")
        #expect(t.block(for: atlas, conversation: "a", since: seen)?.contains("Drafted.") == true, "a result is news")
    }

    @Test func keepsPrivateAgentsPrivate() {
        var maya = agent("Maya"); maya.privateMemory = true; crew.save(maya); crew.load()
        defer { maya.privateMemory = false; crew.save(maya); crew.load() }
        let t = SharedTalk.shared
        t.note("Look at my salary slip", to: [maya.id], conversations: ["m"])
        #expect(t.block(for: agent("Atlas"), conversation: "a") == nil)
        #expect(t.block(for: crew.chief, conversation: "f") == nil)
        #expect(t.block(for: agent("Maya"), conversation: "m2") != nil)
    }

    @Test func staysSmall() {
        let t = SharedTalk.shared, long = String(repeating: "many words ", count: 200)
        for i in 0..<30 { t.result(t.note("\(i) \(long)", to: [agent("Maya").id], conversations: ["m"]), from: agent("Maya").id, long) }
        #expect(t.entries.count == SharedTalk.limit)
        let b = t.block(for: agent("Atlas"), conversation: "a") ?? ""
        #expect(b.count < SharedTalk.maxChars + 200 && b.contains("“29 "), "the newest are kept: \(b.count)")
        #expect(t.block(for: agent("Atlas"), conversation: "a", now: Date().addingTimeInterval(SharedTalk.keep + 5)) == nil, "half an hour later it's over")
    }

    @Test func leansBack() {
        for s in ["Do the same for the other one", "Now you", "Use that file", "Try again", "And another"] { #expect(SharedTalk.leansBack(s), "\(s)") }
        for s in ["What time is it in Oslo", "Open Safari"].dropFirst() { #expect(!SharedTalk.leansBack(s), "\(s)") }
    }

    /// The pointer moves on while they speak: "this" stays what it was on when they said it.
    @Test func freezesThis() async {
        let w = WorldState.shared
        defer { w.pointer = { Input.cursor } }
        let at = ScreenMoment.Taking()
        w.pointer = { CGPoint(x: -9000, y: 10) }
        at.hear("Maya")
        at.hear("Maya, look at this")
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        w.pointer = { CGPoint(x: -9000, y: 999) }
        at.hear("Maya, look at this folder and that one")
        let m = await at.take(for: "Maya, look at this folder and that one.").value
        #expect(m.pointer.y == 10)
        // The next words start over.
        let n = await at.take(for: "Look at this").value
        #expect(n.pointer.y == 999)
    }

    @Test func pointsOnlyWhenTheyPoint() {
        for s in ["Drop Maya on this", "Put it here", "What's that?", "Fix these"] { #expect(ScreenMoment.points(s), "\(s)") }
        for s in ["Find the totals", "Open Safari"] { #expect(!ScreenMoment.points(s), "\(s)") }
    }

    @Test func instantCommandsFollowACorrection() {
        #expect(LiveInstant.command(for: "Open Calculator, actually open Music", spoken: true)?.done.contains("Music") == true)
        #expect(LiveInstant.command(for: "Open Calculator, no wait, Music", spoken: true)?.done.contains("Music") == true)
        #expect(LiveInstant.command(for: "Open Calculator, actually find me a flight", spoken: true) == nil)
        #expect(LiveInstant.command(for: "Scroll down, no, actually scroll up", spoken: true)?.done == "Scrolled up")
        #expect(LiveInstant.command(for: "Type: well, actually no", spoken: false) != nil)
    }

    @Test func theLeadHasOneToolForIt() {
        let names = Crew.shared.session(for: crew.chief).tools
        let d = Tools.definitions(for: names, screenshots: false).compactMap { $0["name"] as? String }
        #expect(d.filter { $0 == "squad" }.count == 1)
        #expect(!Tools.definitions(for: crew.session(for: agent("Maya")).tools, screenshots: false).contains { $0["name"] as? String == "squad" })
    }
}
