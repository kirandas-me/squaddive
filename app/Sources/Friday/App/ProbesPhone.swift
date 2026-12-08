import Foundation

extension Probes {
    /// `--phone-probe`: the live phone line, end to end except Twilio itself. A WebSocket client plays Twilio's
    /// ConversationRelay side (setup, prompt, interrupt, dtmf) against Friday's real gateway, and the replies come
    /// from real Claude turns. Run with FRIDAY_DATA_DIR pointing at a scratch folder: it pairs a test contact.
    @MainActor static func phone() async {
        print("— Phone line —")
        Crew.shared.load()
        let g = Gateway.shared
        g.start()
        let port = 19_900 + Int.random(in: 0..<90)
        g.port = port
        g.publicURL = "https://phone-probe.example.test"
        g.enabled.insert("twilio")
        try? await Task.sleep(nanoseconds: 400_000_000)

        // Pair a test caller as the owner the same way a keypad code does.
        let handle = "+15550001111"
        let paired = await g.inbound(channel: "call", handle: handle, name: "Probe Owner", text: g.ownerCode)
        guard let contact = g.contact("call", handle), contact.owner else { check(false, "owner code pairs the caller (\(paired ?? "nil"))"); return }
        check(true, "owner code pairs the caller as owner")

        // 1. TwiML for a live call.
        guard let twiml = PhoneLine.shared.connectTwiML(contact: contact, greeting: "Hi \"Probe\" & co, it's Friday.", reason: String(repeating: "x", count: 1500)) else {
            check(false, "connect TwiML built"); return
        }
        let attrs = TwiMLAttrs(twiml)
        let url = attrs["url"] ?? ""
        check(attrs.ok, "TwiML is valid XML")
        check(url.hasPrefix("wss://phone-probe.example.test/twilio/relay?t="), "ConversationRelay url is the wss relay with a ticket")
        check(attrs["welcomeGreeting"] == "Hi \"Probe\" & co, it's Friday.", "greeting survives XML escaping")
        check(attrs["action"] == "https://phone-probe.example.test/twilio/voice/ended" && attrs["dtmfDetection"] == "true" && attrs["interruptible"] == "any",
              "Connect action, interruptions and keypad are on")
        check(twiml.count < 4000, "fits Twilio's 4000-character inline TwiML limit for placed calls (\(twiml.count))")
        let ticket = String(url.split(separator: "=", maxSplits: 1).last ?? "")

        // 2. The socket refuses strangers and spent tickets.
        check(await Relay.refused("ws://127.0.0.1:\(port)/twilio/relay?t=nope"), "a wrong ticket is refused")
        check(await req(port, "/twilio/voice", body: "From=%2B15550001111&CallSid=CA1") == 403, "unsigned voice webhook → 403")

        let r = Relay("ws://127.0.0.1:\(port)/twilio/relay?t=\(ticket)")
        r.send(["type": "setup", "sessionId": "VXprobe", "callSid": "CAprobe", "from": handle, "to": "+15550002222", "direction": "inbound",
                "customParameters": ["padding": String(repeating: "p", count: 70_000)]])   // > 64 KB frame
        try? await Task.sleep(nanoseconds: 500_000_000)
        check(PhoneLine.shared.calls.count == 1, "valid ticket opens a call (large 70 KB setup frame parsed)")
        check(await Relay.refused("ws://127.0.0.1:\(port)/twilio/relay?t=\(ticket)"), "a ticket works only once")
        check(await r.ping(), "ping → pong")

        // 3. A real turn, streamed back as speech.
        let t0 = Date()
        r.send(["type": "prompt", "voicePrompt": "What's seventeen plus twenty five? Answer with just the number.", "lang": "en-US", "last": true])
        let first = await r.waitText(timeout: 60)
        let latency = Date().timeIntervalSince(t0)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let said = r.texts.joined(separator: " ")
        check(first != nil && (said.contains("42") || said.lowercased().contains("forty")), String(format: "answer spoken in %.1fs: “%@”", latency, said))
        check(r.texts.count == 1, "a short answer is spoken once (\(r.texts.count) pieces)")
        check(r.messages.allSatisfy { $0["type"] as? String == "text" && $0["last"] as? Bool == true }, "every piece goes out as a complete utterance")
        check(!said.contains("*") && !said.contains("`"), "no markdown reaches the voice")

        // 4. Talking over it: nothing more is spoken after the interrupt.
        await waitIdle(g.session(for: contact))
        r.clear()
        r.send(["type": "prompt", "voicePrompt": "Tell me a slow, detailed story about a lighthouse keeper, at least two hundred words.", "last": true])
        _ = await r.waitText(timeout: 60)
        r.send(["type": "interrupt", "utteranceUntilInterrupt": "Once upon", "durationUntilInterruptMs": 900])
        try? await Task.sleep(nanoseconds: 300_000_000)
        let atInterrupt = r.texts.count
        await waitIdle(g.session(for: contact))
        check(r.texts.count == atInterrupt, "after an interrupt the rest of the reply is dropped (\(atInterrupt) pieces before, \(r.texts.count - atInterrupt) after)")

        // 5. Steering while it works.
        r.clear()
        r.send(["type": "prompt", "voicePrompt": "Search the web for today's top technology headline and tell me about it.", "last": true])
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let busy = g.session(for: contact).isBusy
        r.send(["type": "prompt", "voicePrompt": "Actually forget that. What's the capital of France? One word.", "last": true])
        try? await Task.sleep(nanoseconds: 600_000_000)
        await waitIdle(g.session(for: contact))
        try? await Task.sleep(nanoseconds: 800_000_000)
        let steered = r.texts.joined(separator: " ")
        check(!busy || steered.contains("Got it."), "speaking while it works steers the run (“Got it.”)")
        let afterGotIt = steered.components(separatedBy: "Got it.").last ?? steered
        check(steered.contains("Paris"), "…and the answer follows the new request: “\(afterGotIt.prefix(160))”")
        check(afterGotIt.count < 120, "…without finishing the abandoned answer first")

        // 6. Approvals by voice.
        r.clear()
        let s = g.session(for: contact)
        let decision = Task { await s.askApproval(Approval(title: "Delete probe.txt", detail: "Moves probe.txt to the Trash.")) }
        _ = await r.waitText(timeout: 5)
        check(r.texts.joined().contains("need your okay") && r.texts.joined().contains("Delete probe.txt"), "asks for approval out loud: “\(r.texts.joined(separator: " ").prefix(120))”")
        r.send(["type": "prompt", "voicePrompt": "Hmm, the weather is nice.", "last": true])
        try? await Task.sleep(nanoseconds: 400_000_000)
        check(r.texts.last == "Sorry, was that a yes or a no?", "an unclear answer is asked again")
        r.send(["type": "prompt", "voicePrompt": "Yes, go ahead.", "last": true])
        check(await decision.value == true, "“Yes, go ahead” approves")
        let decline = Task { await s.askApproval(Approval(title: "Send the email", detail: "")) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        r.send(["type": "dtmf", "digit": "2"])
        check(await decline.value == false, "keypad 2 declines")
        s.reset()

        // 7. Unit checks.
        check(PhoneCall.yesNo("yeah do it") == true && PhoneCall.yesNo("no, don't do it") == false && PhoneCall.yesNo("what?") == nil, "yes/no understanding")
        check(PhoneCall.isGoodbye("Okay, bye!") && PhoneCall.isGoodbye("That's all") && !PhoneCall.isGoodbye("say bye to the team for me today please"), "goodbye detection")
        check(PhoneCall.speakable("**Done** — see [the doc](https://x.y/z).\n- one\n- two") == "Done — see the doc. one two", "markdown and links become speech: “\(PhoneCall.speakable("**Done** — see [the doc](https://x.y/z).\n- one\n- two"))”")

        // 8. Hanging up.
        try? await Task.sleep(nanoseconds: 300_000_000)
        r.clear()
        r.send(["type": "prompt", "voicePrompt": "Okay bye.", "last": true])
        let ended = await r.waitType("end", timeout: 9)
        check(r.texts.first == "Bye." && ended?["handoffData"] != nil, "“bye” says goodbye and ends the session (\(r.texts), end: \(ended != nil))")
        r.close()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        check(PhoneLine.shared.calls.isEmpty, "the call is cleaned up when the socket closes")

        // 9. Placing a call without Twilio credentials explains what's missing instead of failing silently.
        let err = await g.send(channel: "call", handle: handle, text: "Your build finished.")
        check(err?.contains("TWILIO") == true, "placing a call without credentials says what to add (\(err ?? "nil"))")
    }

    @MainActor private static func waitIdle(_ s: AgentSession) async {
        for _ in 0..<240 where s.isBusy { try? await Task.sleep(nanoseconds: 500_000_000) }
    }

    private static func req(_ port: Int, _ path: String, body: String) async -> Int {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!); r.httpMethod = "POST"
        r.httpBody = Data(body.utf8); r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        guard let (_, resp) = try? await URLSession.shared.data(for: r) else { return 0 }
        return (resp as? HTTPURLResponse)?.statusCode ?? 0
    }

    /// Pulls ConversationRelay's attributes (and Connect's action) out of TwiML with a real XML parser.
    private final class TwiMLAttrs: NSObject, XMLParserDelegate {
        private var a: [String: String] = [:]
        private(set) var ok = false
        subscript(_ k: String) -> String? { a[k] }
        init(_ xml: String) {
            let p = XMLParser(data: Data(xml.utf8))
            super.init()
            p.delegate = self
            ok = p.parse()
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if name == "Connect" { a["action"] = attributes["action"] }
            if name == "ConversationRelay" { a.merge(attributes) { $1 } }
        }
    }

    /// Twilio's side of the socket.
    @MainActor private final class Relay {
        let task: URLSessionWebSocketTask
        private(set) var messages: [[String: Any]] = []
        var texts: [String] { messages.filter { $0["type"] as? String == "text" }.compactMap { $0["token"] as? String } }

        init(_ url: String) {
            task = URLSession.shared.webSocketTask(with: URL(string: url)!)
            task.resume()
            Task { await self.listen() }
        }

        private func listen() async {
            while let m = try? await task.receive() {
                if case .string(let s) = m, let j = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] { messages.append(j) }
            }
        }

        func send(_ j: [String: Any]) {
            let s = String(decoding: try! JSONSerialization.data(withJSONObject: j), as: UTF8.self)
            task.send(.string(s)) { _ in }
        }

        func clear() { messages.removeAll() }

        func waitText(timeout: Double) async -> String? {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end { if let t = texts.first { return t }; try? await Task.sleep(nanoseconds: 50_000_000) }
            return nil
        }

        func waitType(_ type: String, timeout: Double) async -> [String: Any]? {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if let m = messages.first(where: { $0["type"] as? String == type }) { return m }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return nil
        }

        func ping() async -> Bool {
            await withCheckedContinuation { c in task.sendPing { c.resume(returning: $0 == nil) } }
        }

        func close() { task.cancel(with: .normalClosure, reason: nil) }

        static func refused(_ url: String) async -> Bool {
            let t = URLSession.shared.webSocketTask(with: URL(string: url)!)
            t.resume()
            defer { t.cancel() }
            do { _ = try await t.receive(); return false } catch { return true }
        }
    }
}
