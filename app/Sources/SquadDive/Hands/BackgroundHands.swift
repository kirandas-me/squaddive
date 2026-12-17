import AppKit
import ScreenCaptureKit

/// Seeing and rewinding without taking the user's screen: a picture of any app's window even when it's covered or on
/// another Space, and the `rewind` tool (folder snapshots, reversing actions, the timeline of what agents changed).
@MainActor
enum BackgroundHands {
    static let seeWindowDefinition: [String: Any] = [
        "name": "see_window",
        "description": "A picture of one app's window as it is now, even when it's behind other windows or on another Space — the user's screen is not touched. Pair with ax_snapshot / ax_act to work on an app in the background.",
        "input_schema": ["type": "object", "properties": [
            "app": ["type": "string", "description": "app name or bundle id"],
            "title": ["type": "string", "description": "part of the window title, when the app has several"],
        ] as [String: Any], "required": ["app"]],
    ]

    static func seeWindow(_ input: [String: Any]) async -> Tools.Outcome {
        guard let q = input["app"] as? String, let app = AX.app(named: q) else {
            return Tools.Outcome(content: "Error: no running app matches '\(input["app"] as? String ?? "")'.", isError: true, summary: "No such app")
        }
        guard CGPreflightScreenCaptureAccess() else {
            return Tools.Outcome(content: "Error: Screen Recording permission isn't granted to \(Brand.appName). The user can grant it in System Settings → Privacy & Security → Screen & System Audio Recording.", isError: true, summary: "Needs Screen Recording")
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let pid = app.processIdentifier, all = AppWindows.open(pid: pid), held = HeldWindows.get(pid)
            let want = (input["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let pick = want.map { AppWindows.match($0, in: all, prefer: held?.id) } ?? (all.first { $0.id == held?.id } ?? all.first)
            if pick == nil, let want, !all.isEmpty {
                return Tools.Outcome(content: "Error: \(app.localizedName ?? q) has no window “\(want)”. Its windows: \(AppWindows.names(all)).", isError: true, summary: "No such window")
            }
            guard let pick, let w = content.windows.first(where: { $0.windowID == pick.id }) else { return Tools.Outcome(content: "Error: \(app.localizedName ?? q) has no open window.", isError: true, summary: "No window") }
            // Keep the long edge near 1400px: sharp enough to read, small enough for the model.
            let shot = try await WindowPicture.take(w, in: content, maxEdge: 1400)
            let img = shot.image
            guard let data = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
                return Tools.Outcome(content: "Error: couldn't encode the picture.", isError: true, summary: "Capture failed")
            }
            HandsStats.shared.record(background: true)
            // Coordinates in this picture can drive `act` with app set.
            let page = AppWindows.page(w.windowID, pid: pid), others = AppWindows.names(all, except: w.windowID)
            HeldWindows.set(pid, .init(id: w.windowID, title: pick.title, page: page, picture: (shot.area.origin, shot.scale, w.frame), back: held?.id == w.windowID ? held?.back : nil))
            let name = app.localizedName ?? q
            return Tools.Outcome(content: [
                ["type": "text", "text": "\(name) — “\(w.title ?? "")”, \(Int(w.frame.width))×\(Int(w.frame.height)) pt\(w.isOnScreen ? "" : ", not visible on screen right now")\(page.map { ", showing \(AppWindows.shortPage($0))" } ?? "").\(others.isEmpty ? "" : " Other windows of it: \(others).")"],
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]],
            ], summary: "Looked at \(name)")
        } catch {
            return Tools.Outcome(content: "Error: capture failed — \(error.localizedDescription)", isError: true, summary: "Capture failed")
        }
    }

    // MARK: Rewind

    static let rewindDefinition: [String: Any] = [
        "name": "rewind",
        "description": "Make what you do reversible and reverse it. checkpoint: an instant snapshot of a folder before a risky or sweeping change (restored in one step). register_inverse: after doing something outside files that has a reversing tool call (creating an event, sending to a list, changing a setting), record that call so undoing this run performs it. timeline: recent agent runs and what each changed. undo: reverse one run by id, or the latest. File edits, moves and deletes and field changes made through ax_act are recorded automatically.",
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["checkpoint", "register_inverse", "timeline", "undo"]],
            "folder": ["type": "string", "description": "checkpoint: the folder"],
            "description": ["type": "string", "description": "register_inverse: what it undoes, in a few words"],
            "tool": ["type": "string", "description": "register_inverse: the tool to call"],
            "input": ["type": "object", "description": "register_inverse: that tool's input"],
            "id": ["type": "string", "description": "undo: run id from timeline; omit for the latest"],
        ] as [String: Any], "required": ["action"]],
    ]

    static func rewind(_ input: [String: Any], ctx: ToolContext) async -> Tools.Outcome {
        let j = UndoJournal.shared
        switch input["action"] as? String ?? "timeline" {
        case "checkpoint":
            guard let f = input["folder"] as? String else { return .init(content: "Error: folder is required.", isError: true, summary: "Snapshot") }
            if let err = j.checkpoint(ctx.undoGroup, folder: f) { return .init(content: "Error: \(err)", isError: true, summary: "Snapshot failed") }
            return .init(content: "Snapshot taken of \(f). Undoing this run puts the whole folder back as it is now.", summary: "Snapshot · \((f as NSString).lastPathComponent)")
        case "register_inverse":
            guard let d = input["description"] as? String, let t = input["tool"] as? String, let i = input["input"] as? [String: Any] else {
                return .init(content: "Error: description, tool and input are required.", isError: true, summary: "Inverse")
            }
            guard j.recordInverse(ctx.undoGroup, description: d, tool: t, input: i) else { return .init(content: "Error: couldn't record it (no run to attach it to).", isError: true, summary: "Inverse") }
            return .init(content: "Recorded: undoing this run will \(d.lowercased()).", summary: "Reversible · \(d.prefix(50))")
        case "undo":
            let r = (input["id"] as? String).map { j.undo($0) } ?? j.undoLast(excluding: ctx.undoGroup)
            return .init(content: r, isError: r == "Nothing to undo.", summary: "Rewind · \(r.prefix(60))")
        default:
            let groups = j.groups.filter { !$0.ops.isEmpty }.suffix(15).reversed()
            guard !groups.isEmpty else { return .init(content: "No changes recorded yet.", summary: "Timeline") }
            let lines = groups.map { g in
                "\(g.id) · \(g.at.formatted(date: .abbreviated, time: .shortened)) · \(g.agentName) · \(g.title.prefix(60))\(g.undone ? " (undone)" : "")\n" +
                g.ops.prefix(6).map { "   – \($0.label)" }.joined(separator: "\n") + (g.ops.count > 6 ? "\n   – and \(g.ops.count - 6) more" : "")
            }
            return .init(content: lines.joined(separator: "\n"), summary: "Timeline · \(groups.count) runs")
        }
    }
}
