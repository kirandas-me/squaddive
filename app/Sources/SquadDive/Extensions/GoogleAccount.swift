import AppKit
import CryptoKit
import Foundation

/// The user's Google account through Google's official remote MCP servers (Gmail, Calendar, Tasks, Contacts).
/// Google has no dynamic client registration, so the user creates one OAuth client in their own Cloud project
/// ("personal mode", marked for an AI agent) and pastes its ID and secret on the Google connector's page. One browser consent
/// covers every service; the token is stored in the Keychain per server and refreshed automatically by `MCPAuth`.
/// The first account's servers carry the plain names; each further account has a slot, added to them (`gmail-2`).
@MainActor
final class GoogleAccount: ObservableObject {
    static let shared = GoogleAccount()

    struct Service: Sendable { let name, title, url: String; let scopes: [String] }

    nonisolated static let services: [Service] = [
        Service(name: "gmail", title: "Gmail", url: "https://gmailmcp.googleapis.com/mcp/v1",
                scopes: ["gmail.readonly", "gmail.compose", "gmail.modify", "gmail.settings.basic"]),
        Service(name: "google-calendar", title: "Calendar", url: "https://calendarmcp.googleapis.com/mcp/v1",
                scopes: ["calendar.calendarlist.readonly", "calendar.events.freebusy", "calendar.events.readonly", "calendar.events"]),
        Service(name: "google-tasks", title: "Tasks", url: "https://tasksmcp.googleapis.com/mcp/v1",
                scopes: ["tasks.readonly", "tasks"]),
        Service(name: "google-contacts", title: "Contacts", url: "https://people.googleapis.com/mcp/v1",
                scopes: ["contacts.readonly", "directory.readonly", "userinfo.profile"]),
    ]

    nonisolated static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    nonisolated static let tokenURL = "https://oauth2.googleapis.com/token"
    nonisolated static let revokeURL = "https://oauth2.googleapis.com/revoke"
    /// Google Cloud "personal mode" onboarding: creates a single-user OAuth client for an AI agent and enables the
    /// Workspace APIs and MCP services in one go.
    nonisolated static let setupURL = "https://console.cloud.google.com/auth/overview/personal?apis=ws,wsmcp,tasksmcp&clientType=web&isAgent=true"
    /// Fallback: enable the product APIs and MCP services in an existing project.
    nonisolated static let enableAPIsURL = "https://console.cloud.google.com/flows/enableapi?apiid=gmail.googleapis.com,gmailmcp.googleapis.com,calendar-json.googleapis.com,calendarmcp.googleapis.com,tasksmcp.googleapis.com,people.googleapis.com"

    nonisolated static var allScopes: [String] {
        ["openid", "email"] + Array(Set(services.flatMap(\.scopes))).sorted().map { "https://www.googleapis.com/auth/" + $0 }
    }

    /// Which account a server belongs to: "" for the first, else its slot ("2").
    nonisolated static func slot(of server: String) -> String {
        for s in services where server.hasPrefix(s.name + "-") { return String(server.dropFirst(s.name.count + 1)) }
        return ""
    }
    nonisolated static func name(_ s: Service, _ slot: String) -> String { slot.isEmpty ? s.name : "\(s.name)-\(slot)" }

    /// The slot for one more account.
    var freeSlot: String {
        func taken(_ slot: String) -> Bool {
            let name = Self.name(Self.services[0], slot)
            return MCPAuth.token(for: name) != nil || Extensions.shared.servers.contains { $0.name == name }
        }
        if !taken("") { return "" }
        return String((2...).first { !taken("\($0)") } ?? 2)
    }

    static var redirectURI: String { "http://127.0.0.1:\(Gateway.shared.port)/oauth/callback" }

    nonisolated static func handles(_ url: String) -> Bool { services.contains { $0.url == url } }
    nonisolated static func isGoogleName(_ s: String) -> Bool {
        let n = s.lowercased()
        return n == "google" || services.contains { n == $0.name || n.hasPrefix($0.name + "-") }
    }

    @Published var clientID: String { didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "google.clientID") } }
    @Published private(set) var email: String? = UserDefaults.standard.string(forKey: "google.email")
    @Published private(set) var busy = false
    @Published var lastError: String?

    private init() { clientID = UserDefaults.standard.string(forKey: "google.clientID") ?? "" }

    var hasSecret: Bool { Self.secret() != nil }
    var configured: Bool { !clientID.trimmingCharacters(in: .whitespaces).isEmpty && hasSecret }
    var connected: Bool { MCPAuth.token(for: Self.services[0].name) != nil }

    // MARK: Client secret (Keychain)

    private static let store = SecretStore("google-oauth")

    static func secret() -> String? { store.read("client_secret").flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 } }

    func setSecret(_ s: String) {
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { Self.store.delete("client_secret") } else { Self.store.write(Data(v.utf8), "client_secret", label: "Google OAuth client secret") }
        objectWillChange.send()
    }

    // MARK: Sign-in

    struct SetupNeeded: Error, LocalizedError {
        var errorDescription: String? {
            "Google isn't set up yet: the user must add their own Google OAuth client once in \(Brand.appName) › Settings › Extensions › Google (it walks them through it). Offer them a button that opens it; never ask for the client secret in chat."
        }
    }

    /// One consent for every Google service, then the servers are installed (or reconnected) with the new token.
    /// `clientID`/`secret` default to the ones saved in Settings (overrides are for self-tests).
    /// Returns where the account was put, and its address.
    @discardableResult
    func signIn(slot wanted: String = "", clientID overrideID: String? = nil, secret overrideSecret: String? = nil) async throws -> (slot: String, email: String?) {
        let id = (overrideID ?? clientID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, let secret = overrideSecret ?? Self.secret() else { throw SetupNeeded() }
        busy = true; lastError = nil
        defer { busy = false }
        Gateway.shared.startServerIfNeeded()
        let redirect = Self.redirectURI
        let verifier = MCPAuth.randomURLSafe(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = MCPAuth.randomURLSafe(24)
        var comps = URLComponents(string: Self.authorizeURL)!
        comps.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: id),
            .init(name: "redirect_uri", value: redirect), .init(name: "scope", value: Self.allScopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "select_account consent"), .init(name: "include_granted_scopes", value: "true"),
        ]
        do {
            let params = try await MCPAuth.authorizeInBrowser(comps.url!, state: state, server: Self.name(Self.services[0], wanted))
            if let e = params["error"] { throw MCPAuth.AuthError("Google sign-in was not completed: \(params["error_description"] ?? e)") }
            guard let code = params["code"] else { throw MCPAuth.AuthError("Google returned no authorization code") }
            let json = try await MCPAuth.post(URL(string: Self.tokenURL)!, form: [
                "grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
                "client_id": id, "client_secret": secret, "code_verifier": verifier,
            ])
            let granted = Set((json["scope"] as? String ?? "").components(separatedBy: " "))
            let missing = Self.services.filter { s in !s.scopes.contains { granted.contains("https://www.googleapis.com/auth/" + $0) } }.map(\.title)
            let mail = (json["id_token"] as? String).flatMap { Self.claim("email", in: $0) }
            let slot = place(for: mail, wanted: wanted)
            // Disconnected or cancelled while Google was answering.
            try Task.checkCancellation()
            if slot.isEmpty, let mail { email = mail; UserDefaults.standard.set(mail, forKey: "google.email") }
            for s in Self.services {
                var t = try MCPAuth.parseToken(json, clientID: id, clientSecret: secret, tokenEndpoint: Self.tokenURL, resource: s.url, previousRefresh: nil)
                t.omitResource = true
                MCPAuth.store(t, for: Self.name(s, slot))
            }
            installServers(slot: slot, account: mail)
            for s in Self.services { MCPHub.shared.reconnect(Self.name(s, slot)) }
            if !missing.isEmpty { lastError = "Signed in, but access to \(missing.joined(separator: ", ")) wasn't granted — sign in again and tick every box." }
            objectWillChange.send()
            return (slot, mail)
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// The address an account signs in with. The first one's was kept elsewhere before there could be several.
    private func address(_ s: Extensions.ServerConfig) -> String? { s.email ?? (Self.slot(of: s.name).isEmpty ? email : nil) }

    /// Where a sign-in belongs: with the account it is, when that's already here; else where it was wanted, unless another
    /// account is there, which it mustn't replace.
    func place(for mail: String?, wanted: String) -> String {
        guard let mail else { return wanted }
        let mine = Extensions.shared.servers.filter { Self.handles($0.url ?? "") }
        if let there = mine.first(where: { address($0) == mail }) { return Self.slot(of: there.name) }
        let taken = mine.first { Self.slot(of: $0.name) == wanted }.flatMap(address)
        return taken == nil ? wanted : freeSlot
    }

    func signOut(slot: String = "") async {
        let names = Self.services.map { Self.name($0, slot) }
        let old = MCPAuth.token(for: names[0])
        Extensions.shared.removeServers(Set(names))
        if slot.isEmpty { email = nil; UserDefaults.standard.removeObject(forKey: "google.email"); promote() }
        objectWillChange.send()
        if let old { _ = try? await MCPAuth.post(URL(string: Self.revokeURL)!, form: ["token": old.refresh ?? old.access]) }
    }

    /// With the first account gone, the next one takes its place: the calendar and mail watchers follow the first.
    private func promote() {
        guard let next = Extensions.shared.servers.first(where: { Self.handles($0.url ?? "") }) else { return }
        let from = Self.slot(of: next.name)
        // It keeps its label, its rules, and whether it's on.
        let moved = Self.services.compactMap { s in
            Extensions.shared.servers.first { $0.name == Self.name(s, from) }.map { c in var c = c; c.name = s.name; return c }
        }
        for s in Self.services { MCPAuth.move(Self.name(s, from), to: s.name) }
        Extensions.shared.removeServers(Set(Self.services.map { Self.name($0, from) }))
        moved.forEach(Extensions.shared.upsertServer)
        email = next.email
        UserDefaults.standard.set(next.email, forKey: "google.email")
        installServers(account: next.email, enable: false)
    }

    /// Adds the Google servers to mcp.json (only once signed in, so unconnected accounts don't add tools to every request).
    /// `enable` turns an account that's off back on, as signing in to it does.
    func installServers(slot: String = "", account: String? = nil, enable: Bool = true) {
        let all = Extensions.shared.servers.filter { Self.handles($0.url ?? "") && $0.source == "squaddive" }
        let off = all.contains { Self.slot(of: $0.name) == slot && $0.disabled }
        for s in Self.services {
            let name = Self.name(s, slot), existing = all.first { $0.name == name }
            var c = existing ?? Extensions.ServerConfig(name: name)
            c.url = s.url; c.disabled = enable ? false : existing?.disabled ?? off; c.connector = "google"
            // What agents may do holds for every account, so a new one starts with the others' rules.
            if existing == nil { c.rules = all.first { $0.url == s.url }?.rules ?? [:] }
            if let account {
                // A label the person gave the account stays.
                if c.account == nil || c.account == c.email { c.account = account }
                c.email = account
            }
            if c != existing { Extensions.shared.upsertServer(c) }
        }
    }

    /// Re-adds the servers if a token exists but mcp.json lost them (e.g. edited by hand).
    func restoreIfNeeded() {
        // An account switched off stays off.
        if connected, !Self.services.allSatisfy({ s in Extensions.shared.servers.contains { $0.name == s.name } }) { installServers(account: email, enable: false) }
    }

    // MARK: Direct calls (watchers)

    enum CallResult { case ok(Any), notConnected(String), failed(String) }

    /// Calls a tool on one of the Google servers directly and decodes its JSON text result.
    func call(_ server: String, _ tool: String, _ args: [String: Any]) async -> CallResult {
        guard connected else { return .notConnected("Google account not connected (Settings › Extensions › Google)") }
        guard let c = MCPHub.shared.clients[server] else {
            if Extensions.shared.servers.contains(where: { $0.name == server && $0.disabled }) { return .notConnected("Google is turned off (Settings › Extensions › Google)") }
            installServers(enable: false)
            return .failed("\(server) is starting")
        }
        if c.status != "ready" { return c.needsAuth ? .notConnected("Google sign-in expired — sign in again in Settings › Extensions › Google") : .failed("\(server): \(c.status)\(c.lastError.map { " — \($0)" } ?? "")") }
        do {
            let r = try await c.call(tool, arguments: args, onInput: nil)
            let text = r.blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if r.isError { return c.needsAuth ? .notConnected(text) : .failed(String(text.prefix(300))) }
            if let d = text.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) { return .ok(j) }
            return .ok(text)
        } catch {
            return c.needsAuth ? .notConnected(error.localizedDescription) : .failed(error.localizedDescription)
        }
    }

    // MARK: Helpers

    /// Reads one claim from a JWT's payload (the ID token Google returns with the `openid email` scopes).
    nonisolated static func claim(_ key: String, in jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        return o[key] as? String
    }

    /// Google Calendar times: local wall-clock, no offset (the server's documented format).
    nonisolated static func localTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: d)
    }

    nonisolated static func parseTime(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: s)
    }
}
