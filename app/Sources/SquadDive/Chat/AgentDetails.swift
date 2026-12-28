import SwiftUI

/// Everything about one agent, over its chat: what it has learned, what it does on its own, how it listens and speaks, and what it may do.
struct AgentDetails: View {
    @ObservedObject var controller: ChatWindowController
    let agent: AgentProfile
    @ObservedObject private var crew = Crew.shared
    @ObservedObject private var tasks = TaskBoard.shared
    @ObservedObject private var voices = VoiceID.shared
    @ObservedObject private var hub = SubagentHub.shared
    @ObservedObject private var speaker = Speaker.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var pulses = Pulses.shared
    @ObservedObject private var beat = Heartbeat.shared
    @State private var name = ""
    @State private var all = false
    @State private var removing = false
    @State private var typing = false
    @State private var words = ""
    @FocusState private var naming: Bool

    private var a: AgentProfile { crew.agents.first { $0.id == agent.id } ?? agent }
    private var plugin: Bool { a.id.hasPrefix("plugin-") }

    var body: some View {
        let rules = crew.learnedRules(a.id), own = tasks.tasks.filter { $0.agentID == a.id && $0.enabled && $0.recurrence != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                head
                if !rules.isEmpty {
                    section("What \(a.name) has learned", hint: "Learned by talking and watching. Tell \(a.name) if something is wrong.") {
                        ForEach(Array((all ? rules : Array(rules.prefix(5))).enumerated()), id: \.offset) { _, r in
                            SetRow(r).contextMenu { Button("Forget this") { _ = crew.editMemory(a.id, target: "rules", op: "remove", old: "- " + r, new: "") } }
                        }
                        if rules.count > 5 { Button { withAnimation(Motion.row) { all.toggle() } } label: { SetRow(all ? "Show fewer" : "Show all \(rules.count)", symbol: all ? "chevron.up" : "chevron.down") }.buttonStyle(.plain) }
                    }
                }
                if !plugin {
                    let watched = pulses.items(a.id)
                    section("On its own", hint: watched.isEmpty && own.isEmpty ? "Ask \(a.name) to keep an eye on something, or to do something again and again." : "") {
                        ForEach(own) { t in
                            SetRow(t.title, value: Background.when(t).replacingOccurrences(of: " at ", with: ", "))
                                .contextMenu {
                                    Button("Do it now") { _ = tasks.run(t.id) }
                                    Button("Stop doing this", role: .destructive) { tasks.remove(t.id) }
                                }
                        }
                        ForEach(watched, id: \.self) { w in
                            SetRow(Pulse.name(of: w)).help(w).contextMenu { Button("Stop watching this", role: .destructive) { pulses.set(a.id, pulses.items(a.id).filter { $0 != w }) } }
                        }
                        DropRow(title: "Heartbeat", value: heartbeat) { heartbeatMenu(watched) }
                    }
                }
                section("Voice", hint: "Each person teaches \(a.name) their own voice and words.") {
                    callRow
                    knowsRow
                    if settings.oneVoice {
                        Button { controller.go(.settings, settingsTab: .voices) } label: { SetRow("Speaks as", value: "The voice for everyone", symbol: "chevron.right") }.buttonStyle(.plain)
                    } else {
                        DropRow(title: "Speaks as", value: speaker.voice(of: a).label) {
                            Button("Hear it") { speaker.tryOut(speaker.voice(of: a), "Hi, I’m \(a.name). What should I take care of?", id: a.id) }
                            AgentVoicePicker(agent: a, voice: Binding(get: { a.voice }, set: { v in change { $0.voice = v } })).pickerStyle(.inline)
                        }
                    }
                }
                SetCard(fill: DS.well) {
                    DropRow(title: "Model", value: model) { modelMenu }
                    DropRow(title: "Permissions", value: may) { permissionMenu }
                }
                if !a.isChief, !plugin {
                    Button("Remove \(a.name)…") { removing = true }.buttonStyle(QuietText())
                        .confirmationDialog("Remove \(a.name)?", isPresented: $removing) {
                            Button("Remove \(a.name)", role: .destructive) {
                                let id = a.id
                                crew.sessions.filter { $0.agent.id == id && $0.isBusy }.forEach { $0.cancel() }
                                controller.look(at: crew.chief.id)
                                crew.remove(id)
                            }
                        } message: { Text("Its chat, memory and voice go to the Trash.") }
                }
            }
            .padding(.top, 20).padding(.horizontal, 16).padding(.bottom, 14)
        }
        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
        .frame(width: 350)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel("About \(a.name)")
        .onAppear { name = a.name }
        .alert("What should \(a.name) answer to?", isPresented: $typing) {
            TextField("Your own words", text: $words)
            Button("Save") { answer(to: words) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var head: some View {
        HStack(alignment: .center, spacing: 14) {
            AvatarMenu(agent: a, size: 58, phase: Background.shared.phase(of: a.id))
            VStack(alignment: .leading, spacing: 1) {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 20, weight: .medium)).tracking(-0.5).foregroundStyle(DS.ink)
                    .focused($naming).disabled(plugin).help("Click to rename")
                    .onSubmit { naming = false }
                    .onChange(of: naming) { _, on in if !on { crew.rename(a.id, to: name); name = a.name } }
                Text(naming ? crew.problem(withName: name, for: a.id) ?? "Return to save" : a.task.isEmpty ? "Tell \(a.name) what to take care of" : a.task)
                    .font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            RoundButton(symbol: "xmark", label: "Close") { controller.closeOver() }.frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.leading, 4).fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ t: String, hint: String = "", @ViewBuilder _ rows: @escaping () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(DS.ink).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            SetCard(fill: DS.well, content: rows)
            if !hint.isEmpty { Text(hint).font(.system(size: 12)).foregroundStyle(DS.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.leading, 4) }
        }
    }

    // MARK: Heartbeat

    private static func pace(_ m: Int) -> String { m == 0 ? "Off" : m < 60 ? "Every \(m) min" : m == 60 ? "Every hour" : m % 60 == 0 ? "Every \(m / 60) hours" : "Every \(m) min" }

    private var heartbeat: String {
        !beat.enabled ? "Off for everyone" : pulses.looking.contains(a.id) ? "Looking now" : Self.pace(pulses.pulse(a.id).minutes(beat.minutes))
    }

    @ViewBuilder private func heartbeatMenu(_ watched: [String]) -> some View {
        if beat.enabled {
            Picker("Heartbeat", selection: Binding(get: { pulses.pulse(a.id).every ?? -1 }, set: { v in pulses.change(a.id) { $0.every = v < 0 ? nil : v } })) {
                Text("Same as everyone (\(Self.pace(beat.minutes).lowercased()))").tag(-1)
                ForEach([5, 15, 30, 60, 120, 240, 0], id: \.self) { Text(Self.pace($0)).tag($0) }
                if let e = pulses.pulse(a.id).every, ![5, 15, 30, 60, 120, 240, 0].contains(e) { Text(Self.pace(e)).tag(e) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Look now") { let me = a; Task { await pulses.look(me) } }.disabled(watched.isEmpty || !beat.mayAct || pulses.looking.contains(a.id))
        } else {
            Button("Turn on in Settings") { controller.go(.settings) }
        }
    }

    // MARK: Voice

    private var mine: VoiceID.Call? { voices.people.first { $0.id == VoiceID.me }?.calls[a.id] }
    private var call: String { mine?.phrase ?? a.spokenCall }

    private var callRow: some View {
        DropRow(title: "Answers to", value: "“\(call)”") {
            ForEach([a.name, "Hey \(a.name)", "Hello \(a.name)"], id: \.self) { c in
                Button { answer(to: c) } label: { if c == call { Label(c, systemImage: "checkmark") } else { Text(c) } }
            }
            Button("Something else…") { words = call; typing = true }
        }
        .disabled(plugin)
    }

    private var knowsRow: some View {
        let who = voices.whoTaught(a.id)
        return DropRow(title: "Knows the voice of", value: who.isEmpty ? "Nobody yet" : who.map { $0.id == VoiceID.me ? "You" : voices.name(of: $0) }.formatted(.list(type: .and))) {
            Button(mine == nil ? "Teach \(a.name) my voice" : "Teach it again") { Welcome.shared.teach(a) }
            Button("Add someone else…") { Welcome.shared.teach(a, someoneElse: true) }
            if !who.isEmpty { Divider(); Button("Forget these voices") { voices.forget(agent: a.id) } }
        }
        .disabled(plugin)
    }

    private func answer(to c: String) {
        let c = c.trimmingCharacters(in: .whitespacesAndNewlines)
        guard c.contains(where: \.isLetter) else { return }
        crew.setCall(a.id, c); voices.rephrase(c, for: a.id)
        WakeWord.shared.start()
    }

    // MARK: Model and permissions

    private var model: String {
        (a.model.map(SidebarFooter.modelName) ?? "Automatic") + (a.effort.map { ", \($0)" } ?? "")
    }

    @ViewBuilder private var modelMenu: some View {
        Picker("Model", selection: Binding(get: { a.model ?? "" }, set: { v in change { $0.model = v.isEmpty ? nil : v } })) {
            Text("Automatic (\(SidebarFooter.modelName(settings.model)))").tag("")
            ModelOptions(short: true)
        }
        .pickerStyle(.inline).labelsHidden()
        Picker("Effort", selection: Binding(get: { a.effort ?? "" }, set: { v in change { $0.effort = v.isEmpty ? nil : v } })) {
            Text("Automatic").tag("")
            ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0.capitalized).tag($0) }
        }
    }

    private var may: String {
        let t = a.trust.flatMap(TrustMode.init(rawValue:)), own = [t == .askFirst ? "Asks first" : t == .autonomous ? "Full autonomy" : t == .dryRun ? "Only looks" : nil, a.sandbox == nil ? nil : "own sandbox", a.privateMemory ? "private" : nil].compactMap { $0 }
        return own.isEmpty ? "Same as everyone" : own.joined(separator: ", ").firstUppercased
    }

    @ViewBuilder private var permissionMenu: some View {
        Picker("Autonomy", selection: Binding(get: { a.trust ?? "" }, set: { v in change { $0.trust = v.isEmpty ? nil : v } })) {
            Text("Same as everyone").tag("")
            ForEach(TrustMode.allCases) { Text($0.label).tag($0.rawValue) }
        }
        .pickerStyle(.inline).labelsHidden()
        Picker("Shell sandbox", selection: Binding(get: { a.sandbox ?? "" }, set: { v in change { $0.sandbox = v.isEmpty ? nil : v } })) {
            Text("Same as everyone").tag("")
            ForEach(Sandbox.Level.allCases) { Text($0.label.components(separatedBy: " —").first ?? $0.rawValue).tag($0.rawValue) }
        }
        Toggle("Keep its memory private", isOn: Binding(get: { a.privateMemory }, set: { crew.setPrivateMemory(a.id, $0) }))
        Button("Open \(a.name)’s folder") { crew.openFolder(a.id) }
    }

    private func change(_ edit: (inout AgentProfile) -> Void) { crew.choose(a.id, edit) }
}

/// A settings row whose value opens a menu.
struct DropRow<Items: View>: View {
    var title: String
    var value: String
    @ViewBuilder var items: () -> Items
    var body: some View {
        Menu(content: items) { SetRow(title, value: value, symbol: "chevron.down") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("\(title): \(value)")
    }
}

/// A quiet word that can be clicked.
struct QuietText: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink2)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? DS.well : .clear))
            .contentShape(Rectangle()).onHover { hover = $0 }.opacity(c.isPressed ? 0.6 : 1)
    }
}
