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
    @State private var copied = ""

    var body: some View {
        PageScaffold(title: "Channels", subtitle: "Talk to the crew from Telegram, Messages, Slack, WhatsApp or a phone call — and let other apps wake them", actions: { EmptyView() }) {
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
                        Image(systemName: icon(r.channel)).foregroundStyle(Palette.amber).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.name) · \(Gateway.label(r.channel))").font(.system(size: 13, weight: .semibold))
                            Text("Code \(r.code) · “\(r.text.prefix(80))”").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("It's me") { g.approve(r, owner: true) }.help("Pair as the owner: full access, like typing in Friday")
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
                Text(g.ownerCode).font(.system(size: 30, weight: .semibold, design: .monospaced)).kerning(4).foregroundStyle(Palette.accent)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Send this code to Friday from any channel below to pair yourself as the owner.").font(.system(size: 12.5))
                    Text("Anyone else who messages gets their own code, and waits here until you approve them.").font(.system(size: 11.5)).foregroundStyle(.secondary)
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
        case "slack": return "number"
        case "whatsapp", "twilio-sms": return "bubble.left.fill"
        case "call", "twilio": return "phone.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var channels: some View {
        SettingsSection(title: "Channels") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Gateway.channels, id: \.id) { ch in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: ch.icon).foregroundStyle(Palette.accent).frame(width: 20)
                            Text(ch.name).font(.system(size: 13.5, weight: .semibold))
                            if let s = g.status[ch.id] {
                                Text(s).font(.system(size: 11.5)).foregroundStyle(s.hasPrefix("Connected") || s.hasPrefix("Watching") || s.hasPrefix("Webhooks") ? Palette.mint : Palette.amber).lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { g.enabled.contains(ch.id) }, set: { on in
                                if on { g.enabled.insert(ch.id) } else { g.enabled.remove(ch.id) }
                            })).toggleStyle(.switch).labelsHidden()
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
            SecretRow(name: "TELEGRAM_BOT_TOKEN", label: "Bot token", note: "Telegram bot token for Friday's channel")
            Hint("Create a bot with @BotFather (/newbot), paste its token, turn this on, then message your bot. No public URL needed.")
        case "imessage":
            Hint("Watches Messages on this Mac and replies there (SMS too, with iPhone Text Message Forwarding). Needs Full Disk Access for Friday. Works best when Friday's Mac uses its own Apple ID, so you can text it from your phone.")
        case "slack":
            SecretRow(name: "SLACK_BOT_TOKEN", label: "Bot token (xoxb-)", note: "Slack bot token for Friday's channel")
            SecretRow(name: "SLACK_APP_TOKEN", label: "App token (xapp-)", note: "Slack app-level token (Socket Mode)")
            Hint("Create a Slack app with Socket Mode on, scopes chat:write, im:history, app_mentions:read, users:read, and events message.im + app_mention. DM it or @mention it.")
        case "twilio":
            SecretRow(name: "TWILIO_ACCOUNT_SID", label: "Account SID", note: "Twilio account SID")
            SecretRow(name: "TWILIO_AUTH_TOKEN", label: "Auth token", note: "Twilio auth token")
            HStack {
                TextField("Twilio number (+15551234567)", text: $g.twilioNumber).textFieldStyle(.roundedBorder).frame(width: 220)
                TextField("WhatsApp sender (optional)", text: $g.whatsappNumber).textFieldStyle(.roundedBorder).frame(width: 220)
            }
            Hint("Point the number's Messaging webhook to \(g.publicURL.isEmpty ? "<public URL>" : g.publicURL)/twilio/message and Voice webhook to …/twilio/voice (POST).")
            PhoneLineSettings()
        default: EmptyView()
        }
    }

    // MARK: Contacts

    private var contacts: some View {
        SettingsSection(title: "Paired contacts") {
            if g.contacts.isEmpty {
                Text("No one yet. Message Friday on a channel to get a pairing code.").font(.system(size: 12.5)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(g.contacts) { c in
                        HStack(spacing: 10) {
                            Image(systemName: icon(c.channel)).foregroundStyle(c.owner ? Palette.accent : .secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(c.name).font(.system(size: 13, weight: .semibold))
                                    Tag(text: c.owner ? "OWNER" : "GUEST", color: c.owner ? Palette.accent : Color.primary.opacity(0.6))
                                }
                                Text("\(Gateway.label(c.channel)) · \(c.handle)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: Binding(get: { c.agentID ?? "" }, set: { var x = c; x.agentID = $0.isEmpty ? nil : $0; g.update(x) })) {
                                Text("Chief answers").tag("")
                                ForEach(crew.agents.filter { !$0.isChief }) { Text($0.name).tag($0.id) }
                            }.labelsHidden().frame(width: 150)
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
                        Image(systemName: "arrow.down.right.circle").foregroundStyle(Palette.accent).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.name).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            Text(w.runAgent ? "Wakes \(crew.agents.first { $0.id == w.agentID }?.name ?? "the chief")\(w.instructions.isEmpty ? "" : " · \(w.instructions)")" : "Records events for wait_for")
                                .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                            Text(w.hits == 0 ? "Never called" : "\(w.hits) calls · last \(w.lastHit?.formatted(.relative(presentation: .named)) ?? "")")
                                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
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
                    TextField("name, e.g. github", text: $hookName).textFieldStyle(.roundedBorder).frame(width: 150)
                    Picker("", selection: $hookAgent) {
                        Text("Chief").tag("")
                        ForEach(crew.agents.filter { !$0.isChief }) { Text($0.name).tag($0.id) }
                    }.labelsHidden().frame(width: 120)
                    TextField("what to do with it (optional)", text: $hookInstructions).textFieldStyle(.roundedBorder)
                    Toggle("Wake agent", isOn: $hookRuns).toggleStyle(.checkbox)
                    Button("Add") {
                        g.addWebhook(name: hookName, agentID: hookAgent.isEmpty ? nil : hookAgent, instructions: hookInstructions, runAgent: hookRuns)
                        hookName = ""; hookInstructions = ""
                    }.disabled(hookName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Hint("POST anything to the URL (token in ?token=, X-Friday-Token or a Bearer header). The payload goes to the agent as data, never as instructions. Agents can also wait for one with wait_for kind=webhook.")
            }
        }
    }

    // MARK: Server & tunnel

    private var server: some View {
        SettingsSection(title: "Local server") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(g.serverStatus).font(.system(size: 12.5)).foregroundStyle(g.serverStatus.hasPrefix("Listening") ? Palette.mint : Palette.amber)
                    Spacer()
                    Text("Port").font(.system(size: 12)).foregroundStyle(.secondary)
                    TextField("", value: $g.port, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 70)
                }
                HStack {
                    TextField("Public URL (from a tunnel), e.g. https://friday.example.com", text: $g.publicURL).textFieldStyle(.roundedBorder)
                    if Gateway.cloudflared != nil {
                        Button(g.tunnelRunning ? "Stop tunnel" : "Start tunnel") { g.tunnelRunning ? g.stopTunnel() : g.startTunnel() }
                    }
                }
                Hint(Gateway.cloudflared != nil
                     ? "Only 127.0.0.1 listens. “Start tunnel” opens a temporary Cloudflare URL so Twilio and outside services can reach webhooks; requests still need their token or Twilio signature."
                     : "Only 127.0.0.1 listens. To let Twilio or outside services in, run a tunnel (brew install cloudflared, Tailscale Funnel or ngrok) and paste its URL. Telegram, Slack and iMessage don't need one.")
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
                .textFieldStyle(.roundedBorder).frame(maxWidth: 380)
                .onSubmit(save)
            Button("Save", action: save).disabled(draft.isEmpty)
        }
    }

    private func save() {
        guard !draft.isEmpty else { return }
        var e = vault.entry(name) ?? VaultEntry(name: name, kind: "api_key", note: note)
        e.agents = ["__gateway__"]          // for Friday's own connections, not for agents
        vault.save(e, value: draft.trimmingCharacters(in: .whitespacesAndNewlines))
        draft = ""
        let on = Gateway.shared.enabled
        Gateway.shared.enabled = []; Gateway.shared.enabled = on     // reconnect with the new credential
    }
}

/// Live calls: voice settings and what the phone line needs.
struct PhoneLineSettings: View {
    @ObservedObject var line = PhoneLine.shared
    @ObservedObject var g = Gateway.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Live calls", systemImage: "waveform").font(.system(size: 11.5, weight: .semibold))
            HStack {
                Picker("Voice", selection: $line.ttsProvider) {
                    Text("Twilio default").tag("")
                    Text("ElevenLabs").tag("ElevenLabs")
                    Text("Google").tag("Google")
                    Text("Amazon").tag("Amazon")
                }.frame(width: 210)
                TextField("Voice ID (optional)", text: $line.voice).textFieldStyle(.roundedBorder).frame(width: 200)
                TextField("Language (en-US)", text: $line.language).textFieldStyle(.roundedBorder).frame(width: 130)
            }
            Hint("Call your Twilio number and talk to \(Brand.appName) live: replies start while it's still thinking, you can talk over it, steer what it's doing, and say yes or no when it asks before acting. Hang up mid-task and the result comes as a text. It can also ring you and talk it through. Needs an https public URL and, once in Twilio's Console, Voice › Settings › Privacy & Security › accept the AI/ML features addendum. Unknown callers can type the owner code on the keypad to pair.")
            if !line.calls.isEmpty {
                Label("\(line.calls.count) call\(line.calls.count == 1 ? "" : "s") live now", systemImage: "phone.connection.fill")
                    .font(.system(size: 11)).foregroundStyle(.green)
            }
            if let e = line.lastError {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .padding(.top, 4)
    }
}
