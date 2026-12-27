import AppKit

/// How other apps and scripts reach the crew: `POST /api/ask` (returns the reply) and `squaddive://` links.
enum Inbound {
    /// POST /api/ask {text, agent?, wait?} — runs the request and (by default) returns the reply.
    @MainActor
    static func ask(_ body: [String: Any]) async -> HTTPServer.Response {
        let text = (body["text"] as? String ?? body["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .json(["error": "text is required"], status: 400) }
        let agent = (body["agent"] as? String).flatMap { Crew.shared.agent(named: $0) } ?? Crew.shared.chief
        let s = Crew.shared.session(for: agent).isBusy ? Crew.shared.subtaskSession(for: agent) : Crew.shared.session(for: agent)
        if (body["wait"] as? Bool) == false {
            Task { _ = await s.runAndWait(text, origin: "API") }
            return .json(["ok": true, "accepted": true], status: 202)
        }
        let reply = await s.runAndWait(text, origin: "API")
        return .json(["ok": s.phase != .failed, "reply": reply, "agent": agent.name])
    }

    /// squaddive://run?text=…&token=…&agent=…  ·  squaddive://open (the window)  ·  squaddive://ask?text=… (pre-fills the command bar)
    @MainActor
    static func handle(url: URL, bar: CommandBarController?) {
        guard url.scheme?.lowercased() == "squaddive" else { return }
        let q = HTTPServer.parseQuery(url.query ?? "")
        let text = (q["text"] ?? q["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = q["agent"].flatMap { Crew.shared.agent(named: $0) }
        let verb = (url.host ?? "").lowercased()
        if verb == "run", !text.isEmpty, let t = q["token"], !Dashboard.shared.apiToken.isEmpty, Gateway.constantTimeEqual(t, Dashboard.shared.apiToken) {
            let a = agent ?? Crew.shared.chief
            if Crew.shared.session(for: a).isBusy {
                let s = Crew.shared.subtaskSession(for: a)
                Task { _ = await s.runAndWait(text, origin: "Link") }
            } else {
                Crew.shared.session(for: a).run(text, origin: "Link")
            }
            return
        }
        // No (valid) token: never act on a link alone — show it for the user to confirm.
        guard let bar else { return }
        if text.isEmpty, verb != "ask" { ChatWindowController.shared.show(agent: agent); return }
        bar.show(target: agent)
        // With no words in the link, what was typed there before stays.
        if !text.isEmpty { bar.text = text }
    }
}
