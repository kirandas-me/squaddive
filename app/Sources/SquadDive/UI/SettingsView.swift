import AppKit
import AVFoundation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", about = "About you", model = "AI model", voices = "Voices", permissions = "Mac permissions", advanced = "Advanced"
    case speech = "Speech engines", autonomy = "Autonomy and sandbox", followUp = "Check-ins and briefings", personality = "Personality", index = "Personal index"
    case screen = "On screen", shortcuts = "Shortcuts", updates = "Updates", channels = "Messages from other apps", vault = "Passwords and secrets", usage = "Usage"
    var id: String { rawValue }

    /// Where its back button goes. The front page has none.
    var parent: SettingsTab? {
        switch self {
        case .general: nil
        case .about, .model, .voices, .permissions, .advanced: .general
        default: .advanced
        }
    }
    /// Pages with tables and grids take more room.
    var wide: Bool { [.permissions, .channels, .vault, .usage].contains(self) }
}

final class SettingsModel: ObservableObject { @Published var tab: SettingsTab = .general }

// MARK: Building blocks

struct SettingsSection<C: View>: View {
    var title: String
    @ViewBuilder var content: () -> C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).padding(.leading, 2)
            content()
                .buttonStyle(.pill(.secondary, small: true))
                .board(padding: 16)
        }
    }
}

struct Hint: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 11.5)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true) }
}

// MARK: Agents

/// Click an agent's face to pick an image/GIF, have the crew design one, or go back to the orb.
struct AvatarMenu: View {
    let agent: AgentProfile
    var size: CGFloat = 34
    var phase = AgentSession.Phase.idle
    @State private var generating = false
    @State private var choosing = false
    @State private var prompt = ""
    @State private var error = ""

    var body: some View {
        // A Menu would flatten the avatar into a plain label image, so this is a button with a small popover of choices.
        Button { choosing = true } label: { AgentAvatar(agent: agent, phase: phase, size: size) }
        .buttonStyle(.plain)
        .disabled(agent.id.hasPrefix("plugin-"))
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                menuRow("Choose image or GIF…", "photo") { choosing = false; choose() }
                menuRow("Design one with AI…", "sparkles") { choosing = false; generating = true }
                if agent.avatar != nil { menuRow("Use the monogram", "circle") { choosing = false; Crew.shared.setAvatar(agent.id, from: nil) } }
            }
            .padding(6)
        }
        .help("Change \(agent.name)'s avatar")
        .popover(isPresented: $generating) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Design an avatar for \(agent.name)").font(.system(size: 13, weight: .medium))
                TextField("e.g. a calm robot owl in neon cyan, animated blink", text: $prompt, axis: .vertical)
                    .textFieldStyle(.tile).lineLimit(2...4).frame(width: 300)
                Hint("\(Crew.shared.chief.name) makes the image (with any image tool you've connected, or by drawing it in code) and sets it.")
                HStack { Spacer(); Button("Design") { Crew.shared.generateAvatar(for: agent, description: prompt); prompt = ""; generating = false }.buttonStyle(.pill(.primary)) }
            }
            .padding(14)
        }
        .alert("Couldn't set avatar", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) { Button("OK") {} } message: { Text(error) }
    }

    private func menuRow(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .jpeg, .gif, .heic, .webP, .tiff]
        p.allowsMultipleSelection = false
        p.message = "Pick an image or animated GIF for \(agent.name)"
        if p.runModal() == .OK, let url = p.url { error = Crew.shared.setAvatar(agent.id, from: url.path) ?? "" }
    }
}


/// Picker rows for every usable model, grouped by provider (one group when only one is ready).
struct ModelOptions: View {
    var short = false
    var body: some View {
        let models = Settings.models
        let groups = Settings.Provider.allCases.filter { p in models.contains { Settings.provider(of: $0.id) == p } }
        ForEach(groups, id: \.rawValue) { p in
            Section(groups.count > 1 ? p.label : "") {
                ForEach(models.filter { Settings.provider(of: $0.id) == p }, id: \.id) { m in
                    Text(short ? Settings.shortLabel(m.id) : m.label).tag(m.id)
                }
            }
        }
    }
}

/// Live mode on/off and its speed.
struct LiveModeSettings: View {
    @ObservedObject var live = LiveMode.shared
    @ObservedObject private var settings = Settings.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Live mode: always listening, acts as you talk, until you turn it off — ⌃⌥L (Esc Esc stops it)",
                   isOn: Binding(get: { live.isOn }, set: { $0 ? live.start() : live.stop() }))
            Picker("Live speed", selection: Binding(get: { live.speed }, set: { live.speed = $0 })) {
                ForEach(LiveMode.Speed.allCases) { s in Text("\(s.label) — \(s.detail)").tag(s) }
            }
            .pill("Live speed")
            Hint("Speech is transcribed \(settings.hearingEngine.staysHere ? "on this Mac as you talk" : "as you talk, and each finished turn is sent to Google"). Each pause hands your words to \(Crew.shared.chief.name) right away; keep talking to steer it. Moving your mouse or typing pauses its clicks until you stop.")
            if let t = live.lastTiming {
                Hint(String(format: "Last turn: end of speech detected in %d ms, text ready %d ms later%@", t.endMs, t.textMs,
                            t.actMs.map { String(format: ", acting %.1f s after you stopped talking", Double($0) / 1000) } ?? ""))
            }
        }
    }
}

struct MacDockToggle: View {
    @State private var on = MainMenu.shared.inDock
    var body: some View {
        Toggle("Show \(Brand.appName) in the Mac's Dock while it runs", isOn: $on)
            .onChange(of: on) { _, v in MainMenu.shared.inDock = v }
    }
}

/// Its own view, so cursors moving around don't redraw the rest of Settings.
struct AgentCursorToggle: View {
    @State private var on = AgentCursors.shared.enabled
    var body: some View {
        Toggle("Show each agent's cursor while it works in an app", isOn: $on)
            .onChange(of: on) { _, v in AgentCursors.shared.enabled = v }
    }
}
