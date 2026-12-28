import AppKit
import Testing
@testable import SquadDive

/// Commands that run without a model, and the near misses that must reach one.
@MainActor
@Suite("Instant commands")
struct InstantTests {
    private func step(_ said: String, spoken: Bool = true) -> [String: Any]? { LiveInstant.command(for: said, spoken: spoken, pointer: CGPoint(x: 40, y: 50))?.steps.first }

    @Test("Keys and shortcuts", arguments: [
        ("press cmd+t", "cmd+t"), ("Press command T.", "cmd+t"), ("press return", "return"), ("hit the escape key", "escape"), ("press ⌘⇧T", "cmd+shift+t"),
        ("press page down", "page_down"), ("press f5", "f5"), ("press cmd+.", "cmd+."), ("press cmd++", "cmd+="), ("press command s please", "cmd+s"),
        ("next tab", "ctrl+tab"), ("go to the previous tab", "ctrl+shift+tab"), ("Open a new tab.", "cmd+t"), ("close this tab", "cmd+w"),
        ("next window", "cmd+`"), ("previous window", "cmd+shift+`"), ("Minimise.", "cmd+m"), ("minimize the window", "cmd+m"), ("hide this app", "cmd+h"),
        ("zoom in", "cmd+="), ("zoom out", "cmd+minus"), ("scroll to the top", "cmd+up"), ("OK SquadDive, go back", "cmd+["),
    ])
    func keys(_ said: String, _ key: String) throws {
        #expect(step(said)?["key"] as? String == key)
        #expect(key.split(separator: "+").last.map { Input.keyCode(String($0)) != nil } == true)
    }

    @Test("Clicks land where the pointer was", arguments: [("Click.", "click"), ("click here", "click"), ("double-click", "double_click"), ("right click at the pointer", "right_click")])
    func clicks(_ said: String, _ kind: String) {
        #expect(step(said)?[kind] as? CGPoint == CGPoint(x: 40, y: 50))
        #expect(step(said)?.count == 1)
    }

    @Test("Text to type keeps its capitals and punctuation", arguments: [
        ("type hello", "hello"), ("Type Hello World.", "Hello World"), ("type \"see you at 5, ok\"", "see you at 5, ok"), ("type “the date and send it”", "the date and send it"),
        ("please type I'm on my way", "I'm on my way"), ("type: yes please", "yes please"), ("type \"Done.\"", "Done."),
    ])
    func typing(_ said: String, _ text: String) { #expect(step(said)?["type"] as? String == text) }

    @Test func aTypedFullStopIsMeant() {
        #expect(step("type Done.", spoken: false)?["type"] as? String == "Done.")
        #expect(step("type Done.", spoken: true)?["type"] as? String == "Done")
    }

    @Test("Websites", arguments: [
        ("open example.com", "https://example.com"), ("Open Amazon.com.", "https://Amazon.com"), ("open github.com/trending", "https://github.com/trending"),
        ("go to github dot com", "https://github.com"), ("open https://notes.md", "https://notes.md"), ("visit bbc.co.uk please", "https://bbc.co.uk"),
        ("open mailto:hello@example.com?subject=Hello%20there", "mailto:hello@example.com?subject=Hello%20there"),
    ])
    func websites(_ said: String, _ url: String) { #expect(step(said)?["open"] as? String == url) }

    @Test("Apps and folders", arguments: [
        ("Open Calculator.", "/System/Applications/Calculator.app"), ("open the calculator app", "/System/Applications/Calculator.app"),
        ("switch to com.apple.calculator", "/System/Applications/Calculator.app"), ("launch terminal", "/System/Applications/Utilities/Terminal.app"),
        ("open the Downloads folder", NSHomeDirectory() + "/Downloads"), ("open my documents", NSHomeDirectory() + "/Documents"),
        ("open Music", "/System/Applications/Music.app"), ("open the Music folder", NSHomeDirectory() + "/Music"),
    ])
    func opens(_ said: String, _ target: String) { #expect(step(said)?["open"] as? String == target) }

    @Test("Near misses go to the model", arguments: [
        // Tasks that start like a command.
        "click the send button", "click on that link", "double click the file", "right click it and copy", "scroll down until you see the price", "scroll",
        "press send", "press the button", "press command", "press command t twice", "hit reply", "press shift shift a",
        "next slide", "close the window", "close all tabs", "close", "save", "save this", "hide the sidebar", "minimise the video player", "find this", "copy the link",
        "zoom in on the map", "go back to the report", "undo the last three changes",
        // Text that says what to type instead of being it.
        "type my address", "type a reply to Sam", "type the date", "type it again", "type hello and press return", "type hello then send it", "type hello in the search box",
        "type hello three times", "type up my notes", "type an email saying I'm late", "type \"a\" and \"b\"", "type \"unfinished", "type hello and hit enter", "type",
        "type \"one\ntwo\"",
        // Things to open that aren't exactly an app, a folder or a site.
        "open my last email from Sam", "open notes.md", "open run.sh", "open the report folder", "open example.notatld", "open sam@example.com", "open safari and search for cats",
        "open calculatr", "open file:///etc/passwd", "open javascript:alert(1)", "open mailto:a@b.com?cc=x@y.com", "open", "switch to example.com",
        "what is on example.com", "again", "a little more",
    ])
    func toTheModel(_ said: String) { #expect(LiveInstant.command(for: said, spoken: true) == nil, "\(String(describing: step(said)))") }

    @Test func appNamesInOrder() {
        func app(_ path: String, _ own: [String], _ shown: String) -> InstantTarget.App { .init(path: path, id: path, names: [[path], own, [shown]]) }
        let calc = app("Calculator", ["com.apple.calculator"], "Rechner"), other = app("Rechner", ["org.other"], "Other"), notes = app("Notes", [], "Notizen")
        #expect(InstantTarget.match("rechner", in: [calc, notes]) == calc)            // a translated name works
        #expect(InstantTarget.match("rechner", in: [calc, other]) == other)           // but never beats an app's own
        #expect(InstantTarget.match("notizen", in: [notes, app("B", [], "Notizen")]) == nil)   // two apps share it: open neither
        #expect(InstantTarget.match("note", in: [notes]) == nil)
    }

    @Test("Stop", arguments: [("Stop.", LiveInstant.Stop.one), ("cancel that", .one), ("stop everything", .all)])
    func stop(_ said: String, _ what: LiveInstant.Stop) { #expect(LiveInstant.stop(in: said) == what) }

    @Test("Not a stop", arguments: ["stop the music", "stop sending those emails", "cancel my meeting", "don't stop", "thanks"])
    func notStop(_ said: String) { #expect(LiveInstant.stop(in: said) == nil) }

    @Test("An open question keeps the answer with the agent", arguments: [
        ("Which app should I open?", true), ("I found two.\n\nWhich one do you mean? **Safari or Chrome?**", true), ("Shall I send it? I can also wait.", true),
        ("Done.", false), ("What did I do? I closed it.\n\nAll tabs are closed.", false), ("See https://example.com/a?b=c for more.", false),
    ])
    func questions(_ reply: String, _ asks: Bool) { #expect(AgentSession.asks(reply) == asks) }

    @MainActor @Test func refusalsAreWordedForTheUser() {
        #expect(LiveInstant.explain(PrivateApps.error("Notes")) == "You keep Notes private, so nothing was done. Change that in Settings › Mac permissions.")
        for e in [PrivateApps.error(nil), PrivateApps.coveredError, OffLimits.promptError, OffLimits.passwordError] {
            #expect(!LiveInstant.explain(e).contains("the user") && !LiveInstant.explain(e).contains("agents"))
        }
    }
}
