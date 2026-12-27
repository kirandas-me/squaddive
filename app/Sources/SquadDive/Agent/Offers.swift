import AppKit
import Contacts
import SwiftUI

/// Action cards: real buttons an agent (or SquadDive itself) puts under a reply — "Sign in to Linear", "Allow Calendar
/// access", "Add a widget for this", "Yes, track it daily". Each button *does* the thing (opens the OAuth flow,
/// System Settings pane, adds the widget, sends the follow-up) instead of a dead-end "not connected".
struct Offer: Codable, Identifiable, Equatable {
    struct Action: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var label: String
        /// sign_in · install · settings · prompt · add_widget · url · open_view · dismiss
        var kind: String
        var value: String = ""
        /// For add_widget: the widget spec as JSON (same fields as the dashboard tool's `add`).
        var widget: String?
    }
    var id = UUID().uuidString
    var title: String
    var body: String = ""
    var icon: String = "sparkles"
    var actions: [Action]
    var resolved: String?
}

@MainActor
enum Offers {
    // MARK: Privacy panes

    static let panes: [String: (title: String, url: String)] = [
        "contacts": ("Contacts", "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts"),
        "automation": ("Automation", "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"),
        "accessibility": (ControlPermission.name(), "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
        "screen": ("Screen Recording", "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
        "microphone": ("Microphone", "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"),
        "camera": ("Camera", "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"),
        "full_disk": ("Full Disk Access", "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
        "photos": ("Photos", "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"),
        "location": ("Location", "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"),
        "notifications": ("Notifications", "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
    ]

    // MARK: Performing an action

    static func perform(_ a: Offer.Action, offer: Offer, session: AgentSession?) async -> String {
        switch a.kind {
        case "sign_in":
            if GoogleAccount.isGoogleName(a.value) {
                guard GoogleAccount.shared.configured else { openConnector("google", session); return "" }
                do {
                    try await GoogleAccount.shared.signIn()
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    followUp(session, "I connected my Google account. Carry on with what you were doing.")
                    return "Connected Google."
                } catch { return "Sign-in failed: \(error.localizedDescription)" }
            }
            guard let cfg = Extensions.shared.servers.first(where: { $0.name == a.value }), cfg.isRemote else {
                guard let c = Connector.named(a.value) else { return "There's no connector named \(a.value)." }
                guard c.oneClick else { openConnector(c.id, session); return "" }
                if let failure = await Connections.shared.connect(c) { return failure }
                followUp(session, "I connected \(c.name). Carry on with what you were doing.")
                return "Connected \(c.name)."
            }
            // A pasted key is replaced on the service's page; there's nothing to sign in to.
            if Connections.usesKey(cfg) { openConnector(Connector.of(cfg)?.id ?? cfg.name, session); return "" }
            if let failure = await Connections.shared.signIn(cfg) { return "Sign-in failed: \(failure)" }
            followUp(session, "I connected \(cfg.name) (signed in). Carry on with what you were doing.")
            return "Connected \(cfg.name)."
        case "connector": openConnector(a.value, session); return ""
        case "install":
            // A service from the directory connects right here, or opens its page when it needs a key first.
            if let c = Connector.named(a.value) {
                guard c.oneClick, c.auth != .google || GoogleAccount.shared.configured else { openConnector(c.id, session); return "" }
                if let failure = await Connections.shared.connect(c) { return failure }
                followUp(session, "I connected \(c.name). Carry on with what you were doing.")
                return "Connected \(c.name)."
            }
            followUp(session, "Install and connect the \(a.value) connector from the extensions catalog (search it, install it, and sign in if it needs it), then carry on.")
            return "Installing \(a.value)…"
        case "settings":
            let p = panes[a.value] ?? panes.first { $0.value.title.lowercased() == a.value.lowercased() }?.value
            if let p, let u = URL(string: p.url) { NSWorkspace.shared.open(u) }
            else if let u = URL(string: a.value), a.value.hasPrefix("x-apple") { NSWorkspace.shared.open(u) }
            PermissionWatcher.watch(a.value) { followUp(session, "I granted the \(p?.title ?? a.value) permission. Try again.") }
            return "Opened System Settings › Privacy & Security › \(p?.title ?? a.value). SquadDive continues once it's allowed."
        case "prompt":
            followUp(session, a.value.isEmpty ? a.label : a.value)
            return ""
        case "add_widget":
            guard let json = a.widget, let d = json.data(using: .utf8), var spec = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
                return "That widget suggestion was incomplete."
            }
            spec["action"] = "add"
            let agent = session?.agent ?? Crew.shared.chief
            let r = await Tools.runDashboard(spec, ctx: ToolContext(agent: agent, isSubtask: false))
            if !r.isError, !BackgroundMode.shared.isOn { ChatWindowController.shared.go(.dashboard) }
            return r.isError ? "Couldn't add it: \(r.content)" : "Added to your dashboard."
        case "url":
            if let u = URL(string: a.value) { NSWorkspace.shared.open(u) }
            return ""
        case "open_view":
            ChatWindowController.shared.go(Destination.named(a.value) ?? Destination(route: .chat))
            return ""
        default: return ""
        }
    }

    /// Opens a service's own page in Settings › Extensions. Once it's connected there, the work that needed it goes on.
    static func openConnector(_ id: String, _ session: AgentSession?) {
        ExtensionsNav.shared.tab = .connectors
        ExtensionsNav.shared.open(.service(id))
        let name = Connector.find(id)?.name ?? id
        Connections.shared.then[id] = { [weak session] in if let session { followUp(session, "I connected \(name). Carry on with what you were doing.") } }
        ChatWindowController.shared.go(.settings, settingsTab: .extensions)
    }

    private static func followUp(_ session: AgentSession?, _ text: String) {
        let s = session ?? Crew.shared.session(for: Crew.shared.chief)
        if s.isBusy { s.steer(text, attachments: []) } else { s.run(text, keepThread: true) }
    }

    // MARK: Automatic offers from errors

    /// Recognises dead ends in a tool result (permissions, sign-in, missing connectors) and returns the fix.
    static func fromError(tool: String, text: String) -> Offer? {
        let t = text.lowercased()
        if tool.hasPrefix("mcp__") || t.contains("needs sign-in") {
            let server = tool.hasPrefix("mcp__") ? String(tool.dropFirst(5).components(separatedBy: "__").first ?? "") : ""
            if t.contains("needs sign-in") || t.contains("unauthorized"), GoogleAccount.isGoogleName(server) {
                return Offer(title: "Connect your Google account", body: "One sign-in connects Gmail, Calendar, Tasks and Contacts.",
                             icon: "person.badge.key", actions: [.init(label: "Sign in with Google", kind: "sign_in", value: "google")])
            }
            if t.contains("needs sign-in") || t.contains("unauthorized"), !server.isEmpty {
                let name = Extensions.shared.servers.first { $0.name == server }.flatMap(Connector.of)?.name ?? server
                return Offer(title: "Sign in to \(name)", body: "\(name) wants you to sign in again. It opens in your browser and connects once you allow it.",
                             icon: "person.badge.key", actions: [.init(label: "Sign in to \(name)", kind: "sign_in", value: server)])
            }
        }
        if t.contains("-1743") || t.contains("not authorized to send apple events") || t.contains("not allowed to send apple events") {
            let app = text.range(of: #"(?<=to )[A-Z][A-Za-z ]+(?=\.| \()"#, options: .regularExpression).map { String(text[$0]) } ?? "that app"
            return Offer(title: "Let SquadDive control \(app)", body: "macOS blocked SquadDive from scripting \(app). Allow it under Automation, then SquadDive retries.",
                         icon: "lock.open", actions: [.init(label: "Open Automation settings", kind: "settings", value: "automation")])
        }
        for (key, words) in [("contacts", ["contacts access", "cncontactstore", "access to contacts"]),
                             ("screen", ["screen recording", "screencapturekit", "screen capture permission"]),
                             ("accessibility", ["accessibility permission", "accessibility access", "axiselementtrusted"]),
                             ("full_disk", ["operation not permitted"])] where words.contains(where: t.contains) && (t.contains("denied") || t.contains("not") || t.contains("permission")) {
            let p = panes[key]!
            return Offer(title: "Allow \(p.title) access", body: "SquadDive needs \(p.title) permission for this. Turn it on for SquadDive, then it retries automatically.",
                         icon: "lock.open", actions: [.init(label: "Open \(p.title) settings", kind: "settings", value: key)])
        }
        return nil
    }
}

/// After the user is sent to System Settings, polls the permission and continues the task once it's granted.
@MainActor
enum PermissionWatcher {
    private static var timers: [String: Timer] = [:]

    static func granted(_ key: String) -> Bool? {
        switch key {
        case "contacts": return CNContactStore.authorizationStatus(for: .contacts) == .authorized
        case "accessibility": return AXIsProcessTrusted()
        case "screen": return CGPreflightScreenCaptureAccess()
        default: return nil
        }
    }

    static func watch(_ key: String, then: @escaping @MainActor () -> Void) {
        guard granted(key) == false else { return }
        timers[key]?.invalidate()
        var ticks = 0
        timers[key] = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            Task { @MainActor in
                ticks += 1
                if granted(key) == true { t.invalidate(); timers[key] = nil; then() }
                else if ticks > 150 { t.invalidate(); timers[key] = nil }
            }
        }
    }
}

// MARK: - Tools

extension Tools {
    @MainActor static var offerDefinitions: [[String: Any]] {
        [
            tool("offer_options",
                 """
                 Put real buttons under your reply so the user can act in one click — use this instead of telling them something "isn't connected" or asking a yes/no question in prose. Each option has a `do`:
                 - `sign_in` (value = connector name): sign in to a remote MCP connector that needs OAuth.
                 - `install` (value = what to connect, e.g. "Google Calendar"): install + connect a connector from the catalog.
                 - `settings` (value = contacts|automation|accessibility|screen|microphone|camera|full_disk|photos|location|notifications): open that Privacy pane; SquadDive resumes when it's granted.
                 - `add_widget` (widget = the dashboard `add` spec: title, kind, icon, size, data, source{type,prompt|script|url|server/tool,every}): add a dashboard widget.
                 - `prompt` (value = what the user would say): e.g. "Yes, check it every morning".
                 - `url` (value = link) · `open_view` (value = dashboard|tasks|memory|people|…).
                 Proactively offer an add_widget button when the user asks you to track, watch or monitor something over time (a fare, a stock, a package, a deadline, weather for a trip): build the widget spec with a real source.
                 The user's click comes back to you as a new message (or the action just happens). Keep 1–4 options.
                 """,
                 ["title": ["type": "string", "description": "short question or headline"],
                  "body": ["type": "string"],
                  "options": ["type": "array", "items": ["type": "object", "properties": [
                      "label": ["type": "string"], "do": ["type": "string", "enum": ["sign_in", "install", "settings", "add_widget", "prompt", "url", "open_view"]],
                      "value": ["type": "string"], "widget": ["type": "object"]], "required": ["label", "do"]]]],
                 required: ["title", "options"]),
            tool("connect_account",
                 "Connect one of the user's services, or sign in again to one that answered \"needs sign-in\". Opens the service's own sign-in page in their browser, waits for them to approve, and makes its tools available. `google` connects the user's Google account (Gmail, Google Calendar, Google Tasks, Google Contacts) in one sign-in. Use when they ask to connect, when a connector needs sign-in, or when the task needs an account that isn't connected yet.",
                 ["server": ["type": "string", "description": "the service's name, or the connector name as listed in Extensions; `google` for Google"]], required: ["server"]),
        ]
    }

    @MainActor static func runOffer(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let opts = (input["options"] as? [[String: Any]] ?? []).prefix(4)
        let actions: [Offer.Action] = opts.compactMap { o in
            guard let label = o["label"] as? String, let kind = o["do"] as? String else { return nil }
            var widget: String?
            if let w = o["widget"] as? [String: Any], let d = try? JSONSerialization.data(withJSONObject: w) { widget = String(decoding: d, as: UTF8.self) }
            return Offer.Action(label: label, kind: kind, value: o["value"] as? String ?? "", widget: widget)
        }
        guard !actions.isEmpty else { return Outcome(content: "Give at least one option with a label and `do`.", isError: true, summary: "No options") }
        if actions.contains(where: { $0.kind == "add_widget" && $0.widget == nil }) {
            return Outcome(content: "`add_widget` options need a `widget` spec (title, kind, data and/or source).", isError: true, summary: "Widget spec missing")
        }
        let icon = actions.contains { $0.kind == "add_widget" } ? "square.grid.2x2" : actions.contains { $0.kind == "sign_in" || $0.kind == "install" } ? "link" : actions.contains { $0.kind == "settings" } ? "lock.open" : "hand.tap"
        let offer = Offer(title: input["title"] as? String ?? "Options", body: input["body"] as? String ?? "", icon: icon, actions: actions)
        ctx.session?.addOffer(offer)
        return Outcome(content: "Shown to the user as buttons under your reply. Don't repeat the options in prose; if they pick one you'll hear about it.",
                       summary: "Offered · \(offer.title.prefix(50))")
    }

    @MainActor static func runConnect(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        let name = input["server"] as? String ?? ""
        if GoogleAccount.isGoogleName(name) {
            let g = GoogleAccount.shared
            guard g.configured else {
                ctx.session?.addOffer(Offer(title: "Connect your Google account", body: "Google needs you to create your own sign-in client once; Settings walks you through it (about two minutes).",
                                            icon: "person.badge.key", actions: [.init(label: "Set up Google", kind: "connector", value: "google")]))
                return Outcome(content: GoogleAccount.SetupNeeded().localizedDescription + " A button to open Settings is already shown under your reply.", isError: true, summary: "Google not set up")
            }
            do {
                let (slot, mail) = try await g.signIn()
                func server(_ s: GoogleAccount.Service) -> String { GoogleAccount.name(s, slot) }
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if GoogleAccount.services.allSatisfy({ MCPHub.shared.clients[server($0)]?.status == "ready" }) { break }
                }
                let ready = GoogleAccount.services.map { s in "\(server(s)) (\(MCPHub.shared.clients[server(s)].map { $0.status == "ready" ? "\($0.tools.count) tools" : $0.status } ?? "starting"))" }
                return Outcome(content: "Signed in to Google\(mail.map { " as \($0)" } ?? ""). Connected: \(ready.joined(separator: ", ")). Their tools are available from your next step.\(g.lastError.map { " Note: \($0)" } ?? "")",
                               summary: "Connected Google")
            } catch {
                return Outcome(content: "Google sign-in didn't complete: \(error.localizedDescription)", isError: true, summary: "Sign-in failed")
            }
        }
        guard let cfg = Extensions.shared.servers.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            if let c = Connector.named(name) {
                guard c.oneClick else {
                    ctx.session?.addOffer(Offer(title: "Connect \(c.name)", body: "\(c.name) needs a key or an app from your account there. Its page shows where to get it.",
                                                icon: "person.badge.key", actions: [.init(label: "Set up \(c.name)", kind: "connector", value: c.id)]))
                    return Outcome(content: "\(c.name) can't be connected without the user: it needs a key or an app they create there. A button to its setup page is already shown under your reply. Never ask for the key in chat.", isError: true, summary: "\(c.name) needs setup")
                }
                if let failure = await Connections.shared.connect(c) { return Outcome(content: "Couldn't connect \(c.name): \(failure)", isError: true, summary: "Not connected") }
                let tools = MCPHub.shared.clients.values.first { $0.config.connector == c.id }?.tools.count ?? 0
                return Outcome(content: "Connected \(c.name) with \(tools) tools (available from your next step).", summary: "Connected \(c.name)")
            }
            let known = Extensions.shared.servers.filter(\.isRemote).map(\.name).joined(separator: ", ")
            return Outcome(content: "No connector named \(name). Remote connectors: \(known.isEmpty ? "none — install one from the catalog first" : known).", isError: true, summary: "Unknown connector")
        }
        guard cfg.isRemote else { return Outcome(content: "\(cfg.name) runs locally and doesn't use sign-in; set its env/inputs in Extensions.", isError: true, summary: "Local connector") }
        if Connections.usesKey(cfg) {
            let name = Connector.of(cfg)?.name ?? cfg.name
            ctx.session?.addOffer(Offer(title: "Replace the key for \(name)", body: "\(name) connects with a key from your account. Its page takes a new one.",
                                        icon: "person.badge.key", actions: [.init(label: "Open \(name)", kind: "connector", value: Connector.of(cfg)?.id ?? cfg.name)]))
            return Outcome(content: "\(name) uses a key, which only the user can replace. A button to its page is already shown under your reply. Never ask for the key in chat.", isError: true, summary: "\(name) needs a key")
        }
        if let failure = await Connections.shared.signIn(cfg) { return Outcome(content: "Sign-in didn't complete: \(failure)", isError: true, summary: "Sign-in failed") }
        return Outcome(content: "Signed in. \(cfg.name) is connected with \(MCPHub.shared.clients[cfg.name]?.tools.count ?? 0) tools (available from your next step).", summary: "Connected \(cfg.name)")
    }
}

// MARK: - Views

struct OfferCard: View {
    let offer: Offer
    var session: AgentSession?
    var compact = false
    @State private var busy: String?
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: offer.icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.cyan)
                Text(offer.title).font(.system(size: compact ? 12.5 : 13, weight: .semibold))
            }
            if !offer.body.isEmpty, !compact {
                Text(offer.body).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: 6) {
                ForEach(offer.actions) { a in
                    Button {
                        guard busy == nil else { return }
                        busy = a.id
                        Task {
                            let r = await Offers.perform(a, offer: offer, session: session)
                            busy = nil
                            if !r.isEmpty { result = r }
                            session?.resolveOffer(offer.id, with: a.label)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if busy == a.id { ProgressView().controlSize(.mini) }
                            Text(a.label).font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Capsule().fill(a.id == offer.actions.first?.id ? Palette.accent.opacity(0.85) : Color.primary.opacity(0.1)))
                        .foregroundStyle(a.id == offer.actions.first?.id ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(offer.resolved != nil && a.kind != "settings" && a.kind != "url")
                }
            }
            if let r = result ?? offer.resolved.map({ "Chose “\($0)”" }) {
                Text(r).font(.system(size: 11)).foregroundStyle(DS.ink2)
            }
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.board))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.cyan.opacity(0.25)))
    }
}
