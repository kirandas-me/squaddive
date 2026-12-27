import AppKit
import ApplicationServices
import Foundation
import LocalAuthentication
import Security

/// One confidential item. The value lives only in the macOS Keychain; this record (names, hints, rules) is all
/// agents ever see.
struct VaultEntry: Codable, Identifiable, Hashable {
    var name: String                 // UPPER_SNAKE, e.g. GITHUB_TOKEN
    var kind: String = "password"    // password, api_key, card, note
    var note: String = ""            // what it is / where it's used (shown to agents)
    var username: String? = nil      // login name, visible to agents
    var sites: [String] = []         // hosts or app names it may be filled into; empty = anywhere
    var agents: [String] = []        // agent ids allowed to use it; empty = every agent
    var shell: Bool = false          // may be passed to shell commands as $VAULT_<NAME>
    var created = Date()
    var lastUsed: Date? = nil
    var uses = 0
    var id: String { name }

    static let kinds = ["password", "api_key", "card", "note"]
}

extension VaultEntry: Kept {
    static var blank: Self { .init(name: "") }
    // Empty limits mean "anywhere" and "every agent", so an entry that lost its limits is left out rather than opened up.
    static var needs: [String] { ["name", "sites", "agents"] }
}

/// Confidential information agents can *use* but never *read*: SquadDive fills a password into a field, or passes an
/// API key to a command as an environment variable, and scrubs the value out of anything the model sees.
@MainActor
final class Vault: ObservableObject {
    static let shared = Vault()
    @Published private(set) var entries: [VaultEntry] = []
    private let service = Brand.keychainService + ".vault"
    private var indexURL: URL { Brand.dataDir.appendingPathComponent("vault.json") }
    /// Values read this session, kept only in memory so outputs can be redacted.
    private var known: [String: String] = [:]

    init() { load() }

    nonisolated static func normalize(_ name: String) -> String {
        let up = name.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return String(up).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    func entry(_ name: String) -> VaultEntry? {
        let n = Self.normalize(name)
        return entries.first { $0.name == n }
    }

    private func load() {
        entries = SafeStore.list(indexURL)
    }

    private func persist() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        SafeStore.write(try? enc.encode(entries), to: indexURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
    }

    // MARK: Keychain

    private func base(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    @discardableResult
    func save(_ e: VaultEntry, value: String?) -> Bool {
        var e = e
        e.name = Self.normalize(e.name)
        guard !e.name.isEmpty else { return false }
        if let value, !value.isEmpty {
            SecItemDelete(base(e.name) as CFDictionary)
            var add = base(e.name)
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrLabel as String] = "\(Brand.appName) Vault — \(e.name)"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
            known[e.name] = value
        } else if entry(e.name) == nil { return false }
        if let i = entries.firstIndex(where: { $0.name == e.name }) {
            e.created = entries[i].created; e.uses = entries[i].uses; e.lastUsed = entries[i].lastUsed
            entries[i] = e
        } else { entries.append(e) }
        entries.sort { $0.name < $1.name }
        persist()
        if value?.isEmpty == false { Needs.settle { $0.kind == .key && Self.normalize($0.what) == e.name } }
        return true
    }

    func delete(_ name: String) {
        SecItemDelete(base(name) as CFDictionary)
        entries.removeAll { $0.name == name }
        known[name] = nil
        persist()
    }

    /// The secret itself. Internal only: never returned to a model.
    fileprivate func value(_ name: String) -> String? {
        if let v = known[name] { return v }
        var q = base(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let v = String(decoding: d, as: UTF8.self)
        known[name] = v
        return v
    }

    /// Channel credentials (bot tokens) for SquadDive's own connections. Never passed to a model.
    func secretForGateway(_ name: String) -> String? { entry(name) != nil ? value(Vault.normalize(name)) : nil }

    /// Shows a value to the user after Touch ID / password. Used by Settings › Advanced › Passwords and secrets only.
    func reveal(_ name: String) async -> String? {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return value(name) }
        let ok = (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "show \(name) from the SquadDive Vault")) ?? false
        return ok ? value(name) : nil
    }

    private func markUsed(_ name: String) {
        guard let i = entries.firstIndex(where: { $0.name == name }) else { return }
        entries[i].uses += 1; entries[i].lastUsed = Date()
        persist()
    }

    func usable(_ e: VaultEntry, by agent: AgentProfile) -> Bool {
        if agent.id.hasPrefix("guest-") { return false }      // people paired as guests never get the owner's secrets
        return e.agents.isEmpty || e.agents.contains(agent.parentID ?? agent.id) || e.agents.contains(agent.id)
    }

    // MARK: Redaction

    /// Replaces every vault value that appears in `text` with a placeholder.
    func redact(_ text: String) -> String {
        if known.count < entries.count { for e in entries where known[e.name] == nil { _ = value(e.name) } }
        var out = text
        for (name, v) in known where v.count >= 4 && out.contains(v) {
            out = out.replacingOccurrences(of: v, with: "[vault:\(name)]")
        }
        return out
    }

    // MARK: Shell

    /// `$VAULT_<NAME>` references in a command → env vars to inject (only entries allowed in the shell for this agent).
    func shellEnv(for command: String, agent: AgentProfile) -> (env: [String: String], denied: [String]) {
        let re = try! NSRegularExpression(pattern: #"\$\{?VAULT_([A-Z0-9_]+)\}?"#)
        var env: [String: String] = [:], denied: [String] = []
        for m in re.matches(in: command, range: NSRange(command.startIndex..., in: command)) {
            guard let r = Range(m.range(at: 1), in: command) else { continue }
            let name = String(command[r])
            guard let e = entry(name) else { denied.append("\(name) (not in the vault)"); continue }
            guard e.shell, usable(e, by: agent) else { denied.append("\(name) (not allowed in shell commands for this agent)"); continue }
            if let v = value(e.name) { env["VAULT_\(e.name)"] = v; markUsed(e.name) }
        }
        return (env, denied)
    }

    // MARK: Filling

    private func siteAllowed(_ e: VaultEntry, host: String?, app: String?) -> Bool {
        guard !e.sites.isEmpty else { return true }
        let h = (host ?? "").lowercased(), a = (app ?? "").lowercased()
        return e.sites.contains { raw in
            let s = raw.lowercased().trimmingCharacters(in: .whitespaces)
            if s.isEmpty { return false }
            if !h.isEmpty, h == s || h.hasSuffix("." + s) { return true }
            return !a.isEmpty && (a == s || a.contains(s))
        }
    }

    /// Fills a secret (or its username) into a field without the model ever seeing it.
    func fill(name: String, field: String, axID: Int?, browserID: Int?, browser: String?, agent: AgentProfile) async -> (String, Bool) {
        guard let e = entry(name) else { return ("No vault entry named \(name). Use vault action=list.", false) }
        guard usable(e, by: agent) else { return ("\(e.name) is not available to \(agent.name).", false) }
        let secret: String
        if field == "username" {
            guard let u = e.username, !u.isEmpty else { return ("\(e.name) has no username saved.", false) }
            secret = u
        } else {
            guard let v = value(e.name) else { return ("Couldn't read \(e.name) from the Keychain.", false) }
            secret = v
        }

        if let browserID {
            let hint = (browser ?? "").lowercased()
            if ["agent", "squaddive", "own", "background", "headless"].contains(hint) {
                let (host, _) = await AgentBrowser.shared.js("return location.host")
                guard siteAllowed(e, host: host, app: nil) else { return ("Refused: \(e.name) may only be filled on \(e.sites.joined(separator: ", ")), not \(host).", false) }
                let (out, ok) = await AgentBrowser.shared.act(id: browserID, action: "type", value: secret)
                if ok { markUsed(e.name) }
                return (ok ? "Filled \(e.name) (\(field)) into [\(browserID)] on \(host)." : redact(out), ok)
            }
            guard let t = Browser.target(browser) else { return ("No supported browser is running.", false) }
            let (host, _) = await Browser.js(t, "return location.host")
            guard siteAllowed(e, host: host, app: t.name) else { return ("Refused: \(e.name) may only be filled on \(e.sites.joined(separator: ", ")), not \(host).", false) }
            let (out, ok) = await Browser.act(t, id: browserID, action: "fill", value: secret, onlyOn: host)
            if ok { markUsed(e.name) }
            return (ok ? "Filled \(e.name) (\(field)) into [\(browserID)] on \(host)." : redact(out), ok)
        }

        if let axID {
            guard let el = AX.element(id: axID) else { return ("Element [\(axID)] not found — take a fresh ax_snapshot.", false) }
            // What counts is the window the field is in, not the one the user has in front.
            let pid = AX.pid(of: el), owner = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
            if let why = OffLimits.appError(pid: pid) { return ("Refused: \(why).", false) }
            let win: AXUIElement? = AX.attr(el, kAXWindowAttribute)
            let page = win.flatMap { AppWindows.id(of: $0) }.flatMap { id in pid.flatMap { AppWindows.page(id, pid: $0) } }
            let site = page.flatMap { URL(string: $0)?.host }
            guard siteAllowed(e, host: site, app: owner?.localizedName) else {
                return ("Refused: \(e.name) may only be filled in \(e.sites.joined(separator: ", ")), not \(site ?? owner?.localizedName ?? "this app").", false)
            }
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let err = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, secret as CFString)
            if err != .success {
                // Secure fields often refuse AXValue: type it instead.
                await AX.makeMain(el)
                try? await Task.sleep(nanoseconds: 120_000_000)
                let focused: AXUIElement? = pid.flatMap { AX.attr(AXUIElementCreateApplication($0), kAXFocusedUIElementAttribute) }
                guard let pid, let focused, CFEqual(focused, el), AX.hasKeyboard(el, pid: pid) else {
                    return ("Couldn't put the cursor in [\(axID)], so nothing was typed.", false)
                }
                Input.type(secret, toPid: pid)
            }
            markUsed(e.name)
            return ("Filled \(e.name) (\(field)) into [\(axID)].", true)
        }
        // Built-in password managers stay open to this: unlocking one is a fill like any other, and nothing is read back.
        let app = WorldState.shared.lastUserApp
        if PrivateApps.isOwn(app?.bundleIdentifier) { return ("Refused: \(PrivateApps.error(app?.localizedName)).", false) }
        let host = app.flatMap { WorldState.shared.browserURL(for: $0) }.flatMap { URL(string: $0)?.host }
        guard siteAllowed(e, host: host, app: app?.localizedName) else {
            return ("Refused: \(e.name) may only be filled in \(e.sites.joined(separator: ", ")), not \(host ?? app?.localizedName ?? "this app").", false)
        }
        app?.activate()
        try? await Task.sleep(nanoseconds: 150_000_000)
        // The user may have switched while this got ready.
        guard let app, app.isActive, app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              WorldState.shared.browserURL(for: app).flatMap({ URL(string: $0)?.host }) == host else {
            return ("The window in front changed, so nothing was typed. Try again.", false)
        }
        Input.type(secret)
        markUsed(e.name)
        return ("Typed \(e.name) (\(field)) into the focused field in \(app.localizedName ?? "the frontmost app").", true)
    }

    // MARK: Agent-facing listing

    func describe(for agent: AgentProfile) -> String {
        let mine = entries.filter { usable($0, by: agent) }
        guard !mine.isEmpty else { return "The vault is empty. The user adds items in Settings › Advanced › Passwords and secrets; you can store new ones with action=save." }
        return mine.map { e in
            var s = "• \(e.name) [\(e.kind)]"
            if let u = e.username, !u.isEmpty { s += " user=\(u)" }
            if !e.note.isEmpty { s += " — \(e.note)" }
            if !e.sites.isEmpty { s += " (only on: \(e.sites.joined(separator: ", ")))" }
            if e.shell { s += " · shell: $VAULT_\(e.name)" }
            return s
        }.joined(separator: "\n")
    }
}

// MARK: Agent tool

extension Tools {
    static var vaultDefinition: [String: Any] {
        tool("vault",
             "The user's vault of confidential items (passwords, API keys, cards). You can USE items but never read their values. list: names, usernames and notes. fill: put an item's password (or username) into a field — give ax_id (from ax_snapshot), or browser_id (from browser_read, with browser), or neither to type into the focused field. save: store a new secret you created or received (e.g. a fresh API key) so it isn't kept in chat or files. For shell commands, reference items allowed in the shell as $VAULT_<NAME>; the value is injected at run time and scrubbed from output. Never ask the user to paste a password into chat; ask them to add it to the Vault page.",
             ["action": ["type": "string", "enum": ["list", "fill", "save"]],
              "name": ["type": "string"],
              "field": ["type": "string", "enum": ["password", "username"], "description": "fill: which part (default password)"],
              "ax_id": ["type": "integer"], "browser_id": ["type": "integer"],
              "browser": ["type": "string", "description": "as in browser_act; \"agent\" for SquadDive's own browser"],
              "value": ["type": "string", "description": "save: the secret"],
              "kind": ["type": "string", "enum": VaultEntry.kinds], "note": ["type": "string"], "username": ["type": "string"],
              "sites": ["type": "array", "items": ["type": "string"], "description": "save: hosts/apps it may be filled into"],
              "shell": ["type": "boolean", "description": "save: allow $VAULT_<NAME> in shell commands"]],
             required: ["action"])
    }

    @MainActor
    static func runVault(_ input: [String: Any], ctx: ToolContext) async -> Outcome {
        let v = Vault.shared
        switch input["action"] as? String ?? "list" {
        case "fill":
            let name = input["name"] as? String ?? ""
            let (out, ok) = await v.fill(name: name, field: input["field"] as? String ?? "password", axID: input["ax_id"] as? Int,
                                         browserID: input["browser_id"] as? Int, browser: input["browser"] as? String, agent: ctx.agent)
            return Outcome(content: out, isError: !ok, summary: ok ? "Filled \(Vault.normalize(name)) from the vault" : "Vault fill refused")
        case "save":
            let name = Vault.normalize(input["name"] as? String ?? "")
            let value = input["value"] as? String ?? ""
            guard !name.isEmpty, !value.isEmpty else { return Outcome(content: "save needs name and value.", isError: true, summary: "Vault save failed") }
            var e = v.entry(name) ?? VaultEntry(name: name)
            if let k = input["kind"] as? String { e.kind = k }
            if let n = input["note"] as? String { e.note = n }
            if let u = input["username"] as? String { e.username = u }
            if let s = input["sites"] as? [String] { e.sites = s }
            if let sh = input["shell"] as? Bool { e.shell = sh } else if e.kind == "api_key" { e.shell = true }
            let ok = v.save(e, value: value)
            return Outcome(content: ok ? "Saved \(name) to the vault. Don't repeat the value anywhere; refer to it by name." : "Couldn't save to the Keychain.",
                           isError: !ok, summary: "Saved \(name) to the vault")
        default:
            return Outcome(content: v.describe(for: ctx.agent), summary: "Vault · \(v.entries.count) items")
        }
    }
}
