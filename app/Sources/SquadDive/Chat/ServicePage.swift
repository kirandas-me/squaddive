import AppKit
import SwiftUI

/// One service: connecting it, its accounts, and what agents may do there.
struct ServicePage: View {
    let id: String
    var back: () -> Void
    @ObservedObject private var ext = Extensions.shared
    @ObservedObject private var hub = MCPHub.shared
    @ObservedObject private var connections = Connections.shared
    @ObservedObject private var google = GoogleAccount.shared
    /// The key or app form is open to add another account, or to replace the key of `again`.
    @State private var form = false
    @State private var again: Connections.Account?

    private var service: Connections.Service {
        connections.service(id) ?? .init(id: id, connector: Connector.find(id), accounts: [])
    }

    var body: some View {
        let s = service, c = s.connector, step = connections.steps[id]
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                BackButton(title: "Connectors", back: back)
                DetailHeader(title: s.name, line: c?.line ?? address(s)) {
                    if let c { Logo(c, size: 56) } else { Logo(name: s.name, size: 56) }
                } actions: {
                    if let c, !connections.busy(id), !showsForm(c, s) {
                        Button(s.accounts.isEmpty ? "Connect" : "Add account") { start(c, s) }
                            .buttonStyle(.pill(s.accounts.isEmpty ? .primary : .secondary))
                            .opacity(s.accounts.isEmpty || c.manyAccounts ? 1 : 0).disabled(!s.accounts.isEmpty && !c.manyAccounts)
                    }
                }
            }
            if c == nil, let own = s.accounts.first(where: { $0.servers[0].isRemote }) {
                let stand = Connector.standIn(for: own.servers[0])
                if let step { ConnectingCard(connector: stand, step: step, retry: { Task { await connections.connect(stand, again: own) } }) }
                if form, !connections.busy(id) { setup(stand, s) }
            }
            if let c {
                if let step { ConnectingCard(connector: c, step: step, retry: { start(c, s) }) }
                if s.accounts.isEmpty, !connections.busy(id), let before = c.before {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle").font(.system(size: 13)).foregroundStyle(DS.ink2)
                        Text(before).text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
                    }.board(padding: 14, radius: 14)
                }
                if s.accounts.isEmpty, step == nil, c.before == nil, !showsForm(c, s) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: c.auth == .open ? "bolt" : "lock").font(.system(size: 13)).foregroundStyle(DS.ink2)
                        Text(c.auth == .open ? "Connects right away, with nothing to sign in to. Every agent can use it, and you decide what they may do."
                             : "You sign in at \(c.name) in your browser. Every agent can then use it, and you decide what they may do. The sign-in stays in your Mac's Keychain.")
                            .text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
                    }.board(padding: 14, radius: 14)
                }
                if showsForm(c, s), !connections.busy(id) { setup(c, s) }
            }
            if !s.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(s.accounts.count > 1 ? "Accounts" : "Account")
                    VStack(spacing: 6) {
                        ForEach(s.accounts) { a in
                            AccountRow(account: a, service: s, hub: hub) {
                                connections.clear(id)
                                if Connections.usesKey(a.servers[0]) { withAnimation(Motion.soft) { again = a; form = true } }
                                else { Task { await connections.connect(c ?? .standIn(for: a.servers[0]), again: a) } }
                            }
                            .transition(.rise)
                        }
                    }
                }
                ToolRules(service: s, hub: hub)
            }
            about(s)
        }
        .animation(Motion.soft, value: s.accounts.map(\.id))
    }

    private func setup(_ c: Connector, _ s: Connections.Service) -> some View {
        SetupForm(connector: c, again: again, cancel: s.accounts.isEmpty ? nil : { withAnimation(Motion.soft) { form = false; again = nil } }) { key, own in
            let target = again
            withAnimation(Motion.soft) { form = false; again = nil }
            Task { if await connections.connect(c, key: key, own: own, again: target) != nil { withAnimation(Motion.soft) { form = true; again = target } } }
        }
        .transition(.rise)
    }

    private func showsForm(_ c: Connector, _ s: Connections.Service) -> Bool {
        if form { return true }
        guard s.accounts.isEmpty else { return false }
        switch c.auth {
        case .key: return true
        case .ownApp: return MCPAuth.client(for: c.url ?? "") == nil
        case .google: return !google.configured
        case .browser, .open: return false
        }
    }

    private func start(_ c: Connector, _ s: Connections.Service) {
        connections.clear(id)
        if case .key = c.auth { withAnimation(Motion.soft) { form = true }; return }
        Task {
            await connections.connect(c)
            // A refused app ID is worth another look at the form.
            if case .failed = connections.steps[id], case .ownApp = c.auth { withAnimation(Motion.soft) { form = true } }
        }
    }

    private func address(_ s: Connections.Service) -> String {
        guard let x = s.accounts.first?.servers.first else { return "" }
        return x.url ?? ([x.command ?? ""] + x.args).joined(separator: " ")
    }

    @ViewBuilder private func about(_ s: Connections.Service) -> some View {
        if let c = s.connector {
            HStack(spacing: 14) {
                if let u = URL(string: c.site) { Link(destination: u) { Label(c.host, systemImage: "arrow.up.right") }.buttonStyle(.pill(.quiet, small: true)).padding(.leading, -10) }
                if case .browser = c.auth, s.accounts.isEmpty, !form, !connections.busy(id) {
                    Button("Use a key instead") { withAnimation(Motion.soft) { form = true } }.buttonStyle(.pill(.quiet, small: true))
                }
                if s.accounts.isEmpty, case .ownApp = c.auth, !showsForm(c, s) {
                    Button("Use a different app") { withAnimation(Motion.soft) { form = true } }.buttonStyle(.pill(.quiet, small: true))
                }
                if c.auth == .google, google.configured, !form {
                    Button("Use a different Google client") { withAnimation(Motion.soft) { form = true } }.buttonStyle(.pill(.quiet, small: true))
                }
                Spacer()
                Text(c.command.isEmpty ? "Runs at \(c.auth == .google ? "Google" : URL(string: c.url ?? "")?.host ?? c.host)" : "Runs on this Mac").text(.caption, DS.ink3)
            }
        }
    }
}

extension Connector {
    /// Services with nothing to sign in to have no second account either.
    var manyAccounts: Bool { auth != .open }
}

// MARK: - Connecting

/// What's going on while a service connects: the two logos with light running between them, and what to do next.
struct ConnectingCard: View {
    let connector: Connector
    let step: Connections.Step
    var retry: () -> Void
    @State private var copied = false

    var body: some View {
        let failed: String? = { if case .failed(let why) = step { return why }; return nil }()
        let shape = RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous)
        HStack(spacing: 18) {
            Link_(connector: connector, running: failed == nil)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).text(.headline).contentTransition(.opacity)
                Text(failed ?? detail).text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if case .browser(let url) = step {
                    Button(copied ? "Copied" : "Copy link") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                    }.help("Open it in another browser or a private window to sign in to a different account")
                    Button("Open again") { NSWorkspace.shared.open(url) }
                }
                if failed == nil { Button("Cancel") { Connections.shared.cancel(connector.id) } }
                else {
                    Button("Dismiss") { Connections.shared.clear(connector.id) }
                    if connector.readyToConnect || connector.before != nil { Button("Try again", action: retry) }
                }
            }
            .buttonStyle(.pill(.secondary, small: true))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clearGlass(shape)
        .overlay(BorderBeam(shape: shape, intensity: failed == nil ? 0.7 : 0, speed: 0.3).allowsHitTesting(false))
        .transition(.rise)
        .animation(Motion.soft, value: step)
    }

    private var title: String {
        switch step {
        case .starting: return "Getting ready"
        case .browser: return "Finish in your browser"
        case .checking: return "Connecting"
        case .failed: return "\(connector.name) isn't connected"
        }
    }

    private var detail: String {
        switch step {
        case .browser: return "Sign in to \(connector.name) and allow access. You can keep working; it connects by itself."
        case .checking: return "Checking that \(connector.name) answers."
        default: return "Asking \(connector.name) how to sign in."
        }
    }

    /// SquadDive's mark and the service's logo, joined by three dots.
    private struct Link_: View {
        let connector: Connector
        let running: Bool
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                TimelineView(.animation(paused: !running || still)) { t in
                    let now = t.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { i in
                            let wave = running && !still ? max(0, sin(now * 4 - Double(i) * 0.9)) : 0
                            Circle().fill(running ? DS.accent : DS.ink3).frame(width: 4, height: 4).opacity(0.3 + 0.7 * wave)
                        }
                    }
                }
                Logo(connector, size: 36)
            }
        }
    }
}

/// What a service needs before it can connect: a key, an app made there, or Google's client.
struct SetupForm: View {
    let connector: Connector
    var again: Connections.Account?
    var cancel: (() -> Void)?
    var connect: (_ key: String?, _ own: MCPAuth.Client?) -> Void
    @State private var key = ""
    @State private var clientID = ""
    @State private var secret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch connector.auth {
            case .key(let name, let page): keyForm(name, page)
            case .ownApp(let page, let steps): appForm(page, steps, redirect: MCPAuth.redirectURI)
            case .google: googleForm
            case .browser, .open: keyForm("API key", connector.site)
            }
        }
        .board(padding: 20)
    }

    private func keyForm(_ name: String, _ page: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(again == nil ? "Connect with a key" : "Replace the key\(again?.label.map { " for \($0)" } ?? "")").text(.headline)
                Text(known(name)).text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            SecureField(name, text: $key).textFieldStyle(.tile).onSubmit(submitKey)
            HStack(spacing: 8) {
                Button("Get one from \(connector.name)") { if let u = URL(string: page) { NSWorkspace.shared.open(u) } }.buttonStyle(.pill)
                Spacer()
                buttons(ready: !trimmed(key).isEmpty, submitKey)
            }
        }
    }

    private func known(_ name: String) -> String {
        if case .key = connector.auth { return "\(connector.name) connects with a \(name.prefix(3) == "API" ? name : name.lowercased()) from your account. It's kept in your Mac's Keychain." }
        return "Some services take a key from your account instead of a sign-in. It's kept in your Mac's Keychain."
    }

    private func submitKey() { let k = trimmed(key); if !k.isEmpty { key = ""; connect(k, nil) } }

    private func appForm(_ page: String, _ steps: [String], redirect: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up \(connector.name) once").text(.headline)
                Text("\(connector.name) only lets apps in that you've added yourself. It takes a few minutes, and after that you just sign in.")
                    .text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) { ForEach(Array(steps.enumerated()), id: \.offset) { StepLine(number: $0.offset + 1, text: $0.element) } }
            CopyLine(title: "Redirect URL", value: redirect)
            fields
            HStack(spacing: 8) {
                Button("Open \(connector.name)") { if let u = URL(string: page) { NSWorkspace.shared.open(u) } }.buttonStyle(.pill)
                Spacer()
                buttons(ready: !trimmed(clientID).isEmpty) {
                    connect(nil, .init(id: trimmed(clientID), secret: trimmed(secret).isEmpty ? nil : trimmed(secret), method: "", redirect: redirect, own: true))
                    secret = ""
                }
            }
        }
    }

    private var googleForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up Google once").text(.headline)
                Text("Google only lets apps in that you've added yourself. It's free, takes about two minutes, and covers every Google account you add.")
                    .text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                StepLine(number: 1, text: "Open Google's setup page, and pick or create a project.")
                StepLine(number: 2, text: "Choose Web application, keep “Use this client for an AI-powered agent” ticked, and add the redirect URL below.")
                StepLine(number: 3, text: "Accept and continue, then copy the Client ID and Client secret it shows.")
            }
            CopyLine(title: "Redirect URL", value: GoogleAccount.redirectURI)
            fields
            HStack(spacing: 8) {
                Button("Open Google setup") { NSWorkspace.shared.open(URL(string: GoogleAccount.setupURL)!) }.buttonStyle(.pill)
                Button("Turn on its APIs") { NSWorkspace.shared.open(URL(string: GoogleAccount.enableAPIsURL)!) }.buttonStyle(.pill(.quiet))
                    .help("Only needed if Google later says an API is disabled")
                Spacer()
                buttons(ready: !trimmed(clientID).isEmpty && (!trimmed(secret).isEmpty || GoogleAccount.shared.hasSecret)) {
                    GoogleAccount.shared.clientID = trimmed(clientID)
                    if !trimmed(secret).isEmpty { GoogleAccount.shared.setSecret(secret); secret = "" }
                    connect(nil, nil)
                }
            }
        }
        .onAppear { clientID = GoogleAccount.shared.clientID }
    }

    private var fields: some View {
        HStack(spacing: 8) {
            TextField("Client ID", text: $clientID).textFieldStyle(.tile)
            SecureField("Client secret", text: $secret).textFieldStyle(.tile)
        }
    }

    @ViewBuilder private func buttons(ready: Bool, _ go: @escaping () -> Void) -> some View {
        if let cancel { Button("Cancel", action: cancel).buttonStyle(.pill(.quiet)) }
        Button(again == nil ? "Connect" : "Save", action: go).buttonStyle(.pill(.primary)).disabled(!ready)
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct StepLine: View {
    var number: Int
    var text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.ink2).frame(width: 20, height: 20)
                .background(Circle().fill(DS.ink.opacity(0.07)))
            Text(text).text(.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CopyLine: View {
    var title: String
    var value: String
    @State private var copied = false
    var body: some View {
        HStack(spacing: 10) {
            Text(title).text(.caption)
            Text(value).text(.mono).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
                withAnimation(Motion.snap) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation(Motion.snap) { copied = false } }
            } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace)) }
                .buttonStyle(.icon(24)).accessibilityLabel("Copy \(title)")
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 34)
        .well(radius: 10)
    }
}

// MARK: - Accounts

struct AccountRow: View {
    let account: Connections.Account
    let service: Connections.Service
    @ObservedObject var hub: MCPHub
    var signIn: () -> Void
    @State private var renaming = false
    @State private var name = ""
    @State private var leaving = false
    @FocusState private var focused: Bool

    var body: some View {
        let health = Health(account, hub), key = Connections.usesKey(account.servers[0])
        let signs = service.connector.map { $0.auth != .open } ?? (account.servers[0].isRemote && (key || health.color == DS.amber || MCPAuth.token(for: account.id) != nil))
        HStack(spacing: 12) {
            StatusDot(color: health.color, pulse: health.working)
            VStack(alignment: .leading, spacing: 2) {
                if renaming {
                    TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 13, weight: .medium)).focused($focused)
                        .onSubmit(save).onExitCommand { renaming = false }
                        .onChange(of: focused) { _, on in if !on { save() } }
                } else {
                    Text(account.label ?? (service.accounts.count > 1 ? account.id : service.name)).text(.bodyMedium).lineLimit(1)
                }
                Text(health.line).text(.caption, health.color == DS.amber || health.color == DS.red ? health.color : DS.ink2).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            if let plugin = account.plugin { Text("From the \(plugin) plugin").text(.caption, DS.ink3) } else {
                if health.color == DS.amber, signs { Button(key ? "Replace key" : "Sign in", action: signIn).buttonStyle(.pill(.secondary, small: true)) }
                if health.color == DS.red { Button("Try again") { account.names.forEach(hub.reconnect) }.buttonStyle(.pill(.secondary, small: true)) }
                Toggle("On", isOn: Binding(get: { account.on }, set: { Connections.shared.set(account, on: $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).help(account.on ? "Agents can use it" : "Agents can't use it")
                Menu {
                    if signs { Button(key ? "Replace key…" : "Sign in again", action: signIn) }
                    Button("Rename…") { name = account.label ?? ""; renaming = true; focused = true }
                    if let c = service.connector, c.auth == .google { Button("Manage at Google") { NSWorkspace.shared.open(URL(string: "https://myaccount.google.com/connections")!) } }
                    Divider()
                    Button("Disconnect…", role: .destructive) { leaving = true }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.icon(26)).fixedSize().accessibilityLabel("More")
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 11)
        .tile(radius: 14)
        .confirmationDialog("Disconnect \(account.label ?? service.name)?", isPresented: $leaving) {
            Button("Disconnect", role: .destructive) { Connections.shared.disconnect(account) }
        } message: { Text("Agents can't use it any more, and its sign-in is removed from this Mac. Nothing changes in \(service.name) itself.") }
    }

    private func save() {
        guard renaming else { return }
        renaming = false
        Connections.shared.rename(account, to: name)
    }
}

// MARK: - What agents may do

/// Every tool of a service, in groups, each with what agents may do: follow the trust setting, always, ask first, or never.
struct ToolRules: View {
    let service: Connections.Service
    @ObservedObject var hub: MCPHub
    @State private var opened: Set<String> = []

    struct Group: Identifiable {
        var id: String { title }
        var title: String, logo: String?
        var tools: [MCPClient.Tool]
    }

    private var groups: [Group] {
        let first = service.accounts.first { a in a.servers.contains { hub.clients[$0.name]?.tools.isEmpty == false } }
        guard let first else { return [] }
        if service.connector?.auth == .google {
            return zip(GoogleAccount.services, first.servers.sorted { a, b in order(a.name) < order(b.name) }).compactMap { s, _ in
                let tools = hub.clients[GoogleAccount.name(s, GoogleAccount.slot(of: first.id))]?.tools ?? []
                return tools.isEmpty ? nil : Group(title: s.title, logo: s.name, tools: tools)
            }
        }
        let tools = first.servers.flatMap { hub.clients[$0.name]?.tools ?? [] }
        guard tools.contains(where: \.readOnly) else { return [Group(title: "Tools", logo: nil, tools: tools)] }
        return [Group(title: "Looks things up", logo: nil, tools: tools.filter(\.readOnly)), Group(title: "Makes changes", logo: nil, tools: tools.filter { !$0.readOnly })]
            .filter { !$0.tools.isEmpty }
    }

    private func order(_ name: String) -> Int { GoogleAccount.services.firstIndex { name.hasPrefix($0.name) } ?? 9 }

    var body: some View {
        let groups = groups
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("What agents may do", detail: "Automatic follows your trust setting.")
                VStack(spacing: 6) {
                    ForEach(groups) { g in
                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                if let logo = g.logo { Logo(name: g.title, id: logo, size: 24) }
                                Text(g.title).text(.bodyMedium)
                                Text("\(g.tools.count)").text(.caption, DS.ink3)
                                Spacer()
                                RuleMenu(rule: common(g.tools)) { set(g.tools, $0) }
                                Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(DS.ink3)
                                    .rotationEffect(.degrees(opened.contains(g.id) ? 90 : 0)).frame(width: 16)
                            }
                            .padding(.leading, 16).padding(.trailing, 12).frame(height: 46)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(Motion.soft) { _ = opened.remove(g.id) ?? { opened.insert(g.id); return nil }() } }
                            .accessibilityAddTraits(.isButton)
                            if opened.contains(g.id) {
                                LazyVStack(spacing: 0) {
                                    ForEach(g.tools, id: \.name) { t in
                                        Hairline().padding(.leading, 16)
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(t.label).text(.body).lineLimit(1)
                                                if !t.description.isEmpty {
                                                    Text(t.description.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "").text(.caption).lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 12)
                                            RuleMenu(rule: common([t])) { set([t], $0) }
                                        }
                                        .padding(.leading, 16).padding(.trailing, 38).padding(.vertical, 9)
                                        .help(t.description)
                                    }
                                }
                                .transition(.opacity)
                            }
                        }
                        .tile(radius: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
        }
    }

    /// The rule all of them share, in every account; nil when they differ.
    private func common(_ tools: [MCPClient.Tool]) -> String?? {
        let servers = service.accounts.flatMap(\.servers)
        let all = Set(tools.flatMap { t in servers.map { $0.rules[t.name] } })
        return all.count == 1 ? .some(all.first!) : nil
    }

    private func set(_ tools: [MCPClient.Tool], _ rule: String?) { Connections.shared.rule(tools.map(\.name), rule, in: service) }
}

/// Picks a rule. The outer nil means the tools it stands for have different ones.
private struct RuleMenu: View {
    var rule: String??
    var set: (String?) -> Void

    private static let choices: [(String?, String, String)] = [(nil, "Automatic", "sparkles"), ("allow", "Always allow", "checkmark"), ("ask", "Ask first", "hand.raised"), ("off", "Never", "nosign")]

    var body: some View {
        let now = rule.flatMap { r in Self.choices.first { $0.0 == r } }
        Menu {
            ForEach(Self.choices, id: \.1) { c in
                Button { set(c.0) } label: { Label(c.1, systemImage: c.2) }
            }
        } label: { Label(now?.1 ?? "Mixed", systemImage: now?.2 ?? "slider.horizontal.3") }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(now?.0 == nil && now != nil ? .quiet : .secondary, small: true)).fixedSize()
            .accessibilityLabel("Agents may: \(now?.1 ?? "different things")")
    }
}

// MARK: - Servers from outside the directory

/// A server from the public registry: what it is, what it needs, and connecting it.
struct EntryPage: View {
    let entry: Catalog.MCPEntry
    var open: (ExtensionsPage.Place) -> Void
    var back: () -> Void
    @State private var values: [String: String] = [:]
    @State private var failure: String?
    @ObservedObject private var connections = Connections.shared

    var body: some View {
        let busy = connections.busy(entry.name)
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                BackButton(title: "Connectors", back: back)
                DetailHeader(title: entry.title, line: entry.description) { Logo(name: entry.title, url: entry.icon, size: 56) } actions: {
                    HStack(spacing: 8) {
                        if busy { Button("Cancel") { connections.cancel(entry.name) }.buttonStyle(.pill(.quiet)) }
                        Button(action: connect) { HStack(spacing: 6) { if busy { ProgressView().controlSize(.mini) }; Text(busy ? label : "Connect") } }
                            .buttonStyle(.pill(.primary)).disabled(busy || Catalog.filled(entry, values).missing != nil)
                    }
                }
            }
            if let failure { Notice(text: "\(entry.title) isn't connected", lines: [failure], ok: false) { withAnimation(Motion.soft) { self.failure = nil } } }
            if !entry.inputs.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(entry.inputs, id: \.key) { i in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(i.key + (i.required ? "" : " (optional)")).text(.label, DS.ink)
                            let b = Binding(get: { values[i.key] ?? i.defaultValue }, set: { values[i.key] = $0 })
                            if i.secret { SecureField("", text: b).textFieldStyle(.tile) } else { TextField("", text: b).textFieldStyle(.tile) }
                            if !i.help.isEmpty { Text(i.help).text(.caption).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }.board(padding: 20)
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle").font(.system(size: 13)).foregroundStyle(DS.ink2)
                Text(entry.config.isRemote
                     ? "Anyone can list a server in the public registry, and we haven't checked this one. What agents send it goes to \(URL(string: entry.config.url ?? "")?.host ?? "its maker")."
                     : "Anyone can list a server in the public registry, and we haven't checked this one. It runs on your Mac as \(([entry.config.command ?? ""] + entry.config.args).joined(separator: " ")).")
                    .text(.body, DS.ink2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let u = URL(string: entry.website), u.scheme == "https" {
                Link(destination: u) { Label(u.host ?? entry.website, systemImage: "arrow.up.right") }.buttonStyle(.pill(.quiet, small: true)).padding(.leading, -10)
            }
        }
    }

    private var label: String { if case .browser = connections.steps[entry.name] { return "Finish in your browser" }; return "Connecting" }

    private func connect() {
        let (config, missing) = Catalog.filled(entry, values)
        guard missing == nil else { return }
        withAnimation(Motion.soft) { failure = nil }
        Task {
            let r = await connections.add(config)
            if r == nil { open(.service(Extensions.shared.servers.last { $0.name.hasPrefix(config.name) }.map { Connector.of($0)?.id ?? $0.name } ?? config.name)) }
            else if r != "Cancelled." { withAnimation(Motion.soft) { failure = r } }
        }
    }
}

/// Adds any MCP server by its address, or by the command that starts it.
struct CustomConnectorPage: View {
    var open: (ExtensionsPage.Place) -> Void
    var back: () -> Void
    @State private var name = ""
    @State private var address = ""
    @State private var key = ""
    @State private var variables = ""
    @State private var failure: String?
    @ObservedObject private var connections = Connections.shared

    private var config: Extensions.ServerConfig? { Self.config(name: name, address: address, variables: variables) }

    var body: some View {
        let id = config?.name ?? "", busy = connections.busy(id), local = config.map { !$0.isRemote } ?? false
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                BackButton(title: "Connectors", back: back)
                DetailHeader(title: "Add your own", line: "Connect any MCP server by its address, or by the command that starts it on this Mac.") {
                    IconTile(symbol: "powerplug", size: 56)
                } actions: { EmptyView() }
            }
            VStack(alignment: .leading, spacing: 16) {
                field("Name") { TextField("My service", text: $name) }
                field("Address or command") { TextField("https://example.com/mcp", text: $address).font(.system(size: 12.5, design: .monospaced)) }
                if local {
                    field("Settings it needs", "One per line, like NAME=value. Kept in your Mac's Keychain.") {
                        TextField("API_KEY=…", text: $variables, axis: .vertical).lineLimit(2...6).font(.system(size: 12.5, design: .monospaced))
                    }.transition(.rise)
                } else {
                    field("Key, if it uses one", "Leave it empty for a service you sign in to. Your browser opens if it needs that.") { SecureField("", text: $key) }.transition(.rise)
                }
                HStack(spacing: 8) {
                    if case .browser = connections.steps[id] { Text("Finish in your browser").text(.caption) }
                    Spacer()
                    if busy { Button("Cancel") { connections.cancel(id) }.buttonStyle(.pill(.quiet)) }
                    Button(action: connect) { HStack(spacing: 6) { if busy { ProgressView().controlSize(.mini) }; Text(busy ? "Connecting" : "Connect") } }
                        .buttonStyle(.pill(.primary)).disabled(busy || config == nil).keyboardShortcut(.defaultAction)
                }
            }
            .animation(Motion.soft, value: local)
            .board(padding: 20)
            if let failure { Notice(text: "That didn't connect", lines: [failure], ok: false) { withAnimation(Motion.soft) { self.failure = nil } } }
        }
    }

    private func field<F: View>(_ title: String, _ help: String = "", @ViewBuilder _ content: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).text(.label, DS.ink)
            content().textFieldStyle(.tile)
            if !help.isEmpty { Text(help).text(.caption).fixedSize(horizontal: false, vertical: true) }
        }
    }

    /// What was typed as a server, or nil while something is missing.
    static func config(name: String, address: String, variables: String) -> Extensions.ServerConfig? {
        let slug = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty, !a.isEmpty else { return nil }
        var c = Extensions.ServerConfig(name: slug)
        if a.contains("://") {
            guard let u = URL(string: a), ["https", "http"].contains(u.scheme ?? ""), u.host != nil else { return nil }
            c.url = a
            return c
        }
        // Quotes keep words together, as they would in Terminal.
        var words: [String] = [], word = "", quote: Character?, some = false
        for ch in a {
            if let q = quote { if ch == q { quote = nil } else { word.append(ch) } }
            else if ch == "\"" || ch == "'" { quote = ch; some = true }
            else if ch == " " { if some || !word.isEmpty { words.append(word) }; word = ""; some = false }
            else { word.append(ch) }
        }
        if some || !word.isEmpty { words.append(word) }
        c.command = words.first; c.args = Array(words.dropFirst())
        for l in variables.components(separatedBy: .newlines) {
            let p = l.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if p.count == 2 { c.env[p[0]] = p[1]; c.secrets.insert(p[0]) }
        }
        return c
    }

    private func connect() {
        guard let config else { return }
        withAnimation(Motion.soft) { failure = nil }
        Task {
            let r = await connections.add(config, key: key.trimmingCharacters(in: .whitespacesAndNewlines))
            if r == nil { key = ""; open(.service(Connector.of(config)?.id ?? Extensions.shared.servers.last { $0.name.hasPrefix(config.name) }?.name ?? config.name)) }
            else if r != "Cancelled." { withAnimation(Motion.soft) { failure = r } }
        }
    }
}
