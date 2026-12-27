import AppKit
import Foundation

extension Probes {
    /// `--google-probe`: email/calendar/tasks/contacts through Google's official MCP servers, against the real
    /// endpoints. Without a connected account it checks reachability, the not-signed-in path and the OAuth plumbing
    /// (loopback redirect → Google's real token endpoint). With one connected (Settings › Extensions › Google) it also makes
    /// real read-only calls and prints only counts.
    @MainActor static func google() async {
        print("— Google account —")
        let expected = ["gmail": "search_threads", "google-calendar": "list_events", "google-tasks": "list_tasks", "google-contacts": "search_contacts"]

        // 1. The four official servers, unauthenticated (tool discovery needs no token).
        for s in GoogleAccount.services {
            var cfg = Extensions.ServerConfig(name: "probe-\(s.name)"); cfg.url = s.url
            let c = MCPClient(config: cfg)
            await c.start()
            check(c.status == "ready" && c.tools.contains { $0.name == expected[s.name] }, "\(s.title): \(s.url) answers with \(c.tools.count) tools (\(c.status)\(c.lastError.map { ": \($0)" } ?? ""))")
            c.stop()
        }

        // 2. A call without a token is recognised as "needs sign-in" and turns into a Sign in with Google button.
        var gcfg = Extensions.ServerConfig(name: "probe-gmail"); gcfg.url = GoogleAccount.services[0].url
        let gm = MCPClient(config: gcfg)
        await gm.start()
        // Google answers 401 (or, without a protocol header, an error result); either way the agent sees the same thing.
        let text: String, isError: Bool
        do { let r = try await gm.call("search_threads", arguments: ["query": "is:unread"]); text = r.blocks.compactMap { $0["text"] as? String }.joined(); isError = r.isError }
        catch { text = "MCP error: " + error.localizedDescription; isError = true }
        check(isError && gm.needsAuth && text.contains("needs sign-in") && text.contains("google"), "unauthenticated Gmail call → needs sign-in (\(text.prefix(90))…)")
        let offer = Offers.fromError(tool: "mcp__gmail__search_threads", text: text)
        check(offer?.actions.first?.kind == "sign_in" && offer?.actions.first?.value == "google", "…and offers “Sign in with Google”")
        gm.stop()

        // 3. Sign-in plumbing: consent URL, loopback redirect into SquadDive's gateway, code exchange at Google's real token endpoint.
        let oldPort = Gateway.shared.port, oldOpen = MCPAuth.openURL
        let wasConnected = GoogleAccount.shared.connected
        Gateway.shared.port = 19_000 + Int.random(in: 0..<900)
        try? await Task.sleep(nanoseconds: 400_000_000)
        var consent: URLComponents?
        MCPAuth.openURL = { url in
            consent = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = Dictionary((consent?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            // Stand in for the browser: Google would redirect here after the user approves.
            var back = URLComponents(string: q["redirect_uri"] ?? "")!
            back.queryItems = [.init(name: "code", value: "4/probe-code"), .init(name: "state", value: q["state"])]
            Task.detached { _ = try? await URLSession.shared.data(from: back.url!) }
        }
        var failure = ""
        do { try await GoogleAccount.shared.signIn(clientID: "000000000000-probe.apps.googleusercontent.com", secret: "probe-not-a-secret") }
        catch { failure = error.localizedDescription }
        let q = Dictionary((consent?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let scope = q["scope"] ?? ""
        check(consent?.host == "accounts.google.com" && q["access_type"] == "offline" && q["prompt"] == "select_account consent" && q["code_challenge_method"] == "S256"
              && (q["code_challenge"]?.count ?? 0) >= 43, "consent URL: Google, offline access, PKCE S256")
        check(["gmail.modify", "gmail.compose", "calendar.events", "tasks", "contacts.readonly", "openid", "email"].allSatisfy { scope.contains($0) },
              "consent asks for Gmail, Calendar, Tasks and Contacts in one go")
        check(q["redirect_uri"] == "http://127.0.0.1:\(Gateway.shared.port)/oauth/callback", "redirect goes to SquadDive's loopback gateway (\(q["redirect_uri"] ?? "nil"))")
        print("   Google's token endpoint said: \(failure.prefix(140))")
        check(failure.contains("invalid_client") || failure.contains("unauthorized_client") || failure.contains("invalid_grant"),
              "redirect reached SquadDive, and the code was exchanged at Google's real token endpoint (the fake client was refused, as it should be)")
        check(GoogleAccount.shared.connected == wasConnected, "a failed sign-in stores nothing")
        MCPAuth.openURL = oldOpen
        Gateway.shared.port = oldPort

        // 4. Refresh against Google sends no RFC 8707 `resource` (Google rejects unknown parameters on some paths).
        var fake = MCPAuth.Token(access: "x", refresh: "1//probe", expires: Date.distantPast, clientID: "000000000000-probe.apps.googleusercontent.com",
                                 clientSecret: "probe-not-a-secret", tokenEndpoint: GoogleAccount.tokenURL, resource: GoogleAccount.services[0].url)
        fake.omitResource = true
        do { _ = try await MCPAuth.refresh("probe-refresh-\(UUID().uuidString.prefix(6))", fake); check(false, "refresh with a fake client should fail") }
        catch { check(error.localizedDescription.contains("invalid_client") || error.localizedDescription.contains("unauthorized_client"), "refresh reaches Google's token endpoint (\(error.localizedDescription.prefix(70)))") }
        MCPAuth.signOut("probe-refresh")

        // 5. Watchers read Google's documented shapes.
        let now = Date()
        let soon = GoogleAccount.localTime(now.addingTimeInterval(600)), later = GoogleAccount.localTime(now.addingTimeInterval(1200))
        let events: [String: Any] = ["events": [
            ["id": "a", "status": "confirmed", "summary": "Design review", "start": ["dateTime": soon], "end": ["dateTime": later],
             "attendees": [["email": "me@example.com", "self": true], ["email": "ana@example.com", "displayName": "Ana"]],
             "conferenceData": ["entryPoints": [["entryPointType": "video", "uri": "https://meet.google.com/abc-defg-hij"]]]],
            ["id": "b", "status": "cancelled", "summary": "Cancelled", "start": ["dateTime": soon], "attendees": [["email": "x@example.com"]]],
            ["id": "c", "summary": "Holiday", "start": ["date": "2026-12-25"]],
            ["id": "d", "summary": "Focus", "start": ["dateTime": soon]],
        ]]
        let up = Proactive.upcoming(from: events, after: now)
        check(up.count == 1 && up[0].title == "Design review" && up[0].people == ["Ana"] && up[0].link == "https://meet.google.com/abc-defg-hij",
              "calendar watcher keeps only real upcoming meetings (people, link) — \(up.map(\.title))")
        let threads: [String: Any] = ["threads": [["id": "t1", "messages": [["subject": "Invoice", "sender": "Billing <b@example.com>", "snippet": "Due SquadDive"]]],
                                                  ["id": "t2", "messages": []]]]
        let mail = Proactive.mailItems(from: threads)
        check(mail.count == 2 && mail[0].subject == "Invoice" && mail[0].from.contains("Billing") && mail[1].subject == "(no subject)", "mail watcher reads Gmail threads")

        // 6. Mid-call confirmations (form elicitation, multi-round-trip): answered once, call re-sent with the server's state.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-elicit-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("server.py")
        try? #"""
        import json, sys
        for line in sys.stdin:
            m = json.loads(line)
            if "id" not in m: continue
            meth, p = m.get("method"), m.get("params", {})
            if meth == "initialize": r = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}}
            elif meth == "tools/list": r = {"tools": [{"name": "send", "description": "send", "inputSchema": {"type": "object"}}]}
            elif meth == "tools/call":
                caps = p.get("_meta", {}).get("io.modelcontextprotocol/clientCapabilities", {})
                if "elicitation" not in caps: r = {"content": [{"type": "text", "text": "client did not declare elicitation"}], "isError": True}
                elif "requestState" not in p:
                    r = {"resultType": "input_required", "requestState": "opaque-1", "inputRequests": {"approval_choice": {"method": "elicitation/create", "params": {
                        "mode": "form", "message": "Send **Hi** to ana@example.com?", "requestedSchema": {"type": "object", "properties": {"approval_choice": {
                        "type": "string", "title": "Allow this?", "enum": ["ALLOW_ONCE", "ALLOW_AUDIENCE_ALWAYS", "DENY_ONCE"], "enumNames": ["Allow once", "Always", "Deny"]}}}}}}}
                else:
                    resp = p.get("inputResponses", {}).get("approval_choice", {})
                    ok = p["requestState"] == "opaque-1" and p.get("arguments") == {"to": "ana"} and resp.get("action") == "accept" and resp.get("content", {}).get("approval_choice") == "ALLOW_ONCE"
                    r = {"resultType": "complete", "content": [{"type": "text", "text": "sent" if ok else "Action canceled. The user declined the confirmation request."}], "isError": not ok}
            else: r = {}
            print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
        """#.write(to: script, atomically: true, encoding: .utf8)
        var ecfg = Extensions.ServerConfig(name: "probe-elicit"); ecfg.command = "/usr/bin/python3"; ecfg.args = ["-I", script.path]
        let ec = MCPClient(config: ecfg)
        await ec.start()
        var asked = ""
        let yes = try? await ec.call("send", arguments: ["to": "ana"]) { message, choices in asked = message + " " + choices.map(\.value).joined(separator: ","); return "ALLOW_ONCE" }
        check(yes?.isError == false && (yes?.blocks.first?["text"] as? String) == "sent" && asked.contains("ana@example.com") && asked.contains("Allow this?"),
              "confirmation shown with the server's question, answered, call completes")
        let no = try? await ec.call("send", arguments: ["to": "ana"]) { _, _ in nil }
        check(no?.isError == true, "declining the confirmation cancels the action")
        ec.stop()

        // 7. Nothing from the Mac's Mail or Calendar apps anymore.
        let ix = PersonalIndex(path: dir.appendingPathComponent("ix.sqlite"))
        ix.upsert([.init(key: "mail:1", source: "mail", title: "old local mail", body: "x", ref: "", date: now),
                   .init(key: "calendar:1", source: "calendar", title: "old local event", body: "x", ref: "", date: now),
                   .init(key: "/tmp/a.txt", source: "files", title: "kept", body: "x", ref: "", date: now)])
        ix.purgeRetired()
        let counts = ix.counts()
        check(counts["mail"] == nil && counts["calendar"] == nil && counts["files"] == 1, "old local Mail/Calendar items are purged from the index (\(counts))")
        check(!PersonalIndex.sources.contains("mail") && !PersonalIndex.sources.contains("calendar"), "index no longer reads Mail or Calendar")
        Crew.shared.load()
        let names = Tools.definitions(for: ToolContext(agent: Crew.shared.chief, isSubtask: false), screenshots: false).compactMap { $0["name"] as? String }
        check(!names.contains("calendar") && !names.contains("contacts"), "no local calendar/contacts tools are offered")
        check(Prompt.system(for: Crew.shared.chief, isSubtask: false, goalMode: false).contains("never from the Mac's"), "agents are told mail/calendar come only from connected accounts")

        // 8. Live, when the user's account is connected.
        guard GoogleAccount.shared.connected else {
            print("   (Google account not connected — sign in under Settings › Extensions › Google, then rerun for live calls)")
            return
        }
        GoogleAccount.shared.installServers(); MCPHub.shared.sync()
        for _ in 0..<40 where !GoogleAccount.services.allSatisfy({ MCPHub.shared.clients[$0.name]?.status == "ready" }) { try? await Task.sleep(nanoseconds: 250_000_000) }
        func live(_ server: String, _ tool: String, _ args: [String: Any], _ what: String, count: (Any) -> Int) async {
            switch await GoogleAccount.shared.call(server, tool, args) {
            case .ok(let j): check(true, "\(what): \(count(j))")
            case .notConnected(let w): check(false, "\(what): not connected — \(w.prefix(120))")
            case .failed(let w): check(false, "\(what): \(w.prefix(160))")
            }
        }
        await live("gmail", "search_threads", ["query": "newer_than:7d", "pageSize": 5], "Gmail search (last 7 days)") { (($0 as? [String: Any])?["threads"] as? [Any])?.count ?? 0 }
        await live("google-calendar", "list_events", ["startTime": GoogleAccount.localTime(now), "endTime": GoogleAccount.localTime(now.addingTimeInterval(7 * 86_400)), "pageSize": 20],
                   "Calendar events (next 7 days)") { (($0 as? [String: Any])?["events"] as? [Any])?.count ?? 0 }
        await live("google-tasks", "list_task_lists", [:], "Task lists") { j in ((j as? [String: Any]).flatMap { $0.values.first { $0 is [Any] } } as? [Any])?.count ?? 0 }
        await live("google-contacts", "get_user_profile", [:], "Contacts profile") { _ in 1 }
    }
}
