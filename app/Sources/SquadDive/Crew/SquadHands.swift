import AppKit
import SwiftUI

/// Does with words what ⇧-dragging and dropping agents does: fills the group basket, empties it, opens its chat, and puts
/// agents on something. It works the dock and the drop box the mouse works, so what follows is the same.
/// Friday uses it too, for anything said more loosely than `SquadSpeech` reads.
@MainActor
final class SquadHands {
    static let shared = SquadHands()

    /// The dock and the drop box on the screen (set by the app).
    weak var dock: DockController?
    weak var bubble: DropBubbleController?
    /// What was done with the last words, for probes.
    private(set) var last = ""
    /// Called once, when the words that came last have led to something.
    var acted: (() -> Void)?

    /// A question the user hasn't answered: which of several things they meant.
    private struct Choice { let errand: SquadSpeech.Errand; let options: [DropTarget]; let spoken: Bool; let at: Date }
    private var choice: Choice?
    private(set) var lastTeam: (ids: [String], at: Date)?

    var basket: [AgentProfile] { dock.map { $0.trayShown ? $0.basket : [] } ?? [] }

    // MARK: Words

    func speech() -> SquadSpeech {
        let team = lastTeam.flatMap { Date().timeIntervalSince($0.at) < 900 ? $0.ids : nil } ?? []
        return SquadSpeech(members: Crew.shared.agents.map { .init(id: $0.id, calls: $0.calls, isChief: $0.isChief) }, basket: basket.map(\.id), lastTeam: team)
    }

    /// Carries out what was said when the words settle it. False: nothing was done, and the words go where they always did.
    /// `otherwise` gets them later, when what they name can't be found.
    func take(_ said: String, spoken: Bool, moment: Task<ScreenMoment, Never>? = nil, otherwise: @escaping () -> Void) -> Bool {
        if let c = choice {
            choice = nil
            if Date().timeIntervalSince(c.at) < 60 {
                if LiveInstant.stop(in: said) != nil { done("Left it."); return true }
                if let t = Self.answer(said, to: c.options) { land(c.errand, on: t, spoken: c.spoken); return true }
            }
        }
        guard Teach.shared.command(in: said) == nil, let commands = speech().commands(in: said) else { return false }
        for c in commands {
            switch c {
            case .together(let ids, let text) where LiveInstant.stop(in: text) != nil: halt(agents(ids))
            case .tell(let id, let text) where LiveInstant.stop(in: text) != nil: halt(agents([id]))
            case .gather(let ids): gather(agents(ids))
            case .takeOut(let ids): takeOut(agents(ids))
            case .emptyBasket: dock?.clearBasket(); done("Emptied the group")
            case .openChat(let ids): openChat(agents(ids))
            case .together(let ids, let text): together(agents(ids), text, target: nil, spoken: spoken, moment: moment)
            case .tell(let id, let text): agents([id]).forEach { tell($0, text, spoken: spoken, moment: moment) }
            case .parts(let parts): start(parts, said: said, spoken: spoken, moment: moment)
            case .send(let e):
                let moment = moment ?? Task { await WorldState.shared.moment(for: said) }
                Task { await self.send(e, spoken: spoken, moment: moment, otherwise: otherwise) }
            }
        }
        return true
    }

    /// "Maya and Atlas, stop."
    private func halt(_ members: [AgentProfile]) {
        Speaker.shared.stop()
        for s in members.flatMap({ CommandRouter.working(.one, for: $0) }) { s.cancel() }
        done("Stopped \(GroupChats.list(members.map(\.name)))")
    }

    private func agents(_ ids: [String]) -> [AgentProfile] { ids.compactMap { id in Crew.shared.agents.first { $0.id == id } } }

    /// A short line for the user, where they are looking: Live mode's caption, or the lead's pill.
    private func done(_ text: String, ask: Bool = false, spoken: Bool = false) {
        last = text
        acted?(); acted = nil
        if LiveMode.shared.isOn { LiveMode.shared.show(text) }
        if !LiveMode.shared.isOn || ask { Crew.shared.session(for: Crew.shared.chief).showNotice(text) }
        if ask, spoken, Settings.shared.speakReplies { Speaker.shared.say(text, as: Crew.shared.chief) }
    }

    // MARK: The basket

    /// Where the basket goes when there is none yet: beside the dock, towards the middle of the screen.
    private var spot: NSPoint {
        guard let dock else { return .zero }
        if let b = dock.basketPanel, dock.trayShown, !dock.basket.isEmpty { return b.frame.center }
        let f = dock.frame
        guard dock.isVisible, let s = NSScreen.screens.first(where: { $0.frame.intersects(f) }) ?? NSScreen.main else { return NSScreen.main?.visibleFrame.center ?? .zero }
        return dock.vertical ? NSPoint(x: f.midX > s.frame.midX ? f.minX - 340 : f.maxX + 60, y: f.midY)
                             : NSPoint(x: f.midX, y: f.midY > s.frame.midY ? f.minY - 90 : f.maxY + 90)
    }

    @discardableResult
    func gather(_ members: [AgentProfile]) -> String {
        guard let dock else { return "The dock isn't there." }
        let new = members.filter { m in !dock.basket.contains { $0.id == m.id } }, to = spot
        for (i, a) in new.enumerated() {
            let ghost = dock.flight([a], from: dock.orbCenter(a.id), grouping: true)
            dock.addToBasket(a, at: to, ghost: ghost, after: Double(i) * 0.07)
        }
        let line = "In the group: \(GroupChats.list(dock.basket.map(\.name)))"
        done(line)
        return line
    }

    @discardableResult
    func takeOut(_ members: [AgentProfile]) -> String {
        guard let dock else { return "The dock isn't there." }
        for m in members where dock.basket.contains(where: { $0.id == m.id }) { dock.removeFromBasket(m) }
        let line = dock.basket.isEmpty || !dock.trayShown ? "The group is empty" : "In the group: \(GroupChats.list(dock.basket.map(\.name)))"
        done(line)
        return line
    }

    @discardableResult
    func openChat(_ members: [AgentProfile]) -> String {
        guard let dock, !members.isEmpty else { return "The group is empty." }
        lastTeam = (members.map(\.id), Date())
        if Set(members.map(\.id)) == Set(dock.basket.map(\.id)) { dock.openBasketChat() } else { dock.onGroupChat?(members) }
        let line = "Opened a chat with \(GroupChats.list(members.map(\.name)))"
        done(line)
        return line
    }

    // MARK: Onto something

    private func send(_ e: SquadSpeech.Errand, spoken: Bool, moment: Task<ScreenMoment, Never>, otherwise: @escaping () -> Void) async {
        let m = await moment.value
        switch await find(e.place, m, strict: e.addressed) {
        case .one(let t): land(e, on: t, spoken: spoken, moment: moment, pointer: m.pointer)
        case .several(let all):
            choice = Choice(errand: e, options: Array(all.prefix(4)), spoken: spoken, at: Date())
            done(Self.question(all), ask: true, spoken: spoken)
        case .refused:
            done("There's a private app or a macOS prompt there, so nobody was sent.", ask: true, spoken: spoken)
        case .none:
            // What was said to the agents reaches them anyway; anything else is for the lead to make out.
            let who = agents(e.who)
            if e.addressed, who.count > 1 { together(who, e.whole, target: nil, spoken: spoken, moment: moment) }
            else if e.addressed, let a = who.first { tell(a, e.whole, spoken: spoken, moment: moment) }
            else { otherwise() }
        }
    }

    func find(_ place: SquadSpeech.Place, _ m: ScreenMoment, strict: Bool = false) async -> NamedTarget.Found {
        switch place {
        case .here(let kind):
            if case .one(let t)? = m.pointed, NamedTarget.fits(t, kind) { return .one(t) }
            if kind == nil, let p = m.pointed { return p }
            return await NamedTarget.here(kind, pointer: m.pointer, front: m.front)
        case .named(let name, let kind): return await NamedTarget.named(name, kind, strict: strict)
        }
    }

    private func land(_ e: SquadSpeech.Errand, on t: DropTarget, spoken: Bool, moment: Task<ScreenMoment, Never>? = nil, pointer: CGPoint? = nil) {
        put(agents(e.who), on: t, request: e.request, spoken: spoken, moment: moment, pointer: pointer)
    }

    /// Agents go onto a target as if dropped there: with a request they start on it at once, without one the drop box asks.
    func put(_ members: [AgentProfile], on t: DropTarget, request: String?, spoken: Bool = false, moment: Task<ScreenMoment, Never>? = nil, pointer: CGPoint? = nil) {
        guard let dock, let lead = members.first else { return }
        let fromBasket = dock.trayShown && !dock.basket.isEmpty && Set(members.map(\.id)) == Set(dock.basket.map(\.id))
        let start = fromBasket ? dock.basketPanel?.frame.center : dock.orbCenter(lead.id)
        let end = Self.landing(t, pointer: pointer ?? WorldState.shared.pointer())
        if members.count > 1 { lastTeam = (members.map(\.id), Date()) }
        done("\(GroupChats.list(members.map(\.name))) → \(t.shortLabel)")
        let flight = end.map { dock.fly(members, from: start, onto: t, at: $0) } ?? 0
        if fromBasket { dock.clearBasket() }
        if let request, !request.isEmpty {
            if members.count > 1 {
                let g = GroupChats.shared.start(members: members, target: GroupTarget(t), request: request, show: !spoken && !BackgroundMode.shared.isOn, moment: moment)
                g.announce = spoken
                WorkBadges.shared.show(members, on: t) { [weak g] in g?.liveSession($0.id) }
            } else {
                DropNotes.shared.landed(lead, in: t)
                CommandRouter.handle(request, explicitAgent: lead, viaVoice: spoken, context: t.contextLine, attachments: t.paths, moment: moment, about: t.place)
                WorkBadges.shared.show([lead], on: t) { Crew.shared.session(for: $0) }
            }
        } else {
            let p = end ?? spot
            DispatchQueue.main.asyncAfter(deadline: .now() + flight) {
                if members.count > 1 { dock.onGroupDrop?(members, t, p) } else { dock.onDrop?(lead, t, p) }
            }
        }
    }

    /// Where on the screen a target is: the pointer if it's there, else the middle of the part that can be seen. Nil when
    /// it isn't on the screen at all.
    static func landing(_ t: DropTarget, pointer: CGPoint) -> NSPoint? {
        guard t.frame.width > 1 else { return nil }
        let r = t.frame.cocoaRect
        let p = CGRect(origin: pointer, size: .zero).cocoaRect.origin
        if r.contains(p) { return p }
        guard let s = NSScreen.screens.first(where: { $0.visibleFrame.intersects(r) }) else { return nil }
        return r.intersection(s.visibleFrame).center
    }

    // MARK: For the lead

    static var toolDefinition: [String: Any] {
        Tools.tool("squad",
            "Move agents the way the user does by hand: into the group basket beside the dock (group), out of it (remove, empty), into a chat together (open_chat), or onto something on this Mac (send), where they start on the request at once, or ask the user what to do when there is none. Several agents sent together share a group chat. For what the user says about who goes where; `delegate` is for work you hand out yourself.",
            ["action": ["type": "string", "enum": ["group", "remove", "empty", "open_chat", "send"]],
             "agents": ["type": "array", "items": ["type": "string", "enum": Crew.shared.agents.map(\.name)], "description": "Left out: whoever is in the basket, or was last sent together."],
             "target": ["type": "string", "description": "For send: a path, the name of a folder, file, open window or browser tab, or \"this\" for what the user was pointing at when they asked."],
             "kind": ["type": "string", "enum": ["folder", "file", "window", "tab"], "description": "What the target is, when its name alone doesn't say."],
             "request": ["type": "string", "description": "For send: what they should do there, in full."]],
            required: ["action"])
    }

    func run(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        func fail(_ s: String) -> Tools.Outcome { .init(content: s, isError: true, summary: String(s.prefix(60))) }
        func ok(_ s: String) -> Tools.Outcome { .init(content: s, summary: s) }
        guard dock != nil else { return fail("The dock isn't there.") }
        var members: [AgentProfile] = []
        for n in input["agents"] as? [String] ?? [] {
            guard let a = Crew.shared.agents.first(where: { GroupChats.matches($0, n) }) else { return fail("No agent called \(n).") }
            if !members.contains(where: { $0.id == a.id }) { members.append(a) }
        }
        let said = !members.isEmpty
        if !said { members = !basket.isEmpty ? basket : agents(speech().lastTeam) }
        switch input["action"] as? String ?? "" {
        case "group": return said ? ok(gather(members)) : fail("Say which agents.")
        case "remove": return said ? ok(takeOut(members)) : fail("Say which agents.")
        case "empty": dock?.clearBasket(); return ok("Emptied the group")
        case "open_chat": return members.count > 1 ? ok(openChat(members)) : fail("A group needs at least two agents.")
        case "send":
            guard !members.isEmpty else { return fail("Say which agents.") }
            let name = (input["target"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return fail("Say what to send them to.") }
            let kind: SquadSpeech.Kind? = switch input["kind"] as? String { case "folder": .folder; case "file": .file; case "window": .window; case "tab": .tab; default: nil }
            let path = (name as NSString).expandingTildeInPath
            var asked = ctx.session?.moment
            if asked == nil { asked = Task { await WorldState.shared.moment(for: "this") } }
            let m = await asked!.value
            let found: NamedTarget.Found = if path.hasPrefix("/") { NamedTarget.file(path).map { .one($0) } ?? .none }
                else { await find(["this", "that", "here", "these", "it"].contains(name.lowercased()) ? .here(kind) : .named(name, kind), m) }
            switch found {
            case .one(let t):
                put(members, on: t, request: input["request"] as? String, spoken: ctx.session?.viaVoice == true, moment: asked, pointer: m.pointer)
                return ok("\(GroupChats.list(members.map(\.name))) → \(t.place)")
            case .several(let all): return fail("Several fit: \(all.prefix(6).map(\.place).joined(separator: "; ")). Ask the user which, unless the conversation says; then pass its path or full title.")
            case .refused: return fail("A private app or a macOS prompt is there, so nobody was sent.")
            case .none: return fail("Nothing called \(name) is open, or found by that exact name.")
            }
        default: return fail("Unknown action.")
        }
    }

    // MARK: Which one

    nonisolated static func question(_ all: [DropTarget]) -> String {
        let names = labels(all.prefix(4).map { $0 })
        return "Which one: \(names.dropLast().joined(separator: ", ")) or \(names.last ?? "")?"
    }

    /// Names that tell them apart: where each one is, when they share a name.
    nonisolated static func labels(_ all: [DropTarget]) -> [String] {
        all.map { t in
            guard all.filter({ $0.shortLabel == t.shortLabel }).count > 1, let p = t.path else { return t.shortLabel }
            return "the one in \(((p as NSString).deletingLastPathComponent as NSString).lastPathComponent)"
        }
    }

    /// The option an answer names: "the first one", "the one on the Desktop".
    nonisolated static func answer(_ said: String, to options: [DropTarget]) -> DropTarget? {
        let words = InstantTarget.plain(said).split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 9 else { return nil }
        let order = [["first", "1", "1st"], ["second", "2", "2nd"], ["third", "3", "3rd"], ["fourth", "4", "4th"]]
        if words.count <= 4, words.allSatisfy({ w in ["the", "one", "please"].contains(w) || order.contains { $0.contains(w) } }),
           let i = order.firstIndex(where: { o in words.contains(where: o.contains) }) { return options.indices.contains(i) ? options[i] : nil }
        let filler: Set<String> = ["the", "one", "in", "on", "from", "inside", "at", "my", "folder", "file", "please", "that", "that's", "s", "is", "under", "window", "tab"]
        let want = words.filter { !filler.contains($0) }
        // "The folder", when only one of them is.
        if want.isEmpty {
            let kinds: [(String, SquadSpeech.Kind)] = [("folder", .folder), ("file", .file), ("window", .window), ("tab", .tab)]
            guard let k = kinds.first(where: { words.contains($0.0) })?.1 else { return nil }
            let fit = options.filter { NamedTarget.fits($0, k) }
            return fit.count == 1 ? fit[0] : nil
        }
        // Words that belong to every option don't choose between them.
        let texts = options.map { t in Set(InstantTarget.plain([t.path ?? "", t.title, t.appName, t.url ?? ""].joined(separator: " ")).split(separator: " ").map(String.init)) }
        let hits = options.indices.filter { i in want.allSatisfy(texts[i].contains) }
        return hits.count == 1 ? options[hits[0]] : nil
    }

    // MARK: Several agents at once

    /// One request for several agents, who share it in a group.
    func together(_ members: [AgentProfile], _ text: String, target: DropTarget?, spoken: Bool, moment: Task<ScreenMoment, Never>?) {
        lastTeam = (members.map(\.id), Date())
        let g = GroupChats.shared.start(members: members, target: target.map { GroupTarget($0) }, request: text, show: !spoken && !BackgroundMode.shared.isOn, moment: moment)
        g.announce = spoken
        done("\(GroupChats.list(members.map(\.name))) · \(text)")
    }

    /// Said to one agent, whatever the sentence started with.
    func tell(_ a: AgentProfile, _ text: String, spoken: Bool, moment: Task<ScreenMoment, Never>?) {
        done("\(a.name) · \(text)")
        if LiveMode.shared.isOn, !a.isChief { LiveMode.shared.hand(text, to: a, moment: moment) }
        else { CommandRouter.handle(text, explicitAgent: a, viaVoice: spoken, moment: moment, settled: true) }
    }

    /// Everyone starts on their own part now. A part that needs another's result starts when that is there.
    func start(_ parts: [SquadSpeech.Part], said: String, spoken: Bool, moment: Task<ScreenMoment, Never>?) {
        let people = agents(parts.flatMap(\.who))
        lastTeam = (people.map(\.id), Date())
        var sessions: [String: AgentSession] = [:]
        for p in parts where p.after.isEmpty {
            let who = agents(p.who)
            if who.count > 1 { together(who, p.text, target: nil, spoken: spoken, moment: moment); continue }
            guard let a = who.first else { continue }
            tell(a, p.text, spoken: spoken, moment: moment)
            sessions[a.id] = Crew.shared.session(for: a)
        }
        let waiting = parts.filter { !$0.after.isEmpty }
        for p in waiting {
            guard let a = agents(p.who).first else { continue }
            let first = GroupChats.list(agents(p.after).map(\.name)), s = Crew.shared.session(for: a)
            CrewLink.shared.waits[a.id] = (p.text, first)
            if let seat = Seat(s) { Expectations.shared.add(Expected(id: "part>\(a.id)", kind: "part", seat: seat, from: first, asked: p.text)) }
        }
        done(parts.map { p in GroupChats.list(agents(p.who).map(\.name)) + (p.after.isEmpty ? "" : " after \(GroupChats.list(agents(p.after).map(\.name)))") }.joined(separator: " · "))
        guard !waiting.isEmpty else { return }
        Task {
            var results: [String: (name: String, text: String, ok: Bool)] = [:]
            var left = waiting
            while !left.isEmpty {
                for (id, s) in sessions where results[id] == nil && !s.isBusy {
                    results[id] = (s.agent.name, s.finalText, s.phase != .failed)
                }
                for p in left where p.after.allSatisfy({ results[$0] != nil }) {
                    left.removeAll { $0 == p }
                    guard let a = agents(p.who).first else { continue }
                    CrewLink.shared.waits[a.id] = nil
                    // From here on the run itself is on record, or the user hears that it won't start.
                    defer { Expectations.shared.settle("part>\(a.id)") }
                    let from = p.after.compactMap { results[$0] }
                    guard from.allSatisfy(\.ok) else {
                        // Whoever they waited for was stopped or failed: starting anyway would build on nothing.
                        results[a.id] = (a.name, "", false)
                        done("\(a.name) didn't start: \(GroupChats.list(from.filter { !$0.ok }.map(\.name))) didn't finish.", ask: true, spoken: spoken)
                        continue
                    }
                    let given = from.map { "<crew_update from=\"\($0.name)\" status=\"done\">\n\($0.text.prefix(8000))\n</crew_update>" }.joined(separator: "\n")
                    let s = Crew.shared.session(for: a)
                    if s.isBusy { s.steer(p.text + "\n" + given) }
                    else { s.run(p.text, context: (spoken ? LiveMode.crewContext + "\n" : "") + "What this part waited for:\n" + given, viaVoice: spoken, keepThread: true, moment: moment) }
                    sessions[a.id] = s
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
}

extension DockController {
    /// Whether agents may be seen moving by themselves: not with Reduce Motion, in Background Mode, or while a drag is on.
    private var mayFly: Bool { Pour.shared.allowed() && isVisible && !BackgroundMode.shared.isOn && draggingAgent == nil && ghost == nil && !trayCarried }

    /// Agents lifted off the dock or the basket with no hand under them.
    func flight(_ members: [AgentProfile], from start: NSPoint?, grouping: Bool = false, over t: DropTarget? = nil) -> HUDPanel? {
        guard mayFly, let start else { return nil }
        let model = GhostModel()
        model.grouping = grouping; model.target = t
        let g = PanelFactory.make(HUDPanel.self, root: Carried(members: members, model: model), size: Carried.size)
        g.ignoresMouseEvents = true
        g.level = .popUpMenu
        g.setFrameOrigin(NSPoint(x: start.x - Carried.size.width / 2, y: start.y - Carried.size.height / 2))
        g.orderFrontRegardless()
        return g
    }

    /// Takes agents from where they are onto a target, which lights up as it does under a drag. Returns how long that takes.
    func fly(_ members: [AgentProfile], from start: NSPoint?, onto t: DropTarget, at p: NSPoint) -> TimeInterval {
        guard let lead = members.first else { return 0 }
        guard let g = flight(members, from: start, over: t) else {
            if !BackgroundMode.shared.isOn, isVisible { flash(t, lead) }
            return 0
        }
        let time = 0.42
        flash(t, lead)
        g.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = time
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.05, 0.15, 1)
            // The frame, not the origin: only that is animated.
            g.animator().setFrame(NSRect(origin: NSPoint(x: p.x - Carried.size.width / 2, y: p.y - Carried.size.height / 2), size: g.frame.size), display: true)
        }, completionHandler: { Task { @MainActor in self.settle(g, at: p, tint: members.count > 1 ? DS.accentNS : lead.nsTint) } })
        return time + 0.1
    }

    private func flash(_ t: DropTarget, _ lead: AgentProfile) {
        guard t.frame.width > 1, draggingAgent == nil, ghost == nil, !trayCarried else { return }
        hoveredTarget = t
        showHighlight(t, agent: lead)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            guard let self, self.draggingAgent == nil, self.ghost == nil, self.hoveredTarget == t else { return }
            self.hoveredTarget = nil
            self.showHighlight(nil, agent: lead)
        }
    }

    /// The agents sink into what they were let go on.
    func settle(_ g: HUDPanel, at m: NSPoint, tint: NSColor) {
        Ripple.play(at: m, tint: tint)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            g.animator().alphaValue = 0
            g.animator().setFrame(NSRect(x: m.x - 12, y: m.y - 12, width: 24, height: 24), display: true)
        }, completionHandler: { Task { @MainActor in g.orderOut(nil) } })
    }
}
