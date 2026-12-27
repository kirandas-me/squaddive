import AppKit
import ApplicationServices
import Foundation

/// One reversible change: to a file, a whole folder (checkpoint), a field in some app, or anything else with a known
/// reversing action.
struct UndoOp: Codable, Equatable {
    enum Kind: String, Codable { case created, modified, moved, trashed, mkdir, checkpoint, field, inverse }
    var kind: Kind
    var path: String            // file/folder now; field: app name; inverse: what it reverses (description)
    var from: String? = nil     // moved/trashed: where it was
    var backup: String? = nil   // modified: copy of the previous contents; checkpoint: the folder's clone
    var value: String? = nil    // field: the text before SquadDive changed it
    var ref: String? = nil      // field: live element id this session; inverse: tool name
    var input: String? = nil    // inverse: JSON input for the reversing tool call
    var note: String? = nil     // human description

    var label: String {
        switch kind {
        case .created: return "Created \((path as NSString).lastPathComponent)"
        case .modified: return "Edited \((path as NSString).lastPathComponent)"
        case .moved: return "Moved \((path as NSString).lastPathComponent)"
        case .trashed: return "Deleted \((path as NSString).lastPathComponent)"
        case .mkdir: return "Made folder \((path as NSString).lastPathComponent)"
        case .checkpoint: return "Snapshot of \((path as NSString).lastPathComponent)"
        case .field: return note ?? "Changed a field in \(path)"
        case .inverse: return note ?? path
        }
    }
    var icon: String {
        switch kind {
        case .created: return "doc.badge.plus"
        case .modified: return "pencil"
        case .moved: return "arrow.right.doc.on.clipboard"
        case .trashed: return "trash"
        case .mkdir: return "folder.badge.plus"
        case .checkpoint: return "camera.aperture"
        case .field: return "character.cursor.ibeam"
        case .inverse: return "arrow.uturn.backward.circle"
        }
    }
}

/// Everything one agent run changed, undoable as a unit.
struct UndoGroup: Codable, Identifiable, Equatable {
    var id: String
    var agentName: String
    var title: String
    var at = Date()
    var ops: [UndoOp] = []
    var undone = false
}

/// Records file changes made by agents and reverses them on request.
/// - File-editor edits are recorded directly (with backups taken before the change).
/// - Shell commands run with wrappers for rm/mv/cp/mkdir that log each change first; `rm` moves to the Trash.
@MainActor
final class UndoJournal: ObservableObject {
    static let shared = UndoJournal()
    @Published private(set) var groups: [UndoGroup] = []

    var dir: URL { Brand.dataDir.appendingPathComponent("undo", isDirectory: true) }
    var shimsDir: URL { Brand.dataDir.appendingPathComponent("shims", isDirectory: true) }
    private var file: URL { dir.appendingPathComponent("journal.json") }

    func start() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        installShims()
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: file), let g = try? dec.decode([UndoGroup].self, from: data) { groups = g }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if groups.count > 100 { groups.removeFirst(groups.count - 100) }
        try? enc.encode(groups).write(to: file, options: .atomic)
    }

    // MARK: Recording

    func begin(_ id: String, agent: String, title: String) {
        groups.removeAll { $0.id == id }
        groups.append(UndoGroup(id: id, agentName: agent, title: String(title.prefix(120))))
    }

    func record(_ id: String?, _ op: UndoOp) {
        guard let id, let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].ops.append(op)
        save()
    }

    /// Path of the log the shell wrappers append to for this group.
    func shellLog(_ id: String) -> String { dir.appendingPathComponent("\(id).tsv").path }

    /// Folds the shell wrappers' log into the group. Returns whether the group changed anything.
    @discardableResult
    func finish(_ id: String) -> Bool {
        drain(id)
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return false }
        if groups[i].ops.isEmpty { groups.remove(at: i); save(); return false }
        save()
        return !groups[i].undone
    }

    /// Appends whatever the wrappers logged since last time, keeping ops in the order they happened.
    func drain(_ id: String?) {
        guard let id, let i = groups.firstIndex(where: { $0.id == id }) else { return }
        let live = URL(fileURLWithPath: shellLog(id))
        // Move the log aside first, so lines the wrappers write while we read go to a fresh file, not lost.
        let log = live.appendingPathExtension("draining")
        try? FileManager.default.removeItem(at: log)
        guard (try? FileManager.default.moveItem(at: live, to: log)) != nil else { return }
        if let text = try? String(contentsOf: log, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 2, let k = UndoOp.Kind(rawValue: f[0]) else { continue }
                var op = UndoOp(kind: k, path: f[1])
                if f.count > 2, !f[2].isEmpty { if k == .modified { op.backup = f[2] } else { op.from = f[2] } }
                groups[i].ops.append(op)
            }
            try? FileManager.default.removeItem(at: log)
            save()
        }
    }

    func group(_ id: String?) -> UndoGroup? { id.flatMap { id in groups.first { $0.id == id } } }
    func canUndo(_ id: String?) -> Bool { group(id).map { !$0.undone && !$0.ops.isEmpty } ?? false }

    // MARK: Undoing

    /// Reverses a group's changes, newest first. Nothing is ever deleted outright: files the agent created go to the Trash.
    @discardableResult
    func undo(_ id: String) -> String {
        guard let i = groups.firstIndex(where: { $0.id == id }), !groups[i].undone else { return "Nothing to undo." }
        let fm = FileManager.default
        var restored = 0, failed: [String] = []
        for op in groups[i].ops.reversed() {
            let name = (op.path as NSString).lastPathComponent
            do {
                switch op.kind {
                case .created:
                    if fm.fileExists(atPath: op.path) { try fm.trashItem(at: URL(fileURLWithPath: op.path), resultingItemURL: nil) }
                case .modified:
                    guard let b = op.backup, fm.fileExists(atPath: b) else { failed.append(name); continue }
                    if fm.fileExists(atPath: op.path) {
                        Tools.backup(URL(fileURLWithPath: op.path))           // keep what we're replacing, just in case
                        try fm.removeItem(atPath: op.path)
                    }
                    try fm.copyItem(atPath: b, toPath: op.path)
                case .moved, .trashed:
                    guard let from = op.from else { continue }
                    if fm.fileExists(atPath: from) { failed.append(name); continue }      // never overwrite
                    guard fm.fileExists(atPath: op.path) else { failed.append(name); continue }
                    try fm.createDirectory(at: URL(fileURLWithPath: from).deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(atPath: op.path, toPath: from)
                case .mkdir:
                    if let items = try? fm.contentsOfDirectory(atPath: op.path), items.filter({ $0 != ".DS_Store" }).isEmpty {
                        try? fm.removeItem(atPath: op.path)
                    }
                case .checkpoint:
                    // Put the whole folder back as it was: the current one goes to the Trash, the clone comes back.
                    guard let clone = op.backup, fm.fileExists(atPath: clone) else { failed.append(name); continue }
                    if fm.fileExists(atPath: op.path) { try fm.trashItem(at: URL(fileURLWithPath: op.path), resultingItemURL: nil) }
                    guard Self.clone(clone, to: op.path) else { failed.append(name); continue }
                case .field:
                    guard let ref = op.ref, let el = liveFields[ref], let old = op.value,
                          AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, old as CFString) == .success else { failed.append(op.label); continue }
                case .inverse:
                    pendingInverses.append(op)
                }
                restored += 1
            } catch {
                failed.append(name)
            }
        }
        groups[i].undone = true
        save()
        let inverses = pendingInverses; pendingInverses = []
        if !inverses.isEmpty {
            restored -= inverses.count
            let agentName = groups[i].agentName
            Task { @MainActor in
                let msgs = await self.runInverses(inverses, agentName: agentName)
                Tools.notify(title: "Rewind", body: msgs.joined(separator: "\n"), speak: false)
            }
        }
        let what = "\(restored) change\(restored == 1 ? "" : "s")\(inverses.isEmpty ? "" : " and reversing \(inverses.count) app action\(inverses.count == 1 ? "" : "s")")"
        return failed.isEmpty ? "Undid \(groups[i].agentName)'s \(what) from “\(groups[i].title.prefix(50))”."
            : "Undid \(what); couldn't restore \(failed.prefix(4).joined(separator: ", "))\(failed.count > 4 ? "…" : "") (changed since, or the original path is taken)."
    }

    func undoLast(excluding id: String? = nil) -> String {
        guard let g = groups.last(where: { !$0.undone && !$0.ops.isEmpty && $0.id != id }) else { return "Nothing to undo." }
        return undo(g.id)
    }

    // MARK: Beyond files

    /// Elements whose text SquadDive replaced this session, so the old text can be put back.
    private var liveFields: [String: AXUIElement] = [:]
    private var pendingInverses: [UndoOp] = []
    var checkpointsDir: URL { Brand.dataDir.appendingPathComponent("checkpoints", isDirectory: true) }

    /// Remembers a field's text before SquadDive changes it.
    func recordField(_ group: String?, element: AXUIElement, old: String, app: String, label: String) {
        guard group != nil else { return }
        let ref = UUID().uuidString
        liveFields[ref] = element
        record(group, UndoOp(kind: .field, path: app, value: old, ref: ref, note: "Changed “\(label.prefix(40))” in \(app)"))
    }

    /// Records the tool call that reverses something SquadDive did outside files (deleting an event it created, etc.).
    func recordInverse(_ group: String?, description: String, tool: String, input: [String: Any]) -> Bool {
        guard group != nil, let d = try? JSONSerialization.data(withJSONObject: input), let json = String(data: d, encoding: .utf8) else { return false }
        record(group, UndoOp(kind: .inverse, path: description, ref: tool, input: json, note: description))
        return true
    }

    /// An instant copy-on-write snapshot of a folder (APFS clone), restorable in one step. Returns an error message
    /// or nil.
    func checkpoint(_ group: String?, folder: String) -> String? {
        let path = (folder as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return "Not a folder: \(folder)" }
        let home = NSHomeDirectory()
        guard path != home, path != "/", !path.hasPrefix("/System"), path.hasPrefix("/") else { return "Won't snapshot \(path) — pick a specific folder." }
        // Keep it quick: very large trees (dependency folders, whole drives) are better left to backups.
        var count = 0
        if let e = FileManager.default.enumerator(atPath: path) { while e.nextObject() != nil { count += 1; if count > 60_000 { return "Too big to snapshot (more than 60,000 items)." } } }
        let dest = checkpointsDir.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let clone = dest.appendingPathComponent((path as NSString).lastPathComponent).path
        guard Self.clone(path, to: clone) else { return "Snapshot failed: couldn't copy \(path)" }
        record(group, UndoOp(kind: .checkpoint, path: path, backup: clone, note: "Snapshot of \((path as NSString).lastPathComponent) (\(count) items)"))
        return nil
    }

    /// Copy-on-write copy of a file tree (instant and free on APFS; a real copy elsewhere).
    static func clone(_ src: String, to dst: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/cp")
        p.arguments = ["-c", "-R", "-p", src, dst]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard p.runToEnd() else { return false }
        if p.terminationStatus == 0 { return true }
        // Not APFS: fall back to an ordinary copy.
        try? FileManager.default.removeItem(atPath: dst)
        return (try? FileManager.default.copyItem(atPath: src, toPath: dst)) != nil
    }

    /// Commands that rewrite many files at once in ways the rm/mv/cp wrappers can't see.
    static func isBulkRewrite(_ cmd: String) -> Bool {
        let patterns = [#"\bsed\s+(-[a-zA-Z]*i|--in-place)"#, #"\bperl\s+-[a-zA-Z]*i"#, #"\bfind\b[^|;]*\s-(delete|exec)\b"#, #"\brsync\b[^|;]*--delete"#,
                        #"\bgit\s+(reset\s+--hard|clean\s+-[a-zA-Z]*f|checkout\s+--\s|restore\b)"#, #"\bxargs\b[^|;]*\b(rm|sed|mv)\b"#,
                        #"\b(rename|prettier\s+--write|black|ruff\s+format|gofmt\s+-w|swift-format\s+-i)\b"#]
        return patterns.contains { cmd.range(of: $0, options: .regularExpression) != nil }
    }

    /// Runs recorded reversing tool calls, newest first.
    func runInverses(_ ops: [UndoOp], agentName: String) async -> [String] {
        let agent = Crew.shared.agent(named: agentName) ?? Crew.shared.chief
        let ctx = ToolContext(agent: agent, isSubtask: true)
        var out: [String] = []
        for op in ops.reversed() {
            guard let tool = op.ref, let json = op.input, let d = json.data(using: .utf8),
                  var input = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            // It was allowed when it was recorded (see Policy). What has been turned off since stays off.
            input = Tools.annotate(tool, input.filter { !AgentSession.ownKeys.contains($0.key) })
            if case .deny(let why) = Policy.check(tool: tool, input: input, trust: .autonomous) { out.append("✗ \(op.label) — \(why)"); continue }
            input["_approved"] = true
            let r = await Tools.run(tool, input, ctx: ctx)
            out.append("\(r.isError ? "✗" : "✓") \(op.label)\(r.isError ? " — \((r.content as? String ?? "").prefix(120))" : "")")
        }
        return out
    }

    // MARK: Shell wrappers

    /// Small scripts placed first on agents' PATH. With SQUADDIVE_UNDO_LOG unset they behave exactly like the real tools.
    private func installShims() {
        let fm = FileManager.default
        try? fm.createDirectory(at: shimsDir, withIntermediateDirectories: true)
        let common = """
        #!/bin/bash
        # SquadDive undo wrapper. Records changes for one-click undo, then runs the real tool.
        abspath() { local p="$1"; if [ -d "$p" ] && [ ! -L "$p" ]; then (cd "$p" 2>/dev/null && pwd); else local d; d=$(cd "$(dirname "$p")" 2>/dev/null && pwd); echo "${d%/}/$(basename "$p")"; fi; }
        logop() { [ -n "$SQUADDIVE_UNDO_LOG" ] && printf '%s\\t%s\\t%s\\n' "$1" "$2" "$3" >> "$SQUADDIVE_UNDO_LOG"; }
        backup() { local src="$1"; local dst="$SQUADDIVE_BACKUPS/$(date +%Y%m%dT%H%M%S)-$RANDOM$(abspath "$src")"; mkdir -p "$(dirname "$dst")" && /bin/cp -Rp "$src" "$dst" && echo "$dst"; }

        """
        let scripts: [String: String] = [
            "rm": common + """
            [ -z "$SQUADDIVE_UNDO_LOG" ] && exec /bin/rm "$@"
            force=0; paths=()
            for a in "$@"; do case "$a" in --) ;; -*) [[ "$a" == *f* ]] && force=1 ;; *) paths+=("$a") ;; esac; done
            status=0
            for p in "${paths[@]}"; do
              if [ -e "$p" ] || [ -L "$p" ]; then
                abs=$(abspath "$p"); dest="$HOME/.Trash/$(basename "$p") $(date +%H.%M.%S)-$RANDOM"
                if /bin/mv "$p" "$dest"; then logop trashed "$dest" "$abs"; else status=1; fi
              elif [ $force -eq 0 ]; then echo "rm: $p: No such file or directory" >&2; status=1; fi
            done
            exit $status
            """,
            "mv": common + """
            [ -z "$SQUADDIVE_UNDO_LOG" ] && exec /bin/mv "$@"
            args=(); for a in "$@"; do case "$a" in -*) ;; *) args+=("$a") ;; esac; done
            n=${#args[@]}; [ $n -lt 2 ] && exec /bin/mv "$@"
            dest="${args[$((n-1))]}"; srcs=("${args[@]:0:$((n-1))}")
            declare -a froms tos
            for s in "${srcs[@]}"; do
              if [ -d "$dest" ]; then t="${dest%/}/$(basename "$s")"; else t="$dest"; fi
              if [ -e "$t" ] && [ ! -d "$t" ]; then b=$(backup "$t") && logop modified "$(abspath "$t")" "$b"; fi
              froms+=("$(abspath "$s")"); tos+=("$t")
            done
            /bin/mv "$@"; status=$?
            for i in "${!froms[@]}"; do
              [ ! -e "${froms[$i]}" ] && [ -e "${tos[$i]}" ] && logop moved "$(abspath "${tos[$i]}")" "${froms[$i]}"
            done
            exit $status
            """,
            "cp": common + """
            [ -z "$SQUADDIVE_UNDO_LOG" ] && exec /bin/cp "$@"
            args=(); for a in "$@"; do case "$a" in -*) ;; *) args+=("$a") ;; esac; done
            n=${#args[@]}; [ $n -lt 2 ] && exec /bin/cp "$@"
            dest="${args[$((n-1))]}"; srcs=("${args[@]:0:$((n-1))}")
            declare -a newt
            for s in "${srcs[@]}"; do
              if [ -d "$dest" ]; then t="${dest%/}/$(basename "$s")"; else t="$dest"; fi
              if [ -e "$t" ]; then b=$(backup "$t") && logop modified "$(abspath "$t")" "$b"; else newt+=("$t"); fi
            done
            /bin/cp "$@"; status=$?
            for t in "${newt[@]}"; do [ -e "$t" ] && logop created "$(abspath "$t")" ""; done
            exit $status
            """,
            "mkdir": common + """
            [ -z "$SQUADDIVE_UNDO_LOG" ] && exec /bin/mkdir "$@"
            new=(); for a in "$@"; do case "$a" in -*) ;; *) [ -e "$a" ] || new+=("$a") ;; esac; done
            /bin/mkdir "$@"; status=$?
            for d in "${new[@]}"; do [ -d "$d" ] && logop mkdir "$(abspath "$d")" ""; done
            exit $status
            """,
        ]
        for (name, body) in scripts {
            let url = shimsDir.appendingPathComponent(name)
            try? body.write(to: url, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    /// Shell prelude for agent commands: wrappers first on PATH, logging into this group's log.
    func shellPrelude(_ id: String?) -> String {
        guard let id else { return "" }
        let backups = Brand.dataDir.appendingPathComponent("backups").path
        return "export PATH=\(Tools.quote(shimsDir.path)):\"$PATH\"; export SQUADDIVE_UNDO_LOG=\(Tools.quote(shellLog(id))); export SQUADDIVE_BACKUPS=\(Tools.quote(backups))\n"
    }
}
