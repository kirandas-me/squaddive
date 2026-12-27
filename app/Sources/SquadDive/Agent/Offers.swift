import AppKit
import AVFoundation
import Contacts
import SwiftUI

/// Action cards: real buttons an agent (or SquadDive itself) puts under a reply — "Sign in to Linear", "Allow Calendar
/// access", "Add a widget for this", "Yes, track it daily". Each button *does* the thing (opens the OAuth flow,
/// System Settings pane, adds the widget, sends the follow-up) instead of a dead-end "not connected".
struct Offer: Codable, Identifiable, Equatable {
    struct Action: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var label: String
        /// need · sign_in · install · connector · settings · prompt · add_widget · url · open_view · dismiss
        var kind: String
        var value: String = ""
        /// For `need`: what the user has to give. With `value` set, it's for that widget, which goes on by itself.
        var need: Need?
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

    /// What came of a click. A button that didn't work can be used again.
    struct Result { var text = ""; var worked = true }

    @discardableResult
    static func perform(_ a: Offer.Action, offer: Offer, session: AgentSession?) async -> Result {
        if let need = Need(a), need.known {
            expect(need, offer: offer, action: a, session: session)
            switch await Needs.meet(need) {
            case .done: return Result(text: "Connected \(need.name).")
            case .elsewhere(let s): return Result(text: s, worked: false)
            case .failed(let s): return Result(text: s, worked: false)
            }
        }
        switch a.kind {
        case "sign_in", "install", "need":
            let name = a.need?.name ?? a.value
            followUp(session, "Install and connect the \(name) connector from the extensions catalog (search it, install it, and sign in if it needs it), then carry on.")
            return Result(text: "Looking for \(name)")
        case "prompt":
            followUp(session, a.value.isEmpty ? a.label : a.value)
            return Result()
        case "add_widget":
            guard let json = a.widget, let d = json.data(using: .utf8), var spec = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
                return Result(text: "That widget suggestion was incomplete.", worked: false)
            }
            spec["action"] = "add"
            let agent = session?.agent ?? Crew.shared.chief
            let r = await Tools.runDashboard(spec, ctx: ToolContext(agent: agent, isSubtask: false))
            if !r.isError, !BackgroundMode.shared.isOn { ChatWindowController.shared.go(.dashboard) }
            return r.isError ? Result(text: "Couldn't add it: \(r.content)", worked: false) : Result(text: "Added to your dashboard.")
        case "url":
            if let u = URL(string: a.value) { NSWorkspace.shared.open(u) }
            return Result()
        case "open_view":
            ChatWindowController.shared.go(Destination.named(a.value) ?? Destination(route: .chat))
            return Result()
        default: return Result()
        }
    }

    /// The work in this chat goes on once the user has done their part, wherever they do it.
    static func expect(_ need: Need, offer: Offer, action: Offer.Action, session: AgentSession?) {
        Needs.wait(for: need, id: offer.id) { [weak session] in
            let said: String
            switch need.kind {
            case .service: said = "Connected \(need.name)"
            case .key: said = "Added \(need.name)"
            case .permission: said = "Allowed \(need.name)"
            case .login: said = "Signed in to \(need.name)"
            }
            OfferLedger.shared.use(offer.id, said)
            session?.resolveOffer(offer.id, with: said)
            // A widget goes on by itself.
            guard action.value.isEmpty || action.kind != "need" else { return }
            switch need.kind {
            case .service: followUp(session, "I connected \(need.name). Carry on with what you were doing.")
            case .key: followUp(session, "I added \(need.name). It's in the vault as \(need.what). Carry on with what you were doing.")
            case .permission: followUp(session, "I allowed \(need.name). Try again.")
            case .login: followUp(session, "I signed in to \(need.name). Carry on with what you were doing.")
            }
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

/// Buttons that did their work, also those in talks from before: a widget isn't added twice.
@MainActor
final class OfferLedger: ObservableObject {
    static let shared = OfferLedger()
    @Published private(set) var used: [String: String] = UserDefaults.standard.dictionary(forKey: "offers.used") as? [String: String] ?? [:]
    private var order: [String] = UserDefaults.standard.stringArray(forKey: "offers.order") ?? []

    func use(_ id: String, _ said: String) {
        if used[id] == nil { order.append(id) }
        used[id] = said
        while order.count > 400 { used[order.removeFirst()] = nil }
        UserDefaults.standard.set(used, forKey: "offers.used"); UserDefaults.standard.set(order, forKey: "offers.order")
    }
}

/// After the user is sent to System Settings: notices when the permission is there and goes on. For the ones macOS won't tell
/// about, coming back from System Settings counts, and the next try shows whether it's there.
@MainActor
enum PermissionWatcher {
    private static var timers: [String: Timer] = [:]

    static func granted(_ key: String) -> Bool? {
        switch key {
        case "contacts": return CNContactStore.authorizationStatus(for: .contacts) == .authorized
        case "accessibility": return AXIsProcessTrusted()
        case "screen": return CGPreflightScreenCaptureAccess()
        case "microphone": return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case "camera": return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        case "full_disk": return AccessModel.hasFullDiskAccess()
        default: return nil
        }
    }

    private static var inSettings: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" }

    static func watch(_ key: String, then: @escaping @MainActor () -> Void) {
        guard granted(key) != true else { return then() }
        timers[key]?.invalidate()
        var ticks = 0, seen = 0
        timers[key] = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            Task { @MainActor in
                ticks += 1
                if inSettings { seen += 1 }
                let there = granted(key) ?? (seen >= 2 && !inSettings)
                if there { t.invalidate(); timers[key] = nil; then() } else if ticks > 900 { t.invalidate(); timers[key] = nil }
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
                 - `need` (need = what's missing): something only the user can give: an account, an API key or token (the button opens a field and the key goes to the vault, never to you), a permission, or a command line tool's sign-in. You're called again once it's there.
                 - `sign_in` (value = connector name): sign in to a service or connector.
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
                      "label": ["type": "string"], "do": ["type": "string", "enum": ["need", "sign_in", "install", "settings", "add_widget", "prompt", "url", "open_view"]],
                      "value": ["type": "string"], "need": Need.shape, "widget": ["type": "object"]], "required": ["label", "do"]]]],
                 required: ["title", "options"]),
            tool("connect_account",
                 "Connect one of the user's services, or sign in again to one that answered \"needs sign-in\". The user gets a button under your reply that opens the service's own sign-in page (or a field, when it takes a key). It doesn't wait: end your reply in a few words, and you are called again as soon as it's connected, with its tools available. `google` connects the user's Google account (mail, calendar, tasks and contacts in one sign-in). For a widget, use `dashboard` with `needs` instead.",
                 ["server": ["type": "string", "description": "the service's name, or the connector name as listed in Extensions; `google` for Google"],
                  "now": ["type": "boolean", "description": "the user's own message asks for exactly this sign-in: its page opens right away, without the button"]], required: ["server"]),
        ]
    }

    @MainActor static func runOffer(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let opts = (input["options"] as? [[String: Any]] ?? []).prefix(4)
        var wrong: String?
        let actions: [Offer.Action] = opts.compactMap { o in
            guard let label = o["label"] as? String, let kind = o["do"] as? String else { return nil }
            var widget: String?
            if let w = o["widget"] as? [String: Any], let d = try? JSONSerialization.data(withJSONObject: w) { widget = String(decoding: d, as: UTF8.self) }
            var need: Need?
            if kind == "need" {
                let r = Need.read(o["need"] as? [String: Any] ?? [:])
                if let e = r.error { wrong = e }
                need = r.need
                if let n = need, !n.known { wrong = "SquadDive doesn't know \(n.what). Search `extensions` for it, or give the address of its MCP server as `page`." }
            }
            return Offer.Action(label: label, kind: kind, value: kind == "need" ? "" : o["value"] as? String ?? "", need: need, widget: widget)
        }
        if let wrong { return Outcome(content: wrong, isError: true, summary: "Option incomplete") }
        guard !actions.isEmpty else { return Outcome(content: "Give at least one option with a label and `do`.", isError: true, summary: "No options") }
        if actions.contains(where: { $0.kind == "add_widget" && $0.widget == nil }) {
            return Outcome(content: "`add_widget` options need a `widget` spec (title, kind, data and/or source).", isError: true, summary: "Widget spec missing")
        }
        let icon = actions.contains { $0.kind == "add_widget" } ? "square.grid.2x2" : actions.contains { ["need", "sign_in", "install"].contains($0.kind) } ? "link" : actions.contains { $0.kind == "settings" } ? "lock.open" : "hand.tap"
        let offer = Offer(title: input["title"] as? String ?? "Options", body: input["body"] as? String ?? "", icon: icon, actions: actions)
        ctx.session?.addOffer(offer)
        return Outcome(content: "Shown to the user as buttons under your reply. Don't repeat the options in prose; if they pick one you'll hear about it.",
                       summary: "Offered · \(offer.title.prefix(50))")
    }

    @MainActor static func runConnect(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        let need = Need(kind: .service, what: (input["server"] as? String ?? "").trimmingCharacters(in: .whitespaces))
        guard need.connector != nil || need.server != nil else {
            let known = Extensions.shared.servers.filter(\.isRemote).map(\.name).joined(separator: ", ")
            return Outcome(content: "SquadDive doesn't know \(need.what). Connected: \(known.isEmpty ? "nothing yet" : known). Search `extensions` (kind mcp) for others.", isError: true, summary: "Unknown service")
        }
        let client = need.server.flatMap { MCPHub.shared.clients[$0.name] }
        if let c = client, c.status == "ready" {
            return Outcome(content: "\(need.name) is already connected with \(c.tools.count) tools.", summary: "\(need.name) is connected")
        }
        if let s = need.server, !s.isRemote { return Outcome(content: "\(s.name) runs on this Mac and doesn't use a sign-in: \(client?.lastError ?? "it isn't running"). Set its inputs in Extensions.", isError: true, summary: "Local connector") }
        // Nothing for the user to do.
        if case .open = need.connector?.auth, need.server == nil {
            if case .failed(let why) = await Needs.meet(need) { return Outcome(content: "Couldn't connect \(need.name): \(why)", isError: true, summary: "Not connected") }
            return Outcome(content: "Connected \(need.name). Its tools are available from your next step.", summary: "Connected \(need.name)")
        }
        let action = Offer.Action(label: need.button, kind: "need", need: need)
        let offer = Offer(title: need.button, icon: need.symbol, actions: [action])
        ctx.session?.addOffer(offer)
        if input["now"] as? Bool == true, need.key == nil, let session = ctx.session {
            Offers.expect(need, offer: offer, action: action, session: session)
            Task { if case .failed(let why) = await Needs.meet(need), !why.isEmpty { followUpFailed(need, why, session) } }
            return Outcome(content: "The sign-in page for \(need.name) is opening in the user's browser. Don't wait for it: end your reply in a few words. You are called again once it's connected.", summary: "Signing in to \(need.name)")
        }
        return Outcome(content: "The user has a “\(need.button)” button under your reply. Don't wait for it, and never ask for a key or password in chat: end your reply in a few words. You are called again as soon as it's connected.", summary: "Asked to connect \(need.name)")
    }

    @MainActor private static func followUpFailed(_ need: Need, _ why: String, _ session: AgentSession) {
        session.addOffer(Offer(title: "\(need.name) isn't connected", body: why, icon: need.symbol, actions: [.init(label: need.button, kind: "need", need: need)]))
    }
}

// MARK: - Views

struct OfferCard: View {
    let offer: Offer
    var session: AgentSession?
    var compact = false
    @ObservedObject private var ledger = OfferLedger.shared
    @State private var busy: String?
    @State private var result: String?

    private var chosen: String? { ledger.used[offer.id] ?? offer.resolved }
    /// Buttons for something only the user can give, which may take a field.
    private var needs: [(Offer.Action, Need)] { offer.actions.compactMap { a in Need(a).flatMap { $0.known ? (a, $0) : nil } } }
    private var others: [Offer.Action] { offer.actions.filter { a in !needs.contains { $0.0.id == a.id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: chosen == nil ? offer.icon : "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink2)
                Text(offer.title).font(.system(size: compact ? 12.5 : 13, weight: .semibold))
            }
            if !offer.body.isEmpty, !compact {
                Text(offer.body).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if chosen == nil {
                ForEach(needs, id: \.0.id) { a, n in
                    NeedControl(need: n, start: { Offers.expect(n, offer: offer, action: a, session: session) })
                }
            }
            if !others.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(others) { a in
                        TileButton(label: a.label, primary: needs.isEmpty && a.id == others.first?.id) { press(a) }
                            .overlay(alignment: .leading) { if busy == a.id { ProgressView().controlSize(.mini).padding(.leading, 4) } }
                            .disabled(busy != nil || chosen != nil && a.kind != "url" && a.kind != "open_view")
                    }
                }
            }
            if let r = result ?? chosen {
                Text(r).font(.system(size: 11)).foregroundStyle(DS.ink2)
            }
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.board))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DS.lineStrong, lineWidth: 0.5))
        .animation(Motion.soft, value: chosen)
    }

    private func press(_ a: Offer.Action) {
        guard busy == nil else { return }
        busy = a.id
        Task {
            let r = await Offers.perform(a, offer: offer, session: session)
            busy = nil
            result = r.text.isEmpty ? nil : r.text
            // Looking at something doesn't use the card up, and neither does a button that didn't work.
            guard r.worked, a.kind != "url", a.kind != "open_view" else { return }
            OfferLedger.shared.use(offer.id, a.label)
            session?.resolveOffer(offer.id, with: a.label)
        }
    }
}
