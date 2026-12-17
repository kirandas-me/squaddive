import AppKit
import ScreenCaptureKit
import SwiftUI

// MARK: - Action previews

/// Before you approve an action, show what it will actually do — not just the command text: the files a shell
/// command would delete or overwrite (with sizes), the diff a file edit would make, and where on screen a click lands.
enum ActionPreview {
    struct Result { var text = ""; var image: Data? }

    @MainActor
    static func make(_ tool: String, _ input: [String: Any]) async -> Result {
        switch tool {
        case "bash", "start_job":
            return Result(text: shellPreview(input["command"] as? String ?? "", cwd: input["cwd"] as? String))
        case "str_replace_based_edit_tool":
            return Result(text: editPreview(input))
        case "left_click", "right_click", "double_click", "triple_click", "middle_click", "left_click_drag":
            guard let c = input["coordinate"] as? [Double], c.count == 2 else { return Result() }
            return Result(image: await clickShot(at: Screen.toScreenPoint(c)))
        case "ax_act":
            guard let id = (input["id"] as? NSNumber)?.intValue, let el = AX.element(id: id), let p = AX.center(of: el) else { return Result() }
            return Result(image: await clickShot(at: p))
        default:
            return Result()
        }
    }

    // Shell: find the paths a destructive command touches and say what's there now.
    static let destructive: Set<String> = ["rm", "rmdir", "mv", "cp", "trash", "unlink", "shred", "truncate", "ditto", "rsync", "chmod", "chown", "srm"]

    static func shellPreview(_ command: String, cwd: String?) -> String {
        let dir = (cwd.map { ($0 as NSString).expandingTildeInPath }) ?? FileManager.default.currentDirectoryPath
        var notes: [String] = []
        // Split into simple commands; anything with substitutions isn't expanded (expansion itself could run code).
        for part in command.components(separatedBy: CharacterSet(charactersIn: ";&|\n")) {
            let words = tokens(part)
            guard let verb = words.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            let args = Array(words.dropFirst()).filter { !$0.hasPrefix("-") }
            if destructive.contains(verb) {
                guard !part.contains("$("), !part.contains("`") else { notes.append("\(verb): arguments use command substitution — can't preview safely"); continue }
                var targets = args.flatMap { expand($0, in: dir) }
                let copies = verb == "mv" || verb == "cp" || verb == "ditto" || verb == "rsync"
                let dest = copies ? targets.last : nil
                if copies { targets = Array(targets.dropLast()) }
                let existing = targets.filter { FileManager.default.fileExists(atPath: $0) }
                if existing.isEmpty { notes.append("\(verb): none of the targets exist"); continue }
                let total = existing.reduce(0) { $0 + size($1) }
                let label = verb == "rm" || verb == "trash" || verb == "unlink" || verb == "srm" || verb == "shred" ? "would remove"
                    : verb == "mv" ? "would move" : verb == "cp" || verb == "ditto" || verb == "rsync" ? "would copy" : "would change"
                notes.append("\(verb) \(label) \(existing.count) item\(existing.count == 1 ? "" : "s") (\(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))):")
                notes += existing.prefix(12).map { "  " + $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") + (isDir($0) ? "/" : "") }
                if existing.count > 12 { notes.append("  … and \(existing.count - 12) more") }
                if copies, existing.count == 1, let dest, FileManager.default.fileExists(atPath: dest), !isDir(dest) {
                    notes.append("  ⚠︎ destination exists and would be overwritten: \(dest.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                }
            }
            // Redirections that clobber a file.
            if let r = part.range(of: #"(?<![>&2])>(?!>)\s*([^\s;&|]+)"#, options: .regularExpression) {
                let target = String(part[r]).replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces)
                let p = expand(target, in: dir).first ?? target
                if FileManager.default.fileExists(atPath: p), !p.hasPrefix("/dev/") { notes.append("> would overwrite \(p.replacingOccurrences(of: NSHomeDirectory(), with: "~")) (\(ByteCountFormatter.string(fromByteCount: Int64(size(p)), countStyle: .file)))") }
            }
        }
        return notes.joined(separator: "\n")
    }

    static func tokens(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?
        for ch in s {
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) }; continue }
            if ch == "'" || ch == "\"" { quote = ch; continue }
            if ch == " " || ch == "\t" { if !cur.isEmpty { out.append(cur); cur = "" }; continue }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out.filter { $0 != "sudo" && $0 != "command" }
    }

    static func expand(_ arg: String, in dir: String) -> [String] {
        var p = (arg as NSString).expandingTildeInPath
        if !p.hasPrefix("/") { p = (dir as NSString).appendingPathComponent(p) }
        guard p.contains("*") || p.contains("?") || p.contains("[") else { return [p] }
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(p, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_matchc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    static func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }

    static func size(_ p: String) -> Int {
        guard isDir(p) else { return (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int) ?? 0 }
        var total = 0, n = 0
        let en = FileManager.default.enumerator(at: URL(fileURLWithPath: p), includingPropertiesForKeys: [.fileSizeKey])
        while let u = en?.nextObject() as? URL, n < 20_000 { total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0; n += 1 }
        return total
    }

    // File edits: what changes, in diff form.
    static func editPreview(_ input: [String: Any]) -> String {
        let path = ((input["path"] as? String) ?? "") as NSString
        let full = path.expandingTildeInPath
        let existing = try? String(contentsOfFile: full, encoding: .utf8)
        switch input["command"] as? String ?? "" {
        case "create":
            let new = input["file_text"] as? String ?? ""
            guard let old = existing else { return "New file \(path) — \(new.split(separator: "\n", omittingEmptySubsequences: false).count) lines" }
            return "⚠︎ Overwrites \(path) (\(old.split(separator: "\n", omittingEmptySubsequences: false).count) lines → \(new.split(separator: "\n", omittingEmptySubsequences: false).count) lines)\n" + diff(old, new)
        case "str_replace":
            let a = input["old_str"] as? String ?? "", b = input["new_str"] as? String ?? ""
            guard let old = existing else { return "File not found: \(path)" }
            let hits = old.components(separatedBy: a).count - 1
            if hits != 1 { return hits == 0 ? "The text to replace isn't in \(path) — the edit will fail." : "The text appears \(hits)× in \(path) — the edit will fail (must be unique)." }
            let line = old.components(separatedBy: a)[0].split(separator: "\n", omittingEmptySubsequences: false).count
            return "\(path), line \(line):\n" + diff(a, b)
        case "insert":
            let at = (input["insert_line"] as? NSNumber)?.intValue ?? 0
            return "\(path): insert after line \(at)\n" + (input["insert_text"] as? String ?? input["new_str"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(20).map { "+ \($0)" }.joined(separator: "\n")
        default: return ""
        }
    }

    /// A compact line diff (common prefix/suffix trimmed).
    static func diff(_ a: String, _ b: String, max: Int = 24) -> String {
        var x = a.components(separatedBy: "\n"), y = b.components(separatedBy: "\n")
        var head = 0
        while head < x.count, head < y.count, x[head] == y[head] { head += 1 }
        x.removeFirst(head); y.removeFirst(head)
        while let l = x.last, let r = y.last, l == r { x.removeLast(); y.removeLast() }
        let lines = x.map { "- \($0)" } + y.map { "+ \($0)" }
        if lines.isEmpty { return "(no change)" }
        return (head > 0 ? "@@ line \(head + 1)\n" : "") + lines.prefix(max).joined(separator: "\n") + (lines.count > max ? "\n… \(lines.count - max) more changed lines" : "")
    }

    /// A crop of the screen around the click target with a ring on the exact point.
    static func clickShot(at p: CGPoint) async -> Data? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let d = content.displays.first(where: { $0.frame.contains(p) }) ?? content.displays.first else { return nil }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let w: CGFloat = 420, h: CGFloat = 240
        let local = CGPoint(x: p.x - d.frame.minX, y: p.y - d.frame.minY)
        let rect = CGRect(x: max(0, min(d.frame.width - w, local.x - w / 2)), y: max(0, min(d.frame.height - h, local.y - h / 2)), width: w, height: h)
        let cfg = SCStreamConfiguration()
        let filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        cfg.sourceRect = rect; cfg.width = Int(w * scale); cfg.height = Int(h * scale); cfg.showsCursor = false
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return nil }
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        NSImage(cgImage: cg, size: NSSize(width: w, height: h)).draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        let cx = local.x - rect.minX, cy = h - (local.y - rect.minY)
        NSColor.systemRed.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: cx - 14, y: cy - 14, width: 28, height: 28)); ring.lineWidth = 3; ring.stroke()
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - 3, y: cy - 3, width: 6, height: 6)).fill()
        img.unlockFocus()
        return img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

/// The preview block shown inside approval cards (HUD and chat).
struct ApprovalPreview: View {
    let a: Approval
    var body: some View {
        if !a.preview.isEmpty || a.image != nil {
            VStack(alignment: .leading, spacing: 6) {
                Label("What this will do", systemImage: "eye").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.amber)
                if let d = a.image, let img = NSImage(data: d) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 380).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if !a.preview.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(a.preview.split(separator: "\n", omittingEmptySubsequences: false).prefix(30).enumerated()), id: \.offset) { _, l in
                            Text(String(l)).font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(l.hasPrefix("+ ") ? Palette.mint : l.hasPrefix("- ") ? Palette.red.opacity(0.9) : l.contains("⚠︎") ? Palette.amber : Color.primary.opacity(0.8))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.well))
        }
    }
}

// MARK: - Audit log

/// Every action every agent takes, kept on disk (JSONL per day): what was asked, each tool call with its input and
/// result, approvals and refusals, and how the run ended. Powers the Activity page (search, replay, undo, run again).
@MainActor
final class Audit: ObservableObject {
    static let shared = Audit()

    struct Entry: Codable, Identifiable {
        var id = UUID().uuidString
        var at = Date()
        var run: String               // run id (the undo group)
        var agent: String
        var agentID: String
        var kind: String              // start | tool | approval | blocked | end
        var title: String
        var tool: String?
        var input: String?
        var output: String?
        var ok: Bool = true
        var ms: Int?
        var origin: String?
    }

    struct Run: Identifiable {
        let id: String
        var agent: String, agentID: String, command: String, origin: String
        var started: Date, ended: Date?
        var ok: Bool?
        var result: String
        var actions: [Entry]
    }

    @Published private(set) var recent: [Entry] = []
    private let dir = Brand.dataDir.appendingPathComponent("audit", isDirectory: true)

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        recent = load(days: 7)
    }

    func log(_ e: Entry) {
        var e = e
        if let i = e.input, !Vault.shared.entries.isEmpty { e.input = Vault.shared.redact(i) }
        if let o = e.output, !Vault.shared.entries.isEmpty { e.output = Vault.shared.redact(o) }
        recent.append(e)
        if recent.count > 20_000 { recent.removeFirst(recent.count - 20_000) }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let file = dir.appendingPathComponent("\(f.string(from: e.at)).jsonl")
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: file) }
    }

    func load(days: Int) -> [Entry] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var out: [Entry] = []
        for d in stride(from: days - 1, through: 0, by: -1) {
            let file = dir.appendingPathComponent("\(f.string(from: Date().addingTimeInterval(Double(-d) * 86_400))).jsonl")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            out += text.split(separator: "\n").compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
        }
        return out
    }

    func runs(matching q: String = "") -> [Run] {
        var byRun: [String: Run] = [:]
        for e in recent {
            var r = byRun[e.run] ?? Run(id: e.run, agent: e.agent, agentID: e.agentID, command: "", origin: e.origin ?? "", started: e.at, ended: nil, ok: nil, result: "", actions: [])
            switch e.kind {
            case "start": r.command = e.title; r.started = e.at; r.origin = e.origin ?? ""
            case "end": r.ended = e.at; r.ok = e.ok; r.result = e.output ?? ""
            default: r.actions.append(e)
            }
            byRun[e.run] = r
        }
        let q = q.lowercased()
        return byRun.values
            .filter { !$0.command.isEmpty || !$0.actions.isEmpty }
            .filter { q.isEmpty || $0.command.lowercased().contains(q) || $0.agent.lowercased().contains(q) || $0.result.lowercased().contains(q)
                || $0.actions.contains { ($0.tool ?? "").lowercased().contains(q) || $0.title.lowercased().contains(q) || ($0.input ?? "").lowercased().contains(q) } }
            .sorted { $0.started > $1.started }
    }
}

// MARK: - Audit page

struct AuditPage: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var audit = Audit.shared
    @ObservedObject var undo = UndoJournal.shared
    @State private var query = ""
    @State private var open: String?
    /// The UI demo opens the newest run to show the expanded trace.
    static var demoOpenNewest = false

    var body: some View {
        let runs = audit.runs(matching: query)
        return PageScaffold(title: "Activity", subtitle: "Every run, with its actions, approvals and results. Undo one or run it again",
                     actions: {
                         HStack(spacing: 8) {
                             Button { NSWorkspace.shared.open(Brand.dataDir.appendingPathComponent("audit")) } label: { Label("Raw log", systemImage: "doc.text") }
                             ActivityTabs(controller: controller)
                         }
                     }) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink3)
                TextField("Search requests, tools, files, commands…", text: $query).textFieldStyle(.plain).font(.system(size: 13))
                Text("\(runs.count) runs · \(runs.reduce(0) { $0 + $1.actions.count }) actions (7 days)")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: DS.rControl + 2, style: .continuous).fill(DS.tile))
            .overlay(RoundedRectangle(cornerRadius: DS.rControl + 2, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
            if runs.isEmpty {
                EmptyState(symbol: "checkmark.shield", title: query.isEmpty ? "No runs yet" : "Nothing matches",
                           detail: query.isEmpty ? "Every action, approval and result of your agents shows up here, with undo and replay." : "Try different words.")
                    .frame(maxWidth: .infinity).padding(.vertical, 60)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(runs.prefix(300)) { r in row(r) }
            }
        }
        .onAppear { if Self.demoOpenNewest { open = runs.first?.id } }
    }

    @ViewBuilder private func row(_ r: Audit.Run) -> some View {
        let isOpen = open == r.id
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = isOpen ? nil : r.id } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: r.ok == nil ? "circle.dotted" : r.ok! ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.ok == nil ? Color.secondary : r.ok! ? Palette.mint : Palette.amber).font(.system(size: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.command.isEmpty ? "(background work)" : r.command).font(.system(size: 13, weight: .medium)).lineLimit(isOpen ? 6 : 1)
                        Text("\(r.agent)\(r.origin.isEmpty ? "" : " · \(r.origin)") · \(r.started.formatted(date: .abbreviated, time: .shortened)) · \(r.actions.filter { $0.kind == "tool" }.count) action\(r.actions.filter { $0.kind == "tool" }.count == 1 ? "" : "s")\(r.actions.contains { $0.kind == "approval" } ? " · approvals" : "")\(r.actions.contains { $0.kind == "blocked" } ? " · blocked" : "")")
                            .font(.system(size: 11)).foregroundStyle(DS.ink2)
                    }
                    Spacer()
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(DS.ink3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                TurnView(steps: r.actions.enumerated().map { i, e in
                    TraceStep(ChatItem.StepRecord(icon: e.kind == "approval" ? "hand.raised" : e.kind == "blocked" ? "hand.raised.fill" : AgentSession.icon(e.tool ?? ""),
                                                  title: e.title, ok: e.ok, ms: e.ms, kind: "tool", tool: e.tool, input: e.input, output: e.output,
                                                  blocked: e.kind == "blocked" ? true : nil), index: i)
                }, text: r.result)
                HStack(spacing: 8) {
                    if undo.canUndo(r.id) {
                        Button { _ = undo.undo(r.id) } label: { Label("Undo this run", systemImage: "arrow.uturn.backward") }
                    }
                    if !r.command.isEmpty, let a = Crew.shared.agents.first(where: { $0.id == r.agentID }) {
                        Button {
                            ChatWindowController.shared.show(agent: a)
                            Crew.shared.session(for: a).run(r.command, keepThread: false)
                        } label: { Label("Run again", systemImage: "arrow.clockwise") }
                    }
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(([r.command] + r.actions.map { "[\($0.at.formatted(date: .omitted, time: .standard))] \($0.tool ?? $0.kind): \($0.title)\n\($0.input ?? "")" } + [r.result]).joined(separator: "\n\n"), forType: .string)
                    } label: { Label("Copy log", systemImage: "doc.on.doc") }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(isOpen ? 0.06 : 0.035)))
    }
}
