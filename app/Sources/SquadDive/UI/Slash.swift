import SwiftUI

/// What a line that starts with a slash asks for, in the command bar and in a chat. It is read before anything happens, so one
/// that can't be read leaves the words where they are. Any other word after a slash, a path for one, is ordinary text.
enum Slash: Equatable {
    case new(String), goal(String), repeated(TaskItem.Recurrence, String), task(String), undo, dream, chat, board
    case skill(name: String, rest: String)
    /// What is missing or can't be, in a few words.
    case wrong(String)

    static func read(_ text: String, skills: [String], group: Bool = false) -> Slash? {
        guard text.hasPrefix("/") else { return nil }
        let parts = text.dropFirst().split(maxSplits: 1, omittingEmptySubsequences: false) { $0.isWhitespace }.map(String.init)
        let word = parts[0].lowercased(), rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if group, ["new", "goal", "every", "daily", "undo", "chat", "chats"].contains(word) { return .wrong("/\(word) works in the chat of one agent.") }
        func alone(_ s: Slash) -> Slash { rest.isEmpty ? s : .wrong("/\(word) goes by itself.") }
        switch word {
        case "new": return .new(rest)
        case "goal": return rest.isEmpty ? .wrong("Say what to get done after /goal.") : .goal(rest)
        case "task", "todo": return rest.isEmpty ? .wrong("Say what to add after /\(word).") : .task(rest)
        case "every":
            let p = rest.split(maxSplits: 1) { $0.isWhitespace }.map(String.init)
            guard p.count == 2, let minutes = CommandRouter.parseInterval(p[0]) else { return .wrong("Write it like this: /every 30m, then what to do. A minute at least.") }
            return .repeated(.init(everyMinutes: minutes), p[1].trimmingCharacters(in: .whitespacesAndNewlines))
        case "daily":
            guard let r = rest.range(of: #"^\d{1,2}([:.]\d{2})?(\s*[ap]\.?m\b\.?)?(?=\s)"#, options: [.regularExpression, .caseInsensitive]), let at = TaskItem.Recurrence.clock(String(rest[r])) else {
                return .wrong("Write it like this: /daily 9:30, then what to do.")
            }
            let what = rest[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return what.isEmpty ? .wrong("Say what to do after the time.") : .repeated(.init(dailyAt: at), what)
        case "undo": return alone(.undo)
        case "dream": return alone(.dream)
        case "chat", "chats": return alone(.chat)
        case "tasks", "board": return alone(.board)
        default: return skills.first { $0.lowercased() == word }.map { .skill(name: $0, rest: rest) }
        }
    }

    /// Whether files that wait to be sent go along.
    var takesFiles: Bool {
        switch self {
        case .goal, .repeated, .task, .skill: true
        case .new(let text): !text.isEmpty
        case .undo, .dream, .chat, .board, .wrong: false
        }
    }

    /// Return marks everything in a field, and the next key would replace the words that were to stay.
    @MainActor static func goOnTyping() {
        DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
    }

    // MARK: Suggestions

    enum Place { case bar, chat, group }
    struct Hint: Identifiable, Equatable {
        var word: String, detail: String
        /// It needs words after it, so choosing it only writes it.
        var more = true
        var id: String { word }
    }

    /// The commands that begin with what is typed so far.
    static func hints(for text: String, in place: Place, skills: [(name: String, detail: String)]) -> [Hint] {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
        let q = text.dropFirst().lowercased()
        var all: [Hint] = [.init(word: "task", detail: "Put something on the task list")]
        if place != .group {
            all = [.init(word: "goal", detail: "Keep going until it’s done")] + all
                + [.init(word: "every", detail: "Again and again: /every 30m, then what to do"), .init(word: "daily", detail: "Every day: /daily 9:30, then what to do"),
                   .init(word: "undo", detail: place == .chat ? "Undo the last thing they changed" : "Undo the last thing an agent changed", more: false),
                   .init(word: "new", detail: "Start a new conversation", more: false)]
        }
        all += [.init(word: "tasks", detail: "Open Tasks", more: false), .init(word: "dream", detail: "Sort through what is remembered, now", more: false)]
        all += skills.map { .init(word: $0.name, detail: String($0.detail.prefix(70))) }
        return Array(all.filter { q.isEmpty || $0.word.lowercased().hasPrefix(q) }.prefix(6))
    }

    @MainActor static func hints(for text: String, in place: Place) -> [Hint] {
        text.hasPrefix("/") ? hints(for: text, in: place, skills: Extensions.shared.skills.map { ($0.name, $0.description) }) : []
    }
}

/// The commands above the field a message is written in, and what is wrong with one that can't be read.
/// The arrow keys move, Return takes the marked one, Esc puts the list away until something else is typed.
struct SlashList: ViewModifier {
    @ObservedObject var controller: ChatWindowController
    var place: Slash.Place
    var send: () -> Void
    @State private var at = 0
    @State private var away = false
    /// Where the pointer was at the last key: a list that opens under it, or moves there, isn't being pointed at.
    @State private var rested = NSPoint.zero

    private var hints: [Slash.Hint] { away ? [] : Slash.hints(for: controller.draft, in: place) }

    func body(content: Content) -> some View {
        let hints = hints, at = min(at, max(0, hints.count - 1))
        VStack(alignment: .leading, spacing: 0) {
            if !hints.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(hints.enumerated()), id: \.element.id) { i, h in
                        Row(hint: h, on: i == at) { take(h) }.onHover { if $0, NSEvent.mouseLocation != rested { self.at = i } }
                    }
                }
                .padding(.bottom, 5)
                .overlay(alignment: .bottom) { Hairline() }
                .padding(.bottom, 4)
                .accessibilityElement(children: .contain).accessibilityLabel("Commands")
            } else if let p = controller.problem {
                Text(p).font(.system(size: 12.5)).foregroundStyle(DS.ink2).padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 4).transition(.opacity)
            }
            content
        }
        .animation(Motion.snap, value: hints).animation(Motion.snap, value: controller.problem)
        .onChange(of: controller.draft) { _, _ in self.at = 0; away = false; controller.problem = nil; rested = NSEvent.mouseLocation }
        .onChange(of: controller.problem) { _, p in if p != nil { Slash.goOnTyping() } }
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: [.down, .repeat]) { k in
            guard !hints.isEmpty, k.modifiers.isDisjoint(with: [.shift, .option, .command, .control]) else { return .ignored }
            rested = NSEvent.mouseLocation
            switch k.key {
            case .upArrow: self.at = (at + hints.count - 1) % hints.count
            case .downArrow: self.at = (at + 1) % hints.count
            case .escape: away = true
            default: take(hints[at])
            }
            return .handled
        }
    }

    private func take(_ h: Slash.Hint) {
        controller.draft = "/" + h.word + (h.more ? " " : "")
        if h.more { controller.wantsFocus.toggle() } else { send() }
    }

    private struct Row: View {
        var hint: Slash.Hint
        var on: Bool
        var action: () -> Void
        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    Text("/" + hint.word).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.accent).lineLimit(1).fixedSize()
                    Text(hint.detail).font(.system(size: 13)).foregroundStyle(DS.ink2).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? DS.well : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
