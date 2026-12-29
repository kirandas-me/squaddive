import CoreGraphics
import Foundation
import Testing
@testable import SquadDive

/// What a sentence asks of the squad: when the words settle it, and the many times they don't.
@Suite struct SquadSpeechTests {
    typealias S = SquadSpeech

    func squad(basket: [String] = [], last: [String] = []) -> S {
        S(members: [.init(id: "friday", calls: ["friday"], isChief: true), .init(id: "iris", calls: ["iris"]), .init(id: "maya", calls: ["maya"]), .init(id: "atlas", calls: ["atlas"])],
          basket: basket, lastTeam: last)
    }
    func read(_ s: String, basket: [String] = [], last: [String] = []) -> [S.Command]? { squad(basket: basket, last: last).commands(in: s) }
    func send(_ who: [String], _ place: S.Place, _ request: String?, _ said: String, basket: [String] = [], last: [String] = []) {
        guard case .send(let e)? = read(said, basket: basket, last: last)?.last else { Issue.record("“\(said)” → \(String(describing: read(said, basket: basket, last: last)))"); return }
        #expect(e.who == who, "\(said)"); #expect(e.place == place, "\(said)"); #expect(e.request == request, "\(said)")
    }

    @Test func fillsTheBasket() {
        for s in ["Put Maya and Atlas in the basket.", "put maya and atlas into the group basket", "Friday, put Maya and Atlas in the cart", "Please add Maya and Atlas to the tray.",
                  "Can you put Maya and Atlas in the basket?", "drop Maya, Atlas in the basket", "group Maya and Atlas together", "gather Maya and Atlas", "Hey Friday, group Maya and Atlas."] {
            #expect(read(s) == [.gather(["maya", "atlas"])], "\(s)")
        }
        #expect(read("Put everyone in the basket.") == [.gather(["friday", "iris", "maya", "atlas"])])
        #expect(read("Add Mayo to the basket") == [.gather(["maya"])], "one misheard letter")
        #expect(read("Add Iris too", basket: ["maya"]) == [.gather(["iris"])])
        #expect(read("Add Iris to the group", basket: ["maya"]) == [.gather(["iris"])])
        #expect(read("Add Iris to the group") == nil, "no group on the screen")
    }

    @Test func takesOutEmptiesAndOpens() {
        #expect(read("Take Maya out of the basket", basket: ["maya", "atlas"]) == [.takeOut(["maya"])])
        #expect(read("Remove Atlas from the group.", basket: ["maya", "atlas"]) == [.takeOut(["atlas"])])
        #expect(read("Take Maya out", basket: ["maya", "atlas"]) == [.takeOut(["maya"])])
        #expect(read("Take Maya out") == nil, "she isn't in it")
        #expect(read("Take everyone out of the basket", basket: ["maya", "atlas"]) == [.emptyBasket])
        for s in ["Empty the basket", "clear the cart", "Close the tray, please.", "reset the group"] { #expect(read(s, basket: ["maya"]) == [.emptyBasket], "\(s)") }
        // Emptied and filled again in one breath, whatever the group is called.
        for s in ["Empty the group and put Maya in it", "Empty the basket and put Maya in the group", "clear the tray, then add Maya to it", "Empty the basket and put Maya in the basket"] {
            #expect(read(s, basket: ["iris", "atlas"]) == [.emptyBasket, .gather(["maya"])], "\(s)")
        }
        for s in ["Open the group chat", "open the chat", "Start a group chat.", "open their chat"] { #expect(read(s, basket: ["maya", "atlas"]) == [.openChat(["maya", "atlas"])], "\(s)") }
        #expect(read("Start a group chat with Maya and Atlas") == [.openChat(["maya", "atlas"])])
        #expect(read("Open the group chat") == nil)
    }

    @Test func dropsOnThis() {
        send(["maya"], .here(nil), nil, "Drop Maya on this")
        send(["maya"], .here(nil), nil, "Drop Maya here.")
        send(["maya"], .here(.folder), "find the totals", "Put Maya on this folder and find the totals.")
        send(["maya", "atlas"], .here(nil), "check the numbers", "Send Maya and Atlas to this and have them check the numbers")
        send(["maya", "atlas"], .here(nil), nil, "Drop them on that", basket: ["maya", "atlas"])
        send(["maya", "atlas"], .here(.window), nil, "Drop the group on this window", last: ["maya", "atlas"])
        send(["friday", "iris", "maya", "atlas"], .here(nil), "summarize it", "Drop everyone on this and summarize it")
        send(["atlas"], .here(.file), nil, "Give Atlas this file")
        send(["atlas"], .here(.file), nil, "Give this file to Atlas")
        #expect(read("Drop them on this") == nil, "nobody to be “them”")
    }

    @Test func dropsOnThingsByName() {
        send(["maya", "atlas"], .named("Invoices", .folder), "find the totals", "Maya and Atlas, take the Invoices folder and find the totals.")
        send(["maya"], .named("Invoices", .folder), nil, "Drop Maya on the Invoices folder")
        send(["maya"], .named("Q3 report.pdf", nil), "summarize it", "Drop Maya on Q3 report.pdf and summarize it")
        send(["maya"], .named("Order form", .file), nil, "Put Maya on the file called Order form")
        send(["maya"], .named("Notes", .window), nil, "Move Maya to the Notes window")
        send(["iris"], .named("pricing", .tab), "read it", "Send Iris to the pricing tab and read it")
        send(["maya", "atlas"], .named("Research and Development", .folder), nil, "drop Maya and Atlas on the Research and Development folder")
        send(["maya"], .named("Downloads", nil), nil, "Send Maya to Downloads")
        send(["maya", "iris"], .named("contract", .file), "check the contract file for dates", "Maya and Iris, check the contract file for dates")
    }

    @Test func gathersThenDrops() {
        let c = read("Put Maya and Atlas in the basket and drop them on this folder")
        #expect(c?.first == .gather(["maya", "atlas"]))
        guard case .send(let e)? = c?.last, c?.count == 2 else { Issue.record("\(String(describing: c))"); return }
        #expect(e.who == ["maya", "atlas"] && e.place == .here(.folder))
    }

    /// Sentences that sound alike and mean something else. They go where they always went.
    @Test func leavesTheRestAlone() {
        for s in ["Drop Maya a line", "Send Maya an email", "Put Maya on hold", "Put Maya on speaker", "Put the milk in the basket", "Add a basket to the page", "Empty the trash",
                  "Clear the cart on Amazon", "Drop the file on the desktop", "What's in the basket?", "Is Maya in the basket?", "Who is in the group?", "Put this in the Invoices folder",
                  "Move the invoices to the Archive folder", "Open the group chat in Slack", "Add Maya's number to my contacts", "Send the report to Maya and Atlas by email",
                  "Call Maya", "Text Atlas that I'm late", "Take a note", "Take a screenshot of this", "Summarize this folder", "Open Safari", "Put it on my calendar",
                  "Drop everything and listen", "Send them the file", "Tell me about Maya", "How are Maya and Atlas doing?", "Did Maya finish?", "Remove the background from this picture",
                  "Maya and Atlas are working on the invoices", "Ask Maya and Atlas", "The basket is full", "Get me the Maya documentation", "Show me the atlas",
                  "Tell Maya on Slack that the build is done", "Ask Atlas by email to send the files", "Let Maya know", "Maya's basket", "Drop a pin here",
                  "Which folder did you put Maya on?", "Group the photos by date", "Gather the receipts from March", "Start a chat", "Close the window", "/task put Maya in the basket"] {
            #expect(read(s) == nil, "“\(s)” → \(String(describing: read(s)))")
        }
    }

    /// To one agent, as `Crew.route` already does it.
    @Test func leavesOneAgentToTheRouter() {
        for s in ["Maya, find the pricing terms", "Atlas, take a note", "Maya, ask Iris about the figures", "Maya, email Atlas, Iris and Bob the notes", "Maya, finish what you and Atlas were doing",
                  "Maya, compare notes with Atlas and Iris", "Maya, take over", "Maya, take care of the invoices", "Maya, stop", "Friday, scroll down"] {
            #expect(read(s) == nil, "“\(s)” → \(String(describing: read(s)))")
        }
    }

    @Test func sharesOneRequest() {
        // "The totals" may be something near them; if it isn't, both get the words as they were said.
        #expect(read("Maya and Atlas, both check the totals") == [.send(.init(who: ["maya", "atlas"], place: .named("totals", nil), request: "check the totals", whole: "check the totals", addressed: true))])
        #expect(read("Maya and Atlas, both look for typos in the draft") == [.together(["maya", "atlas"], "look for typos in the draft")])
        #expect(read("Maya, Iris and Atlas: each take one city and find its population") == [.together(["maya", "iris", "atlas"], "take one city and find its population")])
        #expect(read("Everyone, find a name for the launch") == [.together(["friday", "iris", "maya", "atlas"], "find a name for the launch")])
        #expect(read("Tell Maya and Atlas to compare the two plans") == [.together(["maya", "atlas"], "compare the two plans")])
        #expect(read("Maya and Atlas") == nil)
    }

    @Test func passesOn() {
        #expect(read("Tell Atlas to use that file") == [.tell("atlas", "use that file")])
        #expect(read("Ask Maya to check the totals") == [.tell("maya", "check the totals")])
        #expect(read("Have Iris draft the intro") == [.tell("iris", "draft the intro")])
        #expect(read("Now you, Maya") == [.tell("maya", "Now you")])
        #expect(read("Your turn, Atlas") == [.tell("atlas", "Your turn")])
        guard case .tell("maya", let t)? = read("Do the same for the other one, Maya")?.first else { Issue.record("not passed on"); return }
        #expect(t == "Do the same for the other one")
    }

    @Test func splitsParts() {
        func parts(_ s: String) -> [S.Part]? { if case .parts(let p)? = read(s)?.first { p } else { nil } }
        #expect(parts("Maya, add up the invoices. Atlas, make a slide about the launch.") == [.init(who: ["maya"], text: "add up the invoices"), .init(who: ["atlas"], text: "make a slide about the launch")])
        #expect(parts("Maya find the cheapest flight and Atlas book a table for two") == [.init(who: ["maya"], text: "find the cheapest flight"), .init(who: ["atlas"], text: "book a table for two")])
        #expect(parts("Maya, check the contract while Iris drafts the reply")?.last == .init(who: ["iris"], text: "draft the reply"))
        #expect(parts("Friday, open the calendar, and Maya, list the overdue invoices")?.map(\.who) == [["friday"], ["maya"]])
        #expect(parts("Ask Maya to find the figures and Atlas to draw the chart") == [.init(who: ["maya"], text: "find the figures"), .init(who: ["atlas"], text: "draw the chart")])
        #expect(parts("For the launch: Maya, write the post. Atlas, draw the banner.")?.map(\.text) == ["For the launch: write the post", "For the launch: draw the banner"])
        #expect(parts("Maya and Iris, read the reports. Atlas, prepare the slides.")?.map(\.who) == [["maya", "iris"], ["atlas"]])
        // A sentence before the first name is for all of them.
        #expect(parts("We leave for Lisbon on May 12th. Maya, find flights, Atlas, book a table for two.")
            == [.init(who: ["maya"], text: "We leave for Lisbon on May 12th. Find flights"), .init(who: ["atlas"], text: "We leave for Lisbon on May 12th. Book a table for two")])
        #expect(parts("Our big pitch is on January 12th, in San Francisco, Maya, find flights, Atlas, book a table for two.")?.map(\.text)
            == ["Our big pitch is on January 12th, in San Francisco. Find flights", "Our big pitch is on January 12th, in San Francisco. Book a table for two"])
        #expect(parts("Send the report to Sam. Maya, find the figures. Atlas, draw the chart.") == nil)
        #expect(parts("I like what Iris did. Maya, find the figures. Atlas, draw the chart.") == nil)
    }

    /// As the speech model writes it: commas for full stops, names in small letters, a sentence put together from two.
    @Test func splitsWhatWasHeard() {
        for said in ["Maya, list the files in the folder, iris, count the words in the report, atlas, Draw a chart of the sales.",
                     "Maya, list the files in the folder. Iris, count the words in the report. Atlas, draw a chart of the sales."] {
            guard case .parts(let p)? = read(said)?.first else { Issue.record("\(said) → \(String(describing: read(said)))"); continue }
            #expect(p.map(\.who) == [["maya"], ["iris"], ["atlas"]] && p.allSatisfy(\.after.isEmpty), "\(p)")
            #expect(p.map { $0.text.lowercased() } == ["list the files in the folder", "count the words in the report", "draw a chart of the sales"])
        }
    }

    @Test func ordersPartsThatNeedEachOther() {
        func parts(_ s: String) -> [S.Part]? { if case .parts(let p)? = read(s)?.first { p } else { nil } }
        #expect(parts("Maya, add up the invoices. Atlas, make a chart from Maya's numbers.")?.last?.after == ["maya"])
        #expect(parts("Maya, add up the invoices, then Atlas, make a chart of the totals")?.last?.after == ["maya"])
        #expect(parts("Maya, find the figures. Once Maya is done, Atlas, draw the chart.") == [.init(who: ["maya"], text: "find the figures"), .init(who: ["atlas"], text: "draw the chart", after: ["maya"])])
        #expect(parts("Maya, find the figures, and after that, Atlas, draw the chart.")?.last?.after == ["maya"])
        #expect(parts("Maya, find the figures. Iris, call the bank. When Maya and Iris are done, Atlas, write it up.")?.last?.after == ["maya", "iris"])
        // In a circle, or with an "it" from someone else's part: the lead sorts that out.
        #expect(parts("Maya, use Atlas's numbers. Atlas, use Maya's numbers.") == nil)
        #expect(parts("Maya, find the figures. Atlas, put them in a slide.") == nil)
        #expect(parts("Maya, find the figures. Atlas, draw the chart. Then send me both results.") == nil)
    }

    @Test func takesBackWhatWasTakenBack() {
        #expect(read("Put Maya in the basket, no, Atlas.") == [.gather(["atlas"])])
        #expect(read("Put Maya in the basket. Actually, empty the basket.") == [.emptyBasket])
        send(["atlas"], .here(nil), nil, "Drop Maya on this, sorry, Atlas")
        send(["maya"], .named("Contracts", .folder), nil, "Drop Maya on the Invoices folder, no wait, the Contracts folder")
        #expect(read("Drop Maya on this, actually never mind that") == nil)
    }

    @Test func knowsAHalfSentence() {
        let s = squad()
        for t in ["Maya and Atlas,", "Maya and Atlas.", "Drop Maya on", "Put Maya and Atlas on the", "Send Maya to", "Maya,", "Maya, list the files. Iris, count the words, Atlas.", "Maya, find the figures, and Atlas,"] { #expect(s.unfinished(t), "\(t)") }
        for t in ["Maya", "Drop Maya on this", "Put Maya in the basket", "Open Safari", "Yes", "Stop", "Maya, find the totals", "Do the same for the other one, Maya", "Maya, ask Atlas", "Maya, work with Iris and Atlas"] { #expect(!s.unfinished(t), "\(t)") }
    }

    @Test func joinsTheHalves() {
        #expect(read(SquadSpeech.joined("Maya and Atlas.", "Both look for typos.")) == [.together(["maya", "atlas"], "look for typos")])
        send(["maya"], .here(.folder), nil, SquadSpeech.joined("Drop Maya on.", "this folder."))
        #expect(SquadSpeech.joined("Maya, find the figures. Atlas.", "Draw the chart.") == "Maya, find the figures. Atlas, Draw the chart.")
    }

    /// Fast enough to try on every turn. The quickest of many reads is the one measured: on a busy machine the slower ones say
    /// how busy it is, not how long a read takes.
    @Test func readsInNoTime() {
        let s = squad()
        var quickest = Double.infinity
        for _ in 0..<100 {
            let t0 = Date()
            _ = s.commands(in: "Maya, add up the invoices from March and April and write the totals in a table. Atlas, make a slide about the launch.")
            quickest = min(quickest, Date().timeIntervalSince(t0))
        }
        #expect(quickest < 0.02)
    }
}

@Suite struct NamedTargetTests {
    let root: String
    init() throws {
        root = NSTemporaryDirectory() + "squad-targets-" + UUID().uuidString
        for d in ["Clients/Invoices", "Archive/Invoices", "Clients/Reports"] { try FileManager.default.createDirectory(atPath: root + "/" + d, withIntermediateDirectories: true) }
        for f in ["Clients/Pricing.csv", "Clients/Invoices.txt"] { try "x".write(toFile: root + "/" + f, atomically: true, encoding: .utf8) }
    }
    func window(_ path: String) -> DropTarget { var t = NamedTarget.file(root + "/" + path)!; t.frame = CGRect(x: 10, y: 10, width: 300, height: 200); return t }
    func app(_ name: String, _ title: String, _ id: CGWindowID) -> DropTarget { DropTarget(kind: .app, title: title, appName: name, bundleID: name, frame: CGRect(x: 0, y: 0, width: 100, height: 100), windowID: id) }
    func path(_ f: NamedTarget.Found) -> String? { if case .one(let t) = f { t.path.map { String($0.dropFirst(root.count + 1)) } } else { nil } }

    @Test func findsWhatIsNearest() {
        var o = NamedTarget.Open(folders: [window("Clients")])
        #expect(path(NamedTarget.choose("invoices", .folder, among: o)) == "Clients/Invoices")
        #expect(path(NamedTarget.choose("Pricing", .file, among: o)) == "Clients/Pricing.csv")
        #expect(path(NamedTarget.choose("invoices", .file, among: o)) == "Clients/Invoices.txt", "the kind decides between them")
        o.selection = [root + "/Archive/Invoices"]
        #expect(path(NamedTarget.choose("Invoices", .folder, among: o)) == "Archive/Invoices", "what's selected comes first")
    }

    @Test func neverPicksOneOfSeveral() {
        let o = NamedTarget.Open(folders: [window("Clients"), window("Archive")])
        guard case .several(let all) = NamedTarget.choose("Invoices", .folder, among: o) else { Issue.record("picked one"); return }
        #expect(all.count == 2)
        #expect(SquadHands.labels(all) == ["the one in Clients", "the one in Archive"])
        #expect(SquadHands.question(all) == "Which one: the one in Clients or the one in Archive?")
        #expect(SquadHands.answer("the second one", to: all) == all[1])
        #expect(SquadHands.answer("The one in Clients.", to: all) == all[0])
        #expect(SquadHands.answer("invoices", to: all) == nil, "that's both")
        #expect(SquadHands.answer("open Safari and find me a hotel", to: all) == nil)
        let mixed = [NamedTarget.file(root + "/Clients/Invoices")!, NamedTarget.file(root + "/Clients/Invoices.txt")!]
        #expect(SquadHands.answer("the folder", to: mixed) == mixed[0] && SquadHands.answer("the file, please", to: mixed) == mixed[1])
        #expect(SquadHands.answer("the folder", to: all) == nil && SquadHands.answer("the one", to: mixed) == nil)
        #expect(NamedTarget.choose("Invoice", .folder, among: o) == .none, "only exact names")
        #expect(NamedTarget.choose("Contracts", .folder, among: o) == .none)
    }

    @Test func findsWindowsAndTabs() {
        let notes = app("Notes", "Shopping", 1), report = app("Pages", "Q3 report — Edited", 2)
        var web = app("Safari", "Pricing — Acme", 3); web.kind = .web; web.url = "https://acme.com/pricing"
        var docs = app("Safari", "Docs", 4); docs.kind = .web; docs.url = "https://acme.com/docs"
        let o = NamedTarget.Open(windows: [notes, report], tabs: [web, docs])
        #expect(NamedTarget.choose("Notes", .window, among: o) == .one(notes))
        #expect(NamedTarget.choose("notes", nil, among: o) == .one(notes))
        #expect(NamedTarget.choose("Q3 report", .window, among: o) == .one(report))
        #expect(NamedTarget.choose("pricing", .tab, among: o) == .one(web))
        #expect(NamedTarget.choose("acme", .tab, among: o) == .several([web, docs]))
        #expect(NamedTarget.choose("Mail", .window, among: o) == .none)
    }

    @Test func readsFindersAnswer() {
        let o = NamedTarget.parse(finder: "s\t\(root)/Clients/Pricing.csv\nw\t\(root)/Clients/\t10\t20\t310\t220\n")
        #expect(o.selection == [root + "/Clients/Pricing.csv"])
        #expect(o.folders.first?.frame == CGRect(x: 10, y: 20, width: 300, height: 200) && o.folders.first?.kind == .folder)
    }

    @Test func leavesOutWhatIsNotTheUsers() {
        #expect(NamedTarget.isUsers("/Volumes/a/Documents/Invoices", home: "/Volumes/a"))
        for p in ["/Volumes/a/Library/Invoices", "/Volumes/a/code/node_modules/Invoices", "/Volumes/a/.cache/Invoices", "/Volumes/a/Apps/X.app/Contents/Invoices"] { #expect(!NamedTarget.isUsers(p, home: "/Volumes/a")) }
    }
}
