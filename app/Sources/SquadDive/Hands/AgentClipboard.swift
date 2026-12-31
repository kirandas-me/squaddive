import AppKit

/// Every agent has a clipboard of its own. macOS has one for all apps, so a copy or paste of an agent's borrows it: the user's
/// is taken aside, the app copies or pastes, and the user's goes back. Agents take turns with it. Nothing of it is written to disk.
@MainActor
enum AgentClipboard {
    /// What a clipboard holds, in every form its app offered.
    struct Clip {
        var items: [[NSPasteboard.PasteboardType: Data]]
        /// The user's copy it is newer than (see `copies`).
        var after = 0

        init(items: [[NSPasteboard.PasteboardType: Data]]) { self.items = items }
        init(text: String) { items = [[.string: Data(text.utf8)]] }

        var isHidden: Bool { items.contains { $0.keys.contains { AgentClipboard.hidden.contains($0.rawValue) } } }
        var text: String? {
            let t = items.compactMap { $0[.string].flatMap { String(data: $0, encoding: .utf8) } }.joined(separator: "\n")
            return t.isEmpty ? nil : t
        }
        /// What it is, for an agent that can only read text.
        var kinds: String { Set(items.flatMap { $0.keys.map(\.rawValue) }).sorted().prefix(6).joined(separator: ", ") }
    }

    enum Move { case copy, paste }

    nonisolated static let hidden: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
    /// Clipboard histories leave out what carries this.
    private static let passing = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// The Mac's clipboard. Tests use one of their own.
    static var board = NSPasteboard.general
    /// How much longer than usual apps get to copy or paste. Only for tests, which run on slow machines too.
    static var patience = 1.0

    private static var held: [String: Clip] = [:]
    /// The user's clipboard while an agent borrows it.
    private(set) static var theirs: Clip?
    private static var kept: (count: Int, clip: Clip)?

    /// Agents don't touch the user's clipboard, but a spoken "copy that" is the user's own copy.
    private static var hand: String? { Hand.current.flatMap { $0.key == "instant" ? nil : $0.key } }

    // MARK: Whose is newer

    /// How often the user has copied something, and the state the last borrowing left behind.
    private static var copies = 0, left = 0

    private static func notice() {
        guard theirs == nil, board.changeCount != left else { return }
        copies += 1; left = board.changeCount
    }

    /// A new request. What the user has copied since the agent did is what they mean now.
    static func begin(hand: String) {
        notice()
        if let c = held[hand], c.after != copies { held[hand] = nil }
    }

    // MARK: What the agent holds

    static var mine: Clip? { hand.flatMap { held[$0] } }

    static func hold(_ clip: Clip) {
        guard let hand else { return }
        notice()
        var c = clip
        c.after = copies
        if held.count > 40, let old = held.min(by: { $0.value.after < $1.value.after })?.key { held[old] = nil }
        held[hand] = c
    }

    /// The agent put something on the Mac's clipboard itself, with a command or a press: that is what it pastes next.
    static func drop() { if let hand { held[hand] = nil } }

    /// The user's clipboard, also while an agent borrows it.
    static func users() async -> Clip? {
        if let theirs { return theirs }
        return await save()
    }

    /// Puts something on the user's clipboard, because they want it there.
    static func give(_ clip: Clip) async {
        await turn(); defer { done() }
        write(clip); copies += 1; left = board.changeCount
    }

    // MARK: Copying and pasting

    nonisolated static func move(of combo: String) -> Move? {
        let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let mods = Set(parts.dropLast().map { ["command", "super", "meta", "win"].contains($0) ? "cmd" : ["option", "opt"].contains($0) ? "alt" : $0 })
        guard mods.contains("cmd"), !mods.contains("ctrl") else { return nil }
        switch parts.last {
        case "c", "x": return mods == ["cmd"] ? .copy : nil
        case "v": return .paste
        default: return nil
        }
    }

    /// What a menu command or button called this does.
    nonisolated static func move(named title: String) -> Move? {
        switch title.lowercased().split(whereSeparator: { !$0.isLetter }).first {
        case "copy", "cut": return .copy
        case "paste": return .paste
        default: return nil
        }
    }

    /// Presses a key combination, with the agent's clipboard in place of the user's when it copies or pastes.
    static func press(_ combo: String, toPid pid: pid_t? = nil) async -> (ok: Bool, copied: Bool) {
        guard let m = move(of: combo) else { return (Input.press(combo: combo, toPid: pid), true) }
        return await through(m) { Input.press(combo: combo, toPid: pid) }
    }

    /// Does something that copies or pastes. `copied` is false when a copy brought nothing. `body` only sends the press: it mustn't
    /// wait for a keyboard or the front, which another agent could hold while it waits for its turn here.
    static func through<T>(_ move: Move?, _ body: () async -> T) async -> (T, copied: Bool) {
        guard let move else { return (await body(), true) }
        await turn(); defer { done() }
        notice()
        // Without a clipboard of its own this pastes the user's, which stays put until the app has read it.
        guard let hand, move == .copy || held[hand] != nil, let users = await save() else {
            let out = await body()
            busy = Date().addingTimeInterval(0.25)
            return (out, true)
        }
        theirs = users
        defer { theirs = nil }
        return move == .copy ? await copy(hand, users, body) : await paste(held[hand]!, users, body)
    }

    private static func copy<T>(_ hand: String, _ users: Clip, _ body: () async -> T) async -> (T, copied: Bool) {
        let before = board.changeCount
        let out = await body()
        guard await until(1 * patience, { board.changeCount != before }) else { return (out, false) }
        // Apps clear it first and fill it after.
        _ = await until(0.4) { board.pasteboardItems?.contains { !$0.types.isEmpty } == true }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let now = board.changeCount
        guard var clip = await read(), !clip.items.isEmpty else { putBack(users, over: now); return (out, false) }
        clip.after = copies
        held[hand] = clip
        putBack(users, over: now)
        return (out, true)
    }

    private static func paste<T>(_ mine: Clip, _ users: Clip, _ body: () async -> T) async -> (T, copied: Bool) {
        let lender = Lender(mine)
        board.prepareForNewContents(with: .currentHostOnly)
        board.writeObjects(lender.items(marked: passing))
        let count = board.changeCount
        let out = await body()
        let sent = Date()
        // It stays until the app has read it, in all the forms it wants.
        _ = await until(1.5 * patience) {
            guard board.changeCount == count else { return true }
            return lender.asked.map { Date().timeIntervalSince($0) > 0.15 && Date().timeIntervalSince(sent) > 0.25 } ?? false
        }
        putBack(users, over: count)
        return (out, true)
    }

    /// The user's clipboard goes back, unless they copied something in the meantime.
    private static func putBack(_ clip: Clip, over count: Int) {
        guard board.changeCount == count else { return }
        write(clip)
        left = board.changeCount
        kept = (left, clip)
        // Password managers clear what they copied, but don't know it again once it has been put back.
        if clip.isHidden {
            let mine = left
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if board.changeCount == mine { board.clearContents(); left = board.changeCount; kept = nil }
            }
        }
    }

    // MARK: The Mac's clipboard

    /// What is on it, or nil when macOS doesn't let SquadDive read it: then it's left alone.
    private static func save() async -> Clip? {
        let count = board.changeCount
        if let kept, kept.count == count { return kept.clip }
        guard let clip = await read() else { return nil }
        if board.changeCount == count { kept = (count, clip) }
        return clip
    }

    /// The app it came from may have to make the data first, so this doesn't hold up the main thread.
    private static func read() async -> Clip? {
        let b = OwnHands.Carry(it: board)
        return await OwnHands.aside {
            let items = b.it.pasteboardItems ?? []
            var out: [[NSPasteboard.PasteboardType: Data]] = [], offered = false
            for i in items {
                var data: [NSPasteboard.PasteboardType: Data] = [:]
                for t in i.types { offered = true; if let d = i.data(forType: t) { data[t] = d } }
                if !data.isEmpty { out.append(data) }
            }
            return offered && out.isEmpty ? nil : Clip(items: out)
        }
    }

    private static func write(_ clip: Clip) {
        board.clearContents()
        guard !clip.items.isEmpty else { return }
        board.writeObjects(clip.items.map { data in
            let i = NSPasteboardItem()
            for (t, d) in data { i.setData(d, forType: t) }
            return i
        })
    }

    /// Hands out the data when an app asks for it, which tells when it was read.
    private final class Lender: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
        private let clip: Clip
        private var order: [ObjectIdentifier: Int] = [:]
        private(set) var asked: Date?
        init(_ clip: Clip) { self.clip = clip }

        func items(marked: NSPasteboard.PasteboardType) -> [NSPasteboardItem] {
            clip.items.enumerated().map { n, data in
                let i = NSPasteboardItem()
                i.setDataProvider(self, forTypes: Array(data.keys))
                if data[marked] == nil { i.setData(Data(), forType: marked) }
                order[ObjectIdentifier(i)] = n
                return i
            }
        }
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            guard let n = order[ObjectIdentifier(item)], let d = clip.items[n][type] else { return }
            item.setData(d, forType: type)
            asked = Date()
        }
    }

    // MARK: Turns

    private static var taken = false, waiting: [CheckedContinuation<Void, Never>] = [], busy = Date.distantPast

    private static func turn() async {
        if taken { await withCheckedContinuation { waiting.append($0) } } else { taken = true }
        let rest = busy.timeIntervalSinceNow
        if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
    }

    private static func done() { if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() } }

    /// Goes on when a run is cancelled too: the user's clipboard has to go back.
    private static func until(_ limit: Double, _ met: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        var looks = 0
        // Time that passed while the Mac stood still doesn't count: the app had no chance to answer either.
        while Date() < end || looks < 20 {
            if met() { return true }
            looks += 1
            await withCheckedContinuation { c in DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { c.resume() } }
        }
        return met()
    }

    // MARK: Presses and scripts that turn out to copy

    /// Commands and scripts use the Mac's clipboard. What one puts there is what the agent pastes next.
    static func script<T>(_ text: String, _ body: () async -> T) async -> T {
        guard hand != nil, ["pbcopy", "clipboard", "pasteboard", "command down"].contains(where: { text.localizedCaseInsensitiveContains($0) }) else { return await body() }
        notice()
        let was = copies, out = await body()
        notice()
        if copies != was { drop() }
        return out
    }

    /// After a press on something without a telling name: when the clipboard changes right after, the agent has copied that.
    static func pressed() {
        guard let hand, held[hand] != nil else { return }
        notice()
        let was = copies, since = Date()
        Task { @MainActor in
            _ = await until(1) { notice(); return copies != was }
            if copies != was, Takeover.shared.lastWork < since { held[hand] = nil }
        }
    }
}
