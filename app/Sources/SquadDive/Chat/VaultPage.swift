import SwiftUI

/// The user's vault: confidential items agents can fill or pass to commands but never read.
struct VaultPage: View {
    @ObservedObject var vault = Vault.shared
    @ObservedObject var crew = Crew.shared
    @State private var editing: VaultEntry?
    @State private var isNew = false
    @State private var revealed: [String: String] = [:]

    var body: some View {
        PageScaffold(title: "Vault", subtitle: "Passwords and keys your agents can use but never see",
                     actions: {
                         Button { isNew = true; editing = VaultEntry(name: "") } label: { Label("Add item", systemImage: "plus") }
                     }) {
            SettingsSection(title: "How it works") {
                VStack(alignment: .leading, spacing: 6) {
                    explain("key.fill", "Values are stored in your Mac's Keychain (this device only). Agents see names, usernames and notes — never the value.")
                    explain("rectangle.and.pencil.and.ellipsis", "To sign in, an agent asks SquadDive to fill an item into a field; SquadDive types it directly.")
                    explain("terminal", "Items allowed in the shell are passed to commands as $VAULT_NAME and scrubbed from any output.")
                    explain("globe", "Limit an item to certain sites or apps so a malicious page can't get it filled.")
                }
            }
            SettingsSection(title: "\(vault.entries.count) item\(vault.entries.count == 1 ? "" : "s")") {
                if vault.entries.isEmpty {
                    Text("Nothing here yet. Add the logins and API keys you want your agents to be able to use.")
                        .font(.system(size: 12.5)).foregroundStyle(DS.ink2)
                } else {
                    VStack(spacing: 0) {
                        ForEach(vault.entries) { e in
                            row(e)
                            if e.id != vault.entries.last?.id { Divider().opacity(0.4) }
                        }
                    }
                }
            }
        }
        .sheet(item: $editing) { e in
            VaultEditor(entry: e, isNew: isNew) { editing = nil }
        }
    }

    private func explain(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(DS.accent).frame(width: 16)
            Text(text).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "api_key": return "key.horizontal"
        case "card": return "creditcard"
        case "note": return "note.text"
        default: return "person.badge.key"
        }
    }

    private func row(_ e: VaultEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(e.kind)).font(.system(size: 15)).foregroundStyle(DS.accent)
                .frame(width: 32, height: 32).background(Circle().fill(DS.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(e.name).font(.system(size: 13, weight: .medium, design: .monospaced))
                    if e.shell { Tag(text: "SHELL", color: DS.amber) }
                    if !e.agents.isEmpty { Tag(text: e.agents.compactMap { id in crew.agents.first { $0.id == id }?.name }.joined(separator: ", "), color: DS.ink2) }
                }
                let detail = [e.username.map { "user \($0)" }, e.note.isEmpty ? nil : e.note,
                              e.sites.isEmpty ? nil : "only on \(e.sites.joined(separator: ", "))"].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(DS.ink2).lineLimit(1) }
                Text(e.uses == 0 ? "Never used" : "Used \(e.uses)× · last \(e.lastUsed?.formatted(.relative(presentation: .named)) ?? "")")
                    .font(.system(size: 10.5)).foregroundStyle(DS.ink3)
            }
            Spacer()
            if let v = revealed[e.name] {
                Text(v).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).lineLimit(1).frame(maxWidth: 200)
                    .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 15) { revealed[e.name] = nil } }
            }
            Button {
                if revealed[e.name] != nil { revealed[e.name] = nil; return }
                Task { if let v = await vault.reveal(e.name) { revealed[e.name] = v } }
            } label: { Image(systemName: revealed[e.name] == nil ? "eye" : "eye.slash") }
                .buttonStyle(.borderless).help("Show for 15 seconds (asks for Touch ID or your password)")
            Button { isNew = false; editing = e } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).help("Edit")
            Button(role: .destructive) { vault.delete(e.name) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete")
        }
        .padding(.vertical, 8)
    }
}

struct VaultEditor: View {
    @State var entry: VaultEntry
    let isNew: Bool
    var done: () -> Void
    @State private var value = ""
    @State private var sites = ""
    @State private var error = ""
    @ObservedObject var crew = Crew.shared

    init(entry: VaultEntry, isNew: Bool, done: @escaping () -> Void) {
        _entry = State(initialValue: entry)
        _sites = State(initialValue: entry.sites.joined(separator: ", "))
        self.isNew = isNew; self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New vault item" : "Edit \(entry.name)").font(.system(size: 16, weight: .medium))
            Form {
                TextField("Name", text: $entry.name, prompt: Text("GITHUB_TOKEN"))
                    .disabled(!isNew)
                Picker("Kind", selection: $entry.kind) {
                    Text("Password / login").tag("password"); Text("API key / token").tag("api_key")
                    Text("Card").tag("card"); Text("Secure note").tag("note")
                }
                TextField("Username", text: Binding(get: { entry.username ?? "" }, set: { entry.username = $0.isEmpty ? nil : $0 }), prompt: Text("optional"))
                SecureField(isNew ? "Value" : "New value", text: $value, prompt: Text(isNew ? "the secret" : "leave empty to keep the current value"))
                TextField("Note for agents", text: $entry.note, prompt: Text("e.g. personal GitHub, used for gh and API calls"))
                TextField("Only on", text: $sites, prompt: Text("github.com, Slack (empty = anywhere)"))
                Toggle("Allow in shell commands as $VAULT_\(Vault.normalize(entry.name).isEmpty ? "NAME" : Vault.normalize(entry.name))", isOn: $entry.shell)
                Picker("Agents", selection: Binding(get: { entry.agents.first ?? "" }, set: { entry.agents = $0.isEmpty ? [] : [$0] })) {
                    Text("Every agent").tag("")
                    ForEach(crew.agents) { a in Text(a.name).tag(a.id) }
                }
            }
            .formStyle(.grouped)
            if !error.isEmpty { Text(error).font(.system(size: 12)).foregroundStyle(DS.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    entry.sites = sites.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if isNew && value.isEmpty { error = "Enter the value."; return }
                    if isNew, Vault.shared.entry(entry.name) != nil { error = "There is already an item with this name. Edit that one, or choose another name."; return }
                    if Vault.shared.save(entry, value: value.isEmpty ? nil : value) { value = ""; done() } else { error = "Couldn't save to the Keychain." }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Vault.normalize(entry.name).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
        .onChange(of: entry.kind) { _, k in if isNew { entry.shell = k == "api_key" } }
    }
}
