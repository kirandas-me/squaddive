import AppKit
import CryptoKit
import Foundation
import Security
import SwiftUI

/// The user's Google account through Google's official remote MCP servers (Gmail, Calendar, Tasks, Contacts).
/// Google has no dynamic client registration, so the user creates one OAuth client in their own Cloud project
/// ("personal mode", marked for an AI agent) and pastes its ID and secret into Settings. One browser consent covers
/// every service; the token is stored in the Keychain per server and refreshed automatically by `MCPAuth`.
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

    static var redirectURI: String { "http://127.0.0.1:\(Gateway.shared.port)/oauth/callback" }

    nonisolated static func handles(_ url: String) -> Bool { services.contains { $0.url == url } }
    nonisolated static func isGoogleName(_ s: String) -> Bool {
        let n = s.lowercased()
        return n == "google" || services.contains { $0.name == n }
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

    private static let keychainService = "com.agentos.shell.google-oauth"

    static func secret() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: "client_secret", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, let s = String(data: d, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    func setSecret(_ s: String) {
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService, kSecAttrAccount as String: "client_secret"]
        SecItemDelete(base as CFDictionary)
        if !v.isEmpty {
            var add = base
            add[kSecValueData as String] = Data(v.utf8)
            add[kSecAttrLabel as String] = "\(Brand.appName) — Google OAuth client secret"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
        objectWillChange.send()
    }

    // MARK: Sign-in

    struct SetupNeeded: Error, LocalizedError {
        var errorDescription: String? {
            "Google isn't set up yet: the user must add their own Google OAuth client once in \(Brand.appName) › Settings › Google account (it walks them through it). Offer them a button that opens Settings; never ask for the client secret in chat."
        }
    }

    /// One consent for every Google service, then the servers are installed (or reconnected) with the new token.
    /// `clientID`/`secret` default to the ones saved in Settings (overrides are for self-tests).
    func signIn(clientID overrideID: String? = nil, secret overrideSecret: String? = nil) async throws {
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
            .init(name: "prompt", value: "consent"), .init(name: "include_granted_scopes", value: "true"),
        ]
        do {
            let params = try await MCPAuth.authorizeInBrowser(comps.url!, state: state)
            if let e = params["error"] { throw MCPAuth.AuthError("Google sign-in was not completed: \(params["error_description"] ?? e)") }
            guard let code = params["code"] else { throw MCPAuth.AuthError("Google returned no authorization code") }
            let json = try await MCPAuth.post(URL(string: Self.tokenURL)!, form: [
                "grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
                "client_id": id, "client_secret": secret, "code_verifier": verifier,
            ])
            let granted = Set((json["scope"] as? String ?? "").components(separatedBy: " "))
            let missing = Self.services.filter { s in !s.scopes.contains { granted.contains("https://www.googleapis.com/auth/" + $0) } }.map(\.title)
            if let idToken = json["id_token"] as? String, let mail = Self.claim("email", in: idToken) {
                email = mail; UserDefaults.standard.set(mail, forKey: "google.email")
            }
            for s in Self.services {
                var t = try MCPAuth.parseToken(json, clientID: id, clientSecret: secret, tokenEndpoint: Self.tokenURL, resource: s.url, previousRefresh: nil)
                t.omitResource = true
                MCPAuth.store(t, for: s.name)
            }
            installServers()
            for s in Self.services { MCPHub.shared.reconnect(s.name) }
            if !missing.isEmpty { lastError = "Signed in, but access to \(missing.joined(separator: ", ")) wasn't granted — sign in again and tick every box." }
            objectWillChange.send()
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    func signOut() async {
        if let t = MCPAuth.token(for: Self.services[0].name) {
            _ = try? await MCPAuth.post(URL(string: Self.revokeURL)!, form: ["token": t.refresh ?? t.access])
        }
        for s in Self.services { MCPAuth.signOut(s.name) }
        for s in Self.services where Extensions.shared.servers.contains(where: { $0.name == s.name && $0.source == "friday" }) {
            Extensions.shared.removeServer(s.name)
        }
        email = nil; UserDefaults.standard.removeObject(forKey: "google.email")
        objectWillChange.send()
    }

    /// Adds the Google servers to mcp.json (only once signed in, so unconnected accounts don't add tools to every request).
    func installServers() {
        for s in Self.services {
            let existing = Extensions.shared.servers.first { $0.name == s.name }
            if existing?.url == s.url, existing?.disabled == false { continue }
            var c = Extensions.ServerConfig(name: s.name)
            c.url = s.url
            Extensions.shared.upsertServer(c)
        }
    }

    /// Re-adds the servers if a token exists but mcp.json lost them (e.g. edited by hand).
    func restoreIfNeeded() {
        if connected { installServers() }
    }

    // MARK: Direct calls (watchers)

    enum CallResult { case ok(Any), notConnected(String), failed(String) }

    /// Calls a tool on one of the Google servers directly and decodes its JSON text result.
    func call(_ server: String, _ tool: String, _ args: [String: Any]) async -> CallResult {
        guard connected else { return .notConnected("Google account not connected (Settings › Google account)") }
        guard let c = MCPHub.shared.clients[server] else { installServers(); return .failed("\(server) is starting") }
        if c.status != "ready" { return c.needsAuth ? .notConnected("Google sign-in expired — sign in again in Settings › Google account") : .failed("\(server): \(c.status)\(c.lastError.map { " — \($0)" } ?? "")") }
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

// MARK: - Settings

struct GoogleAccountSettings: View {
    @ObservedObject var g = GoogleAccount.shared
    @ObservedObject var hub = MCPHub.shared
    @State private var secret = ""
    @State private var showSetup = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if g.connected {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text("Connected\(g.email.map { " as \($0)" } ?? "")").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Sign in again") { Task { try? await g.signIn() } }.controlSize(.small).disabled(g.busy)
                    Button("Disconnect") { Task { await g.signOut() } }.controlSize(.small)
                }
                HStack(spacing: 12) {
                    ForEach(GoogleAccount.services, id: \.name) { s in
                        let c = hub.clients[s.name]
                        HStack(spacing: 4) {
                            Circle().fill(c?.status == "ready" && c?.needsAuth == false ? Color.green : c == nil ? .gray : .orange).frame(width: 6, height: 6)
                            Text("\(s.title)\(c.map { $0.status == "ready" ? " · \($0.tools.count)" : " · \($0.status)" } ?? "")").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Agents use Gmail, Google Calendar, Google Tasks and Google Contacts directly through Google's official connectors. Nothing is read from the Mac's Mail or Calendar apps.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Connect Gmail, Google Calendar, Tasks and Contacts through Google's official connectors. Google needs you to create your own sign-in client once (about two minutes, free).")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(isExpanded: $showSetup) {
                    VStack(alignment: .leading, spacing: 6) {
                        step(1, "Open Google Cloud's personal setup and pick or create a project.") {
                            Button("Open Google Cloud setup") { NSWorkspace.shared.open(URL(string: GoogleAccount.setupURL)!) }.controlSize(.small)
                        }
                        step(2, "Choose Web application, keep “Use this client for an AI-powered agent” ticked, and add this redirect URI:") {
                            HStack {
                                Text(GoogleAccount.redirectURI).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                                Button(copied ? "Copied" : "Copy") {
                                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(GoogleAccount.redirectURI, forType: .string)
                                    copied = true
                                }.controlSize(.mini)
                            }
                        }
                        step(3, "Accept and continue. Copy the Client ID and Client secret it shows into the fields below.") { EmptyView() }
                        step(4, "If a service later says its API is disabled, enable them all here:") {
                            Button("Enable Google APIs") { NSWorkspace.shared.open(URL(string: GoogleAccount.enableAPIsURL)!) }.controlSize(.small)
                        }
                    }.padding(.top, 4)
                } label: { Text("How to set it up").font(.system(size: 12, weight: .medium)) }
                TextField("Client ID (…apps.googleusercontent.com)", text: $g.clientID).textFieldStyle(.roundedBorder).font(.system(size: 12))
                HStack {
                    SecureField(g.hasSecret ? "Client secret saved in Keychain — paste to replace" : "Client secret", text: $secret)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))
                        .onSubmit { if !secret.isEmpty { g.setSecret(secret); secret = "" } }
                    Button("Save") { g.setSecret(secret); secret = "" }.controlSize(.small).disabled(secret.isEmpty)
                }
                Button {
                    if !secret.isEmpty { g.setSecret(secret); secret = "" }
                    Task { try? await g.signIn() }
                } label: {
                    HStack(spacing: 6) {
                        if g.busy { ProgressView().controlSize(.mini) }
                        Text(g.busy ? "Waiting for Google in your browser…" : "Sign in with Google")
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(g.busy || g.clientID.trimmingCharacters(in: .whitespaces).isEmpty || (!g.hasSecret && secret.isEmpty))
            }
            if let e = g.lastError { Text(e).font(.system(size: 11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func step<V: View>(_ n: Int, _ text: String, @ViewBuilder _ extra: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.system(size: 11, weight: .bold)).frame(width: 16, height: 16).background(Circle().fill(Color.primary.opacity(0.12)))
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
    }
}
