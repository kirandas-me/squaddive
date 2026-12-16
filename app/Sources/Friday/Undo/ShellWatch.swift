import Foundation

/// What a shell command is about to touch, so its changes can be undone. The rm/mv/cp/mkdir wrappers see only those
/// tools; this covers the rest (editors like `sed -i`, scripts, redirection) by copying every file the command names
/// before it runs and recording the ones that really changed. Copies are instant clones on APFS.
/// A file a script changes without the command naming it isn't seen, unless the command is a known bulk rewrite.
struct ShellWatch {
    /// The folders the command works in: where it starts, then wherever it `cd`s.
    private(set) var folders: [String]
    private var before: [String: String] = [:]      // file → its copy
    private var missing: Set<String> = []           // named, but not there yet
    private static let maxFiles = 200, maxBytes = 200_000_000

    init(_ cmd: String, cwd: String) {
        folders = Self.folders(cmd, cwd: cwd)
        for path in Self.named(cmd, folders: folders) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { missing.insert(path); continue }
            guard !isDir.boolValue, before.count < Self.maxFiles else { continue }
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard before[file.path] == nil, (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= Self.maxBytes,
                  let copy = Tools.backup(file) else { continue }
            before[file.path] = copy
        }
    }

    /// True when the files to be rewritten are all known by name, so the whole folder needn't be snapshotted.
    func covers(_ cmd: String) -> Bool {
        !before.isEmpty && cmd.range(of: #"\b(find|xargs|git|rsync|rename|prettier|black|ruff|gofmt|swift-format)\b"#, options: .regularExpression) == nil
    }

    /// The changes the command made. `seen` is what the wrappers already logged for it. Unused copies are removed.
    func changes(seen: [UndoOp]) -> [UndoOp] {
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let known = Set(seen.flatMap { [$0.path, $0.from].compactMap { $0 } }.map(real))
        let fm = FileManager.default
        var ops: [UndoOp] = []
        for (path, copy) in before.sorted(by: { $0.key < $1.key }) {
            if known.contains(path) || fm.contentsEqual(atPath: path, andPath: copy) { try? fm.removeItem(atPath: copy); continue }
            ops.append(fm.fileExists(atPath: path) ? UndoOp(kind: .modified, path: path, backup: copy)
                                                   : UndoOp(kind: .trashed, path: copy, from: path))
        }
        for path in Set(missing.map(real)).sorted() where !known.contains(path) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue { ops.append(UndoOp(kind: .created, path: path)) }
        }
        return ops
    }

    // MARK: Reading the command

    private static let word = #""[^"\n]+"|'[^'\n]+'|(?:\\.|[^\s;&|<>()"'])+"#

    private static func absolute(_ raw: String, in folder: String) -> String {
        let p = (raw as NSString).expandingTildeInPath
        return ((p.hasPrefix("/") ? p : (folder as NSString).appendingPathComponent(p)) as NSString).standardizingPath
    }

    private static func unquote(_ s: String) -> String {
        if s.count > 1, let f = s.first, f == s.last, f == "\"" || f == "'" { return String(s.dropFirst().dropLast()) }
        return s.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
    }

    private static func matches(_ pattern: String, _ s: String, group: Int = 0) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: group), in: s).map { String(s[$0]) } }
    }

    static func folders(_ cmd: String, cwd: String) -> [String] {
        var out = [cwd]
        for dir in matches(#"(?:^|[;&|(\n])\s*cd\s+(\#(word))"#, cmd, group: 1).map(unquote) where !dir.contains("$") && dir != "-" {
            out.append(absolute(dir, in: out[out.count - 1]))
        }
        return out
    }

    /// Every path the command could mean, whether or not it exists yet. Wildcards are expanded.
    static func named(_ cmd: String, folders: [String]) -> [String] {
        // Words as the shell reads them, then the pieces inside quotes (a script passed as an argument).
        var words = matches(word, cmd).map(unquote)
        words += words.flatMap { matches(#"[^\s"'`;&|<>()\[\]{},=]+"#, $0) }
        var out: [String] = [], seen = Set<String>()
        for w in words where w.count < 1000 && !w.hasPrefix("-") && !w.contains("$") && !w.contains("\n") && !w.hasPrefix("/dev/") && !w.contains("://") {
            for f in Set(folders) {
                let p = absolute(w, in: f)
                let paths = w.contains(where: { "*?[".contains($0) }) ? expand(p) : [p]
                for p in paths where seen.insert(p).inserted { out.append(p) }
            }
        }
        return out
    }

    private static func expand(_ pattern: String) -> [String] {
        var g = glob_t(); defer { globfree(&g) }
        guard glob(pattern, GLOB_BRACE, nil, &g) == 0 else { return [] }
        return (0..<min(Int(g.gl_pathc), maxFiles)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}
