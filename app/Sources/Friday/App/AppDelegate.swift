import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var summonLabel = "⌥Space"

    private let session = AgentSession()
    private var bar: CommandBarController!
    private var pill: StatusPillController!
    private let settingsWindow = SettingsWindowController()
    private var statusItem: NSStatusItem!
    private var approvalKeys: [UInt32] = []
    private var cancelKey: UInt32?

    func applicationDidFinishLaunching(_ note: Notification) {
        _ = WorldState.shared
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)

        bar = CommandBarController(session: session)
        pill = StatusPillController(session: session)
        pill.onOpenBar = { [weak self] in self?.bar.show() }
        session.onPhaseChange = { [weak self] p in self?.phaseChanged(p) }

        setUpStatusItem()
        registerSummonHotkey()

        if !Settings.shared.hasAPIKey || !AXIsProcessTrusted() { settingsWindow.show() }
    }

    private func registerSummonHotkey() {
        let mods = Int(optionKey)
        let id = Hotkeys.shared.register(keyCode: kVK_Space, modifiers: mods) { [weak self] in self?.bar.toggle() }
        _ = id
        // ⌥Space is often taken (e.g. ChatGPT). Also register ⌃⌥Space, which is rarely used.
        Hotkeys.shared.register(keyCode: kVK_Space, modifiers: Int(optionKey | controlKey)) { [weak self] in self?.bar.toggle() }
        Self.summonLabel = "⌥Space or ⌃⌥Space"
    }

    private func phaseChanged(_ p: AgentSession.Phase) {
        pill.phaseChanged(p)
        // Approval keys exist only while something is waiting, so they never steal keystrokes otherwise.
        approvalKeys.forEach { Hotkeys.shared.unregister($0) }; approvalKeys.removeAll()
        if p == .awaitingApproval {
            approvalKeys.append(Hotkeys.shared.register(keyCode: kVK_Return, modifiers: Int(optionKey)) { [weak self] in self?.session.resolveApproval(true) })
        }
        if session.isBusy {
            if cancelKey == nil {
                cancelKey = Hotkeys.shared.register(keyCode: kVK_Escape, modifiers: Int(optionKey)) { [weak self] in
                    guard let self else { return }
                    if self.session.phase == .awaitingApproval { self.session.resolveApproval(false) } else { self.session.cancel() }
                }
            }
        } else if let k = cancelKey {
            Hotkeys.shared.unregister(k); cancelKey = nil
        }
        updateStatusIcon(p)
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(.idle)
        let menu = NSMenu()
        menu.addItem(withTitle: "Ask Friday…  (\(Self.summonLabel))", action: #selector(openBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New conversation", action: #selector(newConversation), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(Brand.appName)", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = menu
    }

    private func updateStatusIcon(_ p: AgentSession.Phase) {
        let name: String = switch p {
        case .thinking, .acting: "circle.hexagongrid.fill"
        case .awaitingApproval: "exclamationmark.circle.fill"
        default: "circle.hexagongrid"
        }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: Brand.appName)
        img?.isTemplate = true
        statusItem?.button?.image = img
    }

    @objc private func openBar() { bar.show() }
    @objc private func newConversation() { session.reset(); bar.show() }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func quit() { NSApp.terminate(nil) }
}
