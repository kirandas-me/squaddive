import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import os

/// Meeting copilot: notices a call (Zoom, Meet, Teams, Webex, FaceTime), and — when you start it or allow it to
/// start automatically — transcribes both sides on-device: the call's audio ("Them", via ScreenCaptureKit) and your
/// microphone ("You"). Agents can read the live transcript (`meeting` tool) to answer "what did she just say about the
/// budget?". When the call ends it writes notes — summary, decisions, action items — next to the transcript.
@MainActor
final class MeetingCopilot: ObservableObject {
    static let shared = MeetingCopilot()
    nonisolated static let log = Logger(subsystem: "com.agentos.shell", category: "meeting")

    struct Line: Codable, Equatable { var at: Date; var who: String; var text: String }

    @Published private(set) var detected: String?          // app or site with a call in progress
    @Published private(set) var recording = false
    @Published private(set) var started: Date?
    @Published private(set) var source = ""
    @Published private(set) var lines: [Line] = []
    @Published private(set) var status = ""
    @Published private(set) var lastNotes: URL?

    var autoStart: Bool { UserDefaults.standard.bool(forKey: "meeting.autoStart") }
    func setAutoStart(_ on: Bool) { UserDefaults.standard.set(on, forKey: "meeting.autoStart"); objectWillChange.send() }
    var detectEnabled: Bool { UserDefaults.standard.object(forKey: "meeting.detect") as? Bool ?? true }
    func setDetect(_ on: Bool) { UserDefaults.standard.set(on, forKey: "meeting.detect"); objectWillChange.send() }

    private var timer: Timer?
    private var capture: MeetingCapture?
    private var transcribing = false
    private var queue: [(samples: [Float], rate: Double, who: String, at: Date)] = []
    private var goneSince: Date?
    private var announced: String?
    private var file: URL?

    static var folder: URL {
        let u = Brand.dataDir.appendingPathComponent("meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func startWatching() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { _ in
            Task { @MainActor in MeetingCopilot.shared.tick() }
        }
    }

    // MARK: Detection

    private func tick() {
        guard detectEnabled || recording else { return }
        let now = Self.activeCall()
        if now != detected { detected = now }
        if let now {
            goneSince = nil
            if !recording, announced != now {
                announced = now
                if autoStart { Task { await start(source: now) } }
                else {
                    Tools.notify(title: "Call detected in \(now)",
                                 body: "\(Brand.appName) can take notes — say “Hey \(Brand.appName), take notes” or use the menu bar.", speak: false)
                }
            }
        } else {
            announced = nil
            // Auto-stop a few seconds after the call window closes.
            if recording, source != "Manual" {
                if goneSince == nil { goneSince = Date() }
                else if Date().timeIntervalSince(goneSince!) > 15 { Task { await stop() } }
            }
        }
    }

    /// The meeting app or site with a call window open, if any.
    static func activeCall() -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (w[kCGWindowName as String] as? String) ?? ""
            if let hit = classify(owner: owner, title: title) { return hit }
        }
        return nil
    }

    nonisolated static func classify(owner: String, title: String) -> String? {
        let t = title.lowercased(), o = owner.lowercased()
        if o.contains("zoom"), t.contains("zoom meeting") || t.contains("zoom webinar") || t == "meeting" { return "Zoom" }
        if o.contains("teams"), t.contains("meeting") || t.contains("call") { return "Microsoft Teams" }
        if o.contains("webex"), t.contains("meeting") { return "Webex" }
        if o == "facetime", !t.isEmpty, t != "facetime" { return "FaceTime" }
        if t.hasPrefix("meet - ") || t.contains("meet.google.com/") { return "Google Meet" }
        if t.contains("| microsoft teams"), t.contains("meeting") || t.contains("call") { return "Microsoft Teams" }
        if t.contains("whereby") || t.contains("jitsi meet") { return "Video call" }
        return nil
    }

    // MARK: Recording

    @discardableResult
    func start(source: String = "Manual") async -> String {
        guard !recording else { return "Already taking notes (\(self.source))." }
        let cap = MeetingCapture()
        cap.onAudio = { samples, rate, who in
            Task { @MainActor in MeetingCopilot.shared.enqueue(samples, rate: rate, who: who) }
        }
        do { try await cap.start(mic: VoiceEngine.hasUsableInput()) } catch {
            status = "Couldn't capture call audio: \(error.localizedDescription)"
            Self.log.error("meeting: \(error.localizedDescription, privacy: .public)")
            return status + " — allow Screen & System Audio Recording for \(Brand.appName) in System Settings › Privacy & Security."
        }
        capture = cap
        recording = true; started = Date(); self.source = source; lines = []; goneSince = nil
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmm"
        file = Self.folder.appendingPathComponent("\(f.string(from: Date())) \(source).md")
        status = "Taking notes"
        VoiceEngine.shared.preload()
        Self.log.info("meeting: recording \(source, privacy: .public)")
        return "Taking notes on the \(source) call. Both sides are transcribed on this Mac."
    }

    @discardableResult
    func stop(writeNotes: Bool = true) async -> String {
        guard recording else { return "Not taking notes." }
        await capture?.stop(); capture = nil
        // The final segment arrives through a main-actor hop after stop(); accept it before closing the queue.
        try? await Task.sleep(nanoseconds: 300_000_000)
        recording = false
        // Let queued audio finish transcribing.
        for _ in 0..<60 where transcribing || !queue.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
        saveTranscript()
        status = lines.isEmpty ? "Stopped — nothing was said" : "Stopped"
        guard writeNotes, !lines.isEmpty, let file else { return status }
        Task { await self.writeNotes(to: file) }
        return "Stopped. Writing notes to \(file.lastPathComponent)…"
    }

    private func enqueue(_ samples: [Float], rate: Double, who: String) {
        guard recording else { return }
        queue.append((samples, rate, who, Date().addingTimeInterval(-Double(samples.count) / rate)))
        if queue.count > 40 { queue.removeFirst(queue.count - 40) }
        pump()
    }

    private func pump() {
        guard !transcribing, !queue.isEmpty else { return }
        transcribing = true
        let u = queue.removeFirst()
        Task { @MainActor in
            defer { transcribing = false; pump() }
            guard let text = try? await VoiceEngine.shared.transcribe(u.samples, rate: u.rate), text.count > 1 else { return }
            // With speakers on, your mic also hears the other side: drop "You" lines that are just their audio.
            if u.who == "You", let recent = lines.last(where: { $0.who == "Them" && u.at.timeIntervalSince($0.at) < 30 }),
               VoiceConversation.isEcho(text, of: recent.text) { return }
            lines.append(Line(at: u.at, who: u.who, text: text))
            if lines.count % 8 == 0 { saveTranscript() }
        }
    }

    // MARK: Transcript & notes

    func transcript(lastMinutes: Double? = nil, query: String? = nil) -> String {
        var ls = lines
        if let m = lastMinutes { ls = ls.filter { $0.at > Date().addingTimeInterval(-m * 60) } }
        if let q = query?.lowercased(), !q.isEmpty {
            let words = q.split(separator: " ").map(String.init).filter { $0.count > 2 }
            let idx = ls.indices.filter { i in words.contains { ls[i].text.lowercased().contains($0) } }
            let keep = Set(idx.flatMap { max(0, $0 - 2)...min(ls.count - 1, $0 + 2) })
            ls = ls.indices.filter(keep.contains).map { ls[$0] }
        }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return ls.map { "[\(f.string(from: $0.at))] \($0.who): \($0.text)" }.joined(separator: "\n")
    }

    private func saveTranscript() {
        guard let file, !lines.isEmpty else { return }
        let head = "# \(source) call — \(DateFormatter.localizedString(from: started ?? Date(), dateStyle: .medium, timeStyle: .short))\n\n## Transcript\n\n"
        try? (head + transcript()).write(to: file, atomically: true, encoding: .utf8)
    }

    private func writeNotes(to file: URL) async {
        status = "Writing notes…"
        let crew = Crew.shared
        guard let chief = crew.agents.first(where: \.isChief) else { return }
        let session = crew.subtaskSession(for: chief)
        let brief = """
        Meeting notes — no chat with the user. Below is the transcript of a \(source) call ("You" is the user, "Them" is \
        everyone else; on-device transcription, so fix obvious mis-hearings). Write concise Markdown with these sections: \
        ## Summary (3–6 bullets), ## Decisions, ## Action items (checkboxes "- [ ] owner — task — due if said"), \
        ## Open questions. Reply with ONLY the Markdown.

        \(String(transcript().suffix(60_000)))
        """
        let notes = await session.runAndWait(brief, origin: "Meeting notes")
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let title = existing.components(separatedBy: "\n").first ?? "# Meeting"
        let body = existing.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        try? "\(title)\n\n\(notes.trimmingCharacters(in: .whitespacesAndNewlines))\n\(body)".write(to: file, atomically: true, encoding: .utf8)
        lastNotes = file
        status = "Notes saved"
        Tools.notify(title: "Meeting notes ready", body: file.lastPathComponent, speak: false)
        CanvasModel.shared.open(file.path, reveal: BackgroundMode.mayInterrupt(nil))
        // One click to turn the action items into tasks.
        if notes.contains("- [ ]") {
            crew.session(for: chief).addOffer(Offer(title: "Action items from the \(source) call", actions: [
                Offer.Action(label: "Add them to my tasks", kind: "prompt",
                             value: "Read the action items in \(file.path) and add the ones assigned to me to my task list in my connected account, with due dates where given. Then list what you added."),
            ]))
        }
    }

    // MARK: Tool

    static let toolDefinition: [String: Any] = [
        "name": "meeting",
        "description": "Live, on-device transcript of the current call or any audio playing on the Mac plus the microphone (\"Them\" / \"You\"). action: status | start | stop (writes notes) | transcript (optional minutes: last N minutes; optional query: lines about a topic, with context) | notes (saved notes files). Use the transcript for anything about what was said.",
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["status", "start", "stop", "transcript", "notes"]],
            "minutes": ["type": "number"], "query": ["type": "string"],
        ], "required": ["action"]],
    ]

    func runTool(_ input: [String: Any]) async -> Tools.Outcome {
        switch input["action"] as? String ?? "status" {
        case "start":
            let r = await start(source: detected ?? "Manual")
            return Tools.Outcome(content: r, isError: !recording, summary: "Meeting · \(recording ? "taking notes" : "couldn't start")")
        case "stop":
            return Tools.Outcome(content: await stop(), isError: false, summary: "Meeting · stopped")
        case "transcript":
            let t = transcript(lastMinutes: (input["minutes"] as? NSNumber)?.doubleValue, query: input["query"] as? String)
            return Tools.Outcome(content: t.isEmpty ? (recording ? "Nothing transcribed yet." : "No call is being transcribed. Start with action start.") : String(t.suffix(40_000)),
                                 isError: false, summary: "Meeting · transcript (\(lines.count) lines)")
        case "notes":
            let files = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(10)
            return Tools.Outcome(content: files.isEmpty ? "No meeting notes yet." : files.map(\.path).joined(separator: "\n"), isError: false, summary: "Meeting · notes")
        default:
            let s = recording ? "Taking notes on \(source) since \(started.map { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) } ?? "?") — \(lines.count) lines."
                : detected.map { "A \($0) call is open; not taking notes." } ?? "No call detected."
            return Tools.Outcome(content: s, isError: false, summary: "Meeting · status")
        }
    }
}

// MARK: - Capture (ScreenCaptureKit system audio + microphone)

final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onAudio: ((_ samples: [Float], _ rate: Double, _ who: String) -> Void)?
    private var stream: SCStream?
    private let them = AudioSegmenter(), you = AudioSegmenter()
    private let q = DispatchQueue(label: "friday.meeting.audio")

    func start(mic: Bool) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw NSError(domain: "Friday", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display"]) }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 16_000
        cfg.channelCount = 1
        cfg.width = 2; cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        if #available(macOS 15.0, *) { cfg.captureMicrophone = mic }
        them.onSegment = { [weak self] s, r in self?.onAudio?(s, r, "Them") }
        you.onSegment = { [weak self] s, r in self?.onAudio?(s, r, "You") }
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: q)
        if #available(macOS 15.0, *), cfg.captureMicrophone { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q) }
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        try? await stream?.stopCapture(); stream = nil
        them.flush(); you.flush()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let (samples, rate) = Self.floats(sb) else { return }
        if type == .audio { them.feed(samples, rate: rate) }
        else if #available(macOS 15.0, *), type == .microphone { you.feed(samples, rate: rate) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        MeetingCopilot.log.error("meeting: capture stopped — \(error.localizedDescription, privacy: .public)")
    }

    /// Mono float samples from an audio sample buffer (first channel).
    static func floats(_ sb: CMSampleBuffer) -> ([Float], Double)? {
        guard let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return nil }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
                                                                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let abl = raw.assumingMemoryBound(to: AudioBufferList.self)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: nil, bufferListOut: abl, bufferListSize: size,
                                                                      blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                      flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                                      blockBufferOut: &block) == noErr else { return nil }
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard let first = list.first, let data = first.mData else { return nil }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let ch = Int(max(1, asbd.mChannelsPerFrame))
        var out: [Float]
        if isFloat {
            let n = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let p = data.assumingMemoryBound(to: Float.self)
            out = interleaved && ch > 1 ? stride(from: 0, to: n, by: ch).map { p[$0] } : Array(UnsafeBufferPointer(start: p, count: n))
        } else if asbd.mBitsPerChannel == 16 {
            let n = Int(first.mDataByteSize) / 2
            let p = data.assumingMemoryBound(to: Int16.self)
            out = stride(from: 0, to: n, by: interleaved ? ch : 1).map { Float(p[$0]) / 32768 }
        } else { return nil }
        return (out, asbd.mSampleRate)
    }
}

/// Cuts a continuous audio stream into speech segments (energy VAD): ends a segment on ~0.7 s of quiet after
/// some speech, or at 15 s, so transcripts arrive steadily during long monologues.
final class AudioSegmenter: @unchecked Sendable {
    var onSegment: (([Float], Double) -> Void)?
    private let lock = NSLock()
    private var current: [Float] = []
    private var speaking = false
    private var quiet = 0.0
    private var noise: Float = 0.003
    private var rate = 16_000.0

    func feed(_ samples: [Float], rate: Double) {
        guard !samples.isEmpty else { return }
        var emit: [Float]?
        lock.lock()
        self.rate = rate
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        let dur = Double(samples.count) / rate
        let loud = rms > max(noise * 3, 0.004)
        if !loud { noise = noise * 0.95 + rms * 0.05 }
        if loud { speaking = true; quiet = 0 }
        if speaking {
            current.append(contentsOf: samples)
            if !loud { quiet += dur }
            let length = Double(current.count) / rate
            if (quiet > 0.7 && length > 1.2) || length > 15 {
                emit = current; current = []; speaking = false; quiet = 0
            } else if quiet > 0.7 { current = []; speaking = false; quiet = 0 }
        }
        lock.unlock()
        if let emit { onSegment?(emit, rate) }
    }

    func flush() {
        lock.lock(); let rest = current; current = []; speaking = false; lock.unlock()
        if Double(rest.count) / rate > 1.0 { onSegment?(rest, rate) }
    }
}

// MARK: - HUD pill

struct MeetingPill: View {
    @ObservedObject var m = MeetingCopilot.shared
    var body: some View {
        HStack(spacing: 9) {
            Circle().fill(DS.red).frame(width: 8, height: 8)
                .shadow(color: DS.red.opacity(0.8), radius: 4)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let secs = Int(ctx.date.timeIntervalSince(m.started ?? ctx.date))
                Text("Taking notes · \(m.source) · \(secs / 60):\(String(format: "%02d", secs % 60))")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink)
            }
            if let last = m.lines.last {
                Text("\(last.who): \(last.text)").font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1).frame(maxWidth: 260, alignment: .leading)
            }
            Button { Task { await m.stop() } } label: { Image(systemName: "stop.fill").font(.system(size: 10)) }
                .buttonStyle(.plain).foregroundStyle(DS.ink).help("Stop and write notes")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glass(Capsule(), tint: DS.red)
    }
}
