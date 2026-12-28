import Foundation

/// Reads one message to several agents as parts, one per sentence, and settles who does which: whoever is named in it, or else
/// the next in line.
enum WorkSplit {
    struct Part: Equatable, Identifiable {
        var id: Int
        /// The agent's place among the members.
        var member: Int
        var text: String
    }

    /// `members` are the ways each agent can be called, in lower case. `moved` are parts the user handed to someone else.
    static func parts(_ text: String, members: [[String]], moved: [Int: Int] = [:]) -> [Part] {
        guard !members.isEmpty else { return [] }
        return sentences(text).enumerated().map { i, s in
            let words = s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let named = members.enumerated().compactMap { m, calls in
                calls.compactMap { call in place(of: call.split(separator: " ").map(String.init), in: words) }.min().map { (m, $0) }
            }.min { $0.1 < $1.1 }?.0
            let who = moved[i].flatMap { members.indices.contains($0) ? $0 : nil } ?? named ?? i % members.count
            return Part(id: i, member: who, text: s)
        }
    }

    private static func place(of call: [String], in words: [String]) -> Int? {
        guard !call.isEmpty, words.count >= call.count else { return nil }
        return (0...(words.count - call.count)).first { Array(words[$0..<($0 + call.count)]) == call }
    }

    /// Whole sentences and lines. A dot inside a number, an address or a file name doesn't end one.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = [], now = ""
        let c = Array(text)
        for (i, ch) in c.enumerated() {
            if ch == "\n" { out.append(now); now = ""; continue }
            now.append(ch)
            let next = i + 1 < c.count ? c[i + 1] : " "
            if "。！？".contains(ch) || ".!?".contains(ch) && next.isWhitespace && !abbreviation(now) { out.append(now); now = "" }
        }
        out.append(now)
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static func abbreviation(_ s: String) -> Bool {
        let w = s.lowercased().split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        return ["e.g.", "i.e.", "mr.", "mrs.", "ms.", "dr.", "st.", "vs.", "no.", "approx."].contains(w)
    }
}

extension WorkSplit {
    @MainActor static func parts(_ text: String, among members: [AgentProfile], moved: [Int: Int] = [:]) -> [Part] {
        parts(text, members: members.map(\.calls), moved: moved)
    }
}
