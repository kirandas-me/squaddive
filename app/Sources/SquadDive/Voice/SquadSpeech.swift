import Foundation

/// What a sentence asks of the squad, when the words alone settle it: who goes into the basket, who goes onto what, and who
/// does which part. Grammar only: it knows the agents' names and who is in the basket, and touches nothing. Anything it isn't
/// sure of is nil, and the lead agent gets the sentence as it was said.
struct SquadSpeech {
    struct Member: Equatable {
        let id: String
        /// What it answers to, lowercased, the full name first.
        let calls: [String]
        var isChief = false
    }

    enum Kind: String { case folder, file, window, tab }

    enum Place: Equatable {
        /// "this", "here", "that folder": what the user points at or has selected.
        case here(Kind?)
        case named(String, Kind?)

        /// Certainly a place, with nothing before it to say so: "this", "the Contracts folder", "notes.txt".
        var isPlain: Bool { if case .named(let n, nil) = self { !(n as NSString).pathExtension.isEmpty } else { true } }
    }

    struct Errand: Equatable {
        var who: [String]
        var place: Place
        var request: String?
        /// Everything after the names, for when the place turns out not to be one.
        var whole: String
        /// Said to the agents themselves, so they get the words whatever becomes of the place.
        var addressed = false
    }

    struct Part: Equatable {
        var who: [String]
        var text: String
        /// Whose results it needs before it can start.
        var after: [String] = []
    }

    enum Command: Equatable {
        case gather([String]), takeOut([String]), emptyBasket
        case openChat([String])
        case send(Errand)
        /// One request for several agents, who share it in a group chat.
        case together([String], String)
        case tell(String, String)
        case parts([Part])
    }

    let members: [Member]
    var basket: [String] = []
    /// The agents spoken to last, when they were several: "them" with an empty basket.
    var lastTeam: [String] = []
    /// The basket was named earlier in the sentence, so "it" and "the group" mean the basket, even an empty one.
    var named = false

    // MARK: Words

    struct Word {
        let core: String
        let range: Range<String.Index>
        /// Punctuation between the word before and this one.
        let before: String
    }

    static func words(_ text: String) -> [Word] {
        var out: [Word] = [], gap = "", start: String.Index?
        func isPart(_ i: String.Index) -> Bool {
            let c = text[i]
            if c.isLetter || c.isNumber || c == "_" || c == "@" { return true }
            // Inside a word: "it's", "report.pdf", "follow-up", "a/b".
            guard "'’.-/~+".contains(c), start != nil || "~/.".contains(c) else { return false }
            let next = text.index(after: i)
            return next < text.endIndex && (text[next].isLetter || text[next].isNumber || (c == "~" && text[next] == "/"))
        }
        for i in text.indices {
            if isPart(i) { if start == nil { start = i }; continue }
            if let s = start { out.append(Word(core: core(text[s..<i]), range: s..<i, before: gap)); start = nil; gap = "" }
            if !text[i].isWhitespace || text[i].isNewline { gap.append(text[i]) }
        }
        if let s = start { out.append(Word(core: core(text[s...]), range: s..<text.endIndex, before: gap)) }
        return out
    }

    private static func core(_ s: Substring) -> String { s.lowercased().replacingOccurrences(of: "’", with: "'") }

    /// A sentence being read from one word to the next.
    private struct Reader {
        let text: String
        let words: [Word]
        var i = 0
        var end: Int

        init(_ text: String) { self.text = text; words = SquadSpeech.words(text); end = words.count }

        var done: Bool { i >= end }
        var word: String { i < end ? words[i].core : "" }
        func at(_ k: Int) -> String { i + k < end && i + k >= 0 ? words[i + k].core : "" }
        /// A pause right before this word.
        var paused: Bool { i < end && !words[i].before.isEmpty }
        mutating func take(_ phrase: String) -> Bool {
            let p = phrase.split(separator: " ").map(String.init)
            guard i + p.count <= end, p.indices.allSatisfy({ words[i + $0].core == p[$0] && ($0 == 0 || words[i + $0].before.isEmpty) }) else { return false }
            i += p.count
            return true
        }
        mutating func take(anyOf phrases: [String]) -> String? { phrases.first { take($0) } }
        /// The rest as it was said, with its own punctuation.
        var rest: String { slice(i, end) }
        func slice(_ a: Int, _ b: Int) -> String {
            guard a < b, a < words.count else { return "" }
            let stop = b < words.count ? words[b - 1].range.upperBound : text.endIndex
            return String(text[words[a].range.lowerBound..<stop]).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.!—–-\n"))
        }
    }

    // MARK: Names

    /// The member named at word `k`, and how many words the name takes. Speech recognition is allowed one wrong letter.
    private func member(_ r: Reader, _ k: Int) -> (id: String, length: Int)? {
        guard k < r.end else { return nil }
        for exact in [true, false] {
            for m in members {
                for call in m.calls {
                    let p = call.split(separator: " ").map(String.init)
                    guard k + p.count <= r.end else { continue }
                    let hit = p.indices.allSatisfy { j in
                        let w = r.words[k + j].core
                        return (j == 0 || r.words[k + j].before.isEmpty) && (w == p[j] || !exact && p[j].count >= 4 && !Self.verbs.contains(w) && !Self.common.contains(w) && Crew.near(w, p[j]))
                    }
                    if hit { return (m.id, p.count) }
                }
            }
        }
        return nil
    }

    /// "Maya", "Maya and Atlas", "Maya, Iris & Atlas", "everyone", "them", "the group".
    private func who(_ r: inout Reader) -> [String]? {
        if r.take(anyOf: ["everyone", "everybody", "all of you", "all of them", "the whole squad", "the whole crew", "the whole group", "the squad", "the crew", "all the agents", "all agents"]) != nil {
            return members.map(\.id)
        }
        if r.take(anyOf: ["both of them", "the two of them", "them all", "them", "the group", "the basket"]) != nil {
            return !basket.isEmpty ? basket : lastTeam.count > 1 ? lastTeam : nil
        }
        return names(&r)
    }

    private func names(_ r: inout Reader) -> [String]? {
        guard let first = member(r, r.i) else { return nil }
        var ids = [first.id]
        r.i += first.length
        while !r.done {
            var k = r.i
            while k < r.end, ["and", "plus", "with", "&"].contains(r.words[k].core) { k += 1 }
            let joined = k > r.i || r.words[k < r.end ? k : r.i].before.contains(",") || r.words[k < r.end ? k : r.i].before.contains("&")
            guard joined, k - r.i <= 1, k < r.end, let m = member(r, k) else { break }
            if !ids.contains(m.id) { ids.append(m.id) }
            r.i = k + m.length
        }
        return ids
    }

    // MARK: Reading a sentence

    /// The commands in `said`, in order, or nil when it takes a model to tell.
    func commands(in said: String) -> [Command]? {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 1200, !text.hasPrefix("/"), members.count > 1 else { return nil }
        if let settled = settled(text) { return settled.commands }
        return read(text)
    }

    private func read(_ text: String) -> [Command]? {
        var r = Reader(text)
        guard !r.words.isEmpty, !asks(r) else { return nil }
        // The parts are read first, with the lead's own name still in place: it can have a part too.
        if let p = parts(r) { return [.parts(p)] }
        lead(&r)
        return basketCommands(r) ?? errand(r).map { [$0] } ?? addressed(r).map { [$0] } ?? handOver(r).map { [$0] }
    }

    /// A question is for an agent to answer ("can you put…" isn't one).
    private func asks(_ r: Reader) -> Bool {
        if ["can", "could", "would", "will"].contains(r.word), r.at(1) == "you" { return false }
        // "Do the same for…" isn't "do you…".
        if r.word == "do", !["you", "we", "they", "i"].contains(r.at(1)), !r.text.hasSuffix("?") { return false }
        return Self.askers.contains(r.word) || (r.text.hasSuffix("?") && !["can", "could"].contains(where: { w in r.words.contains { $0.core == w } }))
    }

    /// Words before the command itself.
    private func lead(_ r: inout Reader) {
        while !r.done {
            if let chief = members.first(where: \.isChief), let m = member(r, r.i), m.id == chief.id, r.i + m.length < r.end,
               !["and", "plus", "&"].contains(r.words[r.i + m.length].core), !r.words[r.i + m.length].before.contains("&"),
               Self.verbs.contains(r.words[r.i + m.length].core) || !r.words[r.i + m.length].before.isEmpty, r.words[r.i + m.length].core != "take" { r.i += m.length; continue }
            if r.take(anyOf: ["hey", "ok", "okay", "alright", "all right", "right", "so", "now", "then", "and", "please", "just", "go ahead and", "let's",
                              "can you", "could you", "would you", "will you", "i want you to", "i'd like you to"]) != nil {
                // "Now you, Maya" is said whole.
                if r.word == "you" { r.i -= 1; return }
                continue
            }
            return
        }
    }

    /// Nothing after the command but politeness.
    private func ends(_ r: Reader) -> Bool {
        var r = r
        while r.take(anyOf: ["please", "thanks", "thank you", "now", "right now", "for me", "too", "as well", "again", "instead", "together"]) != nil {}
        return r.done
    }

    /// A half sentence and the rest of it: "Maya and Atlas" + "check this", "Drop Maya on" + "this folder".
    static func joined(_ first: String, _ rest: String) -> String {
        let a = first.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        let last = a.split(separator: " ").last?.lowercased() ?? ""
        return a + (["on", "onto", "to", "into", "in", "over", "the", "my", "and"].contains(last) ? " " : ", ") + rest
    }

    /// Whom it's for, or what to do with them, but not the rest yet: the user stopped for breath.
    func unfinished(_ said: String) -> Bool {
        var r = Reader(said)
        lead(&r)
        guard !r.done, !said.hasSuffix("?") else { return false }
        var n = r
        // "Maya, find the figures. Atlas," has Atlas's part still to come.
        if let first = names(&n), n.paused, !n.done {
            let last = r.words[r.end - 1]
            if let m = members.first(where: { $0.calls.contains(last.core) }), !first.contains(m.id), last.before.contains(where: { ".,;!\n".contains($0) })
                || r.words[r.end - 2].core == "and" && r.words[r.end - 2].before.contains(where: { ".,;!".contains($0) }) { return true }
        }
        n = r
        // One name alone calls an agent; several, or a name with a comma after it, have something coming.
        if let ids = names(&n), n.done || (n.i == n.end - 1 && ["and", "both", "you"].contains(n.word)) {
            return ids.count > 1 || !n.done || said.hasSuffix(",")
        }
        guard r.take(anyOf: ["drop", "put", "place", "send", "bring", "move", "add"]) != nil, who(&r) != nil else { return false }
        return r.done || (r.take(anyOf: ["over to", "on to", "onto", "on", "to", "into", "in", "and"]) != nil && r.take(anyOf: ["the", "my"]) != nil || r.done) && r.done
    }

    // MARK: Basket

    private func basketWord(_ r: inout Reader) -> Bool {
        let start = r.i
        _ = r.take(anyOf: ["the", "my", "your", "a", "that"])
        if r.take(anyOf: ["group basket", "group tray", "agent basket", "basket", "tray", "cart"]) != nil { return true }
        if named || !basket.isEmpty, r.word == "group", r.at(1) != "chat", r.take("group") { return true }
        // "On it" is about something the user points at.
        if named, r.at(-1) != "on", r.take("it") { return true }
        r.i = start
        return false
    }

    private func basketCommands(_ start: Reader) -> [Command]? {
        var r = start
        guard let first = basketCommand(&r) else { return nil }
        if ends(r) { return [first] }
        // "…and drop them on this", with the basket as it will be by then.
        guard r.take(anyOf: ["and then", "and", "then"]) != nil || r.paused else { return nil }
        var next = self
        switch first {
        case .gather(let ids): next.basket += ids.filter { !basket.contains($0) }
        case .takeOut(let ids): next.basket.removeAll { ids.contains($0) }
        case .emptyBasket: next.basket = []
        default: return nil
        }
        next.named = true
        var rest = Reader(r.rest)
        next.lead(&rest)
        let more = next.basketCommands(rest) ?? next.errand(rest).map { [$0] }
        return more.map { [first] + $0 }
    }

    private func basketCommand(_ r: inout Reader) -> Command? {
        let start = r.i
        defer { _ = start }
        if r.take(anyOf: ["empty", "clear out", "clear", "reset", "close", "dismiss", "put away", "never mind", "forget"]) != nil {
            return basketWord(&r) ? .emptyBasket : { r.i = start; return nil }()
        }
        if r.take(anyOf: ["put", "add", "place", "drop", "throw", "stick", "pop", "move", "bring", "get", "gather", "collect", "grab"]) != nil {
            let verb = r.words[r.i - 1].core
            if let ids = who(&r) {
                let named = r.i
                if r.take(anyOf: ["in to", "into", "in", "to", "inside", "on"]) != nil, basketWord(&r) { return .gather(ids) }
                r.i = named
                if ["gather", "collect"].contains(verb), ends(r) || r.take(anyOf: ["together", "up"]) != nil && ends(r) { r.i = r.end; return .gather(ids) }
                // "Add Atlas too" only makes sense with a basket on the screen.
                if verb == "add", !basket.isEmpty, ends(r) { r.i = r.end; return .gather(ids) }
            }
            r.i = start
        }
        if r.take("group") {
            if let ids = names(&r), ids.count > 1 { _ = r.take(anyOf: ["together", "up"]); return .gather(ids) }
            r.i = start
        }
        if r.take(anyOf: ["take", "remove", "pull", "get", "drop", "kick", "leave"]) != nil {
            if let ids = who(&r) {
                let named = r.i
                if r.take(anyOf: ["out of", "out from", "from", "off", "out"]) != nil {
                    if basketWord(&r) { return Set(ids).isSuperset(of: basket) && ids.count > 1 ? .emptyBasket : .takeOut(ids) }
                    r.i = named
                    if r.take("out"), ends(r), !basket.isEmpty, ids.contains(where: basket.contains) { r.i = r.end; return ids.count == basket.count ? .emptyBasket : .takeOut(ids) }
                }
            }
            r.i = start
        }
        if r.take(anyOf: ["open", "start", "begin", "show"]) != nil {
            _ = r.take(anyOf: ["up", "the", "a", "their"])
            if r.take(anyOf: ["group chat", "group's chat", "basket's chat", "chat", "group"]) != nil {
                let chat = r.words[r.i - 1].core
                if r.take(anyOf: ["with", "for", "of"]) != nil {
                    if let ids = who(&r), ids.count > 1 { return .openChat(ids) }
                } else if chat == "chat" || r.words[start].core != "open", !basket.isEmpty, ends(r) { r.i = r.end; return .openChat(basket) }
            }
            r.i = start
        }
        if r.take(anyOf: ["chat with", "talk to"]) != nil {
            if let ids = who(&r), ids.count > 1, ends(r) { r.i = r.end; return .openChat(ids) }
            r.i = start
        }
        return nil
    }

    // MARK: Onto something

    /// "Drop Maya on this", "send them to the Invoices folder and find the totals", "give Atlas this file".
    private func errand(_ start: Reader) -> Command? {
        var r = start
        if r.take(anyOf: ["drop", "put", "place", "send", "set", "get", "bring", "move", "throw", "stick"]) != nil, let ids = who(&r) {
            let whole = r.rest
            if r.word != "here" {
                guard r.take(anyOf: ["over to", "over on", "on to", "onto", "on", "to", "into", "in", "at"]) != nil else { return nil }
            }
            return place(&r).flatMap { p in request(r, for: ids).map { .send(Errand(who: ids, place: p, request: $0.orNil, whole: whole)) } }
        }
        r = start
        if r.take(anyOf: ["give", "hand", "pass", "show"]) != nil {
            let after = r.i
            if let ids = who(&r), let p = place(&r) {
                if case .named(_, nil) = p { return nil }
                return request(r, for: ids).map { .send(Errand(who: ids, place: p, request: $0.orNil, whole: r.text)) }
            }
            r.i = after
            if let p = place(&r, until: ["to", "over"]), r.take(anyOf: ["over to", "to"]) != nil, let ids = who(&r) {
                return request(r, for: ids).map { .send(Errand(who: ids, place: p, request: $0.orNil, whole: r.text)) }
            }
        }
        return nil
    }

    /// The thing named at the reader, which stops after it.
    private func place(_ r: inout Reader, until stops: [String] = []) -> Place? {
        func stop(_ k: Int) -> Bool {
            guard k < r.end else { return true }
            let w = r.words[k]
            if k > r.i, !w.before.isEmpty { return true }
            if stops.contains(w.core) || w.core == "then" { return true }
            // "…and find", but not "R and D".
            guard ["and", "to", "so"].contains(w.core), k + 1 < r.end else { return ["and", "so"].contains(w.core) }
            let next = r.words[k + 1].core
            return Self.verbs.contains(next) || ["have", "ask", "tell", "let", "they", "please", "then"].contains(next)
        }
        if r.take("here") { return .here(nil) }
        let start = r.i
        if r.take(anyOf: ["this", "that", "these", "those"]) != nil {
            if r.done || stop(r.i) || r.paused { return .here(nil) }
            if let k = Self.kinds[r.word] { r.i += 1; return .here(k) }
            if r.take(anyOf: ["one", "thing", "app", "stuff", "here"]) != nil { return .here(nil) }
            if ["please", "now", "for", "too", "right"].contains(r.word) { return .here(nil) }
            // "This Invoices folder": a name after all, when it says what it is.
            var k = r.i
            while k < r.end, k - r.i < 5, !stop(k) { if let kind = Self.kinds[r.words[k].core] { defer { r.i = k + 1 }; return .named(r.slice(r.i, k), kind) }; k += 1 }
            r.i = start
            return nil
        }
        _ = r.take(anyOf: ["the", "my", "our"])
        guard !r.done else { return nil }
        if let kind = Self.kinds[r.word], r.at(1) == "called" || r.at(1) == "named" || (!stop(r.i + 1) && !Self.verbs.contains(r.at(1))) {
            r.i += 1
            _ = r.take(anyOf: ["called", "named"])
            let from = r.i
            while !stop(r.i), r.i - from < 6 { r.i += 1 }
            return from < r.i ? .named(r.slice(from, r.i), kind) : nil
        }
        if let kind = Self.kinds[r.word] { r.i += 1; return .here(kind) }
        let from = r.i
        var k = r.i
        while !stop(k), k - from < 7 {
            if k > from, let kind = Self.kinds[r.words[k].core] { r.i = k + 1; return .named(r.slice(from, k), kind) }
            k += 1
        }
        guard k > from, k - from < 7 else { return nil }
        // With no word for what it is, a name has to look like one.
        let name = r.slice(from, k)
        guard !Self.notPlaces.contains(r.words[from].core), !name.contains(where: { "\"“”".contains($0) }) else { return nil }
        r.i = k
        return .named(name, nil)
    }

    /// What they should do there: "" for nothing said, nil when the rest can't be read.
    private func request(_ start: Reader, for ids: [String]) -> String? {
        if ends(start) { return "" }
        var r = start
        while r.take(anyOf: ["and", "then", "so", "to", "please"]) != nil {}
        if r.take(anyOf: ["have them", "ask them to", "tell them to", "let them", "they should", "they can", "get them to", "have her", "have him", "ask her to",
                          "ask him to", "tell her to", "tell him to", "let her", "let him", "she should", "he should"]) != nil {}
        guard Self.verbs.contains(r.word) || Self.askers.contains(r.word) else { return nil }
        return r.rest
    }

    // MARK: Said to agents by name

    /// "Maya and Atlas, take the Invoices folder and find the totals", "Atlas, take this", "Maya and Iris, compare the plans".
    private func addressed(_ start: Reader) -> Command? {
        var r = start
        guard let ids = who(&r), !r.done else { return nil }
        // "Them" and "the group" are spoken about, not to.
        guard member(start, start.i) != nil || start.word.hasPrefix("every") || start.word == "all" else { return nil }
        let several = ids.count > 1
        var each = false
        while let w = r.take(anyOf: ["both of you", "you both", "you two", "all of you", "each of you", "both", "each", "all", "please", "can you", "could you", "you"]) { each = each || w.contains("each") }
        let whole = r.rest
        guard Self.verbs.contains(r.word), !Self.holds.contains(r.word), !whole.lowercased().contains("respectively") else { return nil }
        let verb = r.i
        if !each, r.take(anyOf: several ? ["take a look at", "have a look at", "take", "work on", "look at", "go through", "get on", "check out", "check", "review", "read", "handle", "tackle", "sort out", "clean up"] : ["take"]) != nil {
            let phrase = r.slice(verb, r.i).lowercased()
            if !["a", "an", "care", "over", "notes", "note", "down", "out", "off", "time", "turns", "charge", "one", "on", "me", "your"].contains(r.word) {
                var after = r
                if let p = place(&after) {
                    var said: String?? = request(after, for: ids)
                    // "Check this and…" says what to do with it; "take this and…" and "work on this" don't.
                    if said != nil, !["take", "work on", "get on"].contains(phrase) { said = .some(whole) }
                    if let said { return .send(Errand(who: ids, place: p, request: (said ?? "").orNil, whole: whole, addressed: true)) }
                }
            }
        }
        return several && whole.split(separator: " ").count > 1 ? .together(ids, whole) : nil
    }

    /// "Tell Atlas to use that file", "have Maya check the totals", "now you, Maya".
    private func handOver(_ start: Reader) -> Command? {
        var r = start
        if let verb = r.take(anyOf: ["tell", "ask", "have", "get", "let"]), let ids = who(&r) {
            let to = r.take("to")
            guard to == !["have", "let"].contains(verb) else { return nil }
            _ = r.take(anyOf: ["both", "please"])
            let text = r.rest, lower = " " + text.lowercased() + " "
            // To a person of that name rather than to the agent.
            guard Self.verbs.contains(r.word), !Self.holds.contains(r.word), !Self.personal.contains(r.word), text.split(separator: " ").count > 1,
                  ![" on slack ", " by email ", " by text ", " via ", " on whatsapp ", " over email "].contains(where: lower.contains),
                  member(r, r.i) == nil else { return nil }
            return ids.count == 1 ? .tell(ids[0], text) : .together(ids, text)
        }
        // A name at the very end, after "you" or "the same": said to that agent.
        for length in 1...3 where start.end - start.i > length {
            let k = start.end - length
            guard let m = member(start, k), m.length == length, member(start, k - 1) == nil, start.words[k - 1].core != "and" else { continue }
            let before = start.words[start.i..<k].map(\.core)
            let paused = start.words[k].before.contains(",")
            guard before.count <= 12, let last = before.last, paused || last == "you" || last == "turn",
                  !["to", "from", "with", "for", "than"].contains(before.count > 1 && !paused ? before[before.count - 2] : ""),
                  before.contains(where: { ["you", "your", "same", "yours"].contains($0) }) else { continue }
            return .tell(m.id, start.slice(start.i, k))
        }
        return nil
    }

    // MARK: Several parts

    /// "Maya, add up the figures. Atlas, make the slide." Each agent with its own part, or nil when it isn't clear who does what.
    private func parts(_ whole: Reader) -> [Part]? {
        var r = whole
        while r.take(anyOf: ["hey", "ok", "okay", "alright", "so", "please", "can you", "could you"]) != nil {}
        struct Start { var at: Int; var who: [String]; var from: Int; var then: Bool; var clause: Int? = nil }
        var starts: [Start] = [], k = r.i, delegating = false
        while k < r.end {
            var c = r; c.i = k
            let opens = k == r.i || c.words[k].before.contains { ".,;:!\n—–".contains($0) } || ["and", "while", "then", "plus", "meanwhile", "whereas", "also"].contains(c.at(-1))
            guard opens else {
                // Names in the middle of a sentence are being talked about, however many there are.
                if names(&c) != nil { k = c.i } else { k += 1 }
                continue
            }
            let delegator = c.take(anyOf: ["have", "get", "let", "ask", "tell"])
            guard let ids = names(&c), !c.done else { k += 1; continue }
            let to = c.word == "to"
            var ok = c.paused && !to
            if delegator != nil || (delegating && to) {
                if to { c.i += 1 }
                ok = to || ["have", "let"].contains(delegator ?? "")
            }
            while c.take(anyOf: ["both", "you both", "you", "please", "should", "can you", "could you", "each"]) != nil { ok = true }
            let verb = Self.verbs.contains(c.word) || (c.words[k].before.isEmpty || !ok) && Self.imperative(c.word) != nil
            guard verb, !Self.holds.contains(c.word), delegator != nil || !to || delegating, ok || verb else { k = max(c.i, k + 1); continue }
            if delegator != nil { delegating = true }
            let then = c.words[k].core == "then" || (k > 0 && whole.words[k - 1].core == "then")
            starts.append(Start(at: k, who: ids, from: c.i, then: then))
            k = c.i + 1
        }
        guard starts.count > 1, let first = starts.first, Set(starts.flatMap(\.who)).count == starts.flatMap(\.who).count else { return nil }

        // "Once Maya is done, Atlas, …": those words are about Atlas's part, not the end of the one before.
        for n in starts.indices.dropFirst() {
            let s = starts[n]
            starts[n].clause = (max(starts[n - 1].from + 1, s.at - 7)..<s.at).last { k in
                ["once", "when", "after"].contains(whole.words[k].core) && (!whole.words[k].before.isEmpty || ["and", "then"].contains(whole.words[k - 1].core))
            }
        }

        // Before the first name there may be what all of it is about ("For the launch: …", "We leave on Friday. …"), but no work.
        var opening = "", sentence = false
        if first.at > r.i {
            opening = r.slice(r.i, first.at)
            let about = ["for", "about", "on", "regarding", "in"].contains(r.word)
            let before = whole.words[first.at].before
            // A sentence of its own that asks nothing and speaks of no agent. Speech writes a comma for its full stop.
            let told = before.contains { ".!,\n".contains($0) } && first.at - r.i > 3 && Self.tellers.contains(r.word)
                && !(r.i..<first.at).contains { member(whole, $0) != nil }
            guard !Self.verbs.contains(r.word), about || told || before.contains(":") else { return nil }
            sentence = told && !about
            opening += sentence ? ". " : ": "
        }
        var out: [Part] = []
        for (n, s) in starts.enumerated() {
            var end = n + 1 < starts.count ? starts[n + 1].clause ?? starts[n + 1].at : r.end
            while end > s.from, ["and", "while", "then", "plus", "meanwhile", "whereas", "also"].contains(whole.words[end - 1].core) { end -= 1 }
            var text = whole.slice(s.from, end)
            guard text.split(separator: " ").count > 1, !text.lowercased().contains("respectively") else { return nil }
            let verb = whole.words[s.from].core
            if !Self.verbs.contains(verb), let v = Self.imperative(verb) { text = v + text.dropFirst(verb.count) }
            let others = starts.indices.filter { $0 != n }.flatMap { starts[$0].who }
            var after = needs(whole, s.from, end, of: others)
            if let c = s.clause {
                let said = (c..<s.at).map { whole.words[$0].core.replacingOccurrences(of: "'s", with: "") }
                let named = others.filter { id in members.contains { $0.id == id && !$0.calls.filter(said.contains).isEmpty } }
                after += (named.isEmpty ? starts[n - 1].who : named).filter { !after.contains($0) }
            } else if s.then || ["afterwards", "after that", "when that's done", "once that's done"].contains(where: text.lowercased().contains) {
                guard n > 0 else { return nil }
                after += starts[n - 1].who.filter { !after.contains($0) }
            }
            if after.isEmpty, leansOnEarlier(whole, s.from, end, first: n == 0) { return nil }
            // A last sentence about all of it belongs to no one in particular.
            if n == starts.count - 1, text.range(of: #"(?i)[.!;]\s.*\b(both|all|everything|together|results|each)\b"#, options: .regularExpression) != nil { return nil }
            out.append(Part(who: s.who, text: opening + (sentence ? text.prefix(1).uppercased() + text.dropFirst() : text), after: after))
        }
        // Waiting works one agent at a time, and never in a circle.
        guard out.allSatisfy({ $0.after.isEmpty || $0.who.count == 1 }), out.contains(where: { $0.after.isEmpty }) else { return nil }
        for p in out where !p.after.isEmpty {
            guard p.after.allSatisfy({ id in out.contains { $0.who == [id] } }) else { return nil }
        }
        var ready = Set(out.filter { $0.after.isEmpty }.flatMap(\.who))
        for _ in out { for p in out where p.after.allSatisfy(ready.contains) { ready.formUnion(p.who) } }
        return ready.count == Set(out.flatMap(\.who)).count ? out : nil
    }

    /// Whose results a part asks for: "use Maya's numbers", "once Atlas is done", "from what Iris finds".
    private func needs(_ r: Reader, _ from: Int, _ to: Int, of others: [String]) -> [String] {
        var out: [String] = []
        for k in from..<to {
            let possessive = r.words[k].core.hasSuffix("'s")
            let name = possessive ? String(r.words[k].core.dropLast(2)) : r.words[k].core
            guard let m = members.first(where: { $0.calls.contains(name) }), others.contains(m.id), !out.contains(m.id) else { continue }
            let before = k > from ? r.words[k - 1].core : "", next = k + 1 < to ? r.words[k + 1].core : ""
            if possessive && !["desk", "folder", "calendar"].contains(next) || ["when", "once", "after", "until", "what", "whatever"].contains(before)
                || (["from", "by", "for"].contains(before) && ["finds", "found", "makes", "made", "gets", "is", "has", "to"].contains(next)) { out.append(m.id) }
        }
        return out
    }

    /// "…put them in a slide": what "them" is comes from another part, so the parts aren't separate.
    private func leansOnEarlier(_ r: Reader, _ from: Int, _ to: Int, first: Bool) -> Bool {
        guard !first else { return false }
        var own = 0
        for k in from..<to {
            let w = r.words[k].core
            if ["it", "them", "their", "those", "they", "its"].contains(w), own < 2 { return true }
            if ["result", "results", "findings", "answer", "output"].contains(w), own < 2 { return true }
            if !Self.common.contains(w), k > from { own += 1 }
        }
        return false
    }

    // MARK: Taking it back

    /// "Put Maya in the basket, no, Atlas". `commands` is nil when it was corrected in a way only a model can follow.
    private func settled(_ text: String) -> (commands: [Command]?, Void)? {
        guard let (head, tail) = Correction.split(text) else { return nil }
        // In "Atlas, no scripts please" and the like, nothing was taken back.
        guard let was = read(head) else { return (tail.isEmpty ? nil : read(tail), ()) }
        if let now = read(tail) { return (now, ()) }
        var r = Reader(tail)
        if let ids = who(&r), ends(r) {
            switch was.last {
            case .gather: return ([.gather(ids)], ())
            case .takeOut: return ([.takeOut(ids)], ())
            case .openChat where ids.count > 1: return ([.openChat(ids)], ())
            case .send(var e): e.who = ids; return ([.send(e)], ())
            case .tell(_, let t) where ids.count == 1: return ([.tell(ids[0], t)], ())
            default: return (nil, ())
            }
        }
        r.i = 0
        let onto = r.take(anyOf: ["on to", "onto", "on", "to", "into", "in"]) != nil
        if case .send(var e) = was.last, let p = place(&r), onto || p.isPlain, let more = request(r, for: e.who) {
            e.place = p
            if !more.isEmpty { e.request = more }
            return ([.send(e)], ())
        }
        return (nil, ())
    }

    // MARK: Vocabulary

    static let kinds: [String: Kind] = [
        "folder": .folder, "directory": .folder, "file": .file, "document": .file, "doc": .file, "pdf": .file, "spreadsheet": .file, "sheet": .file, "csv": .file,
        "presentation": .file, "image": .file, "picture": .file, "photo": .file, "window": .window, "app": .window, "tab": .tab, "page": .tab, "website": .tab, "site": .tab,
    ]

    private static let askers: Set<String> = ["what", "what's", "who", "who's", "whose", "how", "how's", "why", "when", "where", "where's", "which", "is", "are", "was", "were", "did", "does",
                                              "do", "has", "am", "should", "isn't", "didn't", "don't"]

    /// How a sentence begins that tells something rather than asking for it.
    private static let tellers: Set<String> = ["we", "we're", "we've", "we'll", "i", "i'm", "i've", "i'll", "our", "my", "the", "there's", "there", "it's", "today", "tomorrow", "next", "this"]
    /// Said of an agent, but not work for it.
    private static let holds: Set<String> = ["stop", "wait", "cancel", "pause", "hold", "quit"]
    /// More often asked of a person.
    private static let personal: Set<String> = ["call", "text", "phone", "meet", "come", "pick", "buy", "bring", "join", "wait"]
    private static let notPlaces: Set<String> = ["hold", "speaker", "it", "me", "duty", "mute", "leave", "call", "phone", "pause", "work", "bed", "sleep", "standby", "board", "notice", "task", "job",
                                                 "case", "team", "a", "an", "one", "him", "her", "us", "you", "there", "top", "track", "first", "next", "lead", "rest", "other", "back", "his", "their"]

    /// Third person after a name, as in "while Atlas makes the slide", to what it asks for.
    static func imperative(_ w: String) -> String? {
        if w.hasSuffix("ies"), verbs.contains(w.dropLast(3) + "y") { return w.dropLast(3) + "y" }
        if w.hasSuffix("es"), verbs.contains(String(w.dropLast(2))) { return String(w.dropLast(2)) }
        if w.hasSuffix("s"), verbs.contains(String(w.dropLast())) { return String(w.dropLast()) }
        return nil
    }

    static let verbs: Set<String> = Set("""
    add analyze analyse answer append archive arrange ask assemble attach back book bring brief browse build calculate call chart check choose clean clear click close collect combine \
    compare compile compose continue convert copy correct count create cross-check cut debug delete deploy describe design do double-check download draft draw edit email empty estimate \
    examine explain export extract figure file fill find finish fix flag follow format gather generate get give go grab group handle help highlight identify import improve index inspect \
    install investigate keep label launch learn list load locate log look make map mark measure merge monitor move name note open order organise organize outline paste pick plan play plot \
    polish prepare present print process proofread pull push put quote rank read record redo refactor remind remove rename reorder reply report reproduce research resize resolve respond \
    review rewrite run save scan schedule score search see select send set share shorten show simplify sketch skim solve sort split start stop suggest sum summarise summarize switch \
    tackle tag take tell test tidy total trace track transcribe transfer translate trim try turn type update upload use verify visit wait watch work wrap write
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let common: Set<String> = Set("""
    a an the and or but to of in on at for from with by into onto as is are be it this that these those my your our his her their its me you us them they i we up out over then so \
    please just also too now all both each every some any one two three four five new same mine main may later data map make mail male atlases maybe many iris's media
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}

/// "…, no, Atlas": what someone says when they take back what they just said. The words count only after a pause, because they
/// are ordinary words too ("windows with no tabs", "what it actually costs").
enum Correction {
    /// What was said before the last correction and what was said instead, or nil when nothing was taken back.
    static func split(_ text: String) -> (before: String, after: String)? {
        let marker = #/(?i)(?:[,.;:!?…—–]|\s-)\s*(?:(?:oh|um|uh)[, ]+)?(?:no,? wait|wait,? no|no,? sorry|sorry,? no|no,? actually|actually,? no|no,? i (?:meant|mean)|i (?:meant|mean)|scratch that|make that|actually|sorry|no)\b[,.:;!…—–-]*\s+(?:(?:i (?:meant|mean)|make (?:that|it)|actually)\b[, ]*)?/#
        guard let last = text.matches(of: marker).last else { return nil }
        let before = String(text[..<last.range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let after = String(text[last.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        // "Atlas, no scripts": a plain "no" needs its own pause after it.
        let said = text[last.range].lowercased()
        if said.contains(#/\bno\s+$/#), !said.contains("actually"), !said.contains("sorry"), !said.contains("wait") { return nil }
        return before.isEmpty || after.isEmpty ? nil : (before, after)
    }
}

private extension String { var orNil: String? { isEmpty ? nil : self } }
