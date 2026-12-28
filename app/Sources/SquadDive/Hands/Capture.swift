import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// Screenshots and screen recordings agents take on their own — to show you something, file a bug with evidence,
/// keep a record of what they did, or capture a window for a document. Full resolution, saved as files
/// (PNG / MP4) in ~/Pictures/SquadDive unless a path is given. SquadDive's own windows and the apps the
/// user keeps private are always left out.
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {
    static let shared = ScreenRecorder()

    @Published private(set) var recording = false
    @Published private(set) var started: Date?
    @Published private(set) var label = ""
    private(set) var file: URL?
    private var stream: SCStream?
    private var output: AnyObject?            // SCRecordingOutput (macOS 15+)
    private var autoStop: Task<Void, Never>?
    private var follow: Task<Void, Never>?   // keeps private apps out while it runs
    private var finished: CheckedContinuation<Void, Never>?
    private var failure: String?
    /// macOS is setting a recording up, it is being ended, and whether its file is finished already.
    private var starting = false, ended = false
    private var stopping: Task<String, Never>?
    /// Something would be lost if the app went away now.
    var isBusy: Bool { recording || starting || stopping != nil }

    nonisolated static var folder: URL {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/\(Brand.appName)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    nonisolated static func stamp() -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"; return f.string(from: Date()) }

    nonisolated static func resolve(_ path: String?, default name: String, ext: String) -> URL {
        guard var p = path?.trimmingCharacters(in: .whitespaces), !p.isEmpty else { return folder.appendingPathComponent("\(name).\(ext)") }
        let wantsFolder = p.hasSuffix("/")
        p = (p as NSString).expandingTildeInPath
        var u = URL(fileURLWithPath: p)
        var isDir: ObjCBool = false
        if wantsFolder || (FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue) { u = u.appendingPathComponent("\(name).\(ext)") }
        else if u.pathExtension.isEmpty { u = u.appendingPathExtension(ext) }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        return u
    }

    // MARK: Targets

    struct Target { let filter: Sight.Filter; let size: CGSize; let scale: CGFloat; let label: String }

    /// target: "screen" (default: the display with the frontmost window), "window" (front window, or one whose title or
    /// app matches `window`), "app" (every window of `app`), or "region" (x,y,w,h in points on the main display).
    nonisolated static func target(_ kind: String, app: String?, window: String?, display: Int?) async throws -> Target {
        let content = try await Sight.content()
        let me = ProcessInfo.processInfo.processIdentifier
        func scaleOf(_ d: SCDisplay) -> CGFloat {
            CGFloat(CGDisplayCopyDisplayMode(d.displayID).map { CGFloat($0.pixelWidth) / CGFloat(max(1, $0.width)) } ?? 2)
        }
        let windows = content.windows.filter { $0.isOnScreen && $0.owningApplication?.processID != me && $0.windowLayer == 0 && $0.frame.width > 40 && $0.frame.height > 40 }
        func matches(_ w: SCWindow, _ q: String) -> Bool {
            let q = q.lowercased()
            return (w.title ?? "").lowercased().contains(q) || (w.owningApplication?.applicationName ?? "").lowercased().contains(q)
                || (w.owningApplication?.bundleIdentifier ?? "").lowercased() == q
        }
        switch kind {
        case "window":
            let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            let w: SCWindow? = window.flatMap { q in windows.first { matches($0, q) } }
                ?? app.flatMap { q in windows.first { matches($0, q) } }
                // Only without a name: a picture of some other window would pass for the one asked for.
                ?? (window ?? app == nil ? windows.first { $0.owningApplication?.processID == front } ?? windows.first : nil)
            guard let w else { throw err("No window found\((window ?? app).map { " matching “\($0)”" } ?? "")") }
            let d = content.displays.first { $0.frame.intersects(w.frame) } ?? content.displays.first
            return Target(filter: Sight.window(w), size: w.frame.size, scale: d.map(scaleOf) ?? 2,
                          label: "\(w.owningApplication?.applicationName ?? "Window")\(w.title.map { $0.isEmpty ? "" : " — \($0)" } ?? "")")
        case "app":
            guard let q = app ?? window else { throw err("Say which app") }
            guard let a = content.apps.first(where: { $0.applicationName.lowercased().contains(q.lowercased()) || $0.bundleIdentifier.lowercased() == q.lowercased() }),
                  let w = windows.first(where: { $0.owningApplication?.processID == a.processID }) else { throw err("“\(q)” has no window on screen") }
            let d = content.displays.first { $0.frame.intersects(w.frame) } ?? content.displays[0]
            return Target(filter: Sight.app(a, on: d), size: d.frame.size, scale: scaleOf(d), label: a.applicationName)
        default:
            var d = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays.first
            if let i = display, content.displays.indices.contains(i) { d = content.displays[i] }
            else if let fw = windows.first(where: { $0.owningApplication?.processID == NSWorkspace.shared.frontmostApplication?.processIdentifier }) {
                d = content.displays.first { $0.frame.intersects(fw.frame) } ?? d
            }
            guard let d else { throw err("No display found") }
            return Target(filter: Sight.screen(d, content), size: d.frame.size, scale: scaleOf(d),
                          label: content.displays.count > 1 ? "Display \((content.displays.firstIndex(of: d) ?? 0) + 1)" : "Screen")
        }
    }

    nonisolated static func err(_ m: String) -> NSError { NSError(domain: "SquadDive", code: 1, userInfo: [NSLocalizedDescriptionKey: m]) }

    // MARK: Screenshot

    /// Full-resolution PNG (or JPEG if the path says so). Returns the file and a downscaled JPEG for the model to look at.
    nonisolated static func screenshot(kind: String, app: String?, window: String?, display: Int?, region: CGRect?, path: String?) async throws -> (URL, String, Shot) {
        let t = try await target(region != nil ? "screen" : kind, app: app, window: window, display: display)
        let cfg = SCStreamConfiguration()
        var size = t.size
        if let region { cfg.sourceRect = region; size = region.size }
        cfg.width = Int(size.width * t.scale); cfg.height = Int(size.height * t.scale)
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = false
        let cg = try await Sight.picture(t.filter, cfg)
        let rep = NSBitmapImageRep(cgImage: cg)
        let url = resolve(path, default: "\(Brand.appName) \(stamp())", ext: "png")
        let jpg = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        guard let data = rep.representation(using: jpg ? .jpeg : .png, properties: jpg ? [.compressionFactor: 0.9] : [:]) else { throw err("Couldn't encode the image") }
        try data.write(to: url)
        // A small copy the model can see.
        let long = max(cg.width, cg.height), s = min(1, 1456 / CGFloat(long))
        let small = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * s, height: CGFloat(cg.height) * s))
        let preview = small.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        return (url, t.label, Shot(width: cg.width, height: cg.height, previewJPEG: preview?.base64EncodedString() ?? ""))
    }

    struct Shot { let width: Int; let height: Int; let previewJPEG: String }

    // MARK: Recording

    func start(kind: String, app: String?, window: String?, display: Int?, audio: Bool, mic: Bool, seconds: Double?, path: String?) async -> String {
        guard !recording else { return "Already recording \(label) to \(file?.path ?? "?")." }
        guard !starting else { return "A recording is just being started." }
        starting = true
        defer { starting = false }
        guard #available(macOS 15.0, *) else { return "Error: screen recording needs macOS 15 or later." }
        do {
            let t = try await Self.target(kind, app: app, window: window, display: display)
            let cfg = SCStreamConfiguration()
            // Retina recordings are huge; 1× of a 5K display is still sharp. Cap the long edge at 2560 px.
            let s = min(t.scale, 2560 / max(t.size.width, t.size.height))
            cfg.width = Int(t.size.width * s) & ~1; cfg.height = Int(t.size.height * s) & ~1
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            cfg.showsCursor = true
            cfg.capturesAudio = audio
            cfg.excludesCurrentProcessAudio = true
            cfg.captureMicrophone = mic && VoiceEngine.hasUsableInput()
            let url = Self.resolve(path, default: "\(Brand.appName) Recording \(Self.stamp())", ext: "mp4")
            try? FileManager.default.removeItem(at: url)
            let rc = SCRecordingOutputConfiguration()
            rc.outputURL = url
            rc.outputFileType = url.pathExtension.lowercased() == "mov" ? .mov : .mp4
            rc.videoCodecType = .h264
            let out = SCRecordingOutput(configuration: rc, delegate: self)
            let st = Sight.stream(t.filter, cfg)
            try st.addRecordingOutput(out)
            // From here on, what macOS says about the recording is about this one.
            output = out; failure = nil; ended = false
            try await st.startCapture()
            if let failure { throw Self.err(failure) }
            stream = st; file = url; label = t.label; started = Date(); recording = true
            follow = Task { [weak self] in
                await Sight.follow(st, t.filter)
                guard !Task.isCancelled else { return }
                _ = await self?.stop()
            }
            if let seconds, seconds > 0 {
                autoStop = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(min(seconds, 3600) * 1e9))
                    guard !Task.isCancelled else { return }
                    trace("auto-stop")
                    _ = await self?.stop()
                }
            }
            return "Recording \(t.label)\(audio ? " with system audio" : "")\(cfg.captureMicrophone ? " and microphone" : "")\(seconds.map { " for \(Int($0)) s" } ?? "") → \(url.path). Stop with action stop_recording."
        } catch {
            return "Error: couldn't start recording — \(error.localizedDescription). If this is a permission problem: System Settings › Privacy & Security › Screen & System Audio Recording › allow \(Brand.appName)."
        }
    }

    /// Ends the recording and finishes its file. Whoever asks a second time meanwhile gets the same answer.
    func stop() async -> String {
        if let stopping { return await stopping.value }
        guard recording, let st = stream else { return "Not recording." }
        let t = Task { await finish(st) }
        stopping = t
        defer { stopping = nil }
        return await t.value
    }

    private func finish(_ st: SCStream) async -> String {
        autoStop?.cancel(); autoStop = nil
        follow?.cancel(); follow = nil
        let secs = Int(Date().timeIntervalSince(started ?? Date()))
        Task.detached {
            do { try await st.stopCapture() } catch { trace("stopCapture: \(error)") }
            trace("stopCapture returned")
        }
        // The file is finalized when the recording output reports it (delegate); don't wait forever.
        if !ended {
            let limit = Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if !Task.isCancelled { trace("stop timeout"); resumeFinished() }
            }
            await withCheckedContinuation { finished = $0 }
            limit.cancel()
        }
        stream = nil; output = nil; recording = false
        guard let file else { return "Stopped." }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if let failure { return "Error: recording failed — \(failure)" }
        guard size > 0 else { return "Error: recording produced no file at \(file.path)." }
        Activity.shared.post(title: "Screen recording saved", body: file.lastPathComponent)
        return "Saved \(secs) s recording of \(label) → \(file.path) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))."
    }

    fileprivate func resumeFinished() { finished?.resume(); finished = nil }

    /// macOS says the file is finished, or that the recording failed. When nobody asked for that, it is over all the same.
    fileprivate func over(_ id: ObjectIdentifier, _ problem: String?) {
        guard let output, ObjectIdentifier(output) == id else { return }
        ended = true
        if let problem { failure = problem }
        resumeFinished()
        guard recording, stopping == nil else { return }
        Task {
            _ = await stop()
            if let problem { Activity.shared.post(title: "Screen recording stopped", body: problem) }
        }
    }

    // MARK: Tool

    static let toolDefinition: [String: Any] = [
        "name": "screen_capture",
        "description": "Capture what is on screen as files: a screenshot (full-resolution PNG) or a screen recording (MP4, optionally with system audio and microphone). Use it whenever seeing or keeping a visual record helps the task — your judgement, no need to be asked. Targets: a display, a window, an app's windows, or a region. SquadDive's own windows and apps the user keeps private are left out. Saved to ~/Pictures/\(Brand.appName) unless path is set; look=true also returns the screenshot for you to inspect. Recordings run until stop_recording or for `seconds`.",
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["screenshot", "start_recording", "stop_recording", "status"]],
            "target": ["type": "string", "enum": ["screen", "window", "app", "region"], "description": "default screen (the display you're working on)"],
            "app": ["type": "string", "description": "app name for target app/window"],
            "window": ["type": "string", "description": "part of a window title for target window (default: the front window)"],
            "display": ["type": "integer", "description": "display index for target screen"],
            "region": ["type": "array", "items": ["type": "number"], "description": "[x, y, width, height] in points on the main display"],
            "path": ["type": "string", "description": "file or folder to save to"],
            "seconds": ["type": "number", "description": "recording length; stops automatically"],
            "audio": ["type": "boolean", "description": "record system audio (default false)"],
            "mic": ["type": "boolean", "description": "record the microphone (default false)"],
            "look": ["type": "boolean", "description": "screenshot: also return the image so you can see it"],
            "open": ["type": "boolean", "description": "show the result in the canvas"],
        ], "required": ["action"]],
    ]

    func runTool(_ input: [String: Any], reveal: Bool) async -> Tools.Outcome {
        let action = input["action"] as? String ?? "screenshot"
        let kind = input["target"] as? String ?? "screen"
        let app = input["app"] as? String, window = input["window"] as? String
        let display = (input["display"] as? NSNumber)?.intValue, path = input["path"] as? String
        switch action {
        case "start_recording":
            let r = await start(kind: kind, app: app, window: window, display: display, audio: input["audio"] as? Bool ?? false,
                                mic: input["mic"] as? Bool ?? false, seconds: (input["seconds"] as? NSNumber)?.doubleValue, path: path)
            return Tools.Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Recording · \(recording ? label : "failed")")
        case "stop_recording":
            let r = await stop()
            if !r.hasPrefix("Error"), input["open"] as? Bool == true, let file { _ = CanvasModel.shared.open(file.path, reveal: reveal) }
            return Tools.Outcome(content: r, isError: r.hasPrefix("Error"), summary: "Recording · saved")
        case "status":
            return Tools.Outcome(content: recording ? "Recording \(label) since \(Int(Date().timeIntervalSince(started ?? Date()))) s → \(file?.path ?? "")" : "Not recording.",
                                 summary: "Recording · status")
        default:
            var region: CGRect?
            if let r = input["region"] as? [Double], r.count == 4 { region = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) }
            do {
                let (url, what, shot) = try await Self.screenshot(kind: kind, app: app, window: window, display: display, region: region, path: path)
                if input["open"] as? Bool == true { _ = CanvasModel.shared.open(url.path, reveal: reveal) }
                let text = "Saved screenshot of \(what) (\(shot.width)×\(shot.height)) → \(url.path)"
                if input["look"] as? Bool == true, !shot.previewJPEG.isEmpty {
                    return Tools.Outcome(content: [["type": "text", "text": text],
                                                   ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.previewJPEG]]],
                                         summary: "Screenshot · \(what)")
                }
                return Tools.Outcome(content: text, summary: "Screenshot · \(what)")
            } catch {
                return Tools.Outcome(content: "Error: \(error.localizedDescription)", isError: true, summary: "Screenshot failed")
            }
        }
    }
}

private func trace(_ m: String) { if ProcessInfo.processInfo.environment["SQUADDIVE_CAPTURE_TRACE"] == "1" { print("   [\(m)]"); fflush(stdout) } }

@available(macOS 15.0, *)
extension ScreenRecorder: SCRecordingOutputDelegate {
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        if ProcessInfo.processInfo.environment["SQUADDIVE_CAPTURE_TRACE"] == "1" { print("   [recording started]") }
    }
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        trace("recording finished")
        let id = ObjectIdentifier(recordingOutput)
        Task { @MainActor in ScreenRecorder.shared.over(id, nil) }
    }
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        if ProcessInfo.processInfo.environment["SQUADDIVE_CAPTURE_TRACE"] == "1" { print("   [recording failed: \(error)]") }
        let id = ObjectIdentifier(recordingOutput), problem = error.localizedDescription
        Task { @MainActor in ScreenRecorder.shared.over(id, problem) }
    }
}

struct RecordingPill: View {
    @ObservedObject var r = ScreenRecorder.shared
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "record.circle").foregroundStyle(DS.red).font(.system(size: 12, weight: .medium))
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let secs = Int(ctx.date.timeIntervalSince(r.started ?? ctx.date))
                Text("Recording \(r.label) · \(secs / 60):\(String(format: "%02d", secs % 60))")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1)
            }
            Button { Task { _ = await r.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.pill(.secondary, small: true)).help("Stop recording")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7)
        .glass(Capsule(), tint: DS.red)
    }
}
