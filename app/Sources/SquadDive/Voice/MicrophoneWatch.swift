import AVFoundation

/// Tells a microphone that delivers nothing from a quiet room. A working one always has some noise in it; macOS hands
/// out exact zeros when the microphone is muted, not allowed yet or a dead Bluetooth one, and sometimes no audio at all.
struct MicrophoneWatch {
    enum Reading: Equatable {
        case hearing
        /// Opened a moment ago: too early to tell.
        case waiting
        case nothing, silence
    }

    /// Below the quietest sound a 24-bit microphone can deliver.
    static let zero: Float = 1e-8

    private var since = Date()
    private var lastBuffer: Date?
    private var lastSound: Date?

    /// Watches a microphone that was just opened.
    mutating func restart(at now: Date = Date()) { since = now; lastBuffer = nil; lastSound = nil }

    mutating func heard(rms: Float, at now: Date = Date()) {
        lastBuffer = now
        if rms > Self.zero { lastSound = now }
    }

    /// `patience` for a microphone just opened. One that worked before gets `gap`: some go fully silent between words.
    func reading(patience: TimeInterval, gap: TimeInterval, at now: Date = Date()) -> Reading {
        if now.timeIntervalSince(lastBuffer ?? since) > patience { return .nothing }
        if now.timeIntervalSince(lastSound ?? since) > (lastSound == nil ? patience : max(gap, patience)) { return .silence }
        return lastSound == nil ? .waiting : .hearing
    }

    /// What to tell the user, or nil when there's nothing wrong.
    static func problem(_ r: Reading, device: String, justAllowed: Bool = AVCaptureDeviceAuth.justAllowed) -> String? {
        guard r == .nothing || r == .silence else { return nil }
        if justAllowed { return "No sound from \(device) yet. Quit and reopen \(Brand.appName) so it can use the microphone you just allowed." }
        return r == .nothing
            ? "No sound is coming from \(device). Reconnect it, or pick another microphone in System Settings › Sound › Input."
            : "\(device) is sending only silence. Check that it isn't muted, or pick another microphone in System Settings › Sound › Input."
    }
}
