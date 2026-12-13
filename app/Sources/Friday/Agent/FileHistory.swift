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
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: file), let r = try? dec.decode([FileRecord].self, from: data) { records = r }
    }

    func records(conversation id: String) -> [FileRecord] { records.filter { $0.conversationID == id } }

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
            case .trashed, .mkdir: break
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
        try? enc.encode(records).write(to: file, options: .atomic)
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
        if spellings.contains(where: { p.hasPrefix($0 + "/artifacts/") }) { return true }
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
        // Home, external volumes, and Friday's own data folder (artifacts) wherever it lives.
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
    func backfillIfNeeded() async {
        guard !FileManager.default.fileExists(atPath: file.path), !backfilling else { return }
        backfilling = true
        defer { backfilling = false; save() }
        let store = ConversationStore.shared
        for agent in Crew.shared.agents {
            for meta in store.list(agent.id) {
                guard let c = store.load(meta.id, agentID: agent.id) else { continue }
                backfill(c.transcript, agentID: agent.id, conversationID: meta.id, title: meta.title)
                await Task.yield()
            }
        }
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
            var maybe: [String] = []            // named in a step's output or the reply
            var folders: [String] = []          // folders the turn worked in
            for s in item.steps {
                if s.tool == "str_replace_based_edit_tool", let input = s.input {
                    let json = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any]
                    let cmd = json?["command"] as? String ?? ""
                    if ["create", "str_replace", "insert"].contains(cmd), let p = json?["path"] as? String { sure.append((p, cmd == "create")) }
                }
                if let o = s.output { maybe += Self.paths(in: o) }
                if let i = s.input { maybe += Self.paths(in: i); folders += Self.folders(in: i) }
            }
            maybe += Self.paths(in: item.text)
            // Files that appeared in those folders during the turn (written by scripts the turn ran).
            for f in Set(folders) {
                let kids = (try? FileManager.default.contentsOfDirectory(atPath: f)) ?? []
                maybe += kids.prefix(300).map { (f as NSString).appendingPathComponent($0) }
            }
            for op in UndoJournal.shared.group(item.undoGroup)?.ops ?? [] where op.kind == .created || op.kind == .modified {
                sure.append((op.path, op.kind == .created))
            }
            let window = turnStart.addingTimeInterval(-1)...turnEnd
            for (p, created) in sure { note(p, created: created, agent: owner, conversationID: conversationID, chatTitle: title, at: item.at) }
            for p in Set(maybe) {
                guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { continue }
                let made = a[.creationDate] as? Date ?? .distantPast, mod = a[.modificationDate] as? Date ?? .distantPast
                if window.contains(made) || window.contains(mod) {
                    note(p, created: window.contains(made), agent: owner, conversationID: conversationID, chatTitle: title, at: item.at)
                }
            }
        }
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
    private let queue = DispatchQueue(label: "friday.filewatch")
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
