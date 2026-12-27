import CryptoKit
import Foundation
import Testing
@testable import SquadDive

/// A service on this Mac that asks for a sign-in the way real ones do: it publishes where to sign in, registers apps, checks
/// PKCE, hands out short-lived tokens, and takes every refresh token only once.
private final class FakeService: @unchecked Sendable {
    let port: UInt16
    private var server: HTTPServer?
    private let lock = NSLock()
    private var clients: [String: (secret: String?, redirect: String)] = [:]
    private var codes: [String: (challenge: String, client: String)] = [:]
    private var access: Set<String> = ["good-key"], refresh: Set<String> = []
    private(set) var authorized: [[String: String]] = [], refreshes = 0, registrations = 0, failures: [String] = []
    var registers = true, forbids: String?, person = "sam@example.com", toolCount = 3

    var url: String { "http://127.0.0.1:\(port)/mcp" }
    private var origin: String { "http://127.0.0.1:\(port)" }

    init() throws {
        port = UInt16.random(in: 20_000...45_000)
        server = try HTTPServer(port: port) { [weak self] r in self?.answer(r) ?? .text("", status: 404) }
    }
    deinit { server?.stop() }

    func app(_ id: String, _ secret: String, redirect: String) { lock.withLock { clients[id] = (secret, redirect) } }
    func forget() { lock.withLock { access = ["good-key"] } }

    private func answer(_ r: HTTPServer.Request) -> HTTPServer.Response {
        lock.withLock {
            switch r.path {
            case "/.well-known/oauth-protected-resource/mcp": return .json(["resource": url, "authorization_servers": [origin], "scopes_supported": ["read", "write"]])
            case "/.well-known/oauth-authorization-server":
                var o: [String: Any] = ["issuer": origin, "authorization_endpoint": origin + "/authorize", "token_endpoint": origin + "/token",
                                        "scopes_supported": ["read", "write", "offline_access"], "prompt_values_supported": ["login", "select_account"],
                                        "token_endpoint_auth_methods_supported": registers ? ["none"] : ["client_secret_basic"], "authorization_response_iss_parameter_supported": true]
                if registers { o["registration_endpoint"] = origin + "/register" }
                return .json(o)
            case "/register":
                let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
                registrations += 1
                let id = "client-\(registrations)"
                clients[id] = (nil, (o["redirect_uris"] as? [String])?.first ?? "")
                return .json(["client_id": id, "token_endpoint_auth_method": "none"], status: 201)
            case "/authorize":
                authorized.append(r.query)
                guard let id = r.query["client_id"], let c = clients[id], c.redirect == r.query["redirect_uri"], r.query["code_challenge_method"] == "S256" else {
                    failures.append("authorize \(r.query)"); return .text("bad request", status: 400)
                }
                let code = UUID().uuidString
                codes[code] = (r.query["code_challenge"] ?? "", id)
                var back = URLComponents(string: c.redirect)!
                back.queryItems = [.init(name: "code", value: code), .init(name: "state", value: r.query["state"]), .init(name: "iss", value: origin)]
                return .init(status: 302, headers: ["Location": back.url!.absoluteString])
            case "/token":
                var f = HTTPServer.parseQuery(String(decoding: r.body, as: UTF8.self))
                if let basic = r.headers["authorization"]?.split(separator: " ").last, let d = Data(base64Encoded: String(basic)) {
                    let p = String(decoding: d, as: UTF8.self).components(separatedBy: ":")
                    f["client_id"] = p[0]; f["client_secret"] = p[1]
                }
                guard let id = f["client_id"], let c = clients[id], c.secret == f["client_secret"] else { return .json(["error": "invalid_client"], status: 401) }
                if f["grant_type"] == "refresh_token" {
                    guard refresh.remove(f["refresh_token"] ?? "") != nil else { failures.append("reused refresh token"); return .json(["error": "invalid_grant"], status: 400) }
                    refreshes += 1
                } else {
                    let proof = Data(SHA256.hash(data: Data((f["code_verifier"] ?? "").utf8))).base64URL
                    guard let k = codes.removeValue(forKey: f["code"] ?? ""), k.client == id, k.challenge == proof else { return .json(["error": "invalid_grant"], status: 400) }
                }
                let a = "a-" + UUID().uuidString, n = "r-" + UUID().uuidString
                access.insert(a); refresh.insert(n)
                return .json(["access_token": a, "refresh_token": n, "expires_in": 3600, "token_type": "Bearer", "email": person])
            case "/mcp":
                guard let bearer = r.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: ""), access.contains(bearer) else { return .json(["error": "invalid_token"], status: 401) }
                let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
                guard let id = o["id"] else { return .text("", status: 202) }
                switch o["method"] as? String {
                case "initialize": return .json(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:] as [String: Any]], "serverInfo": ["name": "fake", "version": "1"]]])
                case "tools/list":
                    let tools: [[String: Any]] = [
                        ["name": "search_issues", "description": "Search issues", "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true]],
                        ["name": "createIssue", "description": "Make an issue", "inputSchema": ["type": "object"]],
                        ["name": "delete_issue", "description": "Delete an issue for good", "inputSchema": ["type": "object"], "annotations": ["destructiveHint": true]],
                    ] + (3..<max(3, toolCount)).map { ["name": "extra_\($0)", "description": "Something else entirely", "inputSchema": ["type": "object"]] }
                    return .json(["jsonrpc": "2.0", "id": id, "result": ["tools": tools]])
                default:
                    if let forbids { return .json(["message": forbids], status: 403) }
                    return .json(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": "ok"]]]])
                }
            default: return .text("", status: 404)
            }
        }
    }
}

/// Connecting services end to end, against the service above: nothing here leaves this Mac.
@Suite("Connectors", .serialized) @MainActor
struct ConnectorTests {
    init() {
        _ = TestEnv.dataDir
        if Gateway.shared.port == 8765 { Gateway.shared.port = Int.random(in: 46_000...60_000) }   // the app may be running on the usual one
        // Stands in for the person allowing access: follows the consent page's redirect back to the app.
        MCPAuth.openURL = { u in Task.detached { _ = try? await URLSession.shared.data(from: u) } }
        Extensions.shared.removeServers(Set(Extensions.shared.servers.map(\.name)))
    }

    private func connector(_ s: FakeService, _ auth: Connector.Auth = .browser) -> Connector {
        Connector(id: "fake", name: "Fake", line: "", category: .work, url: s.url, auth: auth, site: "https://example.com")
    }
    private var servers: [Extensions.ServerConfig] { Extensions.shared.servers }

    @Test func signingInConnectsAndNamesTheAccount() async throws {
        let s = try FakeService()
        #expect(await Connections.shared.connect(connector(s)) == nil)
        #expect(servers.map(\.name) == ["fake"] && servers.first?.account == "sam@example.com" && servers.first?.connector == "fake")
        #expect(MCPHub.shared.clients["fake"]?.tools.count == 3 && s.failures.isEmpty)
        let asked = try #require(s.authorized.first)
        #expect(asked["scope"] == "read write offline_access" && asked["resource"] == s.url && asked["prompt"] == nil)
        #expect(Connections.shared.steps["fake"] == nil)
        // The token stays out of the file agents and people can read.
        let file = try String(contentsOf: Extensions.shared.mcpFile, encoding: .utf8), token = try #require(MCPAuth.token(for: "fake"))
        #expect(!file.contains(token.access) && file.contains("sam@example.com"))
    }

    @Test func aSecondAccountSitsNextToTheFirst() async throws {
        let s = try FakeService()
        #expect(await Connections.shared.connect(connector(s)) == nil)
        s.person = "sam@work.example"
        #expect(await Connections.shared.connect(connector(s)) == nil)
        #expect(servers.map(\.name) == ["fake", "fake-2"] && servers.map(\.account) == ["sam@example.com", "sam@work.example"])
        #expect(s.registrations == 1 && s.authorized.last?["prompt"] == "select_account", "one registration, and the service asks which account")
        #expect(MCPAuth.token(for: "fake")?.access != MCPAuth.token(for: "fake-2")?.access)
        // Each account's tools say whose they are.
        let from = MCPHub.shared.toolDefinitions().compactMap { $0["description"] as? String }.filter { $0.contains("Search issues") }
        #expect(from == ["[fake, sam@example.com] Search issues", "[fake-2, sam@work.example] Search issues"])
        Connections.shared.disconnect(.init(servers: [servers[0]]))
        #expect(servers.map(\.name) == ["fake-2"] && MCPAuth.token(for: "fake") == nil && MCPAuth.token(for: "fake-2") != nil)
    }

    @Test func agentsInParallelShareOneRefresh() async throws {
        let s = try FakeService()
        #expect(await Connections.shared.connect(connector(s)) == nil)
        var t = try #require(MCPAuth.token(for: "fake"))
        t.expires = Date().addingTimeInterval(-10)
        MCPAuth.store(t, for: "fake")
        s.forget()
        let got = await withTaskGroup(of: String?.self) { g in
            for _ in 0..<12 { g.addTask { await MCPAuth.validToken(for: "fake")?.access } }
            return await g.reduce(into: Set<String?>()) { $0.insert($1) }
        }
        #expect(got.count == 1 && got.first != t.access && s.refreshes == 1 && s.failures.isEmpty)
        // A token the service dropped early is refreshed in the middle of a call.
        s.forget()
        let c = try #require(MCPHub.shared.clients["fake"])
        _ = try await c.call("search_issues", arguments: [:])
        #expect(s.refreshes == 2)
    }

    @Test func walkingAwayLeavesNothingBehind() async throws {
        let s = try FakeService(), open = MCPAuth.openURL
        defer { MCPAuth.openURL = open }
        MCPAuth.openURL = { _ in }
        let going = Task { await Connections.shared.connect(connector(s)) }
        for _ in 0..<300 { if case .browser = Connections.shared.steps["fake"] { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        guard case .browser(let page) = Connections.shared.steps["fake"] else { Issue.record("the browser never opened"); return }
        #expect(page.path == "/authorize")
        Connections.shared.cancel("fake")
        #expect(await going.value == "Cancelled.")
        #expect(servers.isEmpty && MCPAuth.token(for: "fake") == nil && Connections.shared.steps["fake"] == nil)
    }

    @Test func anAppThePersonMadeSignsIn() async throws {
        let s = try FakeService()
        s.registers = false
        let c = connector(s, .ownApp(page: "https://example.com", steps: []))
        #expect(await Connections.shared.connect(c) == "Add the app's client ID first.")
        s.app("mine", "s3cret", redirect: MCPAuth.redirectURI)
        #expect(await Connections.shared.connect(c, own: .init(id: "mine", secret: "wrong", method: "", redirect: "")) != nil)
        #expect(servers.isEmpty)
        #expect(await Connections.shared.connect(c, own: .init(id: "mine", secret: "s3cret", method: "", redirect: "")) == nil)
        #expect(MCPAuth.client(for: s.url)?.own == true && MCPAuth.client(for: s.url)?.method == "client_secret_basic")
        #expect(await Connections.shared.connect(c) == nil, "the next account needs no client ID again")
        #expect(servers.count == 2)
    }

    @Test func aKeyIsCheckedBeforeItsSaved() async throws {
        let s = try FakeService(), c = connector(s, .key(name: "API key", page: "https://example.com"))
        let refused = await Connections.shared.connect(c, key: "bad-key")
        #expect(refused?.contains("didn't accept it") == true && servers.isEmpty && MCPAuth.token(for: "fake") == nil)
        #expect(await Connections.shared.connect(c, key: " good-key ") == nil)
        #expect(MCPAuth.token(for: "fake")?.isKey == true && MCPHub.shared.clients["fake"]?.status == "ready")
        // Replacing it with a wrong one keeps the one that works.
        let a = Connections.Account(servers: [servers[0]])
        #expect(await Connections.shared.connect(c, key: "bad-key", again: a) != nil)
        #expect(MCPAuth.token(for: "fake")?.access == "good-key" && servers.count == 1)
    }

    @Test func addingByAddressOpensTheSignInWhenNeeded() async throws {
        let s = try FakeService()
        let c = try #require(CustomConnectorPage.config(name: "My Service!", address: s.url, variables: ""))
        #expect(c.name == "my-service")
        #expect(await Connections.shared.add(c, key: "") == nil)
        #expect(servers.map(\.name) == ["my-service"] && s.authorized.count == 1)
    }

    @Test func aRefusedCallIsNotASignOut() async throws {
        let s = try FakeService()
        #expect(await Connections.shared.connect(connector(s)) == nil)
        s.forbids = "You can't edit this project"
        let c = try #require(MCPHub.shared.clients["fake"])
        do { _ = try await c.call("createIssue", arguments: [:]); Issue.record("should have failed") } catch { #expect(error.localizedDescription.contains("You can't edit this project")) }
        #expect(!c.needsAuth && c.status == "ready")
    }

    // MARK: What agents may do

    @Test func rulesDecideBeforeTheTrustSetting() async throws {
        let s = try FakeService()
        #expect(await Connections.shared.connect(connector(s)) == nil)
        let service = try #require(Connections.shared.services(servers).first)
        func check(_ t: String, _ trust: TrustMode) -> Policy.Decision { let n = MCPHub.fullName("fake", t); return Policy.check(tool: n, input: Tools.annotate(n, [:]), trust: trust) }
        #expect(check("search_issues", .askFirst).isAllow && check("delete_issue", .askFirst).isAsk && check("createIssue", .askFirst).isAsk && check("delete_issue", .autonomous).isAllow)
        Connections.shared.rule(["delete_issue"], "ask", in: service)
        Connections.shared.rule(["createIssue"], "allow", in: service)
        #expect(check("delete_issue", .autonomous).isAsk && check("createIssue", .askFirst).isAllow)
        let before = MCPHub.shared.clients["fake"].map(ObjectIdentifier.init)
        Connections.shared.rule(["delete_issue"], "off", in: service)
        if case .deny = check("delete_issue", .autonomous) {} else { Issue.record("a tool that's off must not run") }
        #expect(!MCPHub.shared.toolDefinitions().contains { ($0["name"] as? String)?.contains("delete_issue") == true })
        #expect(MCPHub.shared.clients["fake"].map(ObjectIdentifier.init) == before, "changing a rule doesn't reconnect")
        Extensions.shared.reload()
        #expect(servers.first?.rules == ["delete_issue": "off", "createIssue": "allow"], "rules are kept")
    }

    @Test func manyToolsAreLookedUpInsteadOfSentEveryTime() async throws {
        let s = try FakeService()
        s.toolCount = 60
        #expect(await Connections.shared.connect(connector(s)) == nil)
        let hub = MCPHub.shared
        #expect(hub.offered([]).compactMap { $0["name"] as? String } == [MCPHub.lookup])
        let hits = hub.find("find my issues about billing").compactMap { $0["name"] as? String }
        #expect(hits.first == "mcp__fake__search_issues" && hits.contains("mcp__fake__createIssue") && !hits.contains("mcp__fake__extra_5"))
        #expect(hub.offered(Set(hits)).count == hits.count + 1 && hub.find("weather in Oslo").isEmpty)
        #expect(hub.resolve("mcp__fake__extra_7") != nil, "a tool still runs when it's called without looking it up")
        s.toolCount = 10
        hub.reconnect("fake")
        for _ in 0..<300 where hub.clients["fake"]?.status != "ready" { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(hub.offered([]).count == 10)
    }

    // MARK: The directory

    @Test func everyServiceIsComplete() {
        let all = Connector.all
        #expect(Set(all.map(\.id)).count == all.count && all.count > 70)
        for c in all {
            #expect((c.url == nil) == (!c.command.isEmpty || c.auth == .google), "\(c.id) has one way to connect")
            if let u = c.url.flatMap(URL.init) { #expect(MCPAuth.isWeb(u), "\(c.id)") }
            #expect(URL(string: c.site)?.scheme == "https" && !c.line.isEmpty && c.line.count < 80 && !c.line.hasSuffix("."), "\(c.id)")
            #expect(FileManager.default.fileExists(atPath: Self.logos.appendingPathComponent(c.id + ".png").path), "\(c.id) has no logo")
        }
        #expect(Connector.featured.allSatisfy { Connector.find($0) != nil })
        for k in Connector.Category.allCases { #expect(all.contains { $0.category == k }) }
        #expect(Set(PopularSkill.all.map(\.id)).count == PopularSkill.all.count && PopularSkill.all.map(\.installs) == PopularSkill.all.map(\.installs).sorted(by: >))
        #expect(Connector.named("Google Calendar")?.id == "google" && Connector.named("jira")?.id == "atlassian" && Connector.named("nothing like it") == nil)
    }
    private static let logos = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Logos").standardizedFileURL

    @Test func googleAccountsHaveTheirOwnServers() {
        let g = GoogleAccount.services[0]
        #expect(GoogleAccount.name(g, "") == g.name && GoogleAccount.slot(of: g.name) == "")
        #expect(GoogleAccount.slot(of: GoogleAccount.name(g, "2")) == "2" && GoogleAccount.isGoogleName(g.name + "-3") && !GoogleAccount.isGoogleName("gmailish"))
        let list = GoogleAccount.services.flatMap { s in ["", "2"].map { slot in var c = Extensions.ServerConfig(name: GoogleAccount.name(s, slot)); c.url = s.url; c.connector = "google"; return c } }
        let found = Connections.shared.services(list)
        #expect(found.count == 1 && found[0].accounts.count == 2 && found[0].accounts.allSatisfy { $0.servers.count == GoogleAccount.services.count })
    }

    @Test func commandsKeepTheirQuotes() throws {
        let c = try #require(CustomConnectorPage.config(name: "Files", address: "npx -y server \"/Users/me/My Files\"", variables: "A=1\nB = two=2\nbad"))
        #expect(c.command == "npx" && c.args == ["-y", "server", "/Users/me/My Files"] && c.env == ["A": "1", "B": "two=2"])
        #expect(CustomConnectorPage.config(name: "x", address: "ftp://a.b", variables: "") == nil && CustomConnectorPage.config(name: "", address: "npx a", variables: "") == nil)
    }

    // MARK: Skills

    @Test func aSkillIsFoundInItsRepository() {
        let files = ["README.md", ".agents/skills/pdf/SKILL.md", "skills/pdf/SKILL.md", "skills/docx/SKILL.md"]
        #expect(Catalog.folder(of: "pdf", in: files) == "skills/pdf" && Catalog.folder(of: "pdf", in: files, hint: ".agents/skills/pdf") == ".agents/skills/pdf")
        #expect(Catalog.folder(of: "nope", in: files) == nil && Catalog.folder(of: "solo", in: ["SKILL.md"]) == "")
        let found = Catalog.found(["skills": [["skillId": "a", "source": "x/y", "installs": 1], ["skillId": "b", "source": "x/y", "installs": 9], ["skillId": "c", "source": "../../etc", "installs": 99]]])
        #expect(found.map(\.name) == ["b", "a"], "most installed first, and only real repositories")
    }

    @Test func aSkillStaysInItsFolder() throws {
        let dir = TestEnv.dataDir.appendingPathComponent("incoming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: ../../escape\ndescription: x\n---\nHi".write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("notes").path, withDestinationPath: "/etc/hosts")
        let (failure, warnings) = Catalog.shared.install(.init(name: "../../escape", description: "", source: "test", path: "", dir: dir))
        #expect(failure == nil && warnings.contains { $0.contains("links to a file outside") })
        let mine = try #require(Extensions.shared.skills.first { $0.name == "../../escape" })
        #expect(mine.dir.deletingLastPathComponent().standardizedFileURL.path == Extensions.shared.skillsDir.standardizedFileURL.path)
        try FileManager.default.removeItem(at: mine.dir)
        Extensions.shared.reload()
        #expect(SkillPage.instructions("---\nname: a\n---\n\n# Hi") == "# Hi" && SkillPage.Item.words("web-design_guidelines") == "Web design guidelines")
    }
}
