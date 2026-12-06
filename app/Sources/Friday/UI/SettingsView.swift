import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    var frame: NSRect? { window?.frame }
    func close() { window?.orderOut(nil) }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.backgroundColor = .clear
            w.appearance = NSAppearance(named: .darkAqua)
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            let host = NSHostingView(rootView: SettingsView())
            host.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: effect.leadingAnchor), host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                host.topAnchor.constraint(equalTo: effect.topAnchor), host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            w.contentView = effect
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var settings = Settings.shared
    @State private var keyDraft = ""
    @State private var keySaved = Settings.shared.hasAPIKey
    @State private var ax = AXIsProcessTrusted()
    @State private var screen = CGPreflightScreenCaptureAccess()
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    FridayOrb(phase: .thinking, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Brand.appName).font(.system(size: 26, weight: .semibold, design: .rounded))
                        Text("Your Mac, operated at the speed of thought.").font(.system(size: 12.5, design: .rounded)).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 18)

                section("Brain") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            SecureField(keySaved ? "API key stored in Keychain ✓  (paste to replace)" : "Paste Anthropic API key", text: $keyDraft)
                                .textFieldStyle(.roundedBorder)
                            Button("Save") { keySaved = settings.saveAPIKey(keyDraft); keyDraft = "" }
                                .disabled(keyDraft.isEmpty)
                        }
                        Picker("Model", selection: $settings.model) {
                            ForEach(Settings.models, id: \.id) { Text($0.label).tag($0.id) }
                        }
                        HStack {
                            Text("Effort")
                            Picker("", selection: $settings.effort) {
                                Text("Low — fastest").tag("low"); Text("Medium").tag("medium"); Text("High — most careful").tag("high")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }
                }

                section("Autonomy") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $settings.trust) {
                            ForEach(TrustMode.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        Text(settings.trust == .askFirst
                             ? "Sending, deleting, purchase-like clicks and state-changing shell commands wait for ⌥↩. Everything else runs instantly."
                             : "Everything runs instantly. Still blocked: typing passwords, reading the keychain, sudo and disabling system security.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Toggle("Allow screenshots + mouse control as a fallback", isOn: $settings.allowScreenshots)
                    }
                }

                section("Permissions") {
                    VStack(alignment: .leading, spacing: 10) {
                        permissionRow("Accessibility", "Read app UIs, press buttons, type, click", granted: ax) {
                            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                            _ = AXIsProcessTrustedWithOptions(opts)
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                        permissionRow("Screen Recording", "See the screen when a UI can't be read directly", granted: screen) {
                            _ = CGRequestScreenCaptureAccess()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                        Text("Automation prompts (\"Friday wants to control Mail\") appear the first time Friday scripts each app.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }

                section("Shortcuts") {
                    VStack(alignment: .leading, spacing: 6) {
                        shortcut("Summon Friday", AppDelegate.summonLabel)
                        shortcut("Approve staged action", "⌥↩")
                        shortcut("Deny / stop", "⌥⎋")
                    }
                }
            }
            .padding(.horizontal, 26).padding(.bottom, 26)
        }
        .frame(width: 520, height: 640)
        .onReceive(timer) { _ in ax = AXIsProcessTrusted(); screen = CGPreflightScreenCaptureAccess() }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(Palette.cyan.opacity(0.85)).kerning(1.2)
            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.8))
        }
    }

    private func permissionRow(_ name: String, _ why: String, granted: Bool, grant: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Palette.mint : Palette.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button("Grant…", action: grant) }
        }
    }

    private func shortcut(_ name: String, _ keys: String) -> some View {
        HStack { Text(name).font(.system(size: 12.5)); Spacer(); Keycap(text: keys) }
    }
}
