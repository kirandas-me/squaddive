import AppKit
import AVFoundation
import CoreServices
import SwiftUI

/// What SquadDive can reach on this Mac, read live from the system: privacy permissions, which apps it may script,
/// Full Disk Access, the sandbox, connected accounts, and the folders agents have actually worked in.
@MainActor
final class AccessModel: ObservableObject {
    static let shared = AccessModel()

    enum State: Equatable { case granted, limited, missing, notAsked, notRunning }

    struct Permission: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let why: String
        var state: State
        let pane: String
    }

    struct AutomationGrant: Identifiable {
        let id: String          // bundle id
        let name: String
        let icon: NSImage?
        var state: State
    }

    struct Footprint: Identifiable {
        let id: String          // folder path
        let files: Int
        let agents: [String]
        let last: Date
    }

    @Published private(set) var permissions: [Permission] = []
    @Published private(set) var automation: [AutomationGrant] = []
    @Published private(set) var footprint: [Footprint] = []
    @Published private(set) var checkedAt: Date?
    private var timer: Timer?

    var grantedCount: Int { permissions.filter { $0.state == .granted }.count }

    func start() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Task { @MainActor in AccessModel.shared.refreshPermissions() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        refreshPermissions()
        refreshFootprint()
        Task { await refreshAutomation() }
    }

    func refreshPermissions() {
        let mic: State = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .missing
        }
        let control: State = switch ControlPermission.scope { case .all: .granted; case .someApps: .limited; case .none: .missing }
        let controlWhy = control == .limited
            ? "Only the apps you chose are allowed, so agents can't work in the others. For every app, turn on Control Your Entire Mac and All Apps."
            : ["Read and operate any app's interface, in the background.", control == .missing ? ControlPermission.steps() : nil].compactMap { $0 }.joined(separator: " ")
        permissions = [
            Permission(id: "ax", name: ControlPermission.name(), symbol: "accessibility", why: controlWhy,
                       state: control, pane: "Privacy_Accessibility"),
            Permission(id: "screen", name: "Screen & System Audio Recording", symbol: "rectangle.dashed.badge.record",
                       why: "See windows, even covered ones, when an interface can't be read",
                       state: CGPreflightScreenCaptureAccess() ? .granted : .missing, pane: "Privacy_ScreenCapture"),
            Permission(id: "fda", name: "Full Disk Access", symbol: "externaldrive.fill.badge.checkmark",
                       why: "Search Messages and other protected app data",
                       state: Self.hasFullDiskAccess() ? .granted : .missing, pane: "Privacy_AllFiles"),
            Permission(id: "mic", name: "Microphone", symbol: "mic.fill", why: "Voice commands, transcribed on device",
                       state: mic, pane: "Privacy_Microphone"),
        ]
        for p in permissions where p.state == .granted || p.state == .limited { OldPermission.granted(p.id) }
        checkedAt = Date()
    }

    /// Full Disk Access can't be queried directly; reading a file only it unlocks is the reliable test.
    nonisolated static func hasFullDiskAccess() -> Bool {
        let home = NSHomeDirectory()
        for p in ["\(home)/Library/Application Support/com.apple.TCC/TCC.db", "\(home)/Library/Safari/Bookmarks.plist", "\(home)/Library/Mail"] {
            if p.hasSuffix("Mail") {
                if (try? FileManager.default.contentsOfDirectory(atPath: p)) != nil { return true }
            } else if let h = FileHandle(forReadingAtPath: p) {
                try? h.close(); return true
            }
        }
        return false
    }

    func grant(_ p: Permission) {
        if p.id == "mic", p.state == .notAsked {
            AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in AccessModel.shared.refreshPermissions() } }
            return
        }
        // Allowed for some apps only: that entry is this version's own.
        if p.state == .missing { Self.ask(p.id) } else if p.id == "ax" { ControlPermission.request() }
        Self.openPane(p.pane)
    }

    /// Asks macOS for a permission that's missing, so that SquadDive is on its page to turn on.
    static func ask(_ id: String) {
        OldPermission.clear(id)
        switch id {
        case "ax", "accessibility": ControlPermission.request()
        case "screen": _ = CGRequestScreenCaptureAccess()
        // There is no prompt for this one. Trying to read what it protects puts the app on the list.
        case "fda", "full_disk": _ = hasFullDiskAccess()
        default: break
        }
    }

    static func openPane(_ pane: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }

    // MARK: Automation

    /// Scriptable apps that are running now, and whether SquadDive may send them Apple Events. Asking never prompts here.
    func refreshAutomation() async {
        let me = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != me && Self.isScriptable($0)
                && !PrivateApps.hides($0.bundleIdentifier)
        }
        let probes: [(String, String, NSImage?)] = apps.map { ($0.bundleIdentifier!, $0.localizedName ?? $0.bundleIdentifier!, $0.icon) }
        let ids = probes.map(\.0)
        let byID = await OwnHands.aside { () -> [String: State] in
            var out: [String: State] = [:]
            // While macOS has a question open no lookup is answered, so one that isn't stands for the rest.
            for id in ids { guard let s = Self.automation(id) else { break }; out[id] = s }
            return out
        }
        let before = Dictionary(automation.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        automation = probes.map { AutomationGrant(id: $0.0, name: $0.1, icon: $0.2, state: byID[$0.0] ?? before[$0.0] ?? .notAsked) }
            .sorted { ($0.state == .granted ? 0 : $0.state == .missing ? 1 : 2, $0.name) < ($1.state == .granted ? 0 : $1.state == .missing ? 1 : 2, $1.name) }
    }

    /// One lookup or question at a time per app; everybody who wants to know waits for the same one.
    private final class Lookup: @unchecked Sendable {
        let done = DispatchGroup()
        var state = State.notAsked
        static let lock = NSLock()
        nonisolated(unsafe) static var open: [String: Lookup] = [:]
    }

    /// Whether SquadDive may script an app; nil when macOS doesn't say in time. It answers at once, except while it has
    /// a permission question open, about any app: then every lookup waits until the user has answered it.
    nonisolated static func automation(_ bundleID: String, ask: Bool = false, within limit: TimeInterval = 0.6) -> State? {
        let key = (ask ? "?" : "") + bundleID
        Lookup.lock.lock()
        let mine = Lookup.open[key] ?? {
            let l = Lookup()
            l.done.enter()
            Lookup.open[key] = l
            Thread.detachNewThread {
                l.state = automationState(bundleID, ask: ask)
                Lookup.lock.lock(); Lookup.open[key] = nil; Lookup.lock.unlock()
                l.done.leave()
            }
            return l
        }()
        Lookup.lock.unlock()
        return mine.done.wait(timeout: .now() + limit) == .success ? mine.state : nil
    }

    private nonisolated static func automationState(_ bundleID: String, ask: Bool) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .notAsked }
        let st = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch st {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .missing
        case OSStatus(procNotFound): return .notRunning
        default: return .notAsked      // errAEEventWouldRequireUserConsent
        }
    }

    nonisolated static func isScriptable(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL, let info = Bundle(url: url)?.infoDictionary else { return false }
        let flag = info["NSAppleScriptEnabled"]
        let enabled = (flag as? Bool) ?? ((flag as? String)?.uppercased() == "YES")
        return enabled || info["OSAScriptingDefinition"] != nil
    }

    /// Shows the system prompt for one app (the user answers it).
    func askAutomation(_ g: AutomationGrant) {
        if g.state == .missing { Self.openPane("Privacy_Automation"); return }
        let id = g.id
        Task {
            _ = await OwnHands.aside { Self.automation(id, ask: true, within: 120) }
            await refreshAutomation()
        }
    }

    // MARK: Where agents have worked

    func refreshFootprint(days: Int = 30) {
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        var byFolder: [String: (n: Int, agents: Set<String>, last: Date)] = [:]
        for r in FileHistory.shared.records where r.lastAt >= since {
            let f = (r.path as NSString).deletingLastPathComponent
            var e = byFolder[f] ?? (0, [], .distantPast)
            e.n += 1; e.agents.insert(r.agentName); e.last = max(e.last, r.lastAt)
            byFolder[f] = e
        }
        footprint = byFolder.map { Footprint(id: $0.key, files: $0.value.n, agents: $0.value.agents.sorted(), last: $0.value.last) }
            .sorted { $0.last > $1.last }
    }
}

// MARK: - View

struct AccessMapView: View {
    @ObservedObject var model = AccessModel.shared
    @ObservedObject var settings = Settings.shared
    @ObservedObject var extensions = Extensions.shared
    @ObservedObject var crew = Crew.shared
    @ObservedObject var vault = Vault.shared
    @ObservedObject var stats = HandsStats.shared
    @State private var own = PrivateApps.own
    @State private var builtIn = PrivateApps.installedBuiltIn
    @State private var copied = false
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            permissionsCard
            HStack(alignment: .top, spacing: 18) {
                sandboxCard
                accountsCard
            }
            privateCard
            automationCard
            if !compact { footprintCard }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: Cards

    private var permissionsCard: some View {
        card("System permissions", symbol: "lock.shield", trailing: "\(model.grantedCount) of \(model.permissions.count) granted") {
            VStack(spacing: 0) {
                ForEach(Array(model.permissions.enumerated()), id: \.element.id) { i, p in
                    HStack(spacing: 12) {
                        iconTile(p.symbol, tint: p.state == .granted ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.system(size: 13, weight: .medium))
                            Text(p.why).font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if p.state == .granted {
                            stateBadge("Allowed", Color(nsColor: .systemGreen))
                        } else {
                            Button(p.state == .notAsked ? "Allow…" : "Open Settings…") { model.grant(p) }.buttonStyle(.pill(.secondary, small: true))
                        }
                    }
                    .padding(.vertical, 9)
                    if i < model.permissions.count - 1 { Divider().opacity(0.4).padding(.leading, 44) }
                }
                if !compact {
                    Divider().opacity(0.4)
                    HStack(spacing: 12) {
                        Hint("Something not working? Copy a report of what is ready on this Mac, with nothing personal in it.")
                        Spacer(minLength: 8)
                        Button(copied ? "Copied" : "Copy diagnostics") {
                            Task {
                                let report = await Doctor.report().text
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(report, forType: .string)
                                copied = true
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                copied = false
                            }
                        }
                        .buttonStyle(.pill(.secondary, small: true))
                    }
                    .padding(.top, 10)
                }
            }
        }
    }

    private var sandboxCard: some View {
        card("Sandbox", symbol: "shield.lefthalf.filled") {
            VStack(alignment: .leading, spacing: 10) {
                PillTabs(selection: $settings.sandbox, options: Sandbox.Level.allCases.map { ($0, $0.rawValue.capitalized) })
                Text(settings.sandbox.label).font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                let overrides = crew.agents.filter { $0.sandbox != nil }
                if !overrides.isEmpty {
                    ForEach(overrides) { a in
                        HStack { Text(a.name).font(.system(size: 12)); Spacer(); Text((a.sandbox ?? "").capitalized).font(.system(size: 11.5)).foregroundStyle(DS.ink2) }
                    }
                }
                if !Sandbox.available { Text("This Mac can't enforce the sandbox, so agents' commands and scripts don't run.").font(.system(size: 11)).foregroundStyle(Color(nsColor: .systemOrange)) }
                Divider().opacity(0.4)
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fingers.spread").foregroundStyle(DS.ink2)
                    Text(stats.total == 0 ? "No app actions yet" : "\(Int((stats.share * 100).rounded()))% of \(stats.total) app actions ran without taking your screen")
                        .font(.system(size: 11.5)).foregroundStyle(DS.ink2)
                }
            }
        }
    }

    private var accountsCard: some View {
        card("Accounts & keys", symbol: "person.crop.circle.badge.checkmark") {
            VStack(alignment: .leading, spacing: 10) {
                let services = Connections.shared.services(extensions.servers)
                accountRow("Connectors", detail: services.isEmpty ? "None connected" : services.map(\.name).joined(separator: ", "),
                           ok: !services.isEmpty, symbol: "point.3.connected.trianglepath.dotted")
                accountRow("Vault", detail: vault.entries.isEmpty ? "No stored secrets" : "\(vault.entries.count) secret\(vault.entries.count == 1 ? "" : "s"), given to agents by name only",
                           ok: true, symbol: "key.fill")
                Text("Keychains and SSH keys can't be read or changed by agents' commands and scripts unless the sandbox is off.")
                    .font(.system(size: 11)).foregroundStyle(DS.ink3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var privateCard: some View {
        card("Private apps", symbol: "eye.slash", trailing: "Password managers are always private") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Agents can't see these apps or work in them. They're left out of every picture and recording.")
                    .font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    ForEach(builtIn) { privateTile($0, removable: false) }
                    ForEach(own) { privateTile($0, removable: true) }
                }
                Button("Add app…", action: addPrivate).buttonStyle(.pill(.secondary, small: true))
            }
        }
    }

    private func privateTile(_ a: PrivateApps.App, removable: Bool) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: a.path)).resizable().frame(width: 24, height: 24)
            Text(a.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Spacer(minLength: 2)
            if removable {
                Button { PrivateApps.remove(a.id); own = PrivateApps.own } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .medium)) }
                    .buttonStyle(.borderless).help("Let agents use \(a.name) again").accessibilityLabel("Remove \(a.name)")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.board))
    }

    private func addPrivate() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        p.prompt = "Make private"
        guard p.runModal() == .OK else { return }
        let problems = p.urls.compactMap(PrivateApps.add)
        own = PrivateApps.own
        if let first = problems.first { Activity.shared.post(title: "Couldn't add an app", body: first) }
    }

    private var automationCard: some View {
        card("Apps \(Brand.appName) can script", symbol: "applescript",
             trailing: model.automation.isEmpty ? nil : "\(model.automation.filter { $0.state == .granted }.count) allowed · running apps") {
            if model.automation.isEmpty {
                Text("No scriptable apps are running.").font(.system(size: 12)).foregroundStyle(DS.ink2)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                    ForEach(model.automation) { g in
                        HStack(spacing: 9) {
                            if let icon = g.icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24) }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(g.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(g.state == .granted ? "Allowed" : g.state == .missing ? "Denied" : "Not asked yet")
                                    .font(.system(size: 10.5)).foregroundStyle(g.state == .granted ? Color(nsColor: .systemGreen) : g.state == .missing ? Color(nsColor: .systemRed) : .secondary)
                            }
                            Spacer(minLength: 2)
                            if g.state != .granted {
                                Button(g.state == .missing ? "Settings" : "Ask") { model.askAutomation(g) }.controlSize(.mini)
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.board))
                    }
                }
            }
        }
    }

    private var footprintCard: some View {
        card("Where agents worked · last 30 days", symbol: "folder.badge.gearshape",
             trailing: model.footprint.isEmpty ? nil : "\(model.footprint.reduce(0) { $0 + $1.files }) files in \(model.footprint.count) folders") {
            if model.footprint.isEmpty {
                Text("Agents haven't created or changed any files in the last 30 days.").font(.system(size: 12)).foregroundStyle(DS.ink2)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.footprint.prefix(10)) { f in
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: f.id)).resizable().frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((f.id as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                Text("\(f.files) file\(f.files == 1 ? "" : "s") · \(f.agents.joined(separator: ", ")) · \(f.last.formatted(.relative(presentation: .named)))")
                                    .font(.system(size: 10.5)).foregroundStyle(DS.ink2).lineLimit(1)
                            }
                            Spacer()
                            Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f.id) } label: { Image(systemName: "arrow.up.forward.square") }
                                .buttonStyle(.borderless).help("Show in Finder")
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func card<C: View>(_ title: String, symbol: String, trailing: String? = nil, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink2)
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 11)).foregroundStyle(DS.ink2) }
            }
            content()
        }
        .board(padding: 16)
    }

    private func iconTile(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.gradient))
    }

    private func stateBadge(_ text: String, _ c: Color) -> some View {
        Label(text, systemImage: "checkmark").labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .medium)).foregroundStyle(c)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(c.opacity(0.14)))
    }

    private func accountRow(_ name: String, detail: String, ok: Bool, symbol: String) -> some View {
        HStack(spacing: 10) {
            iconTile(symbol, tint: ok ? Color(nsColor: .systemBlue) : Color(nsColor: .systemGray))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1)
            }
        }
    }
}
