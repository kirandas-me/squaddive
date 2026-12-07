import AppKit
import Foundation

/// One reversible file-system change.
struct UndoOp: Codable, Equatable {
    enum Kind: String, Codable { case created, modified, moved, trashed, mkdir }
    var kind: Kind
    var path: String            // where the item is now
    var from: String? = nil     // moved/trashed: where it was
    var backup: String? = nil   // modified: copy of the previous contents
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
        let log = URL(fileURLWithPath: shellLog(id))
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
    var lastUndoable: UndoGroup? { groups.last { !$0.undone && !$0.ops.isEmpty } }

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
                }
                restored += 1
            } catch {
                failed.append(name)
            }
        }
        groups[i].undone = true
        save()
        let what = "\(restored) change\(restored == 1 ? "" : "s")"
        return failed.isEmpty ? "Undid \(groups[i].agentName)'s \(what) from “\(groups[i].title.prefix(50))”."
            : "Undid \(what); couldn't restore \(failed.prefix(4).joined(separator: ", "))\(failed.count > 4 ? "…" : "") (changed since, or the original path is taken)."
    }

    func undoLast(excluding id: String? = nil) -> String {
        guard let g = groups.last(where: { !$0.undone && !$0.ops.isEmpty && $0.id != id }) else { return "Nothing to undo." }
        return undo(g.id)
    }

    // MARK: Shell wrappers

    /// Small scripts placed first on agents' PATH. With FRIDAY_UNDO_LOG unset they behave exactly like the real tools.
    private func installShims() {
        let fm = FileManager.default
        try? fm.createDirectory(at: shimsDir, withIntermediateDirectories: true)
        let common = """
        #!/bin/bash
        # Friday undo wrapper. Records changes for one-click undo, then runs the real tool.
        abspath() { local p="$1"; if [ -d "$p" ] && [ ! -L "$p" ]; then (cd "$p" 2>/dev/null && pwd); else local d; d=$(cd "$(dirname "$p")" 2>/dev/null && pwd); echo "${d%/}/$(basename "$p")"; fi; }
        logop() { [ -n "$FRIDAY_UNDO_LOG" ] && printf '%s\\t%s\\t%s\\n' "$1" "$2" "$3" >> "$FRIDAY_UNDO_LOG"; }
        backup() { local src="$1"; local dst="$FRIDAY_BACKUPS/$(date +%Y%m%dT%H%M%S)-$RANDOM$(abspath "$src")"; mkdir -p "$(dirname "$dst")" && /bin/cp -Rp "$src" "$dst" && echo "$dst"; }

        """
        let scripts: [String: String] = [
            "rm": common + """
            [ -z "$FRIDAY_UNDO_LOG" ] && exec /bin/rm "$@"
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
            [ -z "$FRIDAY_UNDO_LOG" ] && exec /bin/mv "$@"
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
            [ -z "$FRIDAY_UNDO_LOG" ] && exec /bin/cp "$@"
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
            [ -z "$FRIDAY_UNDO_LOG" ] && exec /bin/mkdir "$@"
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
        return "export PATH=\(Tools.quote(shimsDir.path)):\"$PATH\"; export FRIDAY_UNDO_LOG=\(Tools.quote(shellLog(id))); export FRIDAY_BACKUPS=\(Tools.quote(backups))\n"
    }
}
