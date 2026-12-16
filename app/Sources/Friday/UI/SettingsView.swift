import AppKit
import AVFoundation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", crew = "Crew", extensions = "Extensions", automations = "Automations", permissions = "Access"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .crew: return "person.3.fill"
        case .extensions: return "puzzlepiece.extension.fill"
        case .automations: return "repeat"
        case .permissions: return "lock.shield.fill"
        }
    }
}

final class SettingsModel: ObservableObject { @Published var tab: SettingsTab = .general }

// MARK: Building blocks

struct SettingsSection<C: View>: View {
    var title: String
    @ViewBuilder var content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).padding(.leading, 2)
            content()
                .buttonStyle(.pill(.secondary, small: true))
                .board(padding: 16)
        }
    }
}

struct Hint: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true) }
}

// MARK: General

struct GeneralTab: View {
    @AppStorage("learningLoop") private var learningLoop = true
    @ObservedObject var settings = Settings.shared
    @ObservedObject var voice = VoiceEngine.shared
    @ObservedObject var wake = WakeWord.shared
    @ObservedObject var privacy = ScreenPrivacy.shared
    @ObservedObject var convo = VoiceConversation.shared
    @ObservedObject var voiceID = VoiceID.shared
    @AppStorage("meeting.detect") private var meetingDetect = true
    @AppStorage("meeting.autoStart") private var meetingAuto = false
    @AppStorage("screenAwareness") private var screenAware = true
    @AppStorage("localModel.fast") private var localFast = true
    @ObservedObject var beat = Heartbeat.shared
    @ObservedObject var pro = Proactive.shared
    @ObservedObject var away = AwayMode.shared
    @AppStorage("autoExtract") private var autoExtract = true
    @ObservedObject var speaker = Speaker.shared
    @State private var keyDraft = ""
    @State private var keySaved = Settings.shared.hasAPIKey
    @State private var openAIDraft = ""
    @State private var openAISaved = Settings.shared.hasOpenAIKey

    var body: some View {
        SettingsSection(title: "Appearance") {
            HStack {
                Text("Theme").font(.system(size: 12.5))
                Spacer()
                PillTabs(selection: $settings.appearance, options: [("system", "System"), ("light", "Light"), ("dark", "Dark")])
            }
        }
        SettingsSection(title: "Brain") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SecureField(keySaved ? "Anthropic key stored in Keychain ✓  (paste to replace)" : "Paste Anthropic API key", text: $keyDraft)
                        .textFieldStyle(.tile)
                    Button("Save") { keySaved = settings.saveAPIKey(keyDraft); keyDraft = "" }.disabled(keyDraft.isEmpty)
                }
                Text(settings.keySource.isEmpty ? "Tip: put ANTHROPIC_API_KEY=… in a .env file in your project folder or ~/.friday/.env to skip Keychain prompts."
                     : "Using the Anthropic key from \(settings.keySource == "Keychain" ? "the Keychain" : (settings.keySource as NSString).abbreviatingWithTildeInPath).")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2)
                HStack {
                    SecureField(openAISaved ? "OpenAI key stored in Keychain ✓  (paste to replace)" : "Paste OpenAI API key (optional)", text: $openAIDraft)
                        .textFieldStyle(.tile)
                    Button("Save") { openAISaved = settings.saveOpenAIKey(openAIDraft); openAIDraft = "" }.disabled(openAIDraft.isEmpty)
                }
                Text(settings.openAIKeySource.isEmpty ? "Or put OPENAI_API_KEY=… in the same .env file. With both keys, every agent and chat can pick either provider's models."
                     : "Using the OpenAI key from \(settings.openAIKeySource == "Keychain" ? "the Keychain" : (settings.openAIKeySource as NSString).abbreviatingWithTildeInPath).")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2)
                Picker("Default model", selection: $settings.model) { ModelOptions() }
                HStack {
                    Text("Effort")
                    PillTabs(selection: $settings.effort, options: [("low", "Low — fastest"), ("medium", "Medium"), ("high", "High — most careful")])
                }
                Hint("Each agent can override the model in the Crew tab, and each chat in its model menu. Goal mode uses at least Medium effort. A model whose provider has no key runs on the same tier from the other provider.")
            }
        }
        SettingsSection(title: "Google account") { GoogleAccountSettings() }
        SettingsSection(title: "Personality") { PersonalitySettings() }
        SettingsSection(title: "Autonomy") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $settings.trust) { ForEach(TrustMode.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.radioGroup).labelsHidden()
                Hint(settings.trust == .askFirst
                     ? "Sending, deleting, purchase-like clicks, state-changing shell commands and edits outside your home folder wait for ⌥↩. Everything else runs instantly."
                     : "Everything runs instantly. Still blocked: sudo, reading the Keychain, and disabling system security. Passwords go through the Vault.")
                Picker("Shell sandbox", selection: $settings.sandbox) { ForEach(Sandbox.Level.allCases) { Text($0.label).tag($0) } }
                    .frame(maxWidth: 520)
                Hint("Enforced by macOS (Seatbelt) on every command an agent runs and everything it starts. Guarded blocks reading Keychains, cookies and saved browser logins, and writing login items, ~/.ssh or agents' SOUL.md. Each agent can override this.")
                Toggle("Allow screenshots + mouse control as a fallback", isOn: $settings.allowScreenshots)
                Toggle("Web search and web fetch (hosted by the model's provider)", isOn: $settings.webSearch)
                Toggle("Resume interrupted work after a restart", isOn: $settings.resumeInterrupted)
                Toggle("When a model is overloaded or rate-limited, continue on the next one down (Opus → Sonnet → Haiku, Astra → Sol → Terra → Luna)", isOn: $settings.autoFallback)
                Toggle("Learn from corrections (turns \"no, always…\" into lasting rules and skill notes)", isOn: $learningLoop)
                Picker("Keep long chats' prompt cache warm while you're away", selection: $settings.keepWarmMinutes) {
                    Text("Off").tag(0); Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60)
                }
                .frame(maxWidth: 460)
            }
        }
        SettingsSection(title: "Proactive") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Heartbeat: agents check in on their own — prep meetings, watch travel, keep the dashboard fresh, nudge you", isOn: $beat.enabled)
                HStack(spacing: 12) {
                    Picker("Every", selection: $beat.minutes) {
                        Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120); Text("4 hours").tag(240)
                    }
                    .frame(width: 180)
                    Picker("Model", selection: $beat.model) {
                        Text("Cheap (Haiku / Luna)").tag("cheap"); Text("Balanced (Sonnet / Sol)").tag("balanced"); Text("Chief's model").tag("")
                        if !["cheap", "balanced", ""].contains(beat.model) { Text(SidebarFooter.modelName(beat.model)).tag(beat.model) }
                    }
                    .frame(width: 220)
                }
                .disabled(!beat.enabled)
                Hint("Quiet from \(beat.quiet.first ?? 23):00 to \(beat.quiet.last ?? 7):00. During quiet hours, once a day, each agent reflects on its work and improves its own SOUL.md and skills (backed up, see the agent's history folder).\(beat.lastResult.isEmpty ? "" : " Last check: \(beat.lastResult.prefix(120))")")
                Toggle("Learn from every conversation (a cheap model adds people, places, plans and preferences to the knowledge graph)", isOn: $autoExtract)
                Divider().opacity(0.3)
                HStack(spacing: 12) {
                    Toggle("Morning & evening briefings", isOn: $pro.briefingsOn)
                    TextField("08:00", text: $pro.morningAt).frame(width: 60)
                    TextField("18:30", text: $pro.eveningAt).frame(width: 60)
                    Toggle("Read the summary aloud", isOn: $pro.speakBriefings)
                }
                HStack(spacing: 12) {
                    Stepper("Interrupt me at most \(pro.budgetPerHour)× an hour", value: $pro.budgetPerHour, in: 0...12)
                    Stepper("Meeting prep \(pro.calendarLead) min before", value: $pro.calendarLead, in: 2...60)
                }
                Toggle("Triage new email and tell me only about what needs me now", isOn: $pro.mailTriage)
                Toggle("Away mode: when I'm away from the Mac, send approvals, finished work and alerts to my phone (reply YES/NO to approve)", isOn: $away.enabled)
                HStack(spacing: 12) {
                    Stepper("Away after \(away.idleMinutes) min idle (or when locked)", value: $away.idleMinutes, in: 1...60)
                    Picker("Phone channel", selection: $away.preferred) {
                        Text("Automatic").tag("auto"); Text("Telegram").tag("telegram"); Text("WhatsApp").tag("whatsapp"); Text("SMS").tag("twilio-sms")
                    }.frame(width: 220)
                }
                Hint(away.statusLine)
                Hint("Everything else waits for the next briefing. \(Brand.appName) learns from what you open and what you mark “Not useful”, and stops interrupting for kinds you ignore. \(pro.digest.count) held back now; \(pro.watches.count) watch(es) active.")
            }
        }
        SettingsSection(title: "Personal index") {
            PersonalIndexSettings()
        }
        SettingsSection(title: "Voice") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: voice.modelsReady ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(voice.modelsReady ? DS.green : DS.amber)
                    Text(voice.modelsReady ? "On-device speech model ready (Parakeet v3)" : "Preparing on-device speech model (first launch downloads it)…")
                }
                .font(.system(size: 12.5))
                Toggle("Show the crew dock — ⌃⌥D", isOn: Binding(get: { privacy.dockVisible }, set: { privacy.setDockVisible($0) }))
                Toggle("Hide \(Brand.appName) from screen sharing — every window, dock and pop-up is invisible to screen shares, recordings and screenshots, but still visible to you — ⌃⌥H", isOn: Binding(get: { privacy.hideFromCapture }, set: { privacy.setHideFromCapture($0) }))
                Toggle("Background mode: agents keep working but nothing pops up (no HUD, no canvas or window jumping forward) — ⌃⌥B", isOn: Binding(get: { BackgroundMode.shared.isOn }, set: { BackgroundMode.shared.set($0) }))
                LiveModeSettings()
                Toggle("Wake word: say “Hey Friday” (or “Hey” + any agent's name), then your request", isOn: Binding(get: { wake.enabled }, set: { wake.setEnabled($0) }))
                if case .unavailable(let why) = wake.state { Hint(why) }
                else if wake.enabled {
                    Hint("Always listening, fully on-device (Parakeet on the Neural Engine) — works even with Siri/Dictation off. Say “Hey Friday, …” or “Hey Friday” then your request. \(wake.detail)")
                    if !wake.lastHeard.isEmpty { Hint("Last heard: “\(wake.lastHeard)”") }
                }
                Toggle("Conversation mode: after a spoken reply, keep listening ~8 s for a follow-up — no “Hey Friday” needed. Talk over \(Brand.appName) to interrupt; say “stop” to silence it or “cancel” to stop the task", isOn: Binding(get: { convo.enabled }, set: { convo.setEnabled($0) }))
                HStack(spacing: 10) {
                    Text("Voice ID: \(voiceID.status)").font(.system(size: 12.5))
                    Spacer()
                    if voiceID.enrolling > 0 { ProgressView().controlSize(.small) }
                    Button(voiceID.isEnrolled ? "Re-train my voice" : "Train my voice") { voiceID.startEnrolment() }.controlSize(.small)
                    if voiceID.isEnrolled { Button("Forget") { voiceID.reset() }.controlSize(.small) }
                }
                Toggle("Only respond to my voice (ignore other people and the TV)", isOn: Binding(get: { voiceID.onlyOwner }, set: { voiceID.setOnlyOwner($0) }))
                    .disabled(!voiceID.isEnrolled)
                if let s = voiceID.lastScore { Hint(String(format: "Last match: %.2f (needs %.2f)", s, VoiceID.threshold)) }
                Toggle("Notice video calls (Zoom, Meet, Teams, Webex, FaceTime) and offer to take notes", isOn: $meetingDetect)
                Toggle("Take meeting notes automatically when a call starts — both sides transcribed on this Mac; notes with decisions and action items when it ends", isOn: $meetingAuto)
                Toggle("Screen awareness: agents see your selected text and the document in front (secure fields are never read)", isOn: $screenAware)
                Toggle("Fast on-device replies: Apple's on-device model answers simple messages instantly and hands everything else to Claude", isOn: $localFast)
                Hint(LocalModel.status)
                Toggle("Speak replies to voice commands", isOn: $settings.speakReplies)
                Toggle("Neural voice (Phonon, on-device)", isOn: $settings.neuralVoice)
                    .onChange(of: settings.neuralVoice) { _, on in if on { speaker.preload() } }
                if settings.neuralVoice {
                    HStack {
                        Picker("Voice", selection: $settings.ttsVoice) {
                            ForEach(speaker.voices.isEmpty ? [settings.ttsVoice] : speaker.voices, id: \.self) { v in
                                Text(v.replacingOccurrences(of: "en_us_", with: "US · ").replacingOccurrences(of: "en_gb_", with: "UK · ")).tag(v)
                            }
                        }
                        .frame(width: 240)
                        Button("Preview") { speaker.say("Hi, I'm \(Brand.appName). Sorted 14 receipts and flagged a duplicate charge of $212.40.") }
                            .disabled(!speaker.neuralReady)
                    }
                    Text(speaker.neuralStatus).font(.system(size: 11)).foregroundStyle(DS.ink2)
                }
                Hint("Hold Right ⌥ anywhere, speak, release. Start with an agent's name (“Maya, …”) to address them. Audio never leaves your Mac.")
            }
        }
        SettingsSection(title: "Shortcuts") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(ShortcutCatalog.groups.prefix(2)) { ShortcutGroupView(group: $0, compact: true) }
                LinkButton(title: "All features and shortcuts") { ChatWindowController.shared.go(.features) }
            }
        }
    }

    private func shortcut(_ name: String, _ keys: String) -> some View {
        HStack { Text(name).font(.system(size: 12.5)); Spacer(); Keycap(text: keys) }
    }
}

// MARK: Crew

struct CrewTab: View {
    @ObservedObject var crew = Crew.shared
    @State private var name = ""
    @State private var role = ""
    @State private var color = Color(hex: "#FF6B9A")!
    @State private var icon = "sparkles"
    @State private var hireModel = ""
    private let icons = ["sparkles", "globe", "doc.text.magnifyingglass", "terminal.fill", "envelope.fill", "calendar", "chart.bar.fill",
                         "paintbrush.fill", "music.note", "cart.fill", "dollarsign.circle.fill", "brain.head.profile", "hammer.fill", "camera.fill"]

    var body: some View {
        SettingsSection(title: "Your crew") {
            VStack(spacing: 10) {
                ForEach(crew.agents) { a in AgentRow(agent: a) }
            }
        }
        MemorySection()
        SettingsSection(title: "Hire an agent") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Name (e.g. Nova)", text: $name).textFieldStyle(.tile).frame(width: 180)
                    ColorPicker("", selection: $color).labelsHidden()
                    Picker("", selection: $icon) { ForEach(icons, id: \.self) { Label($0, systemImage: $0).labelStyle(.iconOnly).tag($0) } }
                        .labelsHidden().frame(width: 70)
                }
                TextField("Role — what they're great at (e.g. inbox triage and email replies)", text: $role).textFieldStyle(.tile)
                Picker("Model", selection: $hireModel) {
                    Text("Default model (\(SidebarFooter.modelName(Settings.shared.model)))").tag("")
                    ModelOptions()
                }
                .frame(maxWidth: 420)
                HStack {
                    Button("Hire") {
                        let ns = NSColor(color).usingColorSpace(.sRGB)
                        let hex = ns.map { String(format: "#%02X%02X%02X", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? "#FF6B9A"
                        let a = crew.create(name: name.trimmingCharacters(in: .whitespaces), role: role, color: hex, icon: icon,
                                            model: hireModel.isEmpty ? nil : hireModel)
                        name = ""; role = ""; hireModel = ""
                        Crew.shared.openFolder(a.id)
                    }
                    .buttonStyle(.pill(.primary, small: true))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || role.isEmpty)
                    Hint("Opens their folder: edit SOUL.md to shape personality and rules. Changes apply on their next task.")
                }
            }
        }
    }
}

struct AgentRow: View {
    let agent: AgentProfile
    @State private var model: String
    @State private var showOptions = false
    init(agent: AgentProfile) {
        self.agent = agent
        _model = State(initialValue: agent.model ?? "")
    }

    var body: some View {
        HStack(spacing: 12) {
            AvatarMenu(agent: agent, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(agent.name).font(.system(size: 13.5, weight: .medium))
                    if agent.isChief { Chip(text: "Chief") }
                    if agent.id.hasPrefix("plugin-") { Tag(text: "PLUGIN", color: DS.ink2) }
                }
                Text(agent.role).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(2)
            }
            Spacer()
            Picker("", selection: $model) {
                Text("Default model").tag("")
                ModelOptions(short: true)
                if !model.isEmpty, !Settings.models.contains(where: { $0.id == model }) { Text(SidebarFooter.modelName(model)).tag(model) }
            }
            .labelsHidden().frame(width: 170)
            .onChange(of: model) { _, v in var a = agent; a.model = v.isEmpty ? nil : v; Crew.shared.save(a); Crew.shared.load() }
            .disabled(agent.id.hasPrefix("plugin-"))
            Button { Crew.shared.setPrivateMemory(agent.id, !agent.privateMemory) } label: {
                Image(systemName: agent.privateMemory ? "lock.fill" : "lock.open")
            }
            .buttonStyle(.icon(28, active: agent.privateMemory))
            .help(agent.privateMemory ? "Private memory: other agents can't see this agent's logs or knowledge" : "Shared memory: the crew can recall this agent's work")
            .disabled(agent.id.hasPrefix("plugin-"))
            Button { showOptions = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.icon(28))
                .help("Voice, tone, autonomy and sandbox for \(agent.name)")
                .popover(isPresented: $showOptions, arrowEdge: .bottom) { AgentOptions(agent: agent) }
                .disabled(agent.id.hasPrefix("plugin-"))
            Button { Crew.shared.openFolder(agent.id) } label: { Image(systemName: "folder") }.buttonStyle(.icon(28)).help("Open SOUL.md / MEMORY.md / memory/")
                .disabled(agent.id.hasPrefix("plugin-"))
        }
    }
}

// MARK: Extensions

struct ExtensionsTab: View {
    @ObservedObject var ext = Extensions.shared
    @ObservedObject var hub = MCPHub.shared
    @State private var serverName = ""
    @State private var serverCommand = ""
    @State private var serverEnv = ""
    @State private var pluginSource = ""
    @State private var message = ""
    @State private var installing = false

    var body: some View {
        SettingsSection(title: "MCP servers") {
            VStack(alignment: .leading, spacing: 10) {
                if ext.servers.isEmpty { Hint("No servers yet. Add one below or import the ones you use in Claude.") }
                ForEach(ext.servers) { s in
                    let c = hub.clients[s.name]
                    HStack(spacing: 10) {
                        Circle().fill(s.disabled ? DS.ink3 : c?.status == "ready" ? DS.green : c?.status == "error" ? DS.red : DS.amber)
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name).font(.system(size: 13, weight: .medium))
                            Text(s.isRemote ? (s.url ?? "") : ([s.command ?? ""] + s.args).joined(separator: " "))
                                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink2).lineLimit(1).truncationMode(.middle)
                            if let err = c?.lastError, c?.status == "error" { Text(err).font(.system(size: 10.5)).foregroundStyle(DS.red).lineLimit(2) }
                        }
                        Spacer()
                        if let c, c.status == "ready" { Text("\(c.tools.count) tools").font(.system(size: 11)).foregroundStyle(DS.ink2) }
                        if s.source == "friday" {
                            Toggle("", isOn: Binding(get: { !s.disabled }, set: { ext.setServer(s.name, disabled: !$0) })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            Button { ext.removeServer(s.name) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove this server")
                        } else {
                            Tag(text: s.source, color: DS.ink2)
                        }
                    }
                }
                Divider().opacity(0.4)
                HStack {
                    TextField("name", text: $serverName).textFieldStyle(.tile).frame(width: 110)
                    TextField("command + args (npx -y @scope/server …)  or  https://… URL", text: $serverCommand).textFieldStyle(.tile)
                }
                HStack {
                    TextField("env / headers: KEY=value, KEY2=value (optional)", text: $serverEnv).textFieldStyle(.tile)
                    Button("Add") { addServer() }.disabled(serverName.isEmpty || serverCommand.isEmpty)
                }
                HStack {
                    Button("Import from Claude Desktop / Claude Code") {
                        let n = ext.importFromClaude()
                        message = n == 0 ? "Nothing new to import." : "Imported \(n) server\(n == 1 ? "" : "s")."
                    }
                    Button("Open mcp.json") { NSWorkspace.shared.open(ext.mcpFile) }
                    Text(message).font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                }
                Hint("Same format as Claude Code (mcpServers). Local servers run with your login shell's PATH. Remote servers accept static headers; OAuth isn't supported yet.")
            }
        }
        SettingsSection(title: "Skills & workflows") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Use my Claude Code skills (~/.claude/skills)", isOn: $ext.useClaudeSkills)
                if ext.skills.isEmpty { Hint("No skills found. Agents can save workflows here with save_workflow, or add folders with a SKILL.md.") }
                ForEach(ext.skills.prefix(60)) { s in
                    HStack(alignment: .top) {
                        Text("/\(s.name)").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.primary)
                        Text(s.description).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(2)
                        Spacer()
                        Tag(text: s.source, color: DS.ink2)
                    }
                }
                if ext.skills.count > 60 { Hint("…and \(ext.skills.count - 60) more") }
                Button("Open skills folder") { NSWorkspace.shared.open(ext.skillsDir) }
            }
        }
        SettingsSection(title: "Plugins") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(ext.plugins) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(p.name) \(p.version)").font(.system(size: 13, weight: .medium))
                            Text(p.description).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { p.enabled }, set: { ext.setPlugin(p.name, enabled: $0) })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Button { ext.uninstallPlugin(p) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Uninstall this plugin")
                    }
                }
                HStack {
                    TextField("git URL or local folder of a plugin", text: $pluginSource).textFieldStyle(.tile)
                    Button(installing ? "Installing…" : "Install") {
                        installing = true
                        Task { let err = await ext.installPlugin(from: pluginSource); message = err ?? "Installed."; installing = false; if err == nil { pluginSource = "" } }
                    }
                    .disabled(pluginSource.isEmpty || installing)
                }
                Hint("Claude Code plugin layout: skills/, agents/*.md (they join your crew), .mcp.json. Only install plugins you trust — they run code on your Mac.")
            }
        }
    }

    private func addServer() {
        var cfg = Extensions.ServerConfig(name: serverName.trimmingCharacters(in: .whitespaces))
        let kv = Dictionary(serverEnv.split(separator: ",").compactMap { pair -> (String, String)? in
            let p = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return p.count == 2 ? (p[0], p[1]) : nil
        }, uniquingKeysWith: { $1 })
        let cmd = serverCommand.trimmingCharacters(in: .whitespaces)
        if cmd.hasPrefix("http://") || cmd.hasPrefix("https://") { cfg.url = cmd; cfg.headers = kv }
        else {
            let parts = cmd.split(separator: " ").map(String.init)
            cfg.command = parts.first; cfg.args = Array(parts.dropFirst()); cfg.env = kv
        }
        Extensions.shared.upsertServer(cfg)
        serverName = ""; serverCommand = ""; serverEnv = ""
    }
}

// MARK: Automations

struct AutomationsTab: View {
    @ObservedObject var board = TaskBoard.shared
    @ObservedObject var crew = Crew.shared

    var body: some View {
        SettingsSection(title: "Scheduled & recurring tasks") {
            VStack(alignment: .leading, spacing: 10) {
                let scheduled = board.tasks.filter { $0.recurrence != nil || $0.runAt != nil }
                if scheduled.isEmpty { Hint("Nothing scheduled. Ask any agent (“every weekday at 9 summarize my inbox”), use /every 30m <task>, or add one in Mission Control.") }
                ForEach(scheduled) { t in
                    HStack(alignment: .top, spacing: 10) {
                        FridayOrb(phase: board.live[t.id] != nil ? .acting : .idle, size: 22, tint: t.agent?.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                            Text("\(t.agentName ?? "unassigned") · \(t.statusLine)").font(.system(size: 11)).foregroundStyle(DS.ink2)
                            if let r = t.lastResult { Text("Last: \(r)").font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(2) }
                        }
                        Spacer()
                        Button("Run now") { board.run(t.id) }.controlSize(.small)
                        Toggle("", isOn: Binding(get: { t.enabled }, set: { var x = t; x.enabled = $0; board.update(x) })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Button { board.remove(t.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete this task")
                    }
                }
                Button("Open Mission Control (⌃⌥T)") { board.onOpenBoard?() }
            }
        }
        SettingsSection(title: "Goals") {
            VStack(alignment: .leading, spacing: 6) {
                Hint("Type /goal <objective> (or say “Goal: …”). The agent plans, works, verifies and keeps going until it's done or genuinely blocked. Logs: ~/.friday/goals/")
                Button("Open goal logs") {
                    let d = Brand.dataDir.appendingPathComponent("goals"); try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(d)
                }
            }
        }
    }
}

// MARK: Memory

struct MemorySection: View {
    @ObservedObject var memory = MemoryStore.shared
    @State private var result = ""
    var body: some View {
        SettingsSection(title: "Memory & knowledge") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    Label("\(memory.nodes.filter { $0.owner == nil }.count) shared facts", systemImage: "point.3.connected.trianglepath.dotted")
                    Label("\(memory.edges.count) links", systemImage: "link")
                    Label(memory.lastDream.map { "dreamt \($0.formatted(.relative(presentation: .named)))" } ?? "hasn't dreamt yet", systemImage: "moon")
                }
                .font(.system(size: 12)).foregroundStyle(DS.ink2)
                if !memory.coreMemory.isEmpty {
                    Text(memory.coreMemory).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(6)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(DS.board))
                }
                HStack {
                    Button(memory.dreaming ? "Dreaming…" : "Dream now") { Task { result = await memory.dream() } }.disabled(memory.dreaming)
                    Button("Open knowledge folder") { NSWorkspace.shared.open(memory.knowledgeDir) }
                    Text(result).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(2)
                }
                Hint("Each agent keeps dated logs in its memory/ folder. Dreaming (nightly, or after lots of activity) consolidates them into the shared knowledge graph and a core memory every agent starts with. Lock an agent below to keep its memory private.")
            }
        }
    }
}


/// Click an agent's face to pick an image/GIF, have the crew design one, or go back to the orb.
struct AvatarMenu: View {
    let agent: AgentProfile
    var size: CGFloat = 34
    @State private var generating = false
    @State private var choosing = false
    @State private var prompt = ""
    @State private var error = ""

    var body: some View {
        // A Menu would flatten the avatar into a plain label image, so this is a button with a small popover of choices.
        Button { choosing = true } label: { AgentAvatar(agent: agent, size: size) }
        .buttonStyle(.plain)
        .disabled(agent.id.hasPrefix("plugin-"))
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                menuRow("Choose image or GIF…", "photo") { choosing = false; choose() }
                menuRow("Design one with AI…", "sparkles") { choosing = false; generating = true }
                if agent.avatar != nil { menuRow("Use the monogram", "circle") { choosing = false; Crew.shared.setAvatar(agent.id, from: nil) } }
            }
            .padding(6)
        }
        .help("Change \(agent.name)'s avatar")
        .popover(isPresented: $generating) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Design an avatar for \(agent.name)").font(.system(size: 13, weight: .medium))
                TextField("e.g. a calm robot owl in neon cyan, animated blink", text: $prompt, axis: .vertical)
                    .textFieldStyle(.tile).lineLimit(2...4).frame(width: 300)
                Hint("\(Crew.shared.chief.name) makes the image (with any image tool you've connected, or by drawing it in code) and sets it.")
                HStack { Spacer(); Button("Design") { Crew.shared.generateAvatar(for: agent, description: prompt); prompt = ""; generating = false }.buttonStyle(.pill(.primary)) }
            }
            .padding(14)
        }
        .alert("Couldn't set avatar", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") {} } message: { Text(error) }
    }

    private func menuRow(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .jpeg, .gif, .heic, .webP, .tiff]
        p.allowsMultipleSelection = false
        p.message = "Pick an image or animated GIF for \(agent.name)"
        if p.runModal() == .OK, let url = p.url { error = Crew.shared.setAvatar(agent.id, from: url.path) ?? "" }
    }
}


/// Per-agent personality and limits: speaking voice, tone, autonomy and shell sandbox.
struct AgentOptions: View {
    @State var agent: AgentProfile
    @ObservedObject var speaker = Speaker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(agent.name).font(.system(size: 14, weight: .medium))
            Form {
                Picker("Voice", selection: Binding(get: { agent.voice ?? "" }, set: { agent.voice = $0.isEmpty ? nil : $0; save() })) {
                    Text("Default (\(Settings.shared.ttsVoice))").tag("")
                    ForEach(speaker.voices, id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Spacer()
                    Button("Preview") { Speaker.shared.say("Hi, I'm \(agent.name). Here's how I sound.", voice: agent.voice) }.controlSize(.small)
                }
                TextField("Tone", text: Binding(get: { agent.tone ?? "" }, set: { agent.tone = $0.isEmpty ? nil : $0 }),
                          prompt: Text("e.g. dry British wit, brief, no exclamation marks"), axis: .vertical)
                    .lineLimit(2...4)
                    .onSubmit(save)
                Picker("Autonomy", selection: Binding(get: { agent.trust ?? "" }, set: { agent.trust = $0.isEmpty ? nil : $0; save() })) {
                    Text("Default").tag("")
                    ForEach(TrustMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Shell sandbox", selection: Binding(get: { agent.sandbox ?? "" }, set: { agent.sandbox = $0.isEmpty ? nil : $0; save() })) {
                    Text("Default").tag("")
                    ForEach(Sandbox.Level.allCases) { Text($0.label.components(separatedBy: " —").first ?? $0.rawValue).tag($0.rawValue) }
                }
            }
            .formStyle(.grouped)
            Hint("Tone is added to \(agent.name)'s instructions; the voice is used when replies are spoken.")
        }
        .padding(16)
        .frame(width: 400)
        .onDisappear(perform: save)
    }

    private func save() {
        guard let current = Crew.shared.agents.first(where: { $0.id == agent.id }) else { return }
        var a = current
        a.voice = agent.voice; a.tone = agent.tone; a.trust = agent.trust; a.sandbox = agent.sandbox
        guard a != current else { return }
        Crew.shared.save(a); Crew.shared.load()
    }
}

/// Picker rows for every usable model, grouped by provider (one group when only one provider has a key).
struct ModelOptions: View {
    var short = false
    var body: some View {
        let models = Settings.models
        let groups: [Settings.Provider] = [.anthropic, .openai].filter { p in models.contains { Settings.provider(of: $0.id) == p } }
        ForEach(groups, id: \.rawValue) { p in
            Section(groups.count > 1 ? p.label : "") {
                ForEach(models.filter { Settings.provider(of: $0.id) == p }, id: \.id) { m in
                    Text(short ? Settings.shortLabel(m.id) : m.label).tag(m.id)
                }
            }
        }
    }
}

/// Live mode on/off and its speed.
struct LiveModeSettings: View {
    @ObservedObject var live = LiveMode.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Live mode: always listening, acts as you talk, until you turn it off — ⌃⌥L (Esc Esc stops it)",
                   isOn: Binding(get: { live.isOn }, set: { $0 ? live.start() : live.stop() }))
            Picker("Live speed", selection: Binding(get: { live.speed }, set: { live.speed = $0 })) {
                ForEach(LiveMode.Speed.allCases) { s in Text("\(s.label) — \(s.detail)").tag(s) }
            }
            .pickerStyle(.menu).fixedSize()
            Hint("Speech is transcribed on this Mac as you talk. Each pause hands your words to \(Brand.appName) right away; keep talking to steer it. Moving your mouse or typing pauses its clicks until you stop.")
            if let t = live.lastTiming {
                Hint(String(format: "Last turn: end of speech detected in %d ms, text ready %d ms later%@", t.endMs, t.textMs,
                            t.actMs.map { String(format: ", acting %.1f s after you stopped talking", Double($0) / 1000) } ?? ""))
            }
        }
    }
}
