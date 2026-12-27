import AppKit
import CryptoKit
import Foundation
import Security

/// OAuth 2.1 sign-in for remote MCP servers (MCP authorization spec, 2025-06-18):
/// protected-resource metadata → authorization-server metadata → dynamic client registration → PKCE authorization
/// code in the user's browser → loopback callback on SquadDive's local gateway → tokens in the Keychain, refreshed
/// automatically. This is what turns "unauthorized (401)" into a "Sign in" button that actually connects.
enum MCPAuth {
    struct Token: Codable {
        var access: String
        var refresh: String?
        var expires: Date?
        var clientID: String
        var clientSecret: String?
        var tokenEndpoint: String
        var resource: String
        /// Providers that reject the RFC 8707 `resource` parameter (Google) get none on refresh.
        var omitResource: Bool? = nil
        var expired: Bool { expires.map { $0 < Date().addingTimeInterval(60) } ?? false }
    }

    struct AuthError: Error, LocalizedError { let m: String; init(_ m: String) { self.m = m }; var errorDescription: String? { m } }

    private static let service = "com.agentos.shell.mcp-oauth"
    private static let lock = NSLock()
    private static var cache: [String: Token] = [:]

    // MARK: Keychain

    static func token(for server: String) -> Token? {
        lock.lock(); defer { lock.unlock() }
        if let t = cache[server] { return t }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let t = try? JSONDecoder().decode(Token.self, from: d) else { return nil }
        cache[server] = t
        return t
    }

    static func store(_ t: Token, for server: String) {
        lock.lock(); cache[server] = t; lock.unlock()
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: server]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = (try? JSONEncoder().encode(t)) ?? Data()
        add[kSecAttrLabel as String] = "\(Brand.appName) — \(server) sign-in"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func signOut(_ server: String) {
        lock.lock(); cache[server] = nil; lock.unlock()
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: server] as CFDictionary)
    }

    // MARK: Refresh

    /// A usable access token, refreshing it first if it has expired.
    static func validToken(for server: String) async -> Token? {
        guard var t = token(for: server) else { return nil }
        if t.expired { t = (try? await refresh(server, t)) ?? t }
        return t
    }

    static func refresh(_ server: String, _ t: Token) async throws -> Token {
        guard let r = t.refresh, let url = URL(string: t.tokenEndpoint) else { throw AuthError("no refresh token") }
        var form = ["grant_type": "refresh_token", "refresh_token": r, "client_id": t.clientID]
        if t.omitResource != true { form["resource"] = t.resource }
        if let s = t.clientSecret { form["client_secret"] = s }
        let json = try await post(url, form: form)
        var new = try parseToken(json, clientID: t.clientID, clientSecret: t.clientSecret, tokenEndpoint: t.tokenEndpoint, resource: t.resource, previousRefresh: r)
        new.omitResource = t.omitResource
        store(new, for: server)
        return new
    }

    // MARK: Sign-in

    /// Pending browser sign-ins, by `state`.
    @MainActor private static var waiting: [String: CheckedContinuation<[String: String], Error>] = [:]

    /// Runs the whole sign-in: opens the browser and waits (up to 5 minutes) for the user to finish.
    @MainActor
    static func signIn(server: String, url mcpURL: String) async throws {
        if GoogleAccount.handles(mcpURL) { try await GoogleAccount.shared.signIn(); return }
        guard let resource = URL(string: mcpURL) else { throw AuthError("bad server URL") }
        Gateway.shared.startServerIfNeeded()
        let redirect = "http://127.0.0.1:\(Gateway.shared.port)/oauth/callback"

        // 1. Where does this server send people to sign in?
        let challenge = await probeChallenge(resource)
        var asIssuer: URL?
        var scopes: [String] = challenge.scope.map { $0.components(separatedBy: " ") } ?? []
        for prmURL in protectedResourceCandidates(resource, hinted: challenge.metadata) {
            if let prm = try? await getJSON(prmURL), let a = (prm["authorization_servers"] as? [String])?.first, let u = URL(string: a) {
                asIssuer = u
                if scopes.isEmpty { scopes = prm["scopes_supported"] as? [String] ?? [] }
                break
            }
        }
        let issuer = asIssuer ?? URL(string: "\(resource.scheme ?? "https")://\(resource.host ?? "")\(resource.port.map { ":\($0)" } ?? "")")!
        var meta: [String: Any]?
        for u in authServerCandidates(issuer) { if let m = try? await getJSON(u), m["authorization_endpoint"] != nil { meta = m; break } }
        // Legacy servers (2025-03-26) without metadata use fixed paths on the server's origin.
        let authorize = (meta?["authorization_endpoint"] as? String).flatMap(URL.init) ?? issuer.appendingPathComponent("authorize")
        let tokenURL = (meta?["token_endpoint"] as? String).flatMap(URL.init) ?? issuer.appendingPathComponent("token")
        let registration = (meta?["registration_endpoint"] as? String).flatMap(URL.init) ?? (meta == nil ? issuer.appendingPathComponent("register") : nil)
        if scopes.isEmpty, let s = meta?["scopes_supported"] as? [String] { scopes = s.filter { !$0.contains(":") || $0.hasPrefix("mcp") }.prefix(12).map { $0 } }

        // 2. Register SquadDive as a client (dynamic client registration), reusing an earlier registration if we have one.
        var clientID = token(for: server)?.clientID
        var clientSecret = token(for: server)?.clientSecret
        if clientID == nil || token(for: server)?.tokenEndpoint != tokenURL.absoluteString {
            guard let registration else {
                throw AuthError("\(server) doesn't support automatic app registration. Create an OAuth app on the provider's site with redirect URL \(redirect), then add its client ID as a header in Extensions.")
            }
            let body: [String: Any] = ["client_name": Brand.appName, "redirect_uris": [redirect], "grant_types": ["authorization_code", "refresh_token"],
                                       "response_types": ["code"], "token_endpoint_auth_method": "none", "application_type": "native"]
            var req = URLRequest(url: registration)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (d, r) = try await URLSession.shared.data(for: req)
            guard let reg = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = reg["client_id"] as? String else {
                throw AuthError("client registration failed (HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0)): \(String(decoding: d.prefix(200), as: UTF8.self))")
            }
            clientID = id
            clientSecret = reg["client_secret"] as? String
        }
        guard let clientID else { throw AuthError("no client id") }

        // 3. PKCE + browser.
        let verifier = randomURLSafe(48)
        let challengeS256 = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = randomURLSafe(24)
        var comps = URLComponents(url: authorize, resolvingAgainstBaseURL: false)!
        var items = (comps.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect), URLQueryItem(name: "code_challenge", value: challengeS256),
            URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: resource.absoluteString),
        ]
        if !scopes.isEmpty { items.append(URLQueryItem(name: "scope", value: scopes.joined(separator: " "))) }
        comps.queryItems = items
        guard let authURL = comps.url else { throw AuthError("bad authorization URL") }

        let params = try await authorizeInBrowser(authURL, state: state)
        if let e = params["error"] { throw AuthError("sign-in was not completed: \(params["error_description"] ?? e)") }
        guard let code = params["code"] else { throw AuthError("no authorization code returned") }

        // 4. Code → tokens.
        var form = ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect, "client_id": clientID,
                    "code_verifier": verifier, "resource": resource.absoluteString]
        if let s = clientSecret { form["client_secret"] = s }
        let json = try await post(tokenURL, form: form)
        let t = try parseToken(json, clientID: clientID, clientSecret: clientSecret, tokenEndpoint: tokenURL.absoluteString, resource: resource.absoluteString, previousRefresh: nil)
        store(t, for: server)
        MCPHub.shared.reconnect(server)
    }

    /// How a consent page is opened (the user's browser). Self-tests replace it to drive the loopback redirect themselves.
    @MainActor static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Opens the provider's consent page and waits (up to 5 minutes) for its redirect to reach `/oauth/callback`.
    @MainActor
    static func authorizeInBrowser(_ authURL: URL, state: String) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { c in
            waiting[state] = c
            openURL(authURL)
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                if let c = waiting.removeValue(forKey: state) { c.resume(throwing: AuthError("sign-in timed out — try again")) }
            }
        }
    }

    /// The loopback redirect lands here (Gateway route `/oauth/callback`).
    @MainActor
    static func handleCallback(_ query: [String: String]) -> HTTPServer.Response {
        guard let state = query["state"], let c = waiting.removeValue(forKey: state) else {
            return .html(page("This sign-in link has expired", "Start the connection again from \(Brand.appName)."))
        }
        c.resume(returning: query)
        let ok = query["code"] != nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ChatWindowController.activateApp() }
        return .html(page(ok ? "Connected to \(Brand.appName)" : "Sign-in cancelled",
                          ok ? "You can close this tab and return to \(Brand.appName)." : (query["error_description"] ?? query["error"] ?? "")))
    }

    private static func page(_ title: String, _ body: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(title)</title>
        <style>:root{color-scheme:light dark}body{font:15px/1.5 -apple-system,system-ui,sans-serif;background:light-dark(#fcfcfb,#121213);color:light-dark(#111113,#f4f4f2);display:grid;place-items:center;height:90vh;margin:0}
        h2{font-size:20px;font-weight:500;letter-spacing:-.3px;margin:18px 0 4px}p{color:light-dark(#66666b,#9d9da3);margin:0}</style>
        <body><div style="text-align:center">\(SquadDiveMark.svg)<h2>\(title)</h2><p>\(body)</p></div><script>setTimeout(()=>window.close(),1500)</script>
        """
    }

    // MARK: Discovery helpers

    private static func probeChallenge(_ url: URL) async -> (metadata: URL?, scope: String?) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"SquadDive","version":"0.2"}}}"#.utf8)
        guard let (_, r) = try? await URLSession.shared.data(for: req), let h = r as? HTTPURLResponse,
              let www = h.value(forHTTPHeaderField: "WWW-Authenticate") else { return (nil, nil) }
        return (param("resource_metadata", in: www).flatMap(URL.init), param("scope", in: www))
    }

    static func param(_ name: String, in header: String) -> String? {
        guard let r = header.range(of: #"\#(name)="([^"]*)""#, options: .regularExpression) else { return nil }
        let s = header[r]
        return s.split(separator: "\"", maxSplits: 2).dropFirst().first.map(String.init)
    }

    static func protectedResourceCandidates(_ u: URL, hinted: URL?) -> [URL] {
        let origin = "\(u.scheme ?? "https")://\(u.host ?? "")\(u.port.map { ":\($0)" } ?? "")"
        var out: [URL] = []
        if let hinted { out.append(hinted) }
        let path = u.path == "/" ? "" : u.path
        if !path.isEmpty, let p = URL(string: "\(origin)/.well-known/oauth-protected-resource\(path)") { out.append(p) }
        if let p = URL(string: "\(origin)/.well-known/oauth-protected-resource") { out.append(p) }
        return out
    }

    static func authServerCandidates(_ issuer: URL) -> [URL] {
        let origin = "\(issuer.scheme ?? "https")://\(issuer.host ?? "")\(issuer.port.map { ":\($0)" } ?? "")"
        let path = issuer.path == "/" ? "" : issuer.path
        return ["\(origin)/.well-known/oauth-authorization-server\(path)", "\(origin)/.well-known/openid-configuration\(path)",
                "\(origin)\(path)/.well-known/openid-configuration", "\(origin)/.well-known/oauth-authorization-server"].compactMap(URL.init)
    }

    private static func getJSON(_ url: URL) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (d, r) = try await URLSession.shared.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw AuthError("no metadata at \(url)") }
        return o
    }

    static func post(_ url: URL, form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw AuthError("token endpoint HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0): \(String(decoding: d.prefix(200), as: UTF8.self))")
        }
        if let e = o["error"] as? String { throw AuthError("\(e): \(o["error_description"] as? String ?? "")") }
        return o
    }

    static func parseToken(_ o: [String: Any], clientID: String, clientSecret: String?, tokenEndpoint: String, resource: String, previousRefresh: String?) throws -> Token {
        guard let access = o["access_token"] as? String else { throw AuthError("no access token in response") }
        let exp = (o["expires_in"] as? Double) ?? (o["expires_in"] as? NSNumber)?.doubleValue ?? Double(o["expires_in"] as? String ?? "")
        return Token(access: access, refresh: o["refresh_token"] as? String ?? previousRefresh, expires: exp.map { Date().addingTimeInterval($0) },
                     clientID: clientID, clientSecret: clientSecret, tokenEndpoint: tokenEndpoint, resource: resource)
    }

    static func randomURLSafe(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
