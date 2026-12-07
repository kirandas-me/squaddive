import AppKit
import Contacts
import EventKit
import Foundation
import NaturalLanguage
import PDFKit
import SQLite3
import SwiftUI

/// A private, on-device index of your digital life — files, Mail, Messages, browser history, calendar and meeting
/// notes — so any agent can answer "that PDF about the lease", "what did Sam text me about Saturday", "the article on
/// battery chemistry I read last month". SQLite FTS5 for exact words plus Apple's on-device sentence embeddings for
/// meaning, fused by rank. Nothing leaves the Mac; sources the app can't read (no Full Disk Access) are skipped and
/// reported. Read-only on every source.
final class PersonalIndex: @unchecked Sendable {
    static let shared = PersonalIndex()

    struct Doc { var key: String; var source: String; var title: String; var body: String; var ref: String; var date: Date; var who: String = "" }
    struct Hit { let source: String; let title: String; let snippet: String; let ref: String; let date: Date; let who: String; let score: Double }

    static let sources = ["files", "mail", "messages", "browser", "calendar", "meetings"]

    private let q = DispatchQueue(label: "friday.personal-index")
    private var db: OpaquePointer?
    private let wordModel = NLEmbedding.wordEmbedding(for: .english)
    private(set) var path: URL

    init(path: URL? = nil) {
        self.path = path ?? Brand.dataDir.appendingPathComponent("personal-index.sqlite")
        open()
    }

    private func open() {
        q.sync {
            guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return }
            exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
            exec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(key UNINDEXED, source UNINDEXED, title, body, who, ref UNINDEXED, ts UNINDEXED, tokenize='porter unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS vecs(key TEXT PRIMARY KEY, source TEXT, ts REAL, v BLOB);
            CREATE TABLE IF NOT EXISTS seen(key TEXT PRIMARY KEY, stamp REAL);
            CREATE TABLE IF NOT EXISTS marks(source TEXT PRIMARY KEY, value REAL, status TEXT);
            """)
        }
    }

    @discardableResult private func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    // MARK: Writing

    private static let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func upsert(_ docs: [Doc]) {
        guard !docs.isEmpty else { return }
        let vectors: [String: [Float]] = Dictionary(uniqueKeysWithValues: docs.compactMap { d in embed(d.title + ". " + String(d.body.prefix(600))).map { (d.key, $0) } })
        q.sync {
            exec("BEGIN")
            var del: OpaquePointer?, ins: OpaquePointer?, vec: OpaquePointer?
            sqlite3_prepare_v2(db, "DELETE FROM docs WHERE key = ?", -1, &del, nil)
            sqlite3_prepare_v2(db, "INSERT INTO docs(key, source, title, body, who, ref, ts) VALUES (?,?,?,?,?,?,?)", -1, &ins, nil)
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO vecs(key, source, ts, v) VALUES (?,?,?,?)", -1, &vec, nil)
            for d in docs {
                sqlite3_reset(del); sqlite3_bind_text(del, 1, d.key, -1, Self.TRANSIENT); sqlite3_step(del)
                sqlite3_reset(ins)
                for (i, s) in [d.key, d.source, d.title, String(d.body.prefix(20_000)), d.who, d.ref].enumerated() { sqlite3_bind_text(ins, Int32(i + 1), s, -1, Self.TRANSIENT) }
                sqlite3_bind_double(ins, 7, d.date.timeIntervalSince1970)
                sqlite3_step(ins)
                if let v = vectors[d.key] {
                    sqlite3_reset(vec)
                    sqlite3_bind_text(vec, 1, d.key, -1, Self.TRANSIENT); sqlite3_bind_text(vec, 2, d.source, -1, Self.TRANSIENT)
                    sqlite3_bind_double(vec, 3, d.date.timeIntervalSince1970)
                    let f16 = v.map { Float16($0) }
                    f16.withUnsafeBytes { sqlite3_bind_blob(vec, 4, $0.baseAddress, Int32($0.count), Self.TRANSIENT) }
                    sqlite3_step(vec)
                }
            }
            sqlite3_finalize(del); sqlite3_finalize(ins); sqlite3_finalize(vec)
            exec("COMMIT")
        }
    }

    func remove(keys: [String]) {
        guard !keys.isEmpty else { return }
        q.sync {
            exec("BEGIN")
            for k in keys {
                for sql in ["DELETE FROM docs WHERE key = ?", "DELETE FROM vecs WHERE key = ?", "DELETE FROM seen WHERE key = ?"] {
                    var st: OpaquePointer?
                    sqlite3_prepare_v2(db, sql, -1, &st, nil); sqlite3_bind_text(st, 1, k, -1, Self.TRANSIENT); sqlite3_step(st); sqlite3_finalize(st)
                }
            }
            exec("COMMIT")
        }
    }

    func seenStamps(prefix: String) -> [String: Double] {
        q.sync {
            var out: [String: Double] = [:]
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT key, stamp FROM seen WHERE key LIKE ?", -1, &st, nil)
            sqlite3_bind_text(st, 1, prefix + "%", -1, Self.TRANSIENT)
            while sqlite3_step(st) == SQLITE_ROW { out[String(cString: sqlite3_column_text(st, 0))] = sqlite3_column_double(st, 1) }
            sqlite3_finalize(st)
            return out
        }
    }

    func markSeen(_ stamps: [String: Double]) {
        guard !stamps.isEmpty else { return }
        q.sync {
            exec("BEGIN")
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO seen(key, stamp) VALUES (?,?)", -1, &st, nil)
            for (k, v) in stamps { sqlite3_reset(st); sqlite3_bind_text(st, 1, k, -1, Self.TRANSIENT); sqlite3_bind_double(st, 2, v); sqlite3_step(st) }
            sqlite3_finalize(st)
            exec("COMMIT")
        }
    }

    func mark(_ source: String) -> (value: Double, status: String) {
        q.sync {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT value, status FROM marks WHERE source = ?", -1, &st, nil)
            sqlite3_bind_text(st, 1, source, -1, Self.TRANSIENT)
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { return (0, "") }
            return (sqlite3_column_double(st, 0), sqlite3_column_text(st, 1).map { String(cString: $0) } ?? "")
        }
    }

    func setMark(_ source: String, value: Double? = nil, status: String) {
        let v = value ?? mark(source).value
        q.sync {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO marks(source, value, status) VALUES (?,?,?)", -1, &st, nil)
            sqlite3_bind_text(st, 1, source, -1, Self.TRANSIENT); sqlite3_bind_double(st, 2, v); sqlite3_bind_text(st, 3, status, -1, Self.TRANSIENT)
            sqlite3_step(st); sqlite3_finalize(st)
        }
    }

    func counts() -> [String: Int] {
        q.sync {
            var out: [String: Int] = [:]
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT source, count(*) FROM docs GROUP BY source", -1, &st, nil)
            while sqlite3_step(st) == SQLITE_ROW { out[String(cString: sqlite3_column_text(st, 0))] = Int(sqlite3_column_int(st, 1)) }
            sqlite3_finalize(st)
            return out
        }
    }

    // MARK: Meaning
    //
    // Apple's on-device word embeddings power two things: (1) query expansion — "lease" also searches tenancy, rental,
    // contract; "vacation" also trip, holiday — through the same full-text index, and (2) a compact per-document vector
    // (mean of its word vectors) for a weaker "about the same topic" signal. Measured on real documents this beats the
    // sentence and contextual embeddings, whose scores barely separate unrelated texts.

    static func tokens(_ s: String, max: Int = 300) -> [String] {
        var out: [String] = []
        let tok = NLTokenizer(unit: .word); tok.string = s
        tok.enumerateTokens(in: s.startIndex..<s.endIndex) { r, _ in
            let t = s[r].lowercased()
            if t.count > 2, !stop.contains(t), t.contains(where: \.isLetter) { out.append(t) }
            return out.count < max
        }
        return out
    }

    func embed(_ text: String) -> [Float]? {
        guard let e = wordModel else { return nil }
        var acc = [Float](repeating: 0, count: e.dimension), n = 0
        for t in Self.tokens(text) { if let v = e.vector(for: t) { for i in 0..<v.count { acc[i] += Float(v[i]) }; n += 1 } }
        guard n > 0 else { return nil }
        let norm = sqrt(acc.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? acc.map { $0 / norm } : nil
    }

    /// Close neighbours of a query word in embedding space (smaller distance = closer).
    func expand(_ word: String, max: Int = 6) -> [String] {
        guard let e = wordModel else { return [] }
        var out: [String] = []
        for form in [word, word.capitalized] {
            for (w, d) in e.neighbors(for: form, maximumCount: 12) where d < 0.97 {
                let l = w.lowercased()
                guard l.count > 2, l.allSatisfy(\.isLetter), !l.hasPrefix(String(word.prefix(4))), !out.contains(l), !Self.stop.contains(l) else { continue }
                out.append(l)
                if out.count >= max { return out }
            }
        }
        return out
    }

    var semanticAvailable: Bool { wordModel != nil }

    // MARK: Search

    /// Hybrid search: exact words (all, then any), then the words' embedding neighbours, then topic vectors —
    /// each stage ranked by BM25/cosine and fused with decreasing weight.
    func search(_ query: String, sources: [String]? = nil, days: Int? = nil, limit: Int = 12) -> [Hit] {
        let since = days.map { Date().addingTimeInterval(-Double($0) * 86_400).timeIntervalSince1970 } ?? 0
        let allowed = Set(sources?.map { $0.lowercased() } ?? Self.sources)
        let words = query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !Self.stop.contains($0) }
        var scores: [String: Double] = [:]
        var rows: [String: Hit] = [:]
        let quote = { (w: String) in "\"\(w.replacingOccurrences(of: "\"", with: ""))\"*" }
        let expansions = Array(Set(words.flatMap { expand($0) }).subtracting(words))
        var stages: [(String, Double)] = []
        if !words.isEmpty {
            stages.append((words.map(quote).joined(separator: " AND "), 1.0))
            if words.count > 1 { stages.append((words.map(quote).joined(separator: " OR "), 0.7)) }
        }
        if !expansions.isEmpty { stages.append((expansions.map(quote).joined(separator: " OR "), 0.5)) }

        q.sync {
            for (match, weight) in stages {
                var st: OpaquePointer?
                let sql = "SELECT key, source, title, snippet(docs, 3, '«', '»', '…', 24), ref, ts, who FROM docs WHERE docs MATCH ? AND ts >= ? ORDER BY bm25(docs, 0, 0, 4.0, 1.0, 2.0) LIMIT 200"
                guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { continue }
                sqlite3_bind_text(st, 1, match, -1, Self.TRANSIENT); sqlite3_bind_double(st, 2, since)
                var rank = 0
                while sqlite3_step(st) == SQLITE_ROW {
                    let key = String(cString: sqlite3_column_text(st, 0)), source = String(cString: sqlite3_column_text(st, 1))
                    guard allowed.contains(source) else { continue }
                    rank += 1
                    scores[key, default: 0] += weight * 10 / Double(10 + rank)
                    if rows[key] == nil {
                        rows[key] = Hit(source: source, title: String(cString: sqlite3_column_text(st, 2)), snippet: String(cString: sqlite3_column_text(st, 3)),
                                        ref: String(cString: sqlite3_column_text(st, 4)), date: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)),
                                        who: String(cString: sqlite3_column_text(st, 6)), score: 0)
                    }
                }
                sqlite3_finalize(st)
            }
        }

        // Topic vectors (Float16, streamed from disk).
        if let qv = embed(query) {
            var sem: [(String, Float)] = []
            q.sync {
                var st: OpaquePointer?
                sqlite3_prepare_v2(db, "SELECT key, source, v FROM vecs WHERE ts >= ?", -1, &st, nil)
                sqlite3_bind_double(st, 1, since)
                while sqlite3_step(st) == SQLITE_ROW {
                    let source = String(cString: sqlite3_column_text(st, 1))
                    guard allowed.contains(source), let blob = sqlite3_column_blob(st, 2) else { continue }
                    let n = Int(sqlite3_column_bytes(st, 2)) / 2
                    guard n == qv.count else { continue }
                    let p = blob.assumingMemoryBound(to: Float16.self)
                    var dot: Float = 0
                    for i in 0..<n { dot += Float(p[i]) * qv[i] }
                    sem.append((String(cString: sqlite3_column_text(st, 0)), dot))
                }
                sqlite3_finalize(st)
            }
            let top = sem.filter { $0.1 > 0.45 }.sorted { $0.1 > $1.1 }.prefix(30)
            for (rank, (key, _)) in top.enumerated() { scores[key, default: 0] += 0.4 * 10 / Double(10 + rank + 1) }
            let missing = top.map(\.0).filter { rows[$0] == nil }
            if !missing.isEmpty { for h in fetch(missing) { rows[h.key] = h.hit } }
        }
        return scores.sorted { $0.value > $1.value }.prefix(limit).compactMap { k, s in
            rows[k].map { Hit(source: $0.source, title: $0.title, snippet: $0.snippet, ref: $0.ref, date: $0.date, who: $0.who, score: s) }
        }
    }

    private func fetch(_ keys: [String]) -> [(key: String, hit: Hit)] {
        q.sync {
            var out: [(String, Hit)] = []
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT key, source, title, substr(body, 1, 220), ref, ts, who FROM docs WHERE key = ?", -1, &st, nil)
            for k in keys {
                sqlite3_reset(st); sqlite3_bind_text(st, 1, k, -1, Self.TRANSIENT)
                if sqlite3_step(st) == SQLITE_ROW {
                    out.append((k, Hit(source: String(cString: sqlite3_column_text(st, 1)), title: String(cString: sqlite3_column_text(st, 2)),
                                       snippet: String(cString: sqlite3_column_text(st, 3)), ref: String(cString: sqlite3_column_text(st, 4)),
                                       date: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)), who: String(cString: sqlite3_column_text(st, 6)), score: 0)))
                }
            }
            sqlite3_finalize(st)
            return out
        }
    }

    static let stop: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "about", "with", "my", "me", "i", "that", "this", "what", "did", "is", "was", "it", "from", "find", "show", "where", "which", "when", "who", "last", "some", "please", "your", "you", "our", "are", "has", "have", "had", "but", "not", "can", "will", "would", "there", "their", "they", "them", "then", "than", "into", "just", "also", "been", "were", "its", "all", "any", "out", "get", "got", "one", "two"]

    static func format(_ hits: [Hit]) -> String {
        guard !hits.isEmpty else { return "No matches." }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
        return hits.enumerated().map { i, h in
            let snippet = h.snippet.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return "\(i + 1). [\(h.source)] \(f.string(from: h.date)) — \(h.title)\(h.who.isEmpty ? "" : " — \(h.who)")\n   \(snippet.prefix(260))\n   \(h.ref)"
        }.joined(separator: "\n")
    }

    // MARK: Indexing

    /// One incremental pass over every source. Returns a status line per source.
    @discardableResult
    func indexAll(sources: [String] = PersonalIndex.sources, roots: [URL]? = nil, progress: ((String) -> Void)? = nil) async -> [String: String] {
        var out: [String: String] = [:]
        for s in sources {
            progress?(s)
            let status: String
            switch s {
            case "files": status = indexFiles(roots: roots ?? Self.defaultRoots)
            case "mail": status = indexMail()
            case "messages": status = indexMessages()
            case "browser": status = indexBrowsers()
            case "calendar": status = await indexCalendar()
            case "meetings": status = indexFiles(roots: [Brand.dataDir.appendingPathComponent("meetings")], source: "meetings")
            default: continue
            }
            setMark(s, status: status)
            out[s] = status
        }
        return out
    }

    static var defaultRoots: [URL] {
        let h = FileManager.default.homeDirectoryForCurrentUser
        return ["Documents", "Desktop", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs"].map { h.appendingPathComponent($0) }
    }

    static let textExts: Set<String> = ["txt", "md", "markdown", "rtf", "csv", "tsv", "html", "htm", "tex", "org", "eml", "vtt", "srt"]
    /// A folder with one of these is a code project: index its README only, not thousands of source files.
    static let projectMarkers = [".git", "package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml", "setup.py", "Gemfile", "pom.xml", "build.gradle", ".xcodeproj"]
    static let richExts: Set<String> = ["pdf", "docx", "doc", "odt", "rtfd", "webarchive"]
    static let skipDirs: Set<String> = ["node_modules", ".git", "build", "dist", ".build", "DerivedData", "Pods", "venv", ".venv", "__pycache__", "target", ".next", "Library", "vendor", ".cache"]

    func indexFiles(roots: [URL], source: String = "files", maxFiles: Int = 60_000) -> String {
        let fm = FileManager.default
        let prefix = source + ":"
        var seen = seenStamps(prefix: prefix)
        var present = Set<String>()
        var batch: [Doc] = [], stamps: [String: Double] = [:]
        var scanned = 0, added = 0, denied = 0
        var projectReadmes: [URL] = []
        func flush() { upsert(batch); markSeen(stamps); batch.removeAll(); stamps.removeAll() }
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey],
                                         options: [.skipsHiddenFiles], errorHandler: { _, _ in denied += 1; return true }) else { continue }
            for case let u as URL in en {
                guard scanned < maxFiles else { break }
                let rv = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey])
                if rv?.isDirectory == true {
                    if Self.skipDirs.contains(u.lastPathComponent) || u.pathExtension == "app" || (rv?.isPackage == true && u.pathExtension != "rtfd") { en.skipDescendants() }
                    else if let kids = try? fm.contentsOfDirectory(atPath: u.path), kids.contains(where: { k in Self.projectMarkers.contains { k == $0 || ($0.hasPrefix(".") && k.hasSuffix($0)) } }) {
                        en.skipDescendants()
                        for readme in kids where readme.lowercased().hasPrefix("readme") { projectReadmes.append(u.appendingPathComponent(readme)) }
                        continue
                    }
                    if rv?.isPackage != true || u.pathExtension != "rtfd" { continue }
                }
                scanned += 1
                let key = prefix + u.path
                present.insert(key)
                let m = rv?.contentModificationDate?.timeIntervalSince1970 ?? 0
                if let s = seen[key], s >= m { continue }
                let ext = u.pathExtension.lowercased(), size = rv?.fileSize ?? 0
                var body = ""
                if Self.textExts.contains(ext), size < 1_500_000 { body = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, encoding: .isoLatin1)) ?? "" }
                else if Self.richExts.contains(ext), size < 40_000_000 { body = Self.richText(u) }
                if WorldState.looksSecret(String(body.prefix(4000))) { body = "" }    // keys, .env files: name only
                let folder = u.deletingLastPathComponent().path.replacingOccurrences(of: fm.homeDirectoryForCurrentUser.path, with: "~")
                batch.append(Doc(key: key, source: source, title: u.lastPathComponent, body: "\(folder)\n\(body)", ref: u.path, date: Date(timeIntervalSince1970: m)))
                stamps[key] = m; seen[key] = m; added += 1
                if batch.count >= 200 { flush() }
            }
        }
        for u in projectReadmes {
            let key = prefix + u.path
            present.insert(key)
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
            if let s = seen[key], s >= m { continue }
            let body = String(((try? String(contentsOf: u, encoding: .utf8)) ?? "").prefix(20_000))
            batch.append(Doc(key: key, source: source, title: "\(u.deletingLastPathComponent().lastPathComponent) — \(u.lastPathComponent)",
                             body: "Code project at \(u.deletingLastPathComponent().path)\n\(body)", ref: u.deletingLastPathComponent().path, date: Date(timeIntervalSince1970: m)))
            stamps[key] = m; seen[key] = m; added += 1
            if batch.count >= 200 { flush() }
        }
        flush()
        let gone = scanned >= maxFiles ? [] : seen.keys.filter { k in !present.contains(k) && roots.contains { r in k.hasPrefix(prefix + r.path) || k.hasPrefix(prefix + Self.realPath(r)) } }
        remove(keys: Array(gone))
        return "\(scanned) files scanned (\(projectReadmes.count) code projects: README only), \(added) new or changed\(gone.isEmpty ? "" : ", \(gone.count) removed")\(denied > 0 ? " (\(denied) folders unreadable)" : "")"
    }

    static func realPath(_ u: URL) -> String {
        guard let p = realpath(u.path, nil) else { return u.path }
        defer { free(p) }
        return String(cString: p)
    }

    static func richText(_ u: URL) -> String {
        if u.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: u) else { return "" }
            var s = ""
            for i in 0..<min(pdf.pageCount, 40) { s += (pdf.page(at: i)?.string ?? "") + "\n"; if s.count > 40_000 { break } }
            return s
        }
        return (try? NSAttributedString(url: u, options: [:], documentAttributes: nil))?.string ?? ""
    }

    // Apple Mail's own index (subjects, senders, the summary line). Needs Full Disk Access.
    func indexMail() -> String {
        let fm = FileManager.default
        let mailRoot = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mail")
        guard let versions = try? fm.contentsOfDirectory(atPath: mailRoot.path) else { return Self.needsFDA }
        guard let v = versions.filter({ $0.hasPrefix("V") }).sorted(by: { (Int($0.dropFirst()) ?? 0) > (Int($1.dropFirst()) ?? 0) }).first else { return "Mail isn't set up" }
        let path = mailRoot.appendingPathComponent("\(v)/MailData/Envelope Index").path
        let after = mark("mail").value
        var last = after
        var docs: [Doc] = []
        let ok = Self.read(path) { db in
            let withSummary = Self.hasTable(db, "summaries")
            let sql = """
            SELECT m.ROWID, COALESCE(s.subject, ''), COALESCE(a.address, ''), COALESCE(a.comment, ''), m.date_received, \
            \(withSummary ? "COALESCE(sm.summary, '')" : "''"), COALESCE(mb.url, '')
            FROM messages m LEFT JOIN subjects s ON m.subject = s.ROWID LEFT JOIN addresses a ON m.sender = a.ROWID
            \(withSummary ? "LEFT JOIN summaries sm ON m.summary = sm.ROWID" : "") LEFT JOIN mailboxes mb ON m.mailbox = mb.ROWID
            WHERE m.ROWID > ? AND m.deleted = 0 ORDER BY m.ROWID LIMIT 60000
            """
            Self.rows(db, sql, [after]) { st in
                let id = sqlite3_column_int64(st, 0)
                let subject = Self.text(st, 1), addr = Self.text(st, 2), name = Self.text(st, 3), box = Self.text(st, 6)
                let mailbox = (box.removingPercentEncoding ?? box).components(separatedBy: "/").last ?? ""
                docs.append(Doc(key: "mail:\(id)", source: "mail", title: subject.isEmpty ? "(no subject)" : subject,
                                body: "\(Self.text(st, 5))\nMailbox: \(mailbox)", ref: "Mail message \(id) — open: Mail › search “\(subject.prefix(60))”",
                                date: Date(timeIntervalSince1970: sqlite3_column_double(st, 4)), who: name.isEmpty ? addr : "\(name) <\(addr)>"))
                last = max(last, Double(id))
            }
        }
        guard ok else { return Self.needsFDA }
        for chunk in stride(from: 0, to: docs.count, by: 500) { upsert(Array(docs[chunk..<min(chunk + 500, docs.count)])) }
        setMark("mail", value: last, status: "")
        return "\(docs.count) new emails indexed"
    }

    // Messages (iMessage/SMS), one document per conversation per day. Needs Full Disk Access.
    func indexMessages() -> String {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path
        let after = mark("messages").value
        var last = after
        struct Line { let date: Date; let mine: Bool; let who: String; let text: String; let chat: String; let chatName: String }
        var lines: [Line] = []
        let ok = Self.read(path) { db in
            let sql = """
            SELECT m.ROWID, m.date, m.is_from_me, COALESCE(h.id, ''), COALESCE(m.text, ''), m.attributedBody, COALESCE(c.chat_identifier, ''), COALESCE(c.display_name, '')
            FROM message m LEFT JOIN handle h ON m.handle_id = h.ROWID
            LEFT JOIN chat_message_join cmj ON cmj.message_id = m.ROWID LEFT JOIN chat c ON c.ROWID = cmj.chat_id
            WHERE m.ROWID > ? AND m.associated_message_type = 0 ORDER BY m.ROWID LIMIT 200000
            """
            Self.rows(db, sql, [after]) { st in
                var text = Self.text(st, 4)
                if text.isEmpty, let blob = sqlite3_column_blob(st, 5) {
                    text = Gateway.attributedBodyText(Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 5)))) ?? ""
                }
                last = max(last, Double(sqlite3_column_int64(st, 0)))
                guard !text.isEmpty else { return }
                let raw = sqlite3_column_int64(st, 1)
                let secs = raw > 10_000_000_000 ? Double(raw) / 1e9 : Double(raw)
                lines.append(Line(date: Date(timeIntervalSinceReferenceDate: secs), mine: sqlite3_column_int(st, 2) == 1, who: Self.text(st, 3),
                                  text: text, chat: Self.text(st, 6), chatName: Self.text(st, 7)))
            }
        }
        guard ok else { return Self.needsFDA }
        let names = Self.contactNames()
        let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter(); time.dateFormat = "HH:mm"
        var docs: [Doc] = []
        for (key, group) in Dictionary(grouping: lines, by: { "\($0.chat.isEmpty ? $0.who : $0.chat)|\(day.string(from: $0.date))" }) {
            let first = group[0]
            let id = first.chat.isEmpty ? first.who : first.chat
            let person = first.chatName.isEmpty ? (names[Self.normal(id)] ?? id) : first.chatName
            // Merge with what's already indexed for that conversation-day.
            let docKey = "messages:\(key)"
            let earlier = fetchBody(docKey)
            let body = (earlier.map { $0 + "\n" } ?? "") + group.map { "\(time.string(from: $0.date)) \($0.mine ? "Me" : (names[Self.normal($0.who)] ?? $0.who)): \($0.text)" }.joined(separator: "\n")
            docs.append(Doc(key: docKey, source: "messages", title: "Messages with \(person) — \(day.string(from: first.date))", body: body,
                            ref: "Messages chat \(id)", date: group.map(\.date).max() ?? first.date, who: person))
        }
        for chunk in stride(from: 0, to: docs.count, by: 300) { upsert(Array(docs[chunk..<min(chunk + 300, docs.count)])) }
        setMark("messages", value: last, status: "")
        return "\(lines.count) new messages in \(docs.count) conversation-days"
    }

    private func fetchBody(_ key: String) -> String? {
        q.sync {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT body FROM docs WHERE key = ?", -1, &st, nil)
            sqlite3_bind_text(st, 1, key, -1, Self.TRANSIENT)
            defer { sqlite3_finalize(st) }
            return sqlite3_step(st) == SQLITE_ROW ? String(cString: sqlite3_column_text(st, 0)) : nil
        }
    }

    // Safari + Chromium browsers (Chrome, Brave, Edge, Arc, Vivaldi). One document per page (latest visit).
    func indexBrowsers() -> String {
        let h = FileManager.default.homeDirectoryForCurrentUser
        var notes: [String] = [], total = 0
        // Safari
        let safari = h.appendingPathComponent("Library/Safari/History.db").path
        if FileManager.default.fileExists(atPath: safari) {
            let after = mark("browser.safari").value
            var last = after, docs: [Doc] = []
            let ok = Self.read(safari) { db in
                Self.rows(db, "SELECT i.url, COALESCE(v.title, ''), max(v.visit_time) FROM history_items i JOIN history_visits v ON v.history_item = i.id WHERE v.visit_time > ? GROUP BY i.id ORDER BY 3 DESC LIMIT 50000", [after]) { st in
                    let t = sqlite3_column_double(st, 2); last = max(last, t)
                    let url = Self.text(st, 0)
                    docs.append(Doc(key: "browser:\(url)", source: "browser", title: Self.text(st, 1).isEmpty ? url : Self.text(st, 1), body: url, ref: url,
                                    date: Date(timeIntervalSinceReferenceDate: t), who: "Safari"))
                }
            }
            if ok { upsert(docs); setMark("browser.safari", value: last, status: ""); total += docs.count; notes.append("Safari \(docs.count)") }
            else { notes.append("Safari: needs Full Disk Access") }
        }
        // Chromium family: the History file is locked while the browser runs, so read a copy.
        let chromium = [("Chrome", "Google/Chrome"), ("Brave", "BraveSoftware/Brave-Browser"), ("Edge", "Microsoft Edge"), ("Arc", "Arc/User Data"), ("Vivaldi", "Vivaldi")]
        for (name, dir) in chromium {
            let base = h.appendingPathComponent("Library/Application Support/\(dir)")
            guard FileManager.default.fileExists(atPath: base.path) else { continue }
            guard let profiles = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { notes.append("\(name): needs Full Disk Access"); continue }
            for p in profiles where p == "Default" || p.hasPrefix("Profile ") {
                let src = base.appendingPathComponent("\(p)/History")
                guard FileManager.default.fileExists(atPath: src.path) else { continue }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("friday-history-\(UUID().uuidString)")
                guard (try? FileManager.default.copyItem(at: src, to: tmp)) != nil else { notes.append("\(name): unreadable"); continue }
                defer { try? FileManager.default.removeItem(at: tmp) }
                let markKey = "browser.\(name).\(p)"
                let after = mark(markKey).value
                var last = after, docs: [Doc] = []
                _ = Self.read(tmp.path) { db in
                    Self.rows(db, "SELECT url, COALESCE(title, ''), last_visit_time FROM urls WHERE last_visit_time > ? AND hidden = 0 ORDER BY last_visit_time DESC LIMIT 50000", [after]) { st in
                        let t = sqlite3_column_double(st, 2); last = max(last, t)
                        let url = Self.text(st, 0)
                        // WebKit epoch: microseconds since 1601.
                        docs.append(Doc(key: "browser:\(url)", source: "browser", title: Self.text(st, 1).isEmpty ? url : Self.text(st, 1), body: url, ref: url,
                                        date: Date(timeIntervalSince1970: t / 1e6 - 11_644_473_600), who: name))
                    }
                }
                upsert(docs); setMark(markKey, value: last, status: ""); total += docs.count
                notes.append("\(name)\(p == "Default" ? "" : " \(p)") \(docs.count)")
            }
        }
        return notes.isEmpty ? "No browser history found" : "\(total) pages (\(notes.joined(separator: ", ")))"
    }

    func indexCalendar() async -> String {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return "Calendar access not granted (Settings › Privacy & Security › Calendars)" }
        let store = EKEventStore()
        let from = Date().addingTimeInterval(-365 * 86_400), to = Date().addingTimeInterval(180 * 86_400)
        var docs: [Doc] = []
        var cursor = from
        while cursor < to {   // EventKit caps a predicate at four years; go a quarter at a time
            let end = min(cursor.addingTimeInterval(90 * 86_400), to)
            for e in store.events(matching: store.predicateForEvents(withStart: cursor, end: end, calendars: nil)) {
                let people = (e.attendees ?? []).compactMap(\.name).joined(separator: ", ")
                let when = DateFormatter.localizedString(from: e.startDate, dateStyle: .medium, timeStyle: e.isAllDay ? .none : .short)
                docs.append(Doc(key: "calendar:\(e.calendarItemIdentifier):\(e.startDate.timeIntervalSince1970)", source: "calendar", title: e.title ?? "(untitled event)",
                                body: [when, e.location ?? "", e.notes ?? "", people, e.url?.absoluteString ?? "", "Calendar: \(e.calendar.title)"].filter { !$0.isEmpty }.joined(separator: "\n"),
                                ref: "Calendar event on \(when)", date: e.startDate, who: e.organizer?.name ?? ""))
            }
            cursor = end
        }
        let old = seenStamps(prefix: "calendar:")
        let now = Set(docs.map(\.key))
        remove(keys: old.keys.filter { !now.contains($0) })
        upsert(docs)
        markSeen(Dictionary(docs.map { ($0.key, 1.0) }, uniquingKeysWith: { a, _ in a }))
        return "\(docs.count) events (past year, next 6 months)"
    }

    // MARK: SQLite helpers for the sources (read-only)

    static let needsFDA = "Needs Full Disk Access: System Settings › Privacy & Security › Full Disk Access › add \(Brand.appName)"

    static func read(_ path: String, _ body: (OpaquePointer) -> Void) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else { sqlite3_close(db); return false }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW else { sqlite3_finalize(st); return false }
        sqlite3_finalize(st)
        body(db)
        return true
    }

    static func hasTable(_ db: OpaquePointer, _ name: String) -> Bool {
        var st: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", -1, &st, nil)
        sqlite3_bind_text(st, 1, name, -1, TRANSIENT)
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_ROW
    }

    static func rows(_ db: OpaquePointer, _ sql: String, _ args: [Double], _ each: (OpaquePointer) -> Void) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
        for (i, a) in args.enumerated() { sqlite3_bind_double(st, Int32(i + 1), a) }
        while sqlite3_step(st) == SQLITE_ROW { each(st) }
        sqlite3_finalize(st)
    }

    static func text(_ st: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }

    static func normal(_ handle: String) -> String {
        handle.contains("@") ? handle.lowercased() : String(handle.filter(\.isNumber).suffix(10))
    }

    static func contactNames() -> [String: String] {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return [:] }
        var out: [String: String] = [:]
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let name = "\(c.givenName) \(c.familyName)".trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            for p in c.phoneNumbers { out[normal(p.value.stringValue)] = name }
            for e in c.emailAddresses { out[(e.value as String).lowercased()] = name }
        }
        return out
    }
}

// MARK: - Background indexer + tool

@MainActor
final class PersonalIndexer: ObservableObject {
    static let shared = PersonalIndexer()
    @Published private(set) var running = false
    @Published private(set) var current = ""
    @Published private(set) var statuses: [String: String] = [:]
    @Published private(set) var counts: [String: Int] = [:]
    @Published private(set) var lastRun: Date?
    private var timer: Timer?

    var enabled: Bool { UserDefaults.standard.object(forKey: "personalIndex") as? Bool ?? true }

    func start() {
        refreshCounts()
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { self.run() }
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { _ in Task { @MainActor in PersonalIndexer.shared.run() } }
    }

    func refreshCounts() {
        counts = PersonalIndex.shared.counts()
        for s in PersonalIndex.sources where statuses[s] == nil {
            let m = PersonalIndex.shared.mark(s).status
            if !m.isEmpty { statuses[s] = m }
        }
    }

    func run(force: Bool = false) {
        guard enabled || force, !running else { return }
        running = true
        Task.detached(priority: .utility) {
            let r = await PersonalIndex.shared.indexAll { s in Task { @MainActor in PersonalIndexer.shared.current = s } }
            await MainActor.run {
                let me = PersonalIndexer.shared
                me.statuses.merge(r) { _, n in n }
                me.running = false; me.current = ""; me.lastRun = Date()
                me.refreshCounts()
            }
        }
    }

    static let toolDefinition: [String: Any] = [
        "name": "search_personal",
        "description": "Search the user's private on-device index of their own data — files (names and contents, incl. PDF/Word), Mail, Messages, browser history, calendar and meeting notes — by exact words and by meaning. Use it whenever the answer may be in something the user has, wrote, received, read or scheduled. Returns ranked hits with source, date, a snippet and a path/URL/ref to open for the full item. action status shows what's indexed and which sources need permission.",
        "input_schema": ["type": "object", "properties": [
            "query": ["type": "string"],
            "sources": ["type": "array", "items": ["type": "string", "enum": PersonalIndex.sources]],
            "days": ["type": "integer", "description": "only items from the last N days"],
            "limit": ["type": "integer", "description": "default 10, max 40"],
            "action": ["type": "string", "enum": ["search", "status", "reindex"]],
        ]],
    ]

    func runTool(_ input: [String: Any]) async -> Tools.Outcome {
        switch input["action"] as? String ?? "search" {
        case "status":
            refreshCounts()
            let lines = PersonalIndex.sources.map { "- \($0): \(counts[$0] ?? 0) items — \(statuses[$0] ?? "not indexed yet")" }
            return Tools.Outcome(content: (running ? "Indexing now (\(current))…\n" : "") + lines.joined(separator: "\n"), summary: "Personal index · status")
        case "reindex":
            run(force: true)
            return Tools.Outcome(content: "Re-indexing in the background.", summary: "Personal index · reindex")
        default:
            let query = input["query"] as? String ?? ""
            guard !query.isEmpty else { return Tools.Outcome(content: "Error: give a query.", isError: true, summary: "Search refused") }
            let sources = input["sources"] as? [String]
            let days = (input["days"] as? NSNumber)?.intValue
            let limit = min(40, (input["limit"] as? NSNumber)?.intValue ?? 10)
            let hits = await Task.detached { PersonalIndex.shared.search(query, sources: sources, days: days, limit: limit) }.value
            var text = PersonalIndex.format(hits)
            if counts.values.reduce(0, +) == 0 { text += "\n(The index is still being built — try again in a few minutes, or use other tools meanwhile.)" }
            return Tools.Outcome(content: text, summary: "Searched your stuff · \(query.prefix(40)) · \(hits.count)")
        }
    }
}

struct PersonalIndexSettings: View {
    @ObservedObject var ix = PersonalIndexer.shared
    @AppStorage("personalIndex") private var on = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Index my files, Mail, Messages, browser history and calendar on this Mac so agents can find anything (never uploaded)", isOn: $on)
            ForEach(PersonalIndex.sources, id: \.self) { s in
                HStack(alignment: .firstTextBaseline) {
                    Text(s.capitalized).font(.system(size: 12, weight: .medium)).frame(width: 80, alignment: .leading)
                    Text("\(ix.counts[s] ?? 0)").font(.system(size: 12).monospacedDigit()).frame(width: 60, alignment: .trailing)
                    Text(ix.statuses[s] ?? "—").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack {
                Button(ix.running ? "Indexing \(ix.current)…" : "Re-index now") { ix.run(force: true) }.disabled(ix.running).controlSize(.small)
                if ix.statuses.values.contains(where: { $0.contains("Full Disk Access") }) {
                    Button("Open Full Disk Access settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }.controlSize(.small)
                }
            }
        }
        .onAppear { ix.refreshCounts() }
    }
}
