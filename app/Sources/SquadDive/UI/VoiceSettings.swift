import SwiftUI

// Settings › Voices: what listens, what speaks, and when SquadDive listens at all.

/// One engine in a list: pick it, or download it first.
struct EngineRow: View {
    var name: String
    var about: String
    var size: String = ""
    var state: EngineState
    var selected: Bool
    var pick: () -> Void
    var get: () -> Void
    /// nil when it can't be stopped.
    var cancel: (() -> Void)?
    /// nil when there is nothing of ours to delete.
    var remove: (() -> Void)?
    @State private var hover = false

    private var usable: Bool { state == .ready }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 14)).foregroundStyle(selected ? DS.accent : DS.ink3).opacity(usable || selected ? 1 : 0.4)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).text(.bodyMedium)
                Text(detail.text).text(.caption, detail.bad ? DS.amber : DS.ink2).fixedSize(horizontal: false, vertical: true)
                if case .fetching(let p?) = state { SegmentMeter(fraction: p, height: 4).padding(.top, 5).transition(.opacity) }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(hover: hover && usable, selected: selected)
        .contentShape(Rectangle())
        .onTapGesture { if usable, !selected { withAnimation(Motion.snap) { pick() } } }
        .onHover { hover = $0 }
        .contextMenu { if let remove, usable { Button("Delete the download", action: remove) } }
        .animation(Motion.soft, value: state)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { if usable { pick() } }
    }

    private var detail: (text: String, bad: Bool) {
        switch state {
        case .failed(let why): return (why, true)
        default: return (about, false)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch state {
        case .ready:
            HStack(spacing: 8) {
                if remove != nil, hover, let remove {
                    Button(action: remove) { Image(systemName: "trash") }.buttonStyle(.icon(24)).help("Delete the download (\(size))")
                }
                Chip(text: "Ready", dot: DS.green)
            }
        case .absent(let partly): Button(partly ? "Continue" : size.isEmpty ? "Download" : "Download \(size)", action: get)
        case .fetching(let p):
            HStack(spacing: 8) {
                if let p { Text("\(Int(p * 100))%").text(.caption).monospacedDigit().contentTransition(.numericText()) } else { ProgressView().controlSize(.small) }
                if let cancel { Button("Cancel", action: cancel) }
            }
        case .stopping: Text("Stopping…").text(.caption)
        case .failed: Button("Try again", action: get)
        case .unavailable(let why): Text(why).text(.caption, DS.ink3)
        }
    }
}

struct VoiceSettings: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var engines = SpeechEngines.shared
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        SettingsSection(title: "Listening") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 4) {
                    ForEach(HearingEngine.allCases) { e in
                        EngineRow(name: e.name, about: about(e), size: size(e), state: engines.hearing[e] ?? .fetching(nil), selected: settings.hearingEngine == e,
                                  pick: { settings.hearingEngine = e; engines.warm() },
                                  get: { engines.get(e, thenUse: true) }, cancel: e == .parakeet ? nil : { engines.cancel(e) },
                                  remove: e == .qwen ? { engines.remove(e) } : nil)
                    }
                }
                if let why = engines.fellBack { note("\(settings.hearingEngine.name) couldn't read the last phrase, so Parakeet did: \(why)") }
                if settings.hearingEngine != .parakeet {
                    Hint("\(settings.hearingEngine.name) reads what you say to an agent: push-to-talk, requests after “Hey \(Crew.shared.chief.name)”, and each finished turn in Live mode. Parakeet still spots the wake phrase and shows the words while you talk.")
                }
                SpeechLanguagePicker()
                Hint("Hold Right ⌥ anywhere, speak, release. Start with an agent's name to address them.")
                Hairline()
                LiveModeSettings()
            }
        }
        SettingsSection(title: "Speaking") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Speak replies to voice commands", isOn: $settings.speakReplies)
                let now = Voice(settings.ttsVoice)
                VStack(spacing: 4) {
                    ForEach(SpeakingEngine.allCases) { e in
                        EngineRow(name: e.name, about: e.about, size: e == .kokoro ? ByteCountFormatter.string(fromByteCount: Speaker.kokoroBytes, countStyle: .file) : e == .phonon ? "170 MB" : "",
                                  state: engines.speaking[e] ?? .fetching(nil), selected: now.engine == e,
                                  pick: { settings.ttsVoice = Voice.first(of: e).id; speaker.preload() },
                                  get: { engines.get(e) }, cancel: e == .kokoro ? { engines.cancel(e) } : nil,
                                  remove: e == .kokoro ? { engines.remove(e) } : nil)
                    }
                }
                HStack(spacing: 10) {
                    Picker("Voice", selection: $settings.ttsVoice) {
                        VoiceOptions(voices: speaker.voices(of: now.engine), current: now)
                    }
                    .pill("Voice")
                    Button(speaker.speaking ? "Stop" : "Preview") {
                        speaker.speaking ? speaker.stop() : speaker.tryOut(speaker.standard, "Hi, I'm \(Crew.shared.chief.name). I found three receipts and sorted them by date.", id: "standard")
                    }
                    .disabled(engines.speaking[now.engine] != .ready)
                }
                if let why = speaker.fellBack { note("The last reply was spoken by a macOS voice: \(why)") }
            }
        }
        .onAppear { engines.refresh() }
        .onChange(of: settings.speechLanguage) { _, _ in engines.refresh() }
    }

    private func about(_ e: HearingEngine) -> String {
        e == .apple && !engines.appleLanguage.isEmpty ? "Listens for one language at a time, now \(engines.appleLanguage). Expects the names of your agents and apps." : e.about
    }

    private func size(_ e: HearingEngine) -> String {
        e == .qwen ? ByteCountFormatter.string(fromByteCount: QwenHearing.downloadBytes, countStyle: .file) : ""
    }

    private func note(_ s: String) -> some View {
        Label(s, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(DS.amber).fixedSize(horizontal: false, vertical: true)
    }
}

/// Picker rows for voices. macOS has one for many languages, so those are grouped.
struct VoiceOptions: View {
    var voices: [Voice]
    var current: Voice?

    var body: some View {
        if let current, !voices.contains(current) { Text(current.label).tag(current.id) }
        if voices.first?.engine == .system {
            ForEach(voices.prefix(1), id: \.id) { Text($0.label).tag($0.id) }
            let named = voices.dropFirst().compactMap { v in Speaker.systemVoice(v.name).map { (v, $0) } }
            let groups = named.reduce(into: [String]()) { if $0.last != $1.1.language, !$0.contains($1.1.language) { $0.append($1.1.language) } }
            ForEach(groups, id: \.self) { l in
                Section(Locale(identifier: "en").localizedString(forIdentifier: l) ?? l) {
                    ForEach(named.filter { $0.1.language == l }, id: \.0.id) { v, s in
                        Text(s.name + (s.quality == .premium && !s.name.contains("(") ? " (Premium)" : s.quality == .enhanced && !s.name.contains("(") ? " (Enhanced)" : "")).tag(v.id)
                    }
                }
            }
        } else {
            ForEach(voices, id: \.id) { Text($0.label).tag($0.id) }
        }
    }
}

/// One voice for everyone, or a voice for each agent, with the squad side by side to compare and change them.
struct SquadVoices: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var crew = Crew.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PillTabs(selection: Binding(get: { settings.oneVoice }, set: { on in withAnimation(Motion.soft) { settings.oneVoice = on } }),
                     options: [(false, "Each agent has its own voice"), (true, "One voice for everyone")])
            if settings.oneVoice {
                HStack(spacing: 10) {
                    AgentVoicePicker(pill: "Voice", shared: true, voice: Binding(get: { settings.ttsVoice }, set: { if let v = $0 { settings.ttsVoice = v } }))
                    TryVoice(id: "standard", name: crew.chief.name) { Speaker.shared.standard }
                }
                Hint("Everyone speaks in this voice. Voices you picked for agents are kept for when you switch back.")
            } else {
                VStack(spacing: 6) { ForEach(crew.agents) { SquadVoiceRow(agent: $0) } }
                Hint("On Automatic, an agent gets a voice nobody else has and keeps it. If two answer at once, they take turns.")
            }
        }
    }
}

struct SquadVoiceRow: View {
    let agent: AgentProfile

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(agent: agent, size: 24)
            Text(agent.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 12)
            AgentVoicePicker(agent: agent, pill: "", voice: Binding(get: { agent.voice }, set: { v in
                Crew.shared.choose(agent.id) { $0.voice = v }
            }))
            TryVoice(id: agent.id, name: agent.name) { Speaker.shared.voice(of: agent) }
        }
    }
}

/// Plays a voice, or stops it.
struct TryVoice: View {
    let id: String, name: String
    let voice: () -> Voice
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        let on = speaker.trying == id
        Button { on ? speaker.stop() : speaker.tryOut(voice(), "Hi, I'm \(name). Here's how I sound.", id: id) } label: {
            Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: 10))
        }
        .buttonStyle(.icon(26, active: on))
        .help(on ? "Stop" : "Hear \(name)")
        .accessibilityLabel(on ? "Stop" : "Hear \(name)")
    }
}

/// An agent's own voice: the one it gets by itself, or one from any engine that is ready.
struct AgentVoicePicker: View {
    /// Nil while it is being created.
    var agent: AgentProfile?
    /// Its label as a capsule outside a form.
    var pill: String?
    /// The one voice everybody shares, so there is no automatic one.
    var shared = false
    @Binding var voice: String?
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var speaker = Speaker.shared
    @ObservedObject private var engines = SpeechEngines.shared

    var body: some View {
        if let pill { picker.pill(pill) } else { picker }
    }

    private var picker: Picker<Text, String, some View> {
        let mine = voice.map { Voice($0) }
        return Picker("Voice", selection: Binding(get: { voice ?? "" }, set: { voice = $0.isEmpty ? nil : $0 })) {
            if !shared { Text(automatic).tag("") }
            ForEach(SpeakingEngine.allCases) { e in
                let all = speaker.voices(of: e)
                if e == .system {
                    // Its languages are the sections.
                    VoiceOptions(voices: all)
                } else if !all.isEmpty {
                    Section(e.name) { ForEach(all, id: \.id) { Text($0.label).tag($0.id) } }
                }
            }
            if let mine, !SpeakingEngine.allCases.contains(where: { speaker.voices(of: $0).contains(mine) }) {
                Text("\(mine.label) (not available now)").tag(mine.id)
            }
        }
    }

    private var automatic: String {
        guard let agent else { return "Automatic (one nobody else has)" }
        return agent.isChief ? "Default (\(speaker.standard.label))" : "Automatic (\(speaker.automatic(for: agent).label))"
    }
}

/// Which language you speak. Automatic is right for most people; a choice settles the alphabet and short replies.
struct SpeechLanguagePicker: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var engines = SpeechEngines.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("Language you speak", selection: $settings.speechLanguage) {
                    Text("Automatic").tag(SpeechLanguage.automatic)
                    Divider()
                    ForEach(SpeechLanguage.all, id: \.self) { Text(SpeechLanguage.name($0)).tag($0) }
                }
                .pill("Language you speak")
                if let better { Button("Use \(better.name)") { withAnimation(Motion.snap) { settings.hearingEngine = better }; engines.warm() } }
            }
            Hint(hint)
        }
    }

    /// A ready engine on this Mac for a language the chosen one can't hear.
    private var better: HearingEngine? {
        guard let l = SpeechLanguage.picked, !settings.hearingEngine.knows(l) else { return nil }
        return [HearingEngine.parakeet, .qwen, .apple].first { $0.knows(l) && engines.hearing[$0] == .ready }
    }

    private var hint: String {
        let e = settings.hearingEngine
        guard let l = SpeechLanguage.picked, l != "en" else {
            return e == .apple ? "Apple's engine doesn't recognize the language by itself. On Automatic it listens for your Mac's language."
                : "Replies in another language than English use the macOS voice for it."
        }
        let name = SpeechLanguage.name(l)
        if !e.knows(l) {
            let others = [HearingEngine.parakeet, .qwen, .apple].filter { $0.knows(l) }.map(\.name)
            return "\(e.name) doesn't know \(name).\(others.isEmpty ? "" : " \(others.joined(separator: " and ")) \(others.count == 1 ? "does" : "do").")"
        }
        let waking = SpeechLanguage.parakeet(l) == nil ? " Live mode shows the words only after you pause." : ""
        return (SpeechLanguage.voice(for: l).map { "Replies in \(name) are spoken by \($0.name)." }
            ?? "macOS has no \(name) voice installed. Add one under System Settings › Accessibility, or replies use the English voice.") + waking
    }
}

/// The wake phrase, follow-ups, and whose voice counts.
struct WakeSettings: View {
    @ObservedObject private var wake = WakeWord.shared
    @ObservedObject private var convo = VoiceConversation.shared
    @ObservedObject private var voiceID = VoiceID.shared
    @ObservedObject private var crew = Crew.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Wake word: say “Hey \(Crew.shared.chief.name)” (or “Hey” + any agent's name), then your request", isOn: Binding(get: { wake.enabled }, set: { wake.setEnabled($0) }))
            if case .unavailable(let why) = wake.state { Hint(why) }
            else if let p = wake.problem { Hint(p) }
            else if wake.enabled {
                Hint("Always listening, on this Mac only. It works with Siri and Dictation off. \(wake.detail)")
                if !wake.lastHeard.isEmpty { Hint("Last heard: “\(wake.lastHeard)”") }
            }
            Toggle("Conversation mode: after a spoken reply, keep listening ~8 s for a follow-up without “Hey \(Crew.shared.chief.name)”. Talk over \(Brand.appName) to interrupt; say “stop” to silence it or “cancel” to stop the task", isOn: Binding(get: { convo.enabled }, set: { convo.setEnabled($0) }))
            ForEach(voiceID.people) { p in
                HStack(spacing: 10) {
                    Text(voiceID.name(of: p)).font(.system(size: 12.5, weight: .medium))
                    Text(crew.agents.filter { p.calls[$0.id] != nil }.map(\.name).formatted(.list(type: .and))).font(.system(size: 12)).foregroundStyle(DS.ink2).lineLimit(1)
                    Spacer()
                    Button("Forget") { voiceID.forget(p.id) }.buttonStyle(.pill(.quiet, small: true)).accessibilityLabel("Forget \(voiceID.name(of: p))'s voice")
                }
            }
            if !voiceID.isEnrolled { Hint("Nobody has taught an agent their voice yet. Open an agent's details to do that.") }
            if !voiceID.status.isEmpty { Hint(voiceID.status) }
            Toggle("Answer only the voices it knows (ignores other people and the TV)", isOn: Binding(get: { voiceID.onlyOwner }, set: { voiceID.setOnlyOwner($0) }))
                .disabled(!voiceID.isEnrolled)
            if let s = voiceID.lastScore { Hint(String(format: "Last match: %.2f (needs %.2f)", s, VoiceID.threshold)) }
        }
    }
}
