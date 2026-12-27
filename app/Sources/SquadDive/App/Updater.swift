import AppKit
import SwiftUI

/// Looks for a new version once a day and from "Check for Updates…", and installs it when the user says so. What it has to say
/// is in a small panel in the corner of the screen that never takes the keyboard.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle, checking, upToDate, noRelease
        case available(Release)
        case downloading(Double)
        case installing
        /// Downloaded and checked. It restarts once no agent is working.
        case waiting
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle { didSet { if phase != oldValue { present() } } }
    /// The newer version that was found last, for Settings.
    @Published private(set) var found: Release?

    @Published var daily: Bool { didSet { d.set(daily, forKey: "updates.daily") } }

    private let d = UserDefaults.standard
    private var timer: Timer?
    private var work: Task<Void, Never>?
    private var panel: HUDPanel?

    private init() { daily = d.object(forKey: "updates.daily") as? Bool ?? true }

    // MARK: Checking

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in Task { @MainActor in await Updater.shared.dailyCheck() } }
        Task { try? await Task.sleep(nanoseconds: 60_000_000_000); await dailyCheck() }
    }

    nonisolated static func isDue(last: Date?, now: Date = Date()) -> Bool {
        guard let last, last <= now else { return true }   // a clock that was set back doesn't stop the checks
        return now.timeIntervalSince(last) >= 86_400
    }

    /// Quiet unless there is something new, and a version is offered by itself only once.
    private func dailyCheck() async {
        guard daily, phase == .idle, Self.isDue(last: d.object(forKey: "updates.checked") as? Date) else { return }
        let latest: Release?
        do { latest = try await UpdateInstaller.latest() } catch { return }   // offline: tried again later today
        d.set(Date(), forKey: "updates.checked")
        guard let new = Self.newer(latest) else { return }
        found = new
        guard phase == .idle, d.string(forKey: "updates.offered") != new.version.description, !BackgroundMode.shared.isOn else { return }
        d.set(new.version.description, forKey: "updates.offered")
        phase = .available(new)
    }

    func check() {
        switch phase {
        case .checking, .downloading, .installing, .waiting: panel?.orderFrontRegardless(); return
        default: break
        }
        phase = .checking
        work = Task {
            do {
                let latest = try await UpdateInstaller.latest()
                found = Self.newer(latest)
                phase = found.map { .available($0) } ?? (latest == nil ? .noRelease : .upToDate)
            } catch {
                if !Task.isCancelled { phase = .failed(error is URLError ? "Couldn't reach GitHub. Check your connection and try again." : error.localizedDescription) }
            }
        }
    }

    nonisolated static func newer(_ r: Release?, than current: String = Brand.version) -> Release? {
        guard let r, let now = AppVersion(current), r.version > now else { return nil }
        return r
    }

    // MARK: Installing

    func install(_ r: Release) {
        let app = Bundle.main.bundleURL
        phase = .downloading(0)
        work = Task {
            var ready: URL?
            do {
                let new = try await UpdateInstaller.prepare(r, for: app) { done in
                    Task { @MainActor in
                        guard case .downloading(let shown) = Updater.shared.phase, done > shown else { return }
                        Updater.shared.phase = done >= 1 ? .installing : .downloading(done)
                    }
                }
                ready = new
                try Task.checkCancellation()
                while !Crew.shared.busySessions.isEmpty {
                    phase = .waiting
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                phase = .installing
                try UpdateInstaller.swap(new, with: app)
                ready = nil
                do { try UpdateInstaller.relaunch(app, old: new) } catch {
                    try? UpdateInstaller.swap(new, with: app)   // the old one goes back to its place
                    try? FileManager.default.removeItem(at: new)
                    throw error
                }
                NSApp.terminate(nil)
            } catch {
                if let ready { try? FileManager.default.removeItem(at: ready) }
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// Closes the panel, and gives up on what was going on.
    func dismiss() {
        work?.cancel(); work = nil
        phase = .idle
    }

    // MARK: Panel

    /// For the gallery: shows a phase without anything behind it.
    func demo(_ p: Phase) -> NSRect { phase = p; return panel?.frame ?? .zero }

    private func present() {
        guard phase != .idle else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = PanelFactory.make(HUDPanel.self, root: UpdateCard(updater: self), size: NSSize(width: 372, height: 120))
            PanelFactory.onContentSize(p) { [weak p] s in
                DispatchQueue.main.async {   // never resize a window inside its own layout pass
                    guard let p else { return }
                    let vf = (p.screen ?? PanelFactory.activeScreen()).visibleFrame
                    p.setFrame(PanelFactory.clamp(NSRect(x: vf.maxX - s.width, y: vf.maxY - s.height, width: s.width, height: s.height)), display: true)
                }
            }
            panel = p
        }
        panel?.orderFrontRegardless()
        if phase == .upToDate || phase == .noRelease {
            Task { try? await Task.sleep(nanoseconds: 5_000_000_000); if phase == .upToDate || phase == .noRelease { dismiss() } }
        }
    }
}

private struct UpdateCard: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.ink)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            switch updater.phase {
            case .available(let r):
                if !r.notes.isEmpty {
                    let quiet = r.notes.replacingOccurrences(of: #"(?m)^#{1,6} +(.+)$"#, with: "**$1**", options: .regularExpression)   // headings would outsize the title
                    let notes = MarkdownView(text: quiet, fontSize: 11.5).foregroundStyle(DS.ink)
                    ViewThatFits(in: .vertical) { notes; ScrollView { notes } }.frame(maxHeight: 190)
                }
                buttons { Button("Later") { updater.dismiss() }.buttonStyle(.pill(.secondary, small: true))
                    Button("Update") { updater.install(r) }.buttonStyle(.pill(.primary, small: true)) }
            case .downloading(let done):
                ProgressView(value: done).controlSize(.small)
                buttons { Button("Cancel") { updater.dismiss() }.buttonStyle(.pill(.secondary, small: true)) }
            case .waiting:
                buttons { Button("Cancel") { updater.dismiss() }.buttonStyle(.pill(.secondary, small: true)) }
            case .failed:
                buttons { Button("Download page") { NSWorkspace.shared.open(UpdateInstaller.page); updater.dismiss() }.buttonStyle(.pill(.secondary, small: true))
                    Button("Close") { updater.dismiss() }.buttonStyle(.pill(.secondary, small: true)) }
            case .checking, .installing: ProgressView().progressViewStyle(.linear).controlSize(.small)
            case .idle, .upToDate, .noRelease: EmptyView()
            }
        }
        .padding(14)
        .frame(width: 348)
        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(12)
    }

    private func buttons<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8) { Spacer(); content() }
    }

    private var title: String {
        switch updater.phase {
        case .idle, .checking: "Checking for updates"
        case .upToDate: "\(Brand.appName) is up to date"
        case .noRelease: "No release yet"
        case .available(let r): "\(Brand.appName) \(r.version) is available"
        case .downloading: "Downloading the update"
        case .installing: "Installing the update"
        case .waiting: "The update is ready"
        case .failed: "The update didn't work"
        }
    }

    private var detail: String {
        switch updater.phase {
        case .idle, .checking: "Asking GitHub for the latest release."
        case .upToDate: "\(Brand.version) is the latest version."
        case .noRelease: "There is nothing newer to download. You have \(Brand.version)."
        case .available: "You have \(Brand.version). Updating restarts \(Brand.appName)."
        case .downloading(let done): "\(Int(done * 100))%"
        case .installing: "Checking it, then restarting."
        case .waiting: "\(Brand.appName) restarts when your agents are done."
        case .failed(let why): why
        }
    }
}

/// The switch in Settings › Advanced › Updates.
struct UpdateSettings: View {
    @ObservedObject var updater = Updater.shared
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Toggle("Check for updates", isOn: $updater.daily)
            Spacer()
            Button("Check now") { updater.check() }
        }
        Hint(updater.found.map { "Version \($0.version) is available. You have \(Brand.version)." }
             ?? "Asks GitHub once a day whether there is a new version. You have \(Brand.version).")
    }
}
