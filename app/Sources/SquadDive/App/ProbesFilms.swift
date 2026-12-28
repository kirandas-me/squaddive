import AppKit
import SwiftUI

/// `--tour film:<scene>`: the README's films of SquadDive's own window. The agents, their work and what they fetch are real; the
/// clicks and keys come from here. Scenes: board, agent, and pages for the README's
/// pictures. SQUADDIVE_FILM_FOLDER is the folder the agent scene asks about, and where the pictures go.
extension Tour {
    /// Somebody who has used the app for a while, instead of the first run.
    func seed() {
        let d = UserDefaults.standard
        d.set(true, forKey: "setupDone"); d.set(true, forKey: "welcome.about"); d.set(false, forKey: "speakReplies")
        Personality.shared.callMe = "Alex"
        AboutYou.shared.set { $0.place = "Lisbon, Portugal"; $0.latitude = 38.72; $0.longitude = -9.14 }
        Crew.shared.load()
        guard Crew.shared.agents.isEmpty else { return }
        for n in ["Nova", "Maya", "Atlas"] { _ = Crew.shared.add(n) }
    }

    func film(_ scene: String) async {
        let chat = ChatWindowController.shared
        chat.go(.dashboard); await wait(0.6)
        if let s = NSScreen.main { chat.place(NSRect(x: s.frame.midX - 640, y: s.frame.midY - 470, width: 1280, height: 940)) }
        await wait(1.4)
        switch scene {
        case "board": await board()
        case "agent": await newAgent()
        case "pages": await pages()
        default: check(false, "there is a scene called \(scene)")
        }
    }

    private func mark(_ what: String) { say(String(format: "at %.2f %@", Date().timeIntervalSince1970, what)) }

    private func ask(_ text: String) async {
        await press("keep an eye on?", part: true); await wait(0.25)
        await type(text, pace: 0.028); await wait(0.35)
        enter()
    }

    private func board() async {
        let dash = Dashboard.shared, desk = BoardDesk.shared
        mark("built in")
        await press("Add Weather where I am"); await wait(1.6)
        mark("asking")
        for t in ["Chart the euro against the dollar, last 30 days",
                  "Count down to the next rocket launch",
                  "My flight from Lisbon to Berlin left 70 minutes ago and takes 3 h 30",
                  "World clock with clock faces for Lisbon, New York and Tokyo",
                  "Top 3 stories on Hacker News",
                  "Count my glasses of water, 8 a day",
                  "To-do: send the contract, book the Berlin hotel, call Dana",
                  "Weather in Singapore and in Sydney"] {
            await ask(t); await wait(0.9)
        }
        mark("asked")
        check(await until(150) { desk.open.isEmpty && !Crew.shared.sessions.contains { $0.isBusy } }, "everything asked for is there")
        for w in dash.widgets { say("   \(w.title) (\(w.kind)) \(w.source.map { "from \($0.type)" } ?? "") \(w.error ?? "") \(w.data.prefix(160))") }
        for a in desk.asks { say("   \(a.text.prefix(40)): \(a.answer?.prefix(200) ?? "made")") }
        say(String(format: "   cost $%.2f", Crew.shared.sessions.reduce(0) { $0 + $1.costUSD }))
        mark("made"); await wait(3)
        await tidy()
    }

    /// The finished board once more: opened again, used, and in the dark.
    func tidy() async {
        let chat = ChatWindowController.shared
        if let a = Crew.shared.agents.first { chat.look(at: a.id) }
        await wait(1.2)
        mark("again"); await press("Board"); await wait(4)
        for _ in 0..<3 { await press("One more", within: 1); await wait(0.5) }
        await press("send the contract", within: 1, part: true); await wait(1.5)
        mark("dark"); Settings.shared.appearance = "dark"; await wait(5)
        mark("end")
    }

    private func newAgent() async {
        let crew = Crew.shared
        mark("start")
        await press("New agent"); await wait(1.5)
        await type("Theo", pace: 0.14); await wait(1.3)
        await press("Continue"); await wait(1.6)
        await press("I’ll only type")
        guard check(await until(5) { Welcome.shared.window == nil && crew.agents.contains { $0.name == "Theo" } }, "Theo has joined"), let theo = crew.agents.first(where: { $0.name == "Theo" }) else { return }
        await wait(1.6)
        mark("asking")
        if let f = ProcessInfo.processInfo.environment["SQUADDIVE_FILM_FOLDER"] { ChatWindowController.shared.attach([URL(fileURLWithPath: f)]); await wait(0.9) }
        check(window?.firstResponder is NSTextView, "the answer can be typed right away")
        if !(window?.firstResponder is NSTextView) { return }
        await type("You look after our suppliers. What did we spend in November, and who went up the most?", pace: 0.03); await wait(0.4)
        enter()
        let s = crew.session(for: theo)
        _ = await until(6) { s.isBusy }
        check(await until(60) { !s.isBusy && !s.finalText.isEmpty }, "Theo answers")
        say("   \(s.finalText.prefix(400))"); say(String(format: "   cost $%.2f", s.costUSD))
        mark("answered"); await wait(3)
        await press("Theo", within: 2, part: true); await wait(0.2)
        if ChatWindowController.shared.over != .details { ChatWindowController.shared.toggle(.details) }
        await wait(4)
        mark("end")
    }

    /// Pictures of the pages, with what an agent put there when it was asked to.
    private func pages() async {
        let chat = ChatWindowController.shared, dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SQUADDIVE_FILM_FOLDER"] ?? NSTemporaryDirectory())
        guard let nova = Crew.shared.agents.first(where: { $0.name == "Nova" }) else { return }
        chat.look(at: nova.id); await wait(1); chat.wantsFocus.toggle(); await wait(0.4)
        await type("Every weekday at 9, tell me which invoices are due. Every Friday at 4 pm, draft the supplier summary. Put “Renew the domain” on my list for January 5 and “Call Dana” for tomorrow.", pace: 0.004); enter()
        let s = Crew.shared.session(for: nova)
        check(await until(90) { !s.isBusy && !s.finalText.isEmpty }, "the tasks are there"); say("   \(s.finalText.prefix(300))")
        await type("Remember: Dana runs purchasing at Northwind in Kingston. We visit her on December 29. Priya does our books and works with Harbor Print and Lindgren. I prefer trains to flights, and short emails.", pace: 0.004); enter()
        await wait(2); check(await until(90) { !s.isBusy }, "and what to remember"); say("   \(s.finalText.prefix(300))")
        say(String(format: "   cost $%.2f", s.costUSD))
        for look in ["light", "dark"] {
            Settings.shared.appearance = look; await wait(0.8)
            for (name, route) in [("connectors", MainRoute.connectors), ("tasks", .tasks), ("memory", .memory)] {
                chat.go(route); await wait(name == "memory" ? 4 : 1.6)
                if let n = window?.windowNumber { try? await UIDemo.captureWindow(n, to: dir.appendingPathComponent("\(name)-\(look).png")) }
            }
        }
        mark("end")
    }
}
