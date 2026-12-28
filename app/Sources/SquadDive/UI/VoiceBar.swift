import AppKit
import SwiftUI

// The bar at the bottom of the screen while you talk with the squad: your words as they are heard, and the answer in the same place.

/// What the user was pointing at when they said "this", for the small line under their words.
@MainActor
final class PointedAt: ObservableObject {
    static let shared = PointedAt()
    @Published private(set) var target: DropTarget?
    private var at = Date.distantPast

    func found(_ m: ScreenMoment) {
        guard case .one(let t)? = m.pointed else { return }
        show(t)
    }
    func show(_ t: DropTarget) { target = t; at = Date() }
    func forget() { if target != nil { target = nil } }

    /// What "this" is in `words`, when they lean on something that was just found.
    func target(for words: String) -> DropTarget? { ScreenMoment.points(words) && at.timeIntervalSinceNow > -20 ? target : nil }

    /// “This” is Q4 budget.
    nonisolated static func line(_ words: String, _ t: DropTarget) -> String {
        let said = words.firstMatch(of: #/(?i)\b(this|these|here|that|those)\b/#).map { String($0.1).lowercased() } ?? "this"
        var where_ = t.name
        if t.kind == .file, let p = t.path { where_ += ", in " + ((p as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        return "“\(said.prefix(1).uppercased() + said.dropFirst())” is \(where_)"
    }
}

/// What the bar shows.
enum VoiceScene: Equatable {
    /// Nobody is speaking.
    case idle(String, String)
    /// Your words. `pace` is the time between them when they all came at once.
    case you(String, pace: Double)
    case them(agent: String, String)
    case wait(String)
    case problem(String)

    /// Everything the scene follows from.
    struct Sources {
        var live: LiveMode.State = .off
        var caption = "", lastHeard = "", liveProblem: String?, userHasControl = false
        /// How long ago the last whole request was heard, and whether someone is still on it.
        var heardAgo = Double.infinity, onIt = false
        /// Words after an agent's name, without Live. Nil while nobody was called.
        var called: String?
        var talk: VoiceEngine.State = .idle
        var talkProblem: String?, held = true, modelsReady = true
        var transcript = "", transcribedAgo = Double.infinity
        var saying: (agent: String, text: String)?
        var answer: (agent: String, text: String)?
    }

    static func of(_ s: Sources) -> VoiceScene? {
        // Whoever talks now is on the bar: you before them.
        let talking = s.live == .listening ? s.caption : s.called ?? ""
        if talking.isEmpty, s.talk == .idle {
            if let a = s.saying { return .them(agent: a.agent, a.text) }
            if let a = s.answer { return .them(agent: a.agent, a.text) }
        }
        switch s.live {
        case .off: break
        case .loading: return .wait("Getting the realtime speech model ready…")
        case .failed(let m): return .problem(m)
        case .listening:
            if !s.caption.isEmpty { return .you(s.caption, pace: 0) }
            if let p = s.liveProblem { return .problem(p) }
            if s.userHasControl { return .idle("You have control", "Work goes on when you pause") }
            if !s.lastHeard.isEmpty, s.heardAgo < (s.onIt ? 20 : 4) { return .you(s.lastHeard, pace: 0) }
            return .idle("Listening", "Say a name, or point at something")
        }
        switch s.talk {
        case .listening:
            if let p = s.talkProblem { return .problem(p) }
            return .idle("Listening", s.held ? "Let go when you’re done" : "Click Talk again when you’re done")
        case .transcribing: return .wait(s.modelsReady ? "Listening" : "Loading the speech model, only the first time…")
        case .failed(let m): return .problem(m)
        case .idle: break
        }
        if let w = s.called { return w.isEmpty ? .idle("Listening", "Pause when you’re done") : .you(w, pace: 0) }
        if !s.transcript.isEmpty, s.transcribedAgo < landing(s.transcript) { return .you(s.transcript, pace: Self.yours) }
        return nil
    }

    static let yours = 0.19, theirs = 0.11
    /// How long words that came all at once take to land, and a beat to read the last of them.
    static func landing(_ text: String) -> Double { Double(text.split(separator: " ").count) * yours + 1.2 }
    /// How long an answer stays.
    static func reading(_ text: String) -> Double { min(14, 2 + Double(text.split(separator: " ").count) * 0.32) }
    /// Whether an answer is short and plain enough for the bar. Anything else gets a pill of its own.
    static func fits(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 220 && !text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n") && text.firstMatch(of: #/[|`#]|\]\(/#) == nil
    }

    /// "Maya," and "Maya" in the agent's colour.
    static func tints(_ agents: [AgentProfile], dark: Bool) -> [String: Color] {
        var out: [String: Color] = [:]
        for a in agents { for n in [a.name] + a.name.split(separator: " ").prefix(1).map(String.init) { out[n] = dark ? a.lit : a.deep } }
        return out
    }
}

struct VoiceBar: View {
    let scene: VoiceScene
    var close: () -> Void
    @ObservedObject private var live = LiveMode.shared
    @ObservedObject private var voice = VoiceEngine.shared
    @ObservedObject private var pointed = PointedAt.shared
    @Environment(\.colorScheme) private var scheme

    private var agent: AgentProfile? {
        guard case .them(let id, _) = scene else { return nil }
        return Crew.shared.agents.first { $0.id == id } ?? Crew.shared.chief
    }
    private var color: Color { agent.map { scheme == .dark ? $0.lit : $0.deep } ?? DS.red }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        HStack(spacing: 17) {
            if let agent {
                AgentAvatar(agent: agent, phase: .acting, size: 34).id(agent.id).transition(.scale(scale: 0.6).combined(with: .opacity))
            } else if live.isOn {
                LiveBars(meter: live.meter, idle: quiet).transition(.opacity)
            } else {
                VoiceBars(level: voice.state == .listening ? voice.level : nil, idle: quiet && voice.level < 0.06).transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 5) {
                words
                if let s = sub { s.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            HStack(spacing: 2) {
                if voice.state == .listening, !VoiceHold.shared.held {
                    Button { voice.stop(submit: true) } label: { SendDisc(symbol: "arrow.up", enabled: true) }
                        .buttonStyle(.plain).help("Send").accessibilityLabel("Send")
                }
                RoundButton(symbol: "xmark", label: closes, action: close)
            }
        }
        .padding(.leading, 24).padding([.trailing, .vertical], 13)
        .frame(width: 590)
        .glass(shape)
        .overlay(BorderBeam(shape: shape, colors: [color, .white, color]))
        .contentShape(shape)
        .contextMenu { if live.isOn { menu } }
        .animation(Motion.snap, value: agent?.id)
        .animation(Motion.snap, value: sub == nil)
        .accessibilityElement(children: .contain).accessibilityLabel(live.isOn ? "Live" : "Voice")
    }

    private var quiet: Bool { if case .you = scene { return false }; return true }
    private var closes: String { live.isOn || agent == nil ? "Stop listening" : Speaker.shared.speaking ? "Stop speaking" : "Close" }

    @ViewBuilder private var words: some View {
        switch scene {
        case .idle(let t, _): Text(t).font(.system(size: 16, weight: .medium)).tracking(-0.3).foregroundStyle(DS.ink2)
        case .wait(let t): ShimmerText(text: t, font: .system(size: 16, weight: .medium))
        case .problem(let t): Text(t).font(.system(size: 14, weight: .medium)).foregroundStyle(DS.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        case .you(let t, let pace): LandingWords(text: Self.tail(t), pace: pace, tints: tints)
        case .them(_, let t): LandingWords(text: t, pace: VoiceScene.theirs, tints: tints).id(t)
        }
    }

    private var tints: [String: Color] { VoiceScene.tints(Crew.shared.agents, dark: scheme == .dark) }

    /// The end of a long request: what is being said now matters more than how it began.
    static func tail(_ t: String) -> String {
        let w = t.split(separator: " ")
        return w.count > 36 ? "… " + w.suffix(32).joined(separator: " ") : t
    }

    private var sub: AnyView? {
        func line(_ t: String, _ target: DropTarget? = nil) -> AnyView {
            AnyView(HStack(spacing: 7) {
                if let target { TargetIcon(target: target, size: 16) }
                Text(t).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            }.foregroundStyle(DS.ink2))
        }
        switch scene {
        case .idle(_, let s): return s.isEmpty ? nil : line(s)
        case .you(let t, _): return pointed.target(for: t).map { line(PointedAt.line(t, $0), $0) }
        default: return nil
        }
    }

    @ViewBuilder private var menu: some View {
        Picker("Speed", selection: Binding(get: { live.speed }, set: { live.speed = $0 })) {
            ForEach(LiveMode.Speed.allCases) { s in Text("\(s.label): \(s.detail)").tag(s) }
        }
        if let ms = live.lastTiming?.actMs { Text(String(format: "Reacted in %.1f s", Double(ms) / 1000)) }
        Button("Stop Live (⌃⌥L)") { live.stop() }
    }
}

private struct LiveBars: View {
    @ObservedObject var meter: LiveMode.Meter
    var idle: Bool
    var body: some View { VoiceBars(level: meter.level, idle: idle && meter.level < 0.06) }
}

/// Whether Talk is on because its key is held, or because it was clicked.
@MainActor
final class VoiceHold {
    static let shared = VoiceHold()
    private(set) var held = true
    private var on = false
    func look(_ state: VoiceEngine.State) {
        let now = state == .listening
        if now, !on { held = NSEvent.modifierFlags.contains(.option) }
        on = now
    }
}
