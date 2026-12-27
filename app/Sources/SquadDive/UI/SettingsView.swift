import AppKit
import AVFoundation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", extensions = "Extensions", channels = "Channels", vault = "Vault", usage = "Usage", permissions = "Access"
    var id: String { rawValue }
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
    @ObservedObject var privacy = ScreenPrivacy.shared
    @AppStorage("screenAwareness") private var screenAware = true
    @AppStorage("localModel.fast") private var localFast = true
    @ObservedObject var beat = Heartbeat.shared
    @ObservedObject var pro = Proactive.shared
    @ObservedObject var away = AwayMode.shared
    @AppStorage("autoExtract") private var autoExtract = true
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
        SettingsSection(title: "Updates") { VStack(alignment: .leading, spacing: 8) { UpdateSettings() } }
        SettingsSection(title: "Brain") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SecureField(keySaved ? "Anthropic key stored in Keychain ✓  (paste to replace)" : "Paste an Anthropic API key", text: $keyDraft)
                        .textFieldStyle(.tile)
                    Button("Save") { keySaved = settings.saveAPIKey(keyDraft); keyDraft = "" }.disabled(keyDraft.isEmpty)
                }
                Text(settings.keySource.isEmpty ? "One key is enough, from any of the three providers. You can also put ANTHROPIC_API_KEY=… in \(Brand.dataPath)/.env."
                     : "Using the Anthropic key from \(settings.keySource == "Keychain" ? "the Keychain" : (settings.keySource as NSString).abbreviatingWithTildeInPath).")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2)
                HStack {
                    SecureField(openAISaved ? "OpenAI key stored in Keychain ✓  (paste to replace)" : "Paste an OpenAI API key", text: $openAIDraft)
                        .textFieldStyle(.tile)
                    Button("Save") { openAISaved = settings.saveOpenAIKey(openAIDraft); openAIDraft = "" }.disabled(openAIDraft.isEmpty)
                }
                Text(settings.openAIKeySource.isEmpty ? "Or put OPENAI_API_KEY=… in \(Brand.dataPath)/.env. With several keys, every agent and chat can use any of those providers' models."
                     : "Using the OpenAI key from \(settings.openAIKeySource == "Keychain" ? "the Keychain" : (settings.openAIKeySource as NSString).abbreviatingWithTildeInPath).")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2)
                GeminiKey()
                Hairline()
                OtherModels()
                Hairline()
                Button("Run setup again") { SetupWindow.shared.show() }
                Picker("Default model", selection: $settings.model) { ModelOptions() }.pill("Default model")
                HStack {
                    Text("Effort")
                    PillTabs(selection: $settings.effort, options: [("low", "Low — fastest"), ("medium", "Medium"), ("high", "High — most careful")])
                }
                Toggle("Fast on-device replies: Apple's on-device model answers simple messages instantly and hands everything else to the default model", isOn: $localFast)
                Hint(LocalModel.status)
                Hint("Each agent can override the model on the Agents page, and each chat in its model menu. Goal mode uses at least Medium effort. A model whose provider isn't set up runs on the same tier from the one you use.")
            }
        }
        SettingsSection(title: "Google account") { GoogleAccountSettings() }
        SettingsSection(title: "Personality") { PersonalitySettings() }
        SettingsSection(title: "Autonomy") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $settings.trust) { ForEach(TrustMode.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.radioGroup).labelsHidden()
                Hint(settings.trust == .dryRun
                     ? "Every agent looks, reads and plans, and its cursor shows what it would click, but nothing is clicked, typed, sent or changed. An agent can also have this on its own, on the Agents page."
                     : settings.trust == .askFirst
                     ? "Sending, deleting, purchase-like clicks, state-changing shell commands and edits outside your home folder wait for ⌥↩. Everything else runs instantly."
                     : "Everything runs instantly. Still blocked: sudo, reading the Keychain, and disabling system security. Passwords go through the Vault.")
                Picker("Shell sandbox", selection: $settings.sandbox) { ForEach(Sandbox.Level.allCases) { Text($0.label).tag($0) } }
                    .pill("Shell sandbox")
                Hint("Enforced by macOS (Seatbelt) on every command an agent runs and everything it starts. Guarded blocks reading Keychains, cookies and saved browser logins, and writing login items, ~/.ssh or agents' SOUL.md. Each agent can override this.")
                Toggle("Allow screenshots + mouse control as a fallback", isOn: $settings.allowScreenshots)
                Toggle("Web search and web fetch (hosted by the model's provider)", isOn: $settings.webSearch)
                Toggle("Resume interrupted work after a restart", isOn: $settings.resumeInterrupted)
                Toggle("When a model is overloaded or rate-limited, continue on the next one down (Opus → Sonnet → Haiku, Astra → Sol → Terra → Luna, Carbon → Neon → Flash-Lite)", isOn: $settings.autoFallback)
                Toggle("Learn from corrections (turns \"no, always…\" into lasting rules and skill notes)", isOn: $learningLoop)
                Picker("Keep long chats' prompt cache warm while you're away", selection: $settings.keepWarmMinutes) {
                    Text("Off").tag(0); Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60)
                }
                .pill("Keep long chats' prompt cache warm while you're away")
            }
        }
        SettingsSection(title: "Proactive") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Regular check-ins: \(Brand.appName) looks at what's coming up and acts without being asked. Each check is a model call", isOn: $beat.enabled)
                HStack(spacing: 12) {
                    Picker("Every", selection: $beat.minutes) {
                        Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120); Text("4 hours").tag(240)
                    }
                    .pill("Every")
                    Picker("Model", selection: $beat.model) {
                        Text("Cheap (Haiku / Luna / Flash-Lite)").tag("cheap"); Text("Balanced (Sonnet / Sol / Neon)").tag("balanced"); Text("Chief's model").tag("")
                        if !["cheap", "balanced", ""].contains(beat.model) { Text(SidebarFooter.modelName(beat.model)).tag(beat.model) }
                    }
                    .pill("Model")
                }
                .disabled(!beat.enabled)
                if beat.enabled { Hint("Quiet from \(beat.quiet.first ?? 23):00 to \(beat.quiet.last ?? 7):00. During quiet hours, once a day, each agent reflects on its work and improves its own SOUL.md and skills (backed up, see the agent's history folder).\(beat.lastResult.isEmpty ? "" : " Last check: \(beat.lastResult.prefix(120))")") }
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
                }
                Hint(away.statusLine)
                Hint("Everything else waits for the next briefing. \(Brand.appName) learns from what you open and what you mark “Not useful”, and stops interrupting for kinds you ignore. \(pro.digest.count) held back now; \(pro.watches.count) watch(es) active.")
            }
        }
        SettingsSection(title: "Personal index") {
            PersonalIndexSettings()
        }
        VoiceSettings()
        SettingsSection(title: "On screen") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show the agent dock — ⌃⌥D", isOn: Binding(get: { privacy.dockVisible }, set: { privacy.setDockVisible($0) }))
                MacDockToggle()
                AgentCursorToggle()
                Toggle("Hide \(Brand.appName) from screen sharing — every window, dock and pop-up is invisible to screen shares, recordings and screenshots, but still visible to you — ⌃⌥H", isOn: Binding(get: { privacy.hideFromCapture }, set: { privacy.setHideFromCapture($0) }))
                Toggle("Background mode: agents keep working but nothing pops up (no HUD, no canvas or window jumping forward) — ⌃⌥B", isOn: Binding(get: { BackgroundMode.shared.isOn }, set: { BackgroundMode.shared.set($0) }))
                Toggle("Screen awareness: agents see your selected text and the document in front (secure fields are never read)", isOn: $screenAware)
            }
        }
        SettingsSection(title: "Shortcuts") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(ShortcutCatalog.groups) { ShortcutGroupView(group: $0, compact: true) }
            }
        }
    }
}

// MARK: Crew

struct CrewTab: View {
    @ObservedObject var crew = Crew.shared
    @State private var name = ""
    /// The ready-made role it starts from; empty when the user describes their own.
    @State private var start = Crew.roles[0].id
    @State private var role = ""
    @State private var color = Color(hex: "#FF6B9A")!
    @State private var icon = "sparkles"
    @State private var hireModel = ""
    @State private var voice: String?
    @ObservedObject private var settings = Settings.shared
    private let icons = ["sparkles", "globe", "doc.text.magnifyingglass", "terminal.fill", "envelope.fill", "calendar", "chart.bar.fill",
                         "paintbrush.fill", "music.note", "cart.fill", "dollarsign.circle.fill", "brain.head.profile", "hammer.fill", "camera.fill"]

    private var ready: Crew.Role? { Crew.roles.first { $0.id == start } }
    private var problem: String? { name.isEmpty ? nil : crew.problem(withName: name) }

    var body: some View {
        SettingsSection(title: "Your squad") {
            VStack(spacing: 10) {
                ForEach(crew.agents) { a in AgentRow(agent: a) }
            }
        }
        SettingsSection(title: "Add an agent") {
            VStack(alignment: .leading, spacing: 10) {
                PillTabs(selection: $start, options: [("web", "Web"), ("files", "Files & research"), ("code", "Engineer"), ("", "Your own")])
                HStack {
                    TextField("Name", text: $name).textFieldStyle(.tile).frame(width: 180).onSubmit(create)
                    if ready == nil {
                        ColorPicker("", selection: $color).labelsHidden()
                        Picker("", selection: $icon) { ForEach(icons, id: \.self) { Label($0, systemImage: $0).labelStyle(.iconOnly).tag($0) } }
                            .pill()
                    }
                }
                if let ready { Hint(ready.does) }
                else { TextField("Role: what they're great at", text: $role).textFieldStyle(.tile) }
                Picker("Model", selection: $hireModel) {
                    Text("Default model (\(SidebarFooter.modelName(Settings.shared.model)))").tag("")
                    ModelOptions()
                }
                .pill("Model")
                if !settings.oneVoice {
                    HStack(spacing: 8) {
                        AgentVoicePicker(pill: "Voice", voice: $voice)
                        TryVoice(id: "new", name: name.isEmpty ? "your new agent" : name) { voice.map { Voice($0) } ?? Speaker.shared.automatic(forNew: crew.freeID(for: name)) }
                    }
                }
                HStack {
                    Button("Create", action: create).buttonStyle(.pill(.primary, small: true)).disabled(!canCreate)
                    Hint(problem ?? "You call them by this name, out loud or typed. Their folder holds SOUL.md, for personality and rules.")
                }
            }
        }
    }

    private var canCreate: Bool { !name.isEmpty && problem == nil && (ready != nil || !role.trimmingCharacters(in: .whitespaces).isEmpty) }

    private func create() {
        guard canCreate else { return }
        let called = name.trimmingCharacters(in: .whitespaces), model = hireModel.isEmpty ? nil : hireModel
        withAnimation(Motion.soft) {
            if let ready {
                crew.create(name: called, role: ready.does, color: ready.color, icon: ready.icon, model: model, soul: ready.profile(named: called, id: "").soul, voice: voice)
            } else {
                let ns = NSColor(color).usingColorSpace(.sRGB)
                let hex = ns.map { String(format: "#%02X%02X%02X", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? "#FF6B9A"
                crew.create(name: called, role: role, color: hex, icon: icon, model: model, voice: voice)
            }
        }
        name = ""; role = ""; hireModel = ""; voice = nil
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
            .pill()
            .onChange(of: model) { _, v in var a = agent; a.model = v.isEmpty ? nil : v; Crew.shared.save(a); Crew.shared.load() }
            .disabled(agent.id.hasPrefix("plugin-"))
            Button { Crew.shared.setPrivateMemory(agent.id, !agent.privateMemory) } label: {
                Image(systemName: agent.privateMemory ? "lock.fill" : "lock.open")
            }
            .buttonStyle(.icon(28, active: agent.privateMemory))
            .help(agent.privateMemory ? "Private memory: other agents can't see this agent's logs or knowledge" : "Shared memory: the rest of your squad can recall this agent's work")
            .disabled(agent.id.hasPrefix("plugin-"))
            Button { showOptions = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.icon(28))
                .help("\(agent.isChief ? "Voice" : "Name, voice"), tone, autonomy and sandbox for \(agent.name)")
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
                        if s.source == "squaddive" {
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
                Hint("Claude Code plugin layout: skills/, agents/*.md (they join your squad), .mcp.json. Only install plugins you trust — they run code on your Mac.")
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

// MARK: Agents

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
    @ObservedObject private var settings = Settings.shared
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(agent.name).font(.system(size: 14, weight: .medium))
            Form {
                if !agent.isChief {
                    TextField("Name", text: $name).onSubmit(rename)
                    if let why = name.isEmpty ? nil : Crew.shared.problem(withName: name, for: agent.id) { Hint(why) }
                }
                HStack(spacing: 8) {
                    AgentVoicePicker(agent: agent, voice: Binding(get: { agent.voice }, set: { agent.voice = $0; save() }))
                        .disabled(settings.oneVoice)
                    if !settings.oneVoice { TryVoice(id: "editor-" + agent.id, name: agent.name) { Speaker.shared.voice(of: agent) } }
                }
                if settings.oneVoice { Hint("Everyone speaks in one voice now. To change that: Settings › General › Speaking.") }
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
        .onAppear { name = agent.name }
        .onDisappear { save(); rename() }
    }

    private func rename() {
        Crew.shared.rename(agent.id, to: name)
        if let now = Crew.shared.agents.first(where: { $0.id == agent.id }) { agent.name = now.name }
    }

    private func save() {
        guard let current = Crew.shared.agents.first(where: { $0.id == agent.id }) else { return }
        var a = current
        a.voice = agent.voice; a.tone = agent.tone; a.trust = agent.trust; a.sandbox = agent.sandbox
        guard a != current else { return }
        Crew.shared.save(a); Crew.shared.load()
    }
}

/// Picker rows for every usable model, grouped by provider (one group when only one is ready).
struct ModelOptions: View {
    var short = false
    var body: some View {
        let models = Settings.models
        let groups = Settings.Provider.allCases.filter { p in models.contains { Settings.provider(of: $0.id) == p } }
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
    @ObservedObject private var settings = Settings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Live mode: always listening, acts as you talk, until you turn it off — ⌃⌥L (Esc Esc stops it)",
                   isOn: Binding(get: { live.isOn }, set: { $0 ? live.start() : live.stop() }))
            Picker("Live speed", selection: Binding(get: { live.speed }, set: { live.speed = $0 })) {
                ForEach(LiveMode.Speed.allCases) { s in Text("\(s.label) — \(s.detail)").tag(s) }
            }
            .pill("Live speed")
            Hint("Speech is transcribed \(settings.hearingEngine.staysHere ? "on this Mac as you talk" : "as you talk, and each finished turn is sent to Google"). Each pause hands your words to \(Crew.chiefName) right away; keep talking to steer it. Moving your mouse or typing pauses its clicks until you stop.")
            if let t = live.lastTiming {
                Hint(String(format: "Last turn: end of speech detected in %d ms, text ready %d ms later%@", t.endMs, t.textMs,
                            t.actMs.map { String(format: ", acting %.1f s after you stopped talking", Double($0) / 1000) } ?? ""))
            }
        }
    }
}

private struct MacDockToggle: View {
    @State private var on = MainMenu.shared.inDock
    var body: some View {
        Toggle("Show \(Brand.appName) in the Mac's Dock while it runs", isOn: $on)
            .onChange(of: on) { _, v in MainMenu.shared.inDock = v }
    }
}

/// Its own view, so cursors moving around don't redraw the rest of Settings.
private struct AgentCursorToggle: View {
    @State private var on = AgentCursors.shared.enabled
    var body: some View {
        Toggle("Show each agent's cursor while it works in an app", isOn: $on)
            .onChange(of: on) { _, v in AgentCursors.shared.enabled = v }
    }
}
