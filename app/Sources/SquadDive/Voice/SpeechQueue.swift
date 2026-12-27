import AVFoundation

/// What is waiting to be said. Agents work side by side, so two can answer at once: each has its turn, whole, before the next one
/// starts, and a reply that is still being written keeps its turn until it is finished.
struct SpeechQueue {
    struct Line {
        let text: String
        let voice: Voice
        /// The macOS voice that says it, when the picked engine can't.
        var system: AVSpeechSynthesisVoice?
        var language = "en"
    }
    private struct Turn {
        let owner: String
        var lines: [Line] = []
        var open = true
        var language = "en"
    }
    enum Next { case say(Line, by: String), wait, nothing }

    /// The first one is being spoken.
    private var turns: [Turn] = []
    /// Whose reply was silenced part way: the rest of it is dropped as it arrives.
    private var hushed: Set<String> = []

    /// Whether something is left to say after what is playing now.
    var hasMore: Bool { turns.contains { !$0.lines.isEmpty } }
    /// The language of what this one said just before.
    func language(of owner: String) -> String? { turns.first { $0.owner == owner }?.language }
    func isHushed(_ owner: String) -> Bool { hushed.contains(owner) }

    /// Another sentence of a reply.
    mutating func add(_ line: Line, by owner: String) {
        guard !hushed.contains(owner) else { return }
        if !turns.contains(where: { $0.owner == owner }) { turns.append(Turn(owner: owner)) }
        let i = turns.firstIndex { $0.owner == owner }!
        turns[i].lines.append(line)
        turns[i].language = line.language
        turns[i].open = true
    }

    /// A new, whole reply in place of what this one still had to say. True when that is the reply being spoken, so it has to stop.
    mutating func replace(with line: Line, by owner: String) -> Bool {
        hushed.remove(owner)
        let new = Turn(owner: owner, lines: [line], open: false, language: line.language)
        guard let i = turns.firstIndex(where: { $0.owner == owner }) else { turns.append(new); return false }
        turns[i] = new
        return i == 0
    }

    /// The reply is complete: whoever waits is next once it has been spoken.
    mutating func finish(_ owner: String) {
        hushed.remove(owner)
        if let i = turns.firstIndex(where: { $0.owner == owner }) { turns[i].open = false }
    }

    /// Forgets the reply that has been heard to its end, so its agent goes to the back of the line like anyone else.
    mutating func dropSpoken() { if let f = turns.first, f.lines.isEmpty, !f.open { turns.removeFirst() } }

    /// Silence, for everyone.
    mutating func clear() {
        hushed.formUnion(turns.filter(\.open).map(\.owner))
        turns.removeAll()
    }

    /// What to say now. `quiet`: everything handed out before has been heard.
    mutating func next(quiet: Bool) -> Next {
        while let first = turns.first {
            if let line = first.lines.first { turns[0].lines.removeFirst(); return .say(line, by: first.owner) }
            if !hasMore { return .nothing }
            if first.open || !quiet { return .wait }
            turns.removeFirst()
        }
        return .nothing
    }

    /// Gives the turn away when a reply that was never finished holds everyone up.
    mutating func skipStalled() { if turns.first?.lines.isEmpty == true { turns[0].open = false } }
}
