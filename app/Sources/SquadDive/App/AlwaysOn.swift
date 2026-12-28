import AppKit
import IOKit.ps
import ServiceManagement

/// Keeps the squad going for as long as SquadDive is open: macOS doesn't slow it down for having no window in front, and the Mac
/// doesn't fall asleep on it by itself. The display still does.
@MainActor
final class AlwaysOn: ObservableObject {
    static let shared = AlwaysOn()

    @Published var stayAwake: Bool { didSet { UserDefaults.standard.set(stayAwake, forKey: "stayAwake"); update() } }
    @Published private(set) var isHolding = false
    private var open: NSObjectProtocol?, awake: NSObjectProtocol?, timer: Timer?

    init() { stayAwake = UserDefaults.standard.object(forKey: "stayAwake") as? Bool ?? true }

    func start() {
        guard open == nil else { return }
        open = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Agents keep an eye on things")
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { @MainActor in AlwaysOn.shared.update() } }
        update()
    }

    /// On power for as long as the switch is on; on battery only while somebody works.
    nonisolated static func holds(wanted: Bool, onPower: Bool, working: Bool) -> Bool { working || wanted && onPower }

    func update() {
        guard open != nil else { return }
        let hold = Self.holds(wanted: stayAwake, onPower: Self.onPower, working: Crew.shared.sessions.contains { $0.isBusy && $0.phase != .awaitingApproval })
        guard hold != isHolding else { return }
        isHolding = hold
        if hold { awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Agents are at work") }
        else if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
    }

    nonisolated static var onPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return kind as String != kIOPMBatteryPowerKey
    }
}

/// SquadDive opens when the user logs in, unless they turn that off here or in System Settings.
@MainActor
final class StartAtLogin: ObservableObject {
    static let shared = StartAtLogin()
    @Published private(set) var isOn = false
    @Published private(set) var problem = ""

    /// Only the installed app, on the user's own data: never a check or a copy.
    static var mayAsk: Bool { Brand.isTheApp && ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] == nil }
    private static let chosen = "startAtLogin"

    func refresh() {
        guard Self.mayAsk else { return }
        isOn = SMAppService.mainApp.status == .enabled
        if isOn { problem = "" }
    }

    /// On from the start, once. After that it is as the user left it, wherever they changed it.
    func settle() {
        refresh()
        guard Self.mayAsk, UserDefaults.standard.object(forKey: Self.chosen) == nil else { return }
        set(true)
    }

    func set(_ on: Bool) {
        guard Self.mayAsk else { problem = "Only the installed app can do this."; return }
        UserDefaults.standard.set(on, forKey: Self.chosen)
        problem = ""
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { problem = on ? "macOS didn’t allow it." : "macOS didn’t take it off." }
        isOn = SMAppService.mainApp.status == .enabled
        if on, SMAppService.mainApp.status == .requiresApproval { problem = "Turned off in System Settings." }
        else if isOn == on { problem = "" }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
