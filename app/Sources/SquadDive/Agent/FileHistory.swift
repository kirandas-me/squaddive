import AppKit
import CoreServices
import Foundation

/// A file an agent created or changed, and the chat it came from.
struct FileRecord: Codable, Identifiable, Equatable {
    var path: String
    var id: String { path }
    var agentID: String          // whose chat list the conversation lives in
    var agentName: String        // who wrote it (a helper's own name)
    var conversationID: String?
    var chatTitle: String = ""
    var created: Bool            // new file, rather than an edit of an existing one
    var firstAt: Date
    var lastAt: Date

    var name: String { (path as NSString).lastPathComponent }
    var folder: String { ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

extension FileRecord: Kept {
    static var blank: Self { .init(path: "", agentID: "", agentName: "", created: false, firstAt: Date(), lastAt: Date()) }
    static var needs: [String] { ["path", "agentID"] }
}

/// Every file agents produce, kept across launches so anything made earlier can be found and opened again —
/// in the canvas, in Finder, or in its own app — together with the chat that made it.
///
/// Sources: the file editor and shell wrappers (via the run's undo ops), a file-system watch around shell
/// commands and coding agents (scripts that write files directly), and paths a tool reports having written.
@MainActor
final class FileHistory: ObservableObject {
    static let shared = FileHistory()
    @Published private(set) var records: [FileRecord] = []   // most recent first
    @Published private(set) var backfilling = false

    private var file: URL { Brand.dataDir.appendingPathComponent("files.json") }
    private var saveTask: Task<Void, Never>?
    private let limit = 5000

    init() {
        records = SafeStore.list(file)
    }

    func records(conversation id: String) -> [FileRecord] { records.filter { $0.conversationID == id } }
    func records(conversations ids: [String]) -> [FileRecord] {
        let set = Set(ids)
        return records.filter { $0.conversationID.map(set.contains) ?? false }
    }

    // MARK: Recording

    /// Records one file for a session. Ignores folders, hidden and temporary files, and app internals.
    func note(_ raw: String, created: Bool, agent: AgentProfile, conversationID: String?, chatTitle: String, at: Date = Date()) {
        let path = (raw as NSString).standardizingPath
        guard Self.interesting(path) else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return }
        let owner = agent.parentID ?? agent.id
        if let i = records.firstIndex(where: { $0.path == path }) {
            var r = records.remove(at: i)
            r.lastAt = max(r.lastAt, at); r.agentID = owner; r.agentName = agent.name
            r.conversationID = conversationID ?? r.conversationID
            if !chatTitle.isEmpty { r.chatTitle = chatTitle }
            records.insert(r, at: 0)
        } else {
            records.insert(FileRecord(path: path, agentID: owner, agentName: agent.name, conversationID: conversationID,
                                      chatTitle: chatTitle, created: created, firstAt: at, lastAt: at), at: 0)
        }
        if records.count > limit { records.removeLast(records.count - limit) }
        scheduleSave()
    }

    /// A file moved by an agent keeps its history under the new path.
    private func moved(from old: String, to new: String) -> Bool {
        let o = (old as NSString).standardizingPath
        guard let i = records.firstIndex(where: { $0.path == o }) else { return false }
        records[i].path = (new as NSString).standardizingPath
        records[i].lastAt = Date()
        scheduleSave()
        return true
    }

    /// Everything one tool call produced: undo ops it logged, files the watch saw, and paths named in its output.
    func collect(session: AgentSession, outcome: Tools.Outcome, input: [String: Any], since t0: Date,
                 ops: [UndoOp], watched: [(path: String, created: Bool)], roots: [String]) {
        let agent = session.agent, cid = session.conversationID, title = session.title
        func add(_ p: String, _ created: Bool) { note(p, created: created, agent: agent, conversationID: cid, chatTitle: title) }
        for op in ops {
            switch op.kind {
            case .created: add(op.path, true)
            case .modified: add(op.path, false)
            case .moved: if let from = op.from, moved(from: from, to: op.path) { break } else { add(op.path, true) }
            case .trashed, .mkdir, .checkpoint, .field, .inverse: break
            }
        }
        let text = Self.text(of: outcome.content)
        let mention = text + "\n" + ((try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        // The watch sees the whole home folder; keep what's under the command's folders or named by it,
        // so the user's own activity at the same moment isn't attributed to the agent.
        let home = NSHomeDirectory()
        let under = roots.map { ($0 as NSString).standardizingPath }.filter { $0 != home && $0 != "/" && !$0.isEmpty }
        let picked = watched.filter { w in
            under.contains { w.path.hasPrefix($0 + "/") } || mention.contains((w.path as NSString).lastPathComponent)
        }
        for w in picked.prefix(60) { add(w.path, w.created) }
        // The watch can miss a write still on its way when a fast command returns: look directly for files the call
        // names, in the folders it names or ran in, that were written since it started.
        let names = Set(Self.names(in: mention))
        let since = t0.addingTimeInterval(-1)
        for d in Set(under + Self.folders(in: mention)) where d != home && !names.isEmpty {
            for k in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).prefix(400) where names.contains(k) {
                let p = (d as NSString).appendingPathComponent(k)
                guard !picked.contains(where: { $0.path == p }), let a = try? FileManager.default.attributesOfItem(atPath: p),
                      (a[.type] as? FileAttributeType) == .typeRegular, let mod = a[.modificationDate] as? Date, mod >= since else { continue }
                add(p, ((a[.creationDate] as? Date) ?? mod) >= since)
            }
        }
        // Any tool that reports a path it just wrote (artifacts, downloads, captures, exports, coding agents).
        for p in Self.paths(in: text) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: p),
                  let mod = a[.modificationDate] as? Date, mod >= t0.addingTimeInterval(-1) else { continue }
            add(p, ((a[.creationDate] as? Date) ?? mod) >= t0.addingTimeInterval(-1))
        }
    }

    func remove(_ path: String) {
        records.removeAll { $0.path == path }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        SafeStore.write(try? enc.encode(records), to: file)
    }

    // MARK: Filters

    nonisolated static let skippedFolders: Set<String> = ["node_modules", "__pycache__", "DerivedData", "Pods", "venv", "site-packages", "dist-packages"]
    nonisolated static let skippedExtensions: Set<String> = ["tmp", "temp", "swp", "swx", "lock", "pyc", "pyo", "o", "d", "crdownload", "part",
                                                 "partial", "download", "icloud", "sock", "pid", "lck"]
    nonisolated static let bundleExtensions: Set<String> = ["app", "framework", "bundle", "xcodeproj", "xcworkspace", "xcassets", "photoslibrary", "pkg"]

    nonisolated static func interesting(_ p: String) -> Bool {
        // The data folder in each spelling a path can arrive in (/private/tmp and /tmp, symlinks resolved or not).
        let d = Brand.dataDir.path
        let spellings = Set([d, (d as NSString).standardizingPath, Brand.dataDir.resolvingSymlinksInPath().path])
        if spellings.contains(where: { p.hasPrefix($0 + "/artifacts/") || p.hasPrefix($0 + "/briefings/") }) { return true }
        if spellings.contains(where: { p.hasPrefix($0 + "/") }) { return false }
        let home = NSHomeDirectory()
        if p.hasPrefix(home + "/Library/") || p.hasPrefix(home + "/.Trash/") { return false }
        for bad in ["/System/", "/private/", "/tmp/", "/var/", "/usr/", "/bin/", "/sbin/", "/opt/", "/Library/", "/dev/"] where p.hasPrefix(bad) { return false }
        let comps = p.split(separator: "/").map(String.init)
        guard let name = comps.last, !name.hasPrefix("."), !name.hasPrefix("~$"), !name.hasSuffix("~") else { return false }
        for c in comps.dropLast() {
            if c.hasPrefix(".") || skippedFolders.contains(c) || bundleExtensions.contains((c as NSString).pathExtension.lowercased()) { return false }
        }
        return !skippedExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Absolute (or ~) file paths named in text.
    nonisolated static func paths(in text: String) -> [String] {
        // Home, external volumes, and SquadDive's own data folder (artifacts) wherever it lives.
        let roots = (["~", "/Users", "/Volumes", Brand.dataDir.path, (Brand.dataDir.path as NSString).standardizingPath])
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard text.contains("/"),
              let re = try? NSRegularExpression(pattern: "(\(roots))/[^\\s\"'`<>()\\[\\],;|*]+\\.[A-Za-z0-9]{1,8}") else { return [] }
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            let p = ((String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".:")) as NSString).expandingTildeInPath as NSString).standardizingPath
            var isDir: ObjCBool = false
            if !out.contains(p), FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue { out.append(p) }
            if out.count >= 40 { break }
        }
        return out
    }

    /// Existing folders named in text (not the home folder itself).
    nonisolated static func folders(in text: String) -> [String] {
        guard text.contains("/"), let re = try? NSRegularExpression(pattern: #"(~|/Users|/Volumes)/[^\s"'`<>()\[\],;|*]+"#) else { return [] }
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            var p = ((String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".:")) as NSString).expandingTildeInPath as NSString).standardizingPath
            var isDir: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue) { p = (p as NSString).deletingLastPathComponent }
            if p != NSHomeDirectory(), p.count > 1, !out.contains(p), FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { out.append(p) }
            if out.count >= 10 { break }
        }
        return out
    }

    private static func text(of content: Any) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    // MARK: Earlier chats

    /// First launch with this feature: rebuild the history from saved chats, so files made before it are listed too.
    /// Bumped when the backfill learns to find more, so files made before then are picked up once more.
    nonisolated static let backfillVersion = 2
    /// Per data folder, so a run against another folder (tests) doesn't mark the real history as done.
    nonisolated static var backfillKey: String { "files.backfillVersion:" + Brand.dataDir.path }

    func backfillIfNeeded() async {
        let key = Self.backfillKey
        let noHistory = !FileManager.default.fileExists(atPath: file.path)
        guard noHistory || UserDefaults.standard.integer(forKey: key) < Self.backfillVersion, !backfilling else { return }
        backfilling = true
        defer { backfilling = false; save(); UserDefaults.standard.set(Self.backfillVersion, forKey: key) }
        let store = ConversationStore.shared
        if store.index.isEmpty { store.reloadIndex() }
        for agent in Crew.shared.agents {
            for meta in store.list(agent.id) {
                guard let c = store.load(meta.id, agentID: agent.id) else { continue }
                backfill(c.transcript, agentID: agent.id, conversationID: meta.id, title: meta.title)
                backfill(messages: c.messages, agent: agent, meta: meta)
                await Task.yield()
            }
        }
        // Daily activity logs remember work whose chat has since been cleared.
        for agent in Crew.shared.agents { backfillLog(agent); await Task.yield() }
        backfillBriefings()
        records.sort { $0.lastAt > $1.lastAt }
    }

    private func backfill(_ transcript: [ChatItem], agentID: String, conversationID: String, title: String) {
        guard let owner = Crew.shared.agents.first(where: { $0.id == agentID }) else { return }
        var turnStart = Date.distantPast
        for item in transcript {
            if item.role == .user { turnStart = item.at; continue }
            guard item.role == .assistant else { continue }
            let turnEnd = item.at.addingTimeInterval(30)   // replies are saved when the turn ends
            var sure: [(String, Bool)] = []     // written by the file editor or logged by the run
            var texts = [item.text]             // what the turn said and did (older chats keep only step titles)
            for s in item.steps {
                if s.tool == "str_replace_based_edit_tool", let input = s.input {
                    let json = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any]
                    let cmd = json?["command"] as? String ?? ""
                    if ["create", "str_replace", "insert"].contains(cmd), let p = json?["path"] as? String { sure.append((p, cmd == "create")) }
                }
                texts += [s.title, s.input, s.output, s.detail].compactMap { $0 }
            }
            for op in UndoJournal.shared.group(item.undoGroup)?.ops ?? [] where op.kind == .created || op.kind == .modified {
                sure.append((op.path, op.kind == .created))
            }
            for (p, created) in sure { note(p, created: created, agent: owner, conversationID: conversationID, chatTitle: title, at: item.at) }
            noteMentioned(in: texts.joined(separator: "\n"), window: turnStart.addingTimeInterval(-1)...turnEnd,
                          agent: owner, conversationID: conversationID, title: title, at: item.at, sweep: true)
        }
    }

    /// The model-side record of a chat: every tool call and result in full, which older transcripts don't keep.
    /// Only what the agent did and got back counts (not the user's words or the screen context they carried).
    private func backfill(messages: [[String: Any]], agent: AgentProfile, meta: ConversationStore.Meta) {
        var texts: [String] = []
        for m in messages {
            let role = m["role"] as? String
            if let t = m["content"] as? String { if role == "assistant" { texts.append(t) }; continue }
            for block in m["content"] as? [[String: Any]] ?? [] {
                switch (role, block["type"] as? String) {
                case ("assistant", "text"?): texts.append(block["text"] as? String ?? "")
                case ("assistant", "tool_use"?):
                    if let i = block["input"], let d = try? JSONSerialization.data(withJSONObject: i) { texts.append(String(decoding: d, as: UTF8.self)) }
                case ("user", "tool_result"?):
                    if let c = block["content"] as? String { texts.append(c) }
                    for part in block["content"] as? [[String: Any]] ?? [] { if let t = part["text"] as? String { texts.append(t) } }
                default: break
                }
            }
        }
        guard !texts.isEmpty else { return }
        noteMentioned(in: texts.joined(separator: "\n"), window: meta.created.addingTimeInterval(-1)...meta.updated.addingTimeInterval(60),
                      agent: agent, conversationID: meta.id, title: meta.title, at: meta.updated, onlyNew: true)
    }

    /// Entries in an agent's daily log: "- **8:55 PM** [chat] request" then "  → reply". Logged when the turn ends.
    private func backfillLog(_ agent: AgentProfile) {
        let dir = MemoryStore.shared.memoryDir(agent.id)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let entry = try? NSRegularExpression(pattern: #"^- \*\*([^*]+)\*\* \[([^\]]+)\] (.*)$"#)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        for name in files where name.hasSuffix(".md") {
            let day = String(name.dropLast(3))
            guard let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                guard let m = entry?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let tr = Range(m.range(at: 1), in: line), let rr = Range(m.range(at: 3), in: line) else { continue }
                let time = line[tr].replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
                var at: Date?
                for fmt in ["yyyy-MM-dd h:mm a", "yyyy-MM-dd HH:mm"] where at == nil { f.dateFormat = fmt; at = f.date(from: "\(day) \(time)") }
                guard let at else { continue }
                let request = String(line[rr])
                guard !request.hasPrefix("#remember") else { continue }
                var reply = ""
                if i + 1 < lines.count, lines[i + 1].hasPrefix("  →") { reply = String(lines[i + 1].dropFirst(3)) }
                noteMentioned(in: request + "\n" + reply, window: at.addingTimeInterval(-20 * 60)...at.addingTimeInterval(120),
                              agent: agent, conversationID: nil, title: String(request.prefix(80)), at: at, onlyNew: true)
            }
        }
    }

    /// Morning and evening briefings SquadDive wrote.
    private func backfillBriefings() {
        guard let chief = Crew.shared.agents.first(where: \.isChief) else { return }
        let dir = Brand.dataDir.appendingPathComponent("briefings", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".md") {
            let p = dir.appendingPathComponent(name).path
            guard !records.contains(where: { $0.path == p }) else { continue }
            let mod = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date ?? Date()
            let kind = name.contains("evening") ? "Evening" : name.contains("morning") ? "Morning" : ""
            note(p, created: true, agent: chief, conversationID: nil, chatTitle: "\(kind) briefing".trimmingCharacters(in: .whitespaces), at: mod)
        }
    }

    /// Files a piece of work names — in full, or by bare name in a folder it names — that were made or changed
    /// while it ran.
    private func noteMentioned(in text: String, window: ClosedRange<Date>, agent: AgentProfile, conversationID: String?,
                               title: String, at: Date, onlyNew: Bool = false, sweep: Bool = false) {
        let text = text.replacingOccurrences(of: "\\/", with: "/")
        var candidates = Self.paths(in: text)
        let names = Set(Self.names(in: text))
        let home = NSHomeDirectory()
        // Folders the work named by path: within one turn, anything new there is its doing (scripts it ran).
        let worked = sweep ? Set(Self.folders(in: text)) : []
        var named = Set(candidates.map { ($0 as NSString).deletingLastPathComponent } + [home])
        for word in ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"] where text.contains(word) {
            named.insert((home as NSString).appendingPathComponent(word))
        }
        for f in worked.union(named) {
            let kids = (try? FileManager.default.contentsOfDirectory(atPath: f)) ?? []
            for k in kids.prefix(400) where names.contains(k) || (worked.contains(f) && f != home) {
                candidates.append((f as NSString).appendingPathComponent(k))
            }
        }
        for p in Set(candidates) {
            if onlyNew, records.contains(where: { $0.path == p }) { continue }
            guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { continue }
            let made = a[.creationDate] as? Date ?? .distantPast, mod = a[.modificationDate] as? Date ?? .distantPast
            guard window.contains(made) || window.contains(mod) else { continue }
            note(p, created: window.contains(made), agent: agent, conversationID: conversationID, chatTitle: title, at: at)
        }
    }

    /// Bare file names in text ("report.pdf"), for matching against the folders a turn names.
    nonisolated static func names(in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"[A-Za-z0-9][A-Za-z0-9_.+-]{0,120}\.[A-Za-z][A-Za-z0-9]{0,7}"#) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    // MARK: Tool

    /// `files`: lets agents find what they (or others) made earlier.
    func runTool(_ input: [String: Any]) -> Tools.Outcome {
        let q = (input["query"] as? String ?? "").lowercased()
        let who = (input["agent"] as? String ?? "").lowercased()
        let days = input["days"] as? Int
        let limit = max(1, min(input["limit"] as? Int ?? 30, 200))
        let since = days.map { Date().addingTimeInterval(-Double($0) * 86400) } ?? .distantPast
        let hits = records.filter { r in
            r.lastAt >= since
                && (q.isEmpty || r.path.lowercased().contains(q) || r.chatTitle.lowercased().contains(q))
                && (who.isEmpty || r.agentName.lowercased() == who || r.agentID.lowercased() == who)
        }
        if hits.isEmpty { return Tools.Outcome(content: "No matching files.", summary: "Files · none") }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        let lines = hits.prefix(limit).map { r in
            "\(r.path) · \(r.created ? "created" : "edited") by \(r.agentName) · \(f.string(from: r.lastAt))"
                + (r.chatTitle.isEmpty ? "" : " · chat “\(r.chatTitle)”") + (r.exists ? "" : " · no longer there")
        }
        return Tools.Outcome(content: lines.joined(separator: "\n") + (hits.count > limit ? "\n… \(hits.count - limit) more" : ""),
                             summary: "Files · \(min(hits.count, limit)) found")
    }
}

/// Watches the home folder for files written while a command runs (scripts that save files directly).
final class FileWatch: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let lock = NSLock()
    private var seen: [String: FSEventStreamEventFlags] = [:]
    private let queue = DispatchQueue(label: "squaddive.filewatch")
    private let started = Date()

    init(root: String = NSHomeDirectory()) {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<FileWatch>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            me.lock.lock()
            for i in 0..<min(count, list.count) {
                if let p = list[i] as? String { me.seen[p, default: 0] |= flags[i] }
            }
            me.lock.unlock()
        }
        let opts = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, callback, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, opts)
        if let s = stream { FSEventStreamSetDispatchQueue(s, queue); FSEventStreamStart(s) }
    }

    deinit { _ = stop() }

    /// Stops watching and returns the files written meanwhile that still exist.
    func stop() -> [(path: String, created: Bool)] {
        guard let s = stream else { return [] }
        FSEventStreamFlushSync(s)
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
        queue.sync {}
        lock.lock(); let all = seen; seen = [:]; lock.unlock()
        let isFile = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile)
        let wrote = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemRenamed)
        var out: [(path: String, created: Bool)] = []
        for (p, f) in all where f & isFile != 0 && f & wrote != 0 {
            guard FileHistory.interesting(p), let a = try? FileManager.default.attributesOfItem(atPath: p),
                  (a[.type] as? FileAttributeType) == .typeRegular else { continue }
            let made = a[.creationDate] as? Date ?? .distantPast
            out.append((p, made >= started.addingTimeInterval(-1)))
        }
        return out.sorted { $0.path < $1.path }
    }
}
