import AppKit
import SwiftUI

/// Something only the user can give before work can go on: an account, a key, a permission, or a sign-in in Terminal.
/// Widgets and chats show the same button for it.
struct Need: Codable, Equatable, Hashable {
    enum Kind: String, Codable { case service, key, permission, login }
    var kind: Kind
    /// The service, the key's name in the vault, the privacy pane, or the command that signs in.
    var what: String
    /// What people call it ("NewsAPI key", "GitHub").
    var label: String? = nil
    /// Where to get the key. For a service that isn't in the directory, the address of its MCP server.
    var page: String? = nil
    /// What to do once it's there, for whoever finishes the work.
    var then: String? = nil
    /// Why the last try didn't work.
    var problem: String? = nil

    static let shape: [String: Any] = ["type": "object", "description": "What only the user can give. One of: service, key, permission, login.", "properties": [
        "service": ["type": "string", "description": "a service to connect, by name. With `page` also one that isn't in the directory"],
        "key": ["type": "string", "description": "an API key or token, by the name it gets in the vault, e.g. SERVICE_API_KEY"],
        "permission": ["type": "string", "enum": ["contacts", "automation", "accessibility", "screen", "microphone", "camera", "full_disk", "photos", "location", "notifications"]],
        "login": ["type": "string", "description": "a command line tool's own sign-in command, run in Terminal when the user clicks"],
        "label": ["type": "string", "description": "what the user calls it"],
        "page": ["type": "string", "description": "for a key: the address where the user gets one. For a service that isn't in the directory: its MCP server's address"],
        "then": ["type": "string", "description": "what to do once it's there, complete enough for someone who hasn't seen this chat"]]]

    /// What an agent wrote. An error says what is wrong with it.
    static func read(_ o: [String: Any]) -> (need: Need?, error: String?) {
        func text(_ k: String) -> String? { (o[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        let label = text("label"), page = text("page"), then = text("then")
        if let page, URL(string: page)?.scheme.map({ ["https", "http"].contains($0) }) != true { return (nil, "`page` has to be a web address.") }
        if let s = text("service") { return (Need(kind: .service, what: s, label: label, page: page, then: then), nil) }
        if let k = text("key") {
            let name = Vault.normalize(k.hasPrefix("$") ? String(k.dropFirst()) : k)
            guard !name.isEmpty, name.count <= 60 else { return (nil, "`key` is a name such as SERVICE_API_KEY, never the key itself.") }
            return (Need(kind: .key, what: name.hasPrefix("VAULT_") ? String(name.dropFirst(6)) : name, label: label, page: page, then: then), nil)
        }
        if let p = text("permission") { return (Need(kind: .permission, what: p, then: then), nil) }
        if let l = text("login") {
            guard isLogin(l) else { return (nil, "`login` has to be one plain sign-in command of a command line tool, without pipes, quotes or variables.") }
            return (Need(kind: .login, what: l, label: label, then: then), nil)
        }
        return (nil, "Give one of: service, key, permission, login.")
    }

    /// Runs outside the sandbox on the user's click, so it can only be a tool's own sign-in.
    static func isLogin(_ s: String) -> Bool {
        let w = s.split(separator: " ").map(String.init)
        return w.count >= 2 && w.count <= 10 && s.range(of: #"^[A-Za-z0-9._/:=@+ -]+$"#, options: .regularExpression) != nil
            && w[0].range(of: #"^[A-Za-z0-9._+-]+$"#, options: .regularExpression) != nil
            && !["sh", "bash", "zsh", "sudo", "env", "eval", "exec", "open", "osascript", "curl", "wget", "rm", "python", "python3", "node", "ruby", "perl"].contains(w[0])
            && w.dropFirst().contains { ["login", "auth", "signin", "sign-in", "authenticate"].contains($0) }
    }

    /// The need behind an older card's button, or behind a dead end an agent ran into.
    init?(_ a: Offer.Action) {
        switch a.kind {
        case "need": guard let n = a.need else { return nil }; self = n
        case "sign_in", "connector", "install": self = Need(kind: .service, what: a.value)
        case "settings": self = Need(kind: .permission, what: a.value)
        default: return nil
        }
    }

    init(kind: Kind, what: String, label: String? = nil, page: String? = nil, then: String? = nil, problem: String? = nil) {
        self.kind = kind; self.what = what; self.label = label; self.page = page; self.then = then; self.problem = problem
    }

    /// The same thing, whatever is said about it.
    func same(_ o: Need) -> Bool { kind == o.kind && what.lowercased() == o.what.lowercased() }
}

extension String { fileprivate var nonEmpty: String? { isEmpty ? nil : self } }

// MARK: - What it is, and whether it's there

@MainActor
extension Need {
    var server: Extensions.ServerConfig? {
        guard kind == .service else { return nil }
        let all = Extensions.shared.servers
        if let s = all.first(where: { $0.name.lowercased() == what.lowercased() }) { return s }
        if let c = connector { return all.first { Connector.of($0)?.id == c.id } }
        return page.flatMap { p in all.first { $0.url == p } }
    }

    var connector: Connector? {
        guard kind == .service else { return nil }
        if let c = Connector.named(what) { return c }
        return Extensions.shared.servers.first { $0.name.lowercased() == what.lowercased() }.flatMap(Connector.of)
    }

    /// Whether anything here can connect it. Otherwise an agent has to find it first.
    var known: Bool { kind != .service || connector != nil || server != nil || page != nil }

    var name: String {
        switch kind {
        case .service: return connector?.name ?? label ?? server?.name ?? what
        case .key: return label ?? what.split(separator: "_").map { ["API", "ID", "URL"].contains($0) ? String($0) : $0.capitalized }.joined(separator: " ")
        case .permission: return Offers.panes[what]?.title ?? what
        case .login: return label ?? what.split(separator: " ").first.map(String.init) ?? what
        }
    }

    /// One line on a widget or a card.
    var line: String {
        if let problem { return problem }
        switch kind {
        case .service: return again ? "\(name) wants you to sign in again." : "Needs your \(name) account."
        case .key: return "Needs your \(name)\(name.range(of: "key|token|secret|password|code", options: [.regularExpression, .caseInsensitive]) == nil ? " key" : "")."
        case .permission: return "Needs \(name)."
        case .login: return "Needs you to sign in to \(name)."
        }
    }

    var button: String {
        switch kind {
        case .service: return again ? "Sign in to \(name)" : "Connect \(name)"
        case .key: return "Add key"
        case .permission: return "Allow \(name)"
        case .login: return "Sign in to \(name)"
        }
    }

    /// It was connected before.
    private var again: Bool { server.map { MCPHub.shared.clients[$0.name]?.needsAuth == true && (MCPAuth.token(for: $0.name) != nil || $0.account != nil) } ?? false }

    /// The key it takes, and where to get one.
    var key: (name: String, page: String?)? {
        if kind == .key { return (name, page) }
        guard kind == .service else { return nil }
        if case .key(let n, let p) = connector?.auth { return (n, p) }
        if let s = server, Connections.usesKey(s) { return ("API key", connector?.site) }
        return nil
    }

    /// Whether it's there. Nil when macOS or the tool can't say.
    var met: Bool? {
        switch kind {
        case .service:
            let ready = MCPHub.shared.clients.values.filter { $0.status == "ready" }.map(\.config)
            return ready.contains(where: fits)
        case .key: return Vault.shared.entry(what)?.shell == true
        case .permission: return PermissionWatcher.granted(what)
        case .login: return nil
        }
    }

    /// Whether this server is the service that was asked for.
    func fits(_ s: Extensions.ServerConfig) -> Bool {
        guard kind == .service else { return false }
        if GoogleAccount.isGoogleName(what) || connector?.id == "google" { return GoogleAccount.isGoogleName(s.name) }
        if s.name.lowercased() == what.lowercased() || page != nil && s.url == page { return true }
        return connector != nil && Connector.of(s)?.id == connector?.id
    }

    /// Where `Connections` reports how far it is.
    var step: String { connector?.id ?? server?.name ?? Catalog.folderName(what) ?? what }

    var symbol: String {
        switch kind { case .service, .login: return "person.badge.key"; case .key: return "key"; case .permission: return "lock.open" }
    }
}

// MARK: - Getting it

/// What waits for the user, and going on as soon as it's there, wherever they did it: on the widget, in a chat, or in Connectors.
@MainActor
enum Needs {
    enum Outcome: Equatable {
        case done
        /// Another window has it now; work goes on by itself once it's done there.
        case elsewhere(String)
        case failed(String)
    }

    private static var waiting: [(id: String, need: Need, go: () -> Void)] = []

    /// Runs once the need is met. The same `id` waits only once.
    static func wait(for need: Need, id: String, _ go: @escaping () -> Void) {
        waiting.removeAll { $0.id == id }
        waiting.append((id, need, go))
    }

    static func forget(_ id: String) { waiting.removeAll { $0.id == id } }

    /// Something was connected, saved or allowed.
    static func settle(_ hit: (Need) -> Bool) {
        let now = waiting.filter { hit($0.need) }
        waiting.removeAll { w in now.contains { $0.id == w.id } }
        now.forEach { $0.go() }
        Dashboard.shared.settle(hit)
    }

    /// A server finished starting. Google is several of them, so it counts once all have answered.
    static func answered(_ s: Extensions.ServerConfig) {
        let hub = MCPHub.shared.clients
        if GoogleAccount.isGoogleName(s.name) {
            let google = hub.filter { GoogleAccount.isGoogleName($0.key) }.values
            guard !google.contains(where: { $0.status == "starting" }), google.contains(where: { $0.status == "ready" }) else { return }
        } else if hub[s.name]?.status != "ready" { return }
        settle { $0.fits(s) }
    }

    /// Does what the button says. `key` is what the user typed.
    static func meet(_ need: Need, key: String? = nil) async -> Outcome {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        switch need.kind {
        case .service: return await connect(need, key: key)
        case .key:
            guard let key else { return .failed("Paste your \(need.name) first.") }
            var e = Vault.shared.entry(need.what) ?? VaultEntry(name: need.what, kind: "api_key", note: need.name)
            e.shell = true
            guard Vault.shared.save(e, value: key) else { return .failed("The Keychain didn't take it. Try again.") }
            return .done
        case .permission:
            let pane = Offers.panes[need.what]
            if PermissionWatcher.granted(need.what) == false { AccessModel.ask(need.what) }
            if let u = URL(string: pane?.url ?? need.what), u.scheme == "x-apple.systempreferences" { NSWorkspace.shared.open(u) }
            PermissionWatcher.watch(need.what) { settle { $0.same(need) } }
            return .elsewhere("Turn on SquadDive under \(need.name).")
        case .login: return login(need)
        }
    }

    private static func connect(_ need: Need, key: String?) async -> Outcome {
        let links = Connections.shared
        func said(_ failure: String?) async -> Outcome {
            guard let failure else {
                // Saved, but its tools may still be on their way.
                for _ in 0..<100 where need.met != true { try? await Task.sleep(nanoseconds: 200_000_000) }
                settle { $0.same(need) }
                return .done
            }
            return .failed(failure == "Cancelled." ? "" : failure)
        }
        let server = need.server, account = server.flatMap { s in links.services(Extensions.shared.servers).flatMap(\.accounts).first { $0.names.contains(s.name) } }
        if let s = server, let a = account, !a.on { links.set(a, on: true); if MCPAuth.token(for: s.name) != nil || !s.isRemote { return .elsewhere("Turned on.") } }
        if need.connector?.id == "google", !GoogleAccount.shared.configured { return page("google", need) }
        if need.key != nil {
            guard let key else { return .failed("Paste your key first.") }
            guard let c = need.connector ?? server.map({ .standIn(for: $0) }) else { return .failed("SquadDive doesn't know \(need.name).") }
            return await said(await links.connect(c, key: key, again: account))
        }
        if let c = need.connector {
            if case .ownApp = c.auth, MCPAuth.client(for: c.url ?? "") == nil { return page(c.id, need) }
            return await said(await links.connect(c, again: account))
        }
        if let s = server { return s.isRemote ? await said(await links.signIn(s)) : .failed("\(s.name) runs on this Mac and has no sign-in. Open it in Connectors.") }
        guard let address = need.page else { return .failed("SquadDive doesn't know \(need.name).") }
        var c = Extensions.ServerConfig(name: need.step)
        c.url = address
        return await said(await links.add(c))
    }

    /// A service that takes more than a click is set up on its own page.
    private static func page(_ id: String, _ need: Need) -> Outcome {
        ExtensionsNav.shared.tab = .connectors
        ExtensionsNav.shared.open(.service(id))
        ChatWindowController.shared.go(.connectors)
        return .elsewhere("Set it up once on its page.")
    }

    /// The tool asks its own questions, so its sign-in runs where the user can answer them.
    private static func login(_ need: Need) -> Outcome {
        guard Need.isLogin(need.what) else { return .failed("That isn't a sign-in command.") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-login-\(UUID().uuidString.prefix(8))")
        let script = dir.appendingPathComponent("Sign in.command"), over = dir.appendingPathComponent("over")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try "#!/bin/zsh -l\nclear\nprint -r -- '\(need.what)'\n\(need.what)\nprint -n $? > '\(over.path)'\nprint; print 'You can close this window.'\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { return .failed(error.localizedDescription) }
        NSWorkspace.shared.open(script)
        Task {
            for _ in 0..<900 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let code = try? String(contentsOf: over, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(at: dir)
                if code == "0" { settle { $0.same(need) } }
                return
            }
            try? FileManager.default.removeItem(at: dir)
        }
        return .elsewhere("Finish in Terminal.")
    }
}

// MARK: - The button

/// The button for a need, with a field when it takes a key. The same on a widget and in a chat.
struct NeedControl: View {
    let need: Need
    /// Right before it starts, so whoever waits for it is told.
    var start: () -> Void = {}
    @ObservedObject private var links = Connections.shared
    @State private var asking = false
    @State private var typed = ""
    @State private var busy = false
    @State private var note = ""
    @FocusState private var field: Bool

    private var browser: Bool { if case .browser = links.steps[need.step] { return true }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !note.isEmpty { Text(note).font(.system(size: 12.5)).foregroundStyle(DS.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true).transition(.opacity) }
            if busy || browser {
                HStack(spacing: 8) {
                    JobRing(tint: DS.accent, size: 14)
                    Text(browser ? "Finish in your browser" : "Connecting").font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink)
                    if need.kind == .service {
                        Button { links.cancel(need.step) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(DS.ink2).frame(width: 22, height: 22).contentShape(Circle()) }
                            .buttonStyle(.plain).help("Cancel").accessibilityLabel("Cancel")
                    }
                }
                .frame(height: 30).transition(.opacity)
            } else if asking, let key = need.key {
                HStack(spacing: 7) {
                    SecureField(key.name, text: $typed).textFieldStyle(.plain).font(.system(size: 13)).focused($field).onSubmit(go)
                        .padding(.horizontal, 12).frame(height: 30).frame(maxWidth: 260)
                        .background(Capsule().fill(DS.tile)).overlay(Capsule().strokeBorder(field ? DS.accent : DS.lineStrong, lineWidth: field ? 1.5 : 0.5))
                    TileButton(label: "Save", primary: true, action: go).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .transition(.opacity)
                if let p = key.page, let u = URL(string: p) {
                    Button("Get one\(u.host.map { " from \($0.replacingOccurrences(of: "www.", with: ""))" } ?? "")") { NSWorkspace.shared.open(u) }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(DS.accent).lineLimit(1).help(p)
                }
            } else {
                TileButton(label: need.button, primary: true) {
                    if need.key == nil { go() } else { withAnimation(Motion.soft) { asking = true }; field = true }
                }
                .help(need.kind == .login ? "Runs “\(need.what)” in Terminal" : need.button)
            }
        }
        .animation(Motion.soft, value: busy)
    }

    private func go() {
        guard !busy else { return }
        let key = typed
        busy = true; note = ""
        start()
        Task {
            let r = await Needs.meet(need, key: need.key == nil ? nil : key)
            busy = false
            switch r {
            case .done: typed = ""; asking = false
            case .elsewhere(let s): note = s
            case .failed(let s): note = s
            }
        }
    }
}
