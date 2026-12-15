import AppKit
import Contacts
import SwiftUI

/// Action cards: real buttons an agent (or Friday itself) puts under a reply — "Sign in to Linear", "Allow Calendar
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
        "accessibility": ("Accessibility", "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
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
                guard GoogleAccount.shared.configured else {
                    ChatWindowController.shared.go(.settings)
                    return "Add your Google sign-in client in Settings › Google account, then press Sign in with Google."
                }
                do {
                    try await GoogleAccount.shared.signIn()
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    followUp(session, "I connected my Google account. Carry on with what you were doing.")
                    return "Connected Google."
                } catch { return "Sign-in failed: \(error.localizedDescription)" }
            }
            guard let cfg = Extensions.shared.servers.first(where: { $0.name == a.value }), let url = cfg.url else {
                return "There's no remote connector named \(a.value)."
            }
            do {
                try await MCPAuth.signIn(server: cfg.name, url: url)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                followUp(session, "I connected \(cfg.name) (signed in). Carry on with what you were doing.")
                return "Connected \(cfg.name)."
            } catch { return "Sign-in failed: \(error.localizedDescription)" }
        case "install":
            followUp(session, "Install and connect the \(a.value) connector from the extensions catalog (search it, install it, and sign in if it needs it), then carry on.")
            return "Installing \(a.value)…"
        case "settings":
            let p = panes[a.value] ?? panes.first { $0.value.title.lowercased() == a.value.lowercased() }?.value
            if let p, let u = URL(string: p.url) { NSWorkspace.shared.open(u) }
            else if let u = URL(string: a.value), a.value.hasPrefix("x-apple") { NSWorkspace.shared.open(u) }
            PermissionWatcher.watch(a.value) { followUp(session, "I granted the \(p?.title ?? a.value) permission. Try again.") }
            return "Opened System Settings › Privacy & Security › \(p?.title ?? a.value). Friday continues once it's allowed."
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
            ChatWindowController.shared.go(MainRoute.allCases.first { $0.rawValue.lowercased() == a.value.lowercased() || "\($0)" == a.value } ?? .chat)
            return ""
        default: return ""
        }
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
                return Offer(title: "Sign in to \(server)", body: "This connector needs you to sign in once. Friday opens the provider's page; you approve; it connects.",
                             icon: "person.badge.key", actions: [.init(label: "Sign in to \(server)", kind: "sign_in", value: server)])
            }
        }
        if t.contains("-1743") || t.contains("not authorized to send apple events") || t.contains("not allowed to send apple events") {
            let app = text.range(of: #"(?<=to )[A-Z][A-Za-z ]+(?=\.| \()"#, options: .regularExpression).map { String(text[$0]) } ?? "that app"
            return Offer(title: "Let Friday control \(app)", body: "macOS blocked Friday from scripting \(app). Allow it under Automation, then Friday retries.",
                         icon: "lock.open", actions: [.init(label: "Open Automation settings", kind: "settings", value: "automation")])
        }
        for (key, words) in [("contacts", ["contacts access", "cncontactstore", "access to contacts"]),
                             ("screen", ["screen recording", "screencapturekit", "screen capture permission"]),
                             ("accessibility", ["accessibility permission", "accessibility access", "axiselementtrusted"]),
                             ("full_disk", ["operation not permitted"])] where words.contains(where: t.contains) && (t.contains("denied") || t.contains("not") || t.contains("permission")) {
            let p = panes[key]!
            return Offer(title: "Allow \(p.title) access", body: "Friday needs \(p.title) permission for this. Turn it on for Friday, then it retries automatically.",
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
                 - `settings` (value = contacts|automation|accessibility|screen|microphone|camera|full_disk|photos|location|notifications): open that Privacy pane; Friday resumes when it's granted.
                 - `add_widget` (widget = the dashboard `add` spec: title, kind, icon, size, data, source{type,prompt|script|url|server/tool,every}): add a dashboard widget.
                 - `prompt` (value = what the user would say): e.g. "Yes, check it every morning".
                 - `url` (value = link) · `open_view` (value = dashboard|tasks|memory|people|…).
                 Proactively offer an add_widget button when the user asks you to track, watch or monitor something over time (a fare, a stock, a package, a deadline, weather for a trip): build the widget spec with a live source so it refreshes itself.
                 The user's click comes back to you as a new message (or the action just happens). Keep 1–4 options.
                 """,
                 ["title": ["type": "string", "description": "short question or headline"],
                  "body": ["type": "string"],
                  "options": ["type": "array", "items": ["type": "object", "properties": [
                      "label": ["type": "string"], "do": ["type": "string", "enum": ["sign_in", "install", "settings", "add_widget", "prompt", "url", "open_view"]],
                      "value": ["type": "string"], "widget": ["type": "object"]], "required": ["label", "do"]]]],
                 required: ["title", "options"]),
            tool("connect_account",
                 "Sign the user in to a remote MCP connector that answered \"needs sign-in\" (OAuth). Opens their browser on the provider's consent page and waits up to 5 minutes for them to approve, then reconnects it so its tools are available. `google` connects the user's Google account (Gmail, Google Calendar, Google Tasks, Google Contacts) in one sign-in. Use when they ask to connect, when a connector needs sign-in, or when the task needs an account that isn't connected yet.",
                 ["server": ["type": "string", "description": "connector name as listed in Extensions, or `google`"]], required: ["server"]),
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
                                            icon: "person.badge.key", actions: [.init(label: "Open Google account settings", kind: "open_view", value: "settings")]))
                return Outcome(content: GoogleAccount.SetupNeeded().localizedDescription + " A button to open Settings is already shown under your reply.", isError: true, summary: "Google not set up")
            }
            do {
                try await g.signIn()
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if GoogleAccount.services.allSatisfy({ MCPHub.shared.clients[$0.name]?.status == "ready" }) { break }
                }
                let ready = GoogleAccount.services.map { s in "\(s.name) (\(MCPHub.shared.clients[s.name].map { $0.status == "ready" ? "\($0.tools.count) tools" : $0.status } ?? "starting"))" }
                return Outcome(content: "Signed in to Google\(g.email.map { " as \($0)" } ?? ""). Connected: \(ready.joined(separator: ", ")). Their tools are available from your next step.\(g.lastError.map { " Note: \($0)" } ?? "")",
                               summary: "Connected Google")
            } catch {
                return Outcome(content: "Google sign-in didn't complete: \(error.localizedDescription)", isError: true, summary: "Sign-in failed")
            }
        }
        guard let cfg = Extensions.shared.servers.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            let known = Extensions.shared.servers.filter(\.isRemote).map(\.name).joined(separator: ", ")
            return Outcome(content: "No connector named \(name). Remote connectors: \(known.isEmpty ? "none — install one from the catalog first" : known).", isError: true, summary: "Unknown connector")
        }
        guard let url = cfg.url else { return Outcome(content: "\(cfg.name) runs locally and doesn't use sign-in; set its env/inputs in Extensions.", isError: true, summary: "Local connector") }
        do {
            try await MCPAuth.signIn(server: cfg.name, url: url)
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if MCPHub.shared.clients[cfg.name]?.status == "ready" { break }
            }
            let c = MCPHub.shared.clients[cfg.name]
            return Outcome(content: c?.status == "ready" ? "Signed in. \(cfg.name) is connected with \(c?.tools.count ?? 0) tools (available from your next step)." : "Signed in; \(cfg.name) is \(c?.status ?? "reconnecting")\(c?.lastError.map { ": \($0)" } ?? "").",
                           summary: "Connected \(cfg.name)")
        } catch {
            return Outcome(content: "Sign-in didn't complete: \(error.localizedDescription)", isError: true, summary: "Sign-in failed")
        }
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
                Image(systemName: offer.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.cyan)
                Text(offer.title).font(.system(size: compact ? 12.5 : 13, weight: .semibold))
            }
            if !offer.body.isEmpty, !compact {
                Text(offer.body).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                Text(r).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.cyan.opacity(0.25)))
    }
}
