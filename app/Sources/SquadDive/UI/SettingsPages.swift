import AppKit
import SwiftUI

// Settings: what most people change on one short page, and everything else behind the row that names it.

struct SettingsPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var controller: ChatWindowController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 6) {
                    if let up = model.tab.parent {
                        Button { model.tab = up } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink2).frame(width: 30, height: 30).contentShape(Circle()) }
                            .buttonStyle(.plain).help("Back to \(up == .general ? "Settings" : up.rawValue)").accessibilityLabel("Back").padding(.leading, -8)
                    }
                    Text(model.tab == .general ? "Settings" : model.tab.rawValue).font(.system(size: 23, weight: .medium)).tracking(-0.6).foregroundStyle(DS.ink).accessibilityAddTraits(.isHeader)
                }
                page
            }
            .padding(.top, 34).padding(.horizontal, 28).padding(.bottom, 26)
            .frame(maxWidth: (model.tab.wide ? 900 : 640) + 56, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .id(model.tab)
        .toggleStyle(.squad)
        .environment(\.embeddedPage, true)
    }

    @ViewBuilder private var page: some View {
        switch model.tab {
        case .general: SettingsHome(model: model)
        case .about: AboutSettings()
        case .model: ModelSettings()
        case .voices: VoicesSettings()
        case .permissions: AccessMapView()
        case .advanced: AdvancedSettings(model: model, controller: controller)
        case .speech: VoiceSettings()
        case .autonomy: AutonomySettings()
        case .followUp: FollowUpSettings()
        case .personality: PersonalitySettings().board(padding: 16)
        case .index: PersonalIndexSettings().buttonStyle(.pill(.secondary, small: true)).board(padding: 16)
        case .screen: ScreenSettings()
        case .shortcuts: ShortcutSettings()
        case .updates: VStack(alignment: .leading, spacing: 8) { UpdateSettings() }.buttonStyle(.pill(.secondary, small: true)).board(padding: 16)
        case .channels: ChannelsPage()
        case .vault: VaultPage()
        case .usage: UsagePage()
        }
    }
}

/// A row that opens another page of settings.
private struct GoRow: View {
    var title: String
    var value = ""
    var go: () -> Void
    var body: some View { Button(action: go) { SetRow(title, value: value, symbol: "chevron.right") }.buttonStyle(.plain).accessibilityLabel(value.isEmpty ? title : "\(title): \(value)") }
}

private struct SettingsHome: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var about = AboutYou.shared
    @ObservedObject private var person = Personality.shared
    @ObservedObject private var access = AccessModel.shared
    @ObservedObject private var beat = Heartbeat.shared
    @ObservedObject private var privacy = ScreenPrivacy.shared
    @ObservedObject private var login = StartAtLogin.shared
    @ObservedObject private var on = AlwaysOn.shared

    var body: some View {
        SetCard { GoRow(title: "About you", value: about.short.ifEmpty("Add your name")) { model.tab = .about } }
        SetCard {
            GoRow(title: "AI model", value: brain) { model.tab = .model }
            GoRow(title: "Voices", value: settings.oneVoice ? "One for everyone" : "Each agent has its own") { model.tab = .voices }
            GoRow(title: "Mac permissions", value: allowed) { model.tab = .permissions }
        }
        VStack(alignment: .leading, spacing: 8) {
            SetCard {
                SetRow(title: "Ask before sending, paying or deleting") {
                    Toggle("Ask before sending, paying or deleting", isOn: Binding(get: { settings.trust == .askFirst }, set: { settings.trust = $0 ? .askFirst : .autonomous })).toggleStyle(SquadSwitch(alone: true))
                }
                SetRow(title: "Agents follow up on their own") { Toggle("Agents follow up on their own", isOn: $beat.enabled).toggleStyle(SquadSwitch(alone: true)) }
            }
            HStack(spacing: 0) {
                Text("\(settings.trust == .dryRun ? "Everyone is only looking for now, in Advanced. " : "")Following up uses your model key, up to \(Heartbeat.money(beat.limit)) a day. ")
                Button("You can change the limit.") { model.tab = .followUp }.buttonStyle(.plain)
            }
            .font(.system(size: 12)).foregroundStyle(DS.ink2).padding(.leading, 4)
        }
        VStack(alignment: .leading, spacing: 8) {
            SetCard {
                SetRow(title: "Open when I log in") { Toggle("Open when I log in", isOn: Binding(get: { login.isOn }, set: { login.set($0) })).toggleStyle(SquadSwitch(alone: true)) }
                SetRow(title: "Keep the Mac awake for agents") { Toggle("Keep the Mac awake for agents", isOn: $on.stayAwake).toggleStyle(SquadSwitch(alone: true)) }
            }
            HStack(spacing: 0) {
                if login.problem.isEmpty { Text("While \(Brand.appName) is open and the Mac is plugged in. On battery, only while an agent works.") }
                else { Text(login.problem + " "); Button("Open System Settings.") { login.openSystemSettings() }.buttonStyle(.plain).underline() }
            }
            .font(.system(size: 12)).foregroundStyle(DS.ink2).padding(.leading, 4)
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refresh() }
        SetCard {
            SetRow(title: "Appearance") { PillTabs(selection: $settings.appearance, options: [("system", "System"), ("light", "Light"), ("dark", "Dark")], flat: true) }
            SetRow(title: "Keep the dock on the desktop") { Toggle("Keep the dock on the desktop", isOn: Binding(get: { privacy.dockVisible }, set: { privacy.setDockVisible($0) })).toggleStyle(SquadSwitch(alone: true)) }
        }
        SetCard { GoRow(title: "Advanced", value: "Speech engines, sandbox, shortcuts, usage") { model.tab = .advanced } }
            .onAppear { access.start() }.onDisappear { access.stop() }
    }

    private var brain: String {
        guard settings.hasAnyKey else { return "Not connected" }
        return "\(Settings.family(settings.resolve(settings.model))), connected"
    }
    private var allowed: String {
        let all = access.permissions.count, n = access.grantedCount
        return n == all ? "All set" : "\(n) of \(all) allowed"
    }
}

private struct AboutSettings: View {
    @ObservedObject private var about = AboutYou.shared
    @ObservedObject private var person = Personality.shared
    @State private var age = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SetCard {
                SetRow(title: "Name") { TextField("Your name", text: $person.callMe).textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.system(size: 13)).frame(maxWidth: 220) }
                SetRow(title: "Age") {
                    TextField("Optional", text: $age).textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.system(size: 13)).frame(width: 80)
                        .onAppear { age = about.details.age.map(String.init) ?? "" }
                        .onChange(of: age) { _, t in age = String(t.filter(\.isNumber).prefix(3)); about.set { $0.age = AboutYou.age(from: age) } }
                }
                SetRow(title: "Gender") { PillTabs(selection: Binding(get: { about.details.gender ?? "" }, set: { g in about.set { $0.gender = g.isEmpty ? nil : g } }), options: [("", "Not said")] + AboutYou.genders.map { ($0, $0) }) }
                SetRow(title: "Location") {
                    if let p = about.details.place {
                        HStack(spacing: 8) { Text(p).font(.system(size: 13)).foregroundStyle(DS.ink2); RoundButton(symbol: "xmark", label: "Take it out", size: 22) { about.forgetPlace() } }
                    } else { Button(about.locating ? "Looking…" : "Use my location") { about.locate() }.buttonStyle(.pill(.secondary, small: true)).disabled(about.locating) }
                }
            }
            Hint(about.problem ?? "The more your agents know, the better they suggest. Saved on this Mac, and seen only by the AI you choose.").padding(.leading, 4)
        }
        HStack(spacing: 14) {
            Button("Go through setup again") { Welcome.shared.show(.again) }.buttonStyle(QuietText())
            if Showing.folder != nil { Button("See how it works") { Showing.shared.show() }.buttonStyle(QuietText()) }
        }
        .padding(.leading, -5)
    }
}

private struct ModelSettings: View {
    @ObservedObject var settings = Settings.shared
    @AppStorage("localModel.fast") private var localFast = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProviderKey(provider: .anthropic, hint: "One key is enough, from any of the three providers. You can also put ANTHROPIC_API_KEY=… in \(Brand.dataPath)/.env.")
            ProviderKey(provider: .openai, hint: "Or put OPENAI_API_KEY=… in \(Brand.dataPath)/.env. With several keys, every agent and chat can use any of those providers' models.")
            GeminiKey()
            Hairline()
            OtherModels()
            Hairline()
            Picker("Default model", selection: $settings.model) { ModelOptions() }.pill("Default model")
            HStack {
                Text("Effort")
                PillTabs(selection: $settings.effort, options: [("low", "Low — fastest"), ("medium", "Medium"), ("high", "High — most careful")])
            }
            Toggle("Fast on-device replies: Apple's on-device model answers simple messages instantly and hands everything else to the default model", isOn: $localFast)
            Hint(LocalModel.status)
            Hint("Each agent can have a model of its own, in its details. Goal mode uses at least Medium effort. A model whose provider isn't set up runs on the same tier from the one you use.")
        }
    
            .buttonStyle(.pill(.secondary, small: true)).board(padding: 16)
    }
}

private struct VoicesSettings: View {
    var body: some View {
        SettingsSection(title: "How they speak") { SquadVoices() }
        SettingsSection(title: "Who they listen to") { WakeSettings() }
    }
}

private struct AdvancedSettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var controller: ChatWindowController
    @ObservedObject private var gateway = Gateway.shared
    @ObservedObject private var spend = Spend.shared
    @ObservedObject private var board = TaskBoard.shared

    var body: some View {
        SetCard {
            GoRow(title: "Speech engines") { model.tab = .speech }
            GoRow(title: "Personality") { model.tab = .personality }
            GoRow(title: "Check-ins and briefings") { model.tab = .followUp }
            GoRow(title: "On screen") { model.tab = .screen }
            GoRow(title: "Shortcuts") { model.tab = .shortcuts }
        }
        SetCard {
            GoRow(title: "Autonomy and sandbox") { model.tab = .autonomy }
            GoRow(title: "Passwords and secrets") { model.tab = .vault }
            GoRow(title: "Messages from other apps", value: gateway.pending.isEmpty ? "" : "\(gateway.pending.count) waiting") { model.tab = .channels }
            GoRow(title: "Personal index") { model.tab = .index }
        }
        SetCard {
            GoRow(title: "Tasks", value: board.openCount > 0 ? "\(board.openCount) open" : "") { controller.go(.tasks) }
            GoRow(title: "Memory and people") { controller.go(.memory) }
            GoRow(title: "Activity and files") { controller.go(.activity) }
        }
        SetCard {
            GoRow(title: "Usage", value: String(format: "$%.2f today", spend.today)) { model.tab = .usage }
            GoRow(title: "Updates") { model.tab = .updates }
        }
    }
}

private struct AutonomySettings: View {
    @AppStorage("learningLoop") private var learningLoop = true
    @ObservedObject var settings = Settings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $settings.trust) { ForEach(TrustMode.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.radioGroup).toggleStyle(SquadSwitch(alone: true))
            Hint(settings.trust == .dryRun
                 ? "Every agent looks, reads and plans, and its cursor shows what it would click, but nothing is clicked, typed, sent or changed. An agent can also have this on its own, in its details."
                 : settings.trust == .askFirst
                 ? "Sending, deleting, purchase-like clicks, commands and scripts that may change something, and edits outside your home folder wait for ⌥↩. Everything else runs instantly."
                 : "Everything runs instantly. Still blocked: sudo, reading the Keychain, and disabling system security. Passwords go through the Vault.")
            Picker("Sandbox", selection: $settings.sandbox) { ForEach(Sandbox.Level.allCases) { Text($0.label).tag($0) } }
                .pill("Sandbox")
            Hint("Holds every command and script an agent runs, approved or not. Guarded closes Keychains, cookies, saved logins and ~/.ssh, and protects login items. Git over SSH has no key there, so agents use HTTPS. Each agent can have its own.")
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
    
            .buttonStyle(.pill(.secondary, small: true)).board(padding: 16)
    }
}

private struct FollowUpSettings: View {
    @ObservedObject var beat = Heartbeat.shared
    @ObservedObject var pro = Proactive.shared
    @ObservedObject var away = AwayMode.shared
    @AppStorage("autoExtract") private var autoExtract = true

    private func clock(_ s: Binding<String>) -> Binding<Date> {
        Binding(get: { Alarms.parseWhen(s.wrappedValue) ?? Date() }, set: { s.wrappedValue = Proactive.clock($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Heartbeat: agents look over what they keep an eye on, what's coming up and what they did, and act without being asked", isOn: $beat.enabled)
            Stepper("Spend at most \(Heartbeat.money(beat.limit)) a day on this", value: $beat.limit, in: 0.5...20, step: 0.5)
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
            Toggle("Morning and evening briefings", isOn: $pro.briefingsOn)
            HStack(spacing: 8) {
                DatePicker("Morning at", selection: clock($pro.morningAt), displayedComponents: .hourAndMinute).fixedSize()
                DatePicker("Evening at", selection: clock($pro.eveningAt), displayedComponents: .hourAndMinute).fixedSize().padding(.leading, 6)
            }
            .disabled(!pro.briefingsOn)
            Toggle("Read the summary aloud", isOn: $pro.speakBriefings).disabled(!pro.briefingsOn)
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
    
            .buttonStyle(.pill(.secondary, small: true)).board(padding: 16)
    }
}

private struct ScreenSettings: View {
    @ObservedObject var privacy = ScreenPrivacy.shared
    @ObservedObject var background = BackgroundMode.shared
    @AppStorage("screenAwareness") private var screenAware = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Keep the dock on the desktop — ⌃⌥D", isOn: Binding(get: { privacy.dockVisible }, set: { privacy.setDockVisible($0) }))
            MacDockToggle()
            AgentCursorToggle()
            Toggle("Hide \(Brand.appName) from screen sharing — every window, dock and pop-up is invisible to screen shares, recordings and screenshots, but still visible to you — ⌃⌥H", isOn: Binding(get: { privacy.hideFromCapture }, set: { privacy.setHideFromCapture($0) }))
            Toggle("Background mode: agents keep working but nothing pops up (no HUD, no canvas or window jumping forward) — ⌃⌥B", isOn: Binding(get: { background.isOn }, set: { background.set($0) }))
            Toggle("Screen awareness: agents see your selected text and the document in front (secure fields are never read)", isOn: $screenAware)
        }
    
            .board(padding: 16)
    }
}

private struct ShortcutSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(ShortcutCatalog.groups) { ShortcutGroupView(group: $0, compact: true) }
        }
    
            .board(padding: 16)
    }
}

/// The switch of the design: 36 by 21, blue when on. In a line of text it sits at the end.
struct SquadSwitch: ToggleStyle {
    /// In a row that already says what it is.
    var alone = false
    func makeBody(configuration c: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if !alone {
                c.label.font(.system(size: 13)).foregroundStyle(DS.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            Button { c.isOn.toggle() } label: {
                Capsule().fill(c.isOn ? DS.accent : DS.ink.opacity(0.16)).frame(width: 36, height: 21)
                    .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 1).frame(width: 17, height: 17).padding(2) }
                    .animation(Motion.snap, value: c.isOn)
            }
            .buttonStyle(.plain).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
            .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
        }
    }
}
extension ToggleStyle where Self == SquadSwitch { static var squad: SquadSwitch { SquadSwitch() } }
