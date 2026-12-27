import SwiftUI

/// Reach the crew from your phone and other apps: messaging channels with pairing codes, and incoming webhooks.
struct ChannelsPage: View {
    @ObservedObject var g = Gateway.shared
    @ObservedObject var crew = Crew.shared
    @ObservedObject var vault = Vault.shared
    @State private var hookName = ""
    @State private var hookAgent = ""
    @State private var hookInstructions = ""
    @State private var hookRuns = true
    @State private var hookError = ""
    @State private var copied = ""

    var body: some View {
        PageScaffold(title: "Channels", subtitle: "Talk to your agents from Telegram or Messages, and let other apps wake them", actions: { EmptyView() }) {
            if !g.pending.isEmpty { pairing }
            pairOwner
            channels
            contacts
            webhooks
            server
        }
    }

    // MARK: Pairing

    private var pairing: some View {
        SettingsSection(title: "Waiting for approval") {
            VStack(spacing: 0) {
                ForEach(g.pending) { r in
                    HStack(spacing: 10) {
                        Image(systemName: icon(r.channel)).foregroundStyle(DS.amber).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.name) · \(Gateway.label(r.channel))").font(.system(size: 13, weight: .medium))
                            Text("Code \(r.code) · “\(r.text.prefix(80))”").font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(1)
                        }
                        Spacer()
                        Button("It's me") { g.approve(r, owner: true) }.help("Pair as the owner: full access, like typing in SquadDive")
                        Button("Guest") { g.approve(r, owner: false) }.help("Pair as a guest: asks you before acting, strict sandbox, no access to your vault or private memory")
                        Button(role: .destructive) { g.deny(r) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Deny this request")
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var pairOwner: some View {
        SettingsSection(title: "Pair your phone") {
            HStack(spacing: 16) {
                Text(g.ownerCode).font(.system(size: 30, weight: .medium, design: .monospaced)).kerning(3).monospacedDigit().foregroundStyle(DS.ink)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Send this code to SquadDive from any channel below to pair yourself as the owner.").font(.system(size: 12.5))
                    Text("Anyone else who messages gets their own code, and waits here until you approve them.").font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                }
                Spacer()
                Button { g.rotateOwnerCode() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("New code")
            }
        }
    }

    // MARK: Channels

    private func icon(_ ch: String) -> String {
        switch ch {
        case "telegram": return "paperplane.fill"
        case "imessage", "sms": return "message.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var channels: some View {
        SettingsSection(title: "Channels") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Gateway.channels, id: \.id) { ch in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: ch.icon).foregroundStyle(DS.accent).frame(width: 20)
                            Text(ch.name).font(.system(size: 13.5, weight: .medium))
                            if let s = g.status[ch.id] {
                                Text(s).font(.system(size: 11.5)).foregroundStyle(s.hasPrefix("Connected") || s.hasPrefix("Watching") ? DS.green : DS.amber).lineLimit(1)
                            }
                            Spacer()
                            Toggle(ch.name, isOn: Binding(get: { g.enabled.contains(ch.id) }, set: { on in
                                if on { g.enabled.insert(ch.id) } else { g.enabled.remove(ch.id) }
                            })).toggleStyle(SquadSwitch(alone: true))
                        }
                        setup(ch.id).padding(.leading, 30)
                    }
                    if ch.id != Gateway.channels.last?.id { Divider().opacity(0.4) }
                }
            }
        }
    }

    @ViewBuilder private func setup(_ id: String) -> some View {
        switch id {
        case "telegram":
            SecretRow(name: "TELEGRAM_BOT_TOKEN", label: "Bot token", note: "Telegram bot token for SquadDive's channel")
            Hint("Create a bot with @BotFather (/newbot), paste its token, turn this on, then message your bot. No public URL needed.")
        case "imessage":
            Hint("Watches Messages on this Mac and replies there (SMS too, with iPhone Text Message Forwarding). Needs Full Disk Access for SquadDive. Works best when SquadDive's Mac uses its own Apple ID, so you can text it from your phone.")
        default: EmptyView()
        }
    }

    // MARK: Contacts

    private var contacts: some View {
        SettingsSection(title: "Paired contacts") {
            if g.contacts.isEmpty {
                Text("No one yet. Message SquadDive on a channel to get a pairing code.").font(.system(size: 12.5)).foregroundStyle(DS.ink2)
            } else {
                VStack(spacing: 0) {
                    ForEach(g.contacts) { c in
                        HStack(spacing: 10) {
                            Image(systemName: icon(c.channel)).foregroundStyle(c.owner ? DS.accent : .secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(c.name).font(.system(size: 13, weight: .medium))
                                    Tag(text: c.owner ? "OWNER" : "GUEST", color: c.owner ? DS.accent : Color.primary.opacity(0.6))
                                }
                                Text("\(Gateway.label(c.channel)) · \(c.handle)").font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                            }
                            Spacer()
                            Picker("Who answers \(c.name)", selection: Binding(get: { c.agentID ?? "" }, set: { var x = c; x.agentID = $0.isEmpty ? nil : $0; g.update(x) })) {
                                Text("Chief answers").tag("")
                                ForEach(crew.agents.filter { !$0.isChief }) { Text($0.name).tag($0.id) }
                            }.pill()
                            Button(role: .destructive) { g.remove(c) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove this contact")
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    // MARK: Webhooks

    private var webhooks: some View {
        SettingsSection(title: "Incoming webhooks") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(g.webhooks) { w in
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.right.circle").foregroundStyle(DS.accent).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.name).font(.system(size: 13, weight: .medium, design: .monospaced))
                            Text(w.runAgent ? "Wakes \(crew.agents.first { $0.id == w.agentID }?.name ?? "the chief")\(w.instructions.isEmpty ? "" : " · \(w.instructions)")" : "Records events for wait_for")
                                .font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(1)
                            Text(w.hits == 0 ? "Never called" : "\(w.hits) calls · last \(w.lastHit?.formatted(.relative(presentation: .named)) ?? "")")
                                .font(.system(size: 10.5)).foregroundStyle(DS.ink3)
                        }
                        Spacer()
                        Button(copied == w.name ? "Copied" : "Copy URL") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(g.webhookURL(w), forType: .string)
                            copied = w.name
                        }
                        Button(role: .destructive) { g.removeWebhook(w) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete this webhook")
                    }
                }
                HStack {
                    TextField("name, e.g. github", text: $hookName).textFieldStyle(.tile).frame(width: 150)
                    Picker("Who it wakes", selection: $hookAgent) {
                        Text(crew.chief.name).tag("")
                        ForEach(crew.agents.filter { !$0.isChief }) { Text($0.name).tag($0.id) }
                    }.pill()
                    TextField("what to do with it (optional)", text: $hookInstructions).textFieldStyle(.tile)
                    Toggle("Wake agent", isOn: $hookRuns).toggleStyle(.checkbox)
                    Button("Add") {
                        hookError = g.addWebhook(name: hookName, agentID: hookAgent.isEmpty ? nil : hookAgent, instructions: hookInstructions, runAgent: hookRuns) ?? ""
                        if hookError.isEmpty { hookName = ""; hookInstructions = "" }
                    }.disabled(hookName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !hookError.isEmpty { Text(hookError).font(.system(size: 12.5)).foregroundStyle(DS.amber) }
                Hint("POST anything to the URL (token in ?token=, X-SquadDive-Token or a Bearer header). The payload goes to the agent as data, never as instructions. Agents can also wait for one with wait_for kind=webhook.")
            }
        }
    }

    // MARK: Server & tunnel

    private var server: some View {
        SettingsSection(title: "Local server") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(g.serverStatus).font(.system(size: 12.5)).foregroundStyle(g.serverStatus.hasPrefix("Listening") ? DS.green : DS.amber)
                    Spacer()
                    Text("Port").font(.system(size: 12)).foregroundStyle(DS.ink2)
                    TextField("Port", value: $g.port, format: .number.grouping(.never)).textFieldStyle(.tile).frame(width: 70)
                }
                HStack {
                    TextField("Public URL (from a tunnel), e.g. https://squaddive.example.com", text: $g.publicURL).textFieldStyle(.tile)
                    if Gateway.cloudflared != nil {
                        Button(g.tunnelRunning ? "Stop tunnel" : "Start tunnel") { g.tunnelRunning ? g.stopTunnel() : g.startTunnel() }
                    }
                }
                if !g.tunnelURL.isEmpty { Text("Open at \(g.tunnelURL) until the tunnel stops").font(.system(size: 12.5)).foregroundStyle(DS.green).textSelection(.enabled) }
                Hint(Gateway.cloudflared != nil
                     ? "Only 127.0.0.1 listens. “Start tunnel” opens a temporary Cloudflare URL so outside services can reach your webhooks; requests still need their token."
                     : "Only 127.0.0.1 listens. To let outside services in, run a tunnel (brew install cloudflared, Tailscale Funnel or ngrok) and paste its URL. Telegram and Messages don't need one.")
            }
        }
    }
}

/// Stores a channel credential in the Vault (never shown again; agents can't read it).
struct SecretRow: View {
    let name: String
    let label: String
    let note: String
    @ObservedObject var vault = Vault.shared
    @State private var draft = ""

    var body: some View {
        HStack {
            SecureField(vault.entry(name) != nil ? "\(label) saved in the Vault ✓ (paste to replace)" : label, text: $draft)
                .textFieldStyle(.tile).frame(maxWidth: 380)
                .onSubmit(save)
            Button("Save", action: save).disabled(draft.isEmpty)
        }
    }

    private func save() {
        guard !draft.isEmpty else { return }
        var e = vault.entry(name) ?? VaultEntry(name: name, kind: "api_key", note: note)
        e.agents = ["__gateway__"]          // for SquadDive's own connections, not for agents
        vault.save(e, value: draft.trimmingCharacters(in: .whitespacesAndNewlines))
        draft = ""
        let on = Gateway.shared.enabled
        Gateway.shared.enabled = []; Gateway.shared.enabled = on     // reconnect with the new credential
    }
}
