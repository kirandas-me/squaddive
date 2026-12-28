import AppKit
import CryptoKit
import Foundation
import Security

/// Sign-in for remote MCP servers (OAuth 2.1, MCP authorization spec 2025-06-18): protected-resource metadata →
/// authorization-server metadata → registering the app (or the person's own app) → PKCE authorization in their browser →
/// loopback callback on SquadDive's local gateway → tokens in the Keychain, refreshed automatically.
/// Keys the person pastes for a service are kept the same way, and sent as the bearer token.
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
        /// How the client proves itself at the token endpoint (nil: the secret in the form, when there is one).
        var authMethod: String? = nil
        var expired: Bool { expires.map { $0 < Date().addingTimeInterval(60) } ?? false }
        /// A pasted key rather than a sign-in.
        var isKey: Bool { clientID.isEmpty }

        static func key(_ value: String, for url: String) -> Token {
            Token(access: value, refresh: nil, expires: nil, clientID: "", clientSecret: nil, tokenEndpoint: "", resource: url)
        }
    }

    /// The app a service knows us as: one that registered itself, or one the person made there.
    struct Client: Codable, Equatable {
        var id: String
        var secret: String?
        var method: String
        var redirect: String
        var own = false
    }

    struct AuthError: Error, LocalizedError {
        let m: String
        var cancelled = false
        init(_ m: String, cancelled: Bool = false) { self.m = m; self.cancelled = cancelled }
        var errorDescription: String? { m }
    }

    private static let tokens = SecretStore("mcp-oauth")
    private static let clients = SecretStore("mcp-client")
    private static let lock = NSLock()
    private static var cache: [String: Token] = [:]

    // MARK: Keychain

    static func token(for server: String) -> Token? {
        lock.lock(); defer { lock.unlock() }
        if let t = cache[server] { return t }
        guard let d = tokens.read(server), let t = try? JSONDecoder().decode(Token.self, from: d) else { return nil }
        cache[server] = t
        return t
    }

    static func store(_ t: Token, for server: String) {
        lock.withLock { keep(t, for: server) }
    }

    private static func keep(_ t: Token, for server: String) {
        cache[server] = t
        tokens.write((try? JSONEncoder().encode(t)) ?? Data(), server, label: "\(server) sign-in")
    }

    /// Stores a refreshed sign-in, unless the one it came from is gone by now (disconnected, or signed in anew meanwhile).
    private static func store(_ t: Token, for server: String, replacing old: Token) -> Bool {
        lock.withLock {
            guard cache[server]?.refresh == old.refresh else { return false }
            keep(t, for: server)
            return true
        }
    }

    static func signOut(_ server: String) {
        lock.withLock { cache[server] = nil; tokens.delete(server) }
    }

    /// Moves a sign-in from one server name to another.
    static func move(_ from: String, to: String) {
        guard let t = token(for: from) else { return }
        store(t, for: to); signOut(from)
    }

    static func client(for url: String) -> Client? { clients.read(url).flatMap { try? JSONDecoder().decode(Client.self, from: $0) } }
    static func save(_ c: Client?, for url: String) {
        if let c, let d = try? JSONEncoder().encode(c) { clients.write(d, url, label: "\(URL(string: url)?.host ?? url) app") } else { clients.delete(url) }
    }

    // MARK: Refresh

    /// Agents work in parallel, and many services accept a refresh token only once: calls that find the same expired
    /// token share one refresh.
    private actor Refresher {
        var running: [String: Task<Token, Error>] = [:]
        func refresh(_ server: String, _ t: Token) async throws -> Token {
            if let r = running[server] { return try await r.value }
            // Someone else refreshed between our call failing and now.
            if let now = MCPAuth.token(for: server), now.access != t.access, !now.expired { return now }
            let task = Task { try await MCPAuth.exchange(server, t) }
            running[server] = task
            defer { running[server] = nil }
            return try await task.value
        }
    }
    private static let refresher = Refresher()

    /// A usable access token, refreshing it first if it has expired. Nil when the sign-in was for another address: a server
    /// that ends up with someone else's name doesn't get their token.
    static func validToken(for server: String, at url: String) async -> Token? {
        guard var t = token(for: server), sameOrigin(t.resource, url) else { return nil }
        if t.expired { t = (try? await refresh(server, t)) ?? t }
        return t
    }

    static func sameOrigin(_ a: String, _ b: String) -> Bool {
        guard let a = URL(string: a), let b = URL(string: b), let host = a.host?.lowercased() else { return false }
        func port(_ u: URL) -> Int { u.port ?? (u.scheme?.lowercased() == "http" ? 80 : 443) }
        return host == b.host?.lowercased() && a.scheme?.lowercased() == b.scheme?.lowercased() && port(a) == port(b)
    }

    static func refresh(_ server: String, _ t: Token) async throws -> Token { try await refresher.refresh(server, t) }

    private static func exchange(_ server: String, _ t: Token) async throws -> Token {
        guard let r = t.refresh, let url = URL(string: t.tokenEndpoint) else { throw AuthError("no refresh token") }
        var form = ["grant_type": "refresh_token", "refresh_token": r]
        if t.omitResource != true { form["resource"] = t.resource }
        let json = try await post(url, form: form, as: Client(id: t.clientID, secret: t.clientSecret, method: t.authMethod ?? "client_secret_post", redirect: ""))
        var new = try parseToken(json, clientID: t.clientID, clientSecret: t.clientSecret, tokenEndpoint: t.tokenEndpoint, resource: t.resource, previousRefresh: r)
        new.omitResource = t.omitResource
        new.authMethod = t.authMethod
        if store(new, for: server, replacing: t) { return new }
        guard let now = token(for: server) else { throw AuthError("signed out") }
        return now
    }

    // MARK: Sign-in

    /// Sign-ins waiting for the browser, by `state`.
    @MainActor private static var waiting: [String: (server: String, reply: CheckedContinuation<[String: String], Error>)] = [:]

    /// Most services take any loopback address, but those that only allow one of the two allow this one.
    @MainActor static var redirectURI: String { "http://localhost:\(Gateway.shared.port)/oauth/callback" }

    /// What a service says about signing in to it.
    struct Provider {
        var authorize: URL, token: URL
        var registration: URL?
        var userinfo: URL?
        var scopes: [String] = []
        var resource: String
        var issuer: String?
        var methods: [String] = []
        var prompts: [String] = []
        var namesIssuer = false
    }

    /// Runs the whole sign-in: opens the browser, waits for the person to finish, and stores the token under the server's name.
    /// `own` is an app they made in the service, for services that don't let apps register themselves.
    /// Returns the account they signed in with, when the service says.
    @MainActor @discardableResult
    static func signIn(server: String, url mcpURL: String, own: Client? = nil, another: Bool = false) async throws -> String? {
        if GoogleAccount.handles(mcpURL) { return try await GoogleAccount.shared.signIn(slot: GoogleAccount.slot(of: server)).email }
        guard let url = URL(string: mcpURL) else { throw AuthError("That address isn't valid.") }
        Gateway.shared.startServerIfNeeded()
        let redirect = redirectURI
        let p = try await provider(for: url)
        try Task.checkCancellation()

        // The app to sign in with: the person's own, one that already registered, or a new registration.
        let known = client(for: mcpURL).flatMap { $0.own || $0.redirect == redirect ? $0 : nil }
        var c: Client
        if var own {
            own.own = true; own.redirect = redirect
            own.method = method(for: p, secret: own.secret != nil)
            c = own
        } else if let known {
            c = known; c.redirect = redirect
        } else {
            c = try await register(at: p, redirect: redirect)
        }
        if c != known { save(c, for: mcpURL) }

        let verifier = randomURLSafe(48), state = randomURLSafe(24)
        var comps = URLComponents(url: p.authorize, resolvingAgainstBaseURL: false)!
        var items = (comps.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: c.id),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL),
            URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: p.resource),
        ]
        if !p.scopes.isEmpty { items.append(URLQueryItem(name: "scope", value: p.scopes.joined(separator: " "))) }
        // Adding a second account needs the service to ask which one, where it can.
        if another, let ask = ["select_account", "login"].first(where: p.prompts.contains) { items.append(URLQueryItem(name: "prompt", value: ask)) }
        comps.queryItems = items
        guard let authURL = comps.url else { throw AuthError("The service's sign-in page has no valid address.") }

        let params: [String: String]
        do { params = try await authorizeInBrowser(authURL, state: state, server: server) } catch {
            // The service may have forgotten a registration (it then shows an error page we can't see): start afresh next time.
            if !c.own { save(nil, for: mcpURL) }
            throw error
        }
        if let e = params["error"] {
            if !c.own { save(nil, for: mcpURL) }
            throw AuthError(e == "access_denied" ? "You didn't allow access, so nothing was connected." : "The service refused: \(params["error_description"] ?? e).", cancelled: e == "access_denied")
        }
        if p.namesIssuer || params["iss"] != nil, !same(params["iss"], p.issuer) { throw AuthError("The answer came from a different service than the one you signed in to, so it was ignored.") }
        guard let code = params["code"] else { throw AuthError("The service didn't finish the sign-in. Try again.") }

        let json = try await post(p.token, form: ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
                                                  "code_verifier": verifier, "resource": p.resource], as: c)
        var t = try parseToken(json, clientID: c.id, clientSecret: c.secret, tokenEndpoint: p.token.absoluteString, resource: p.resource, previousRefresh: nil)
        t.authMethod = c.method
        // Disconnected or cancelled while the service was answering.
        try Task.checkCancellation()
        store(t, for: server)
        MCPHub.shared.reconnect(server)
        if let label = account(in: json) { return label }
        guard let u = p.userinfo else { return nil }
        return (try? await getJSON(u, bearer: t.access)).flatMap(account)
    }

    /// Reads how to sign in to a server from its own metadata.
    static func provider(for url: URL) async throws -> Provider {
        let challenge = await probeChallenge(url)
        var issuer: URL?, resource = url.absoluteString
        var scopes = challenge.scope.map { $0.components(separatedBy: " ") } ?? []
        for u in protectedResourceCandidates(url, hinted: challenge.metadata) {
            guard let prm = try? await getJSON(u), let a = (prm["authorization_servers"] as? [String])?.first, let i = URL(string: a) else { continue }
            issuer = i
            if scopes.isEmpty { scopes = prm["scopes_supported"] as? [String] ?? [] }
            if let r = prm["resource"] as? String, sameOrigin(r, url.absoluteString) { resource = r }
            break
        }
        let base = issuer ?? URL(string: "\(url.scheme ?? "https")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")")!
        var meta: [String: Any]?
        var impostor: String?
        for u in authServerCandidates(base) {
            guard let m = try? await getJSON(u), m["authorization_endpoint"] != nil else { continue }
            // The document has to speak for the place it was found at (RFC 8414). Some name another path there, which is still them.
            if let i = m["issuer"] as? String, !sameOrigin(i, base.absoluteString) { impostor = i; continue }
            meta = m; break
        }
        if meta == nil, let impostor { throw AuthError("Its sign-in page says it belongs to \(URL(string: impostor)?.host ?? impostor), not to \(base.host ?? "this service"), so it wasn't opened.") }
        func link(_ key: String) -> URL? { (meta?[key] as? String).flatMap(URL.init) }
        // Servers from before metadata (2025-03-26) use fixed paths on their own origin.
        var p = Provider(authorize: link("authorization_endpoint") ?? base.appendingPathComponent("authorize"),
                         token: link("token_endpoint") ?? base.appendingPathComponent("token"), resource: resource)
        // Where the person signs in and where the answer goes belong together. Otherwise a server could send them to a service
        // they trust and collect the answer itself. The directory's own services are known, and one of them has two domains.
        guard together(p.authorize, p.token) || Connector.all.contains(where: { $0.url == url.absoluteString }) else {
            throw AuthError("It would sign you in at \(p.authorize.host ?? "one service") but send the answer to \(p.token.host ?? "another"), so it wasn't opened.")
        }
        guard isWeb(p.authorize), isWeb(p.token) else { throw AuthError("The service's sign-in page isn't secure (https), so it wasn't opened.") }
        p.registration = link("registration_endpoint") ?? (meta == nil ? base.appendingPathComponent("register") : nil)
        p.userinfo = link("userinfo_endpoint").flatMap { isWeb($0) ? $0 : nil }
        p.issuer = meta?["issuer"] as? String ?? base.absoluteString
        p.methods = meta?["token_endpoint_auth_methods_supported"] as? [String] ?? []
        p.prompts = meta?["prompt_values_supported"] as? [String] ?? []
        p.namesIssuer = meta?["authorization_response_iss_parameter_supported"] as? Bool ?? false
        let offered = meta?["scopes_supported"] as? [String] ?? []
        if scopes.isEmpty { scopes = offered.filter { !$0.contains(":") || $0.hasPrefix("mcp") }.prefix(12).map { $0 } }
        // Without this, some services sign the person out again after an hour.
        if offered.contains("offline_access"), !scopes.contains("offline_access") { scopes.append("offline_access") }
        p.scopes = scopes
        return p
    }

    /// Whether two issuers are the same one (a slash at the end doesn't matter).
    static func same(_ a: String?, _ b: String?) -> Bool {
        func bare(_ s: String?) -> String? { s.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } }
        return a != nil && bare(a) == bare(b)
    }

    /// Whether two pages belong to the same site: api.example.com and www.example.com do.
    static func together(_ a: URL, _ b: URL) -> Bool {
        func site(_ u: URL) -> String {
            let host = u.host?.lowercased() ?? "", parts = host.split(separator: ".")
            guard parts.count > 2, Int(parts.last!) == nil else { return host }
            // Under a host that rents out addresses, every address is someone else's.
            let shared = ["workers.dev", "vercel.app", "pages.dev", "netlify.app", "herokuapp.com", "github.io", "fly.dev", "onrender.com", "railway.app", "run.app",
                          "web.app", "amazonaws.com", "cloudfront.net", "azurewebsites.net", "ngrok.app", "ngrok.io", "ngrok-free.app", "auth0.com", "okta.com", "supabase.co"]
            if shared.contains(parts.suffix(2).joined(separator: ".")) { return host }
            let country = parts.last!.count == 2 && ["co", "com", "org", "net", "gov", "ac", "edu", "ne", "or"].contains(parts[parts.count - 2])
            return parts.suffix(country ? 3 : 2).joined(separator: ".")
        }
        return site(a) == site(b)
    }

    /// Browsers and tokens only ever go to https pages, or to this Mac.
    static func isWeb(_ u: URL) -> Bool {
        u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(u.host ?? ""))
    }

    /// How to prove who we are at the token endpoint, from what the service accepts.
    static func method(for p: Provider, secret: Bool) -> String {
        if !secret { return "none" }
        return p.methods.isEmpty || p.methods.contains("client_secret_post") ? "client_secret_post" : "client_secret_basic"
    }

    private static func register(at p: Provider, redirect: String) async throws -> Client {
        guard let url = p.registration, isWeb(url) else { throw AuthError("This service needs an app you create there first.") }
        let want = p.methods.isEmpty || p.methods.contains("none") ? "none" : method(for: p, secret: true)
        let body: [String: Any] = ["client_name": Brand.appName, "client_uri": Brand.website.absoluteString, "redirect_uris": [redirect],
                                   "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
                                   "token_endpoint_auth_method": want, "application_type": "native"]
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard let reg = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = reg["client_id"] as? String else {
            if code == 401 || code == 403 { throw AuthError("This service only lets apps it has approved sign in, and \(Brand.appName) isn't on its list yet.") }
            throw AuthError("The service didn't accept \(Brand.appName) as an app (HTTP \(code)).")
        }
        let secret = reg["client_secret"] as? String
        let method = reg["token_endpoint_auth_method"] as? String ?? (secret == nil ? "none" : want == "none" ? "client_secret_post" : want)
        return Client(id: id, secret: secret, method: method, redirect: redirect)
    }

    /// The account a token belongs to, from whatever the service sends along with it.
    static func account(in o: [String: Any]) -> String? {
        if let id = o["id_token"] as? String, let who = GoogleAccount.claim("email", in: id) ?? GoogleAccount.claim("name", in: id) { return who }
        func text(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty || $0.count > 80 ? nil : $0 } }
        for key in ["email", "workspace_name", "team_name", "organization_name", "login", "preferred_username", "name"] { if let s = text(o[key]) { return s } }
        for key in ["team", "user", "workspace", "organization", "account"] {
            if let d = o[key] as? [String: Any], let s = text(d["email"]) ?? text(d["name"]) { return s }
        }
        return nil
    }

    /// How a consent page is opened (the user's browser). Self-tests replace it to drive the loopback redirect themselves.
    @MainActor static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Opens the provider's consent page and waits (up to 10 minutes) for its redirect to reach `/oauth/callback`.
    @MainActor
    static func authorizeInBrowser(_ authURL: URL, state: String, server: String = "") async throws -> [String: String] {
        guard isWeb(authURL) else { throw AuthError("The service's sign-in page isn't secure (https), so it wasn't opened.") }
        Connections.shared.waiting(server, at: authURL)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                if Task.isCancelled { c.resume(throwing: AuthError("Cancelled.", cancelled: true)); return }
                waiting[state] = (server, c)
                openURL(authURL)
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) {
                    waiting.removeValue(forKey: state)?.reply.resume(throwing: AuthError("The sign-in took too long. Try again."))
                }
            }
        } onCancel: {
            Task { @MainActor in waiting.removeValue(forKey: state)?.reply.resume(throwing: AuthError("Cancelled.", cancelled: true)) }
        }
    }

    /// The loopback redirect lands here (Gateway route `/oauth/callback`).
    @MainActor
    static func handleCallback(_ query: [String: String]) -> HTTPServer.Response {
        guard let state = query["state"], let w = waiting.removeValue(forKey: state) else {
            return .html(page("This sign-in link has expired", "Start the connection again from \(Brand.appName)."))
        }
        w.reply.resume(returning: query)
        let ok = query["code"] != nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ChatWindowController.activateApp() }
        return .html(page(ok ? "You're signed in" : "Nothing was connected",
                          ok ? "You can close this tab and go back to \(Brand.appName)." : (query["error_description"] ?? "Access wasn't allowed.")))
    }

    private static func page(_ title: String, _ body: String) -> String {
        func safe(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        return """
        <!doctype html><meta charset="utf-8"><title>\(safe(title))</title>
        <style>:root{color-scheme:light dark}body{font:15px/1.5 -apple-system,system-ui,sans-serif;background:light-dark(#fcfcfb,#121213);color:light-dark(#111113,#f4f4f2);display:grid;place-items:center;height:90vh;margin:0}
        h2{font-size:20px;font-weight:500;letter-spacing:-.3px;margin:18px 0 4px}p{color:light-dark(#66666b,#9d9da3);margin:0}</style>
        <body><div style="text-align:center">\(SquadDiveMark.svg)<h2>\(safe(title))</h2><p>\(safe(body))</p></div><script>setTimeout(()=>window.close(),1500)</script>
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

    private static func getJSON(_ url: URL, bearer: String? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: 15)
        if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (d, r) = try await URLSession.shared.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw AuthError("no metadata at \(url)") }
        return o
    }

    static func post(_ url: URL, form: [String: String], as client: Client? = nil) async throws -> [String: Any] {
        guard isWeb(url) else { throw AuthError("The service's token address isn't secure (https).") }
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        var form = form
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let client {
            if client.method == "client_secret_basic", let s = client.secret {
                req.setValue("Basic " + Data("\(enc(client.id)):\(enc(s))".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            } else {
                form["client_id"] = client.id
                if client.method != "none", let s = client.secret { form["client_secret"] = s }
            }
        }
        req.httpBody = Data(form.map { "\($0.key)=\(enc($0.value))" }.joined(separator: "&").utf8)
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw AuthError("The service didn't finish the sign-in (HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        if let e = o["error"] as? String {
            let why = o["error_description"] as? String ?? ""
            throw AuthError("The service refused the sign-in (\(e)\(why.isEmpty ? "" : ": \(why)")).")
        }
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
