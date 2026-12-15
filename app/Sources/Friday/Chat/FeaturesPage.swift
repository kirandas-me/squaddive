import AppKit
import SwiftUI

/// Every keyboard shortcut and command Friday has, in one place. The Features page and Settings both read from here,
/// so a shortcut is documented once.
enum ShortcutCatalog {
    enum Kind { case keys, command, phrase }
    struct Item: Identifiable { let name: String; let keys: String; var kind: Kind = .keys; var id: String { name + keys } }
    struct Group: Identifiable { let title: String; let note: String?; let items: [Item]; var id: String { title } }

    static var groups: [Group] {
        [
            Group(title: "Anywhere on your Mac", note: "These work from any app.", items: [
                Item(name: "Ask \(Brand.appName)", keys: "⌥Space or ⌃⌥Space"),
                Item(name: "Talk", keys: "hold Right ⌥"),
                Item(name: "Live mode — always listening, acts as you talk", keys: "⌃⌥L"),
                Item(name: "Stop everything (agents and Live mode)", keys: "Esc Esc"),
                Item(name: "Open the \(Brand.appName) window", keys: "⌃⌥F"),
                Item(name: "Watch and learn / done watching", keys: "⌃⌥W"),
                Item(name: "Undo the last agent action", keys: "⌃⌥Z"),
                Item(name: "Mission Control (tasks)", keys: "⌃⌥T"),
                Item(name: "Show or hide the crew dock", keys: "⌃⌥D"),
                Item(name: "Hide from screen sharing", keys: "⌃⌥H"),
                Item(name: "Background Mode (no pop-ups)", keys: "⌃⌥B"),
            ]),
            Group(title: "While agents work", note: "Active only while an agent is waiting or running.", items: [
                Item(name: "Approve the staged action", keys: "⌥↩"),
                Item(name: "Deny, or stop the run", keys: "⌥Esc"),
            ]),
            Group(title: "In the \(Brand.appName) window", note: nil, items: [
                Item(name: "Dashboard", keys: "⌘0"),
                Item(name: "Chats", keys: "⌘1"),
                Item(name: "Tasks", keys: "⌘2"),
                Item(name: "Memory", keys: "⌘3"),
                Item(name: "Agents", keys: "⌘4"),
                Item(name: "Extensions", keys: "⌘5"),
                Item(name: "Usage", keys: "⌘6"),
                Item(name: "Channels", keys: "⌘7"),
                Item(name: "Vault", keys: "⌘8"),
                Item(name: "People", keys: "⌘9"),
                Item(name: "Features & Shortcuts", keys: "⌘/"),
                Item(name: "Settings", keys: "⌘,"),
                Item(name: "New chat", keys: "⌘N"),
                Item(name: "New task", keys: "⇧⌘N"),
                Item(name: "Send a message", keys: "↩"),
                Item(name: "Steer a running task", keys: "⌘↩"),
                Item(name: "Toggle the sidebar", keys: "⌃⌘S"),
                Item(name: "Toggle the canvas", keys: "⌥⌘C"),
            ]),
            Group(title: "Commands", note: "Type them in the command bar or a chat. Type / to see them all.", items: [
                Item(name: "Work until it's verifiably done", keys: "/goal <objective>", kind: .command),
                Item(name: "Add to the task board", keys: "/task <title>", kind: .command),
                Item(name: "Open Mission Control", keys: "/tasks", kind: .command),
                Item(name: "Repeat on an interval", keys: "/every 30m <task>", kind: .command),
                Item(name: "Repeat every day", keys: "/daily 09:00 <task>", kind: .command),
                Item(name: "Undo the last agent action", keys: "/undo", kind: .command),
                Item(name: "Consolidate memory now", keys: "/dream", kind: .command),
                Item(name: "Start a fresh conversation", keys: "/new", kind: .command),
                Item(name: "Run a saved skill", keys: "/<skill name>", kind: .command),
            ]),
            Group(title: "Say it", note: "Hold Right ⌥, or turn on the wake word in Settings → Voice.", items: [
                Item(name: "Wake word", keys: "“Hey \(Brand.appName), …”", kind: .phrase),
                Item(name: "Talk to one agent", keys: "“Maya, …”", kind: .phrase),
                Item(name: "Start teaching", keys: "“Watch this and learn”", kind: .phrase),
                Item(name: "Finish and name it", keys: "“Done, call it Weekly report”", kind: .phrase),
                Item(name: "Stop talking / stop the task", keys: "“Stop” · “Cancel”", kind: .phrase),
            ]),
        ]
    }
}

/// What Friday can do, written for people rather than for agents.
private struct Feature: Identifiable {
    let symbol: String
    let tint: Color
    let title: String
    let body: String
    var keys: String? = nil
    var link: (String, () -> Void)? = nil
    var id: String { title }
}

private struct FeatureSection: Identifiable {
    let title: String
    let features: [Feature]
    var id: String { title }
}

@MainActor
private enum FeatureCatalog {
    static func go(_ r: MainRoute, _ tab: SettingsTab? = nil) -> () -> Void { { ChatWindowController.shared.go(r, settingsTab: tab) } }
    static func app(_ selector: String) -> () -> Void { { NSApp.sendAction(Selector((selector)), to: NSApp.delegate, from: nil) } }

    static var highlights: [Feature] {
        [
            Feature(symbol: "dot.radiowaves.left.and.right", tint: AppleStyle.red, title: "Live mode",
                    body: "Turn it on and just talk. \(Brand.appName) keeps listening and works on your Mac as you speak, and anything you add steers what it's doing. Move your mouse to take over; Esc twice stops it. Speech stays on your Mac.",
                    keys: "⌃⌥L", link: ("Go Live", { LiveMode.shared.start() })),
            Feature(symbol: "hand.point.up.left.and.text", tint: AppleStyle.pink, title: "Watch and learn",
                    body: "Do a task once while \(Brand.appName) watches. It becomes a skill that replays in seconds, with no model calls. What you typed becomes an input you can change each run.",
                    keys: "⌃⌥W", link: ("Start teaching", { Teach.shared.start() })),
            Feature(symbol: "macwindow.on.rectangle", tint: AppleStyle.green, title: "Background hands",
                    body: "Agents click, type and read inside apps behind your windows, and can see a window you've covered. Your screen stays yours; only some shortcuts and menus need the app forward for a moment.",
                    link: ("See how often", go(.dashboard))),
            Feature(symbol: "clock.arrow.circlepath", tint: AppleStyle.orange, title: "Rewind",
                    body: "Undo what an agent did: file edits, whole folders snapshotted before bulk changes, text changed in other apps, and actions it can reverse, like an event it created.",
                    keys: "⌃⌥Z", link: ("Open Files", go(.files))),
        ]
    }

    static var sections: [FeatureSection] {
        [
            FeatureSection(title: "Ask and talk", features: [
                Feature(symbol: "command", tint: AppleStyle.blue, title: "Command bar",
                        body: "Ask anything from any app. Start with an agent's name to pick who does it; type / for commands.",
                        keys: "⌥Space", link: ("Open it", app("openBar"))),
                Feature(symbol: "waveform", tint: AppleStyle.blue, title: "Voice",
                        body: "Hold Right ⌥ and speak, or say “Hey \(Brand.appName)”. Transcription runs on your Mac and each agent answers in its own voice.",
                        keys: "hold Right ⌥", link: ("Voice settings", go(.settings, .general))),
                Feature(symbol: "bubble.left.and.bubble.right", tint: AppleStyle.blue, title: "Chats and canvas",
                        body: "Every agent's conversations with full history and search. The canvas opens sheets, Word files, PDFs, images, video, code and web pages.",
                        keys: "⌃⌥F", link: ("Open Chats", go(.chat))),
                Feature(symbol: "antenna.radiowaves.left.and.right", tint: AppleStyle.blue, title: "Channels",
                        body: "Reach the crew from Telegram, iMessage, Slack, WhatsApp or a phone call. Agents can message or call you when work is done.",
                        link: ("Open Channels", go(.channels))),
            ]),
            FeatureSection(title: "Work on your Mac", features: [
                Feature(symbol: "cursorarrow.click.2", tint: AppleStyle.green, title: "Hands",
                        body: "Agents use the Accessibility tree, AppleScript, menus and the shell first, and fall back to screenshots and the mouse only when they must."),
                Feature(symbol: "safari", tint: AppleStyle.green, title: "Browser and web",
                        body: "Control tabs in your own browser, or a separate background Chrome for research. Web search and page fetching are built in."),
                Feature(symbol: "terminal", tint: AppleStyle.green, title: "Code and scripts",
                        body: "A persistent shell, background jobs and a file editor. Big code tasks can go to Claude Code or Codex under your own login."),
                Feature(symbol: "record.circle", tint: AppleStyle.green, title: "Meeting notes and screen recording",
                        body: "Transcribes both sides of a call on your Mac, then writes a summary, decisions and action items. Start it, or a screen recording, from the menu bar icon."),
            ]),
            FeatureSection(title: "Your crew", features: [
                Feature(symbol: "person.3", tint: AppleStyle.purple, title: "Agents",
                        body: "Named agents with their own roles, voices and memory, plus any you create. Any of them can start helpers that work in parallel.",
                        link: ("Open Agents", go(.agents))),
                Feature(symbol: "dock.rectangle", tint: AppleStyle.purple, title: "Crew dock",
                        body: "Click an agent to talk to it. Drag one onto a file, folder, browser tab or window to hand it that work.",
                        keys: "⌃⌥D", link: ("Show the dock", app("toggleDock"))),
                Feature(symbol: "rectangle.3.group", tint: AppleStyle.purple, title: "Mission Control",
                        body: "A task board to assign, schedule and repeat work. /goal keeps going until an independent check agrees it's done.",
                        keys: "⌃⌥T", link: ("Open Tasks", go(.tasks))),
                Feature(symbol: "bell.badge", tint: AppleStyle.purple, title: "Check-ins and reminders",
                        body: "A regular check looks at what's coming up, preps meetings and nudges you. Reminders and alarms can run an agent when they fire."),
            ]),
            FeatureSection(title: "Memory", features: [
                Feature(symbol: "brain.head.profile", tint: AppleStyle.teal, title: "Memory and knowledge graph",
                        body: "Each agent keeps dated notes, and everything links into a shared graph you can explore. Corrections like “always…” become lasting rules.",
                        link: ("Open Memory", go(.memory))),
                Feature(symbol: "person.crop.circle.badge.checkmark", tint: AppleStyle.teal, title: "People",
                        body: "The people in your life and how they relate to you. Faces are learned from photos you add, on your Mac.",
                        link: ("Open People", go(.people))),
                Feature(symbol: "sparkles", tint: AppleStyle.teal, title: "Gets better on its own",
                        body: "Agents write their own skills and refine their instructions. A nightly review looks at their work and improves it, with rollback."),
                Feature(symbol: "square.grid.2x2", tint: AppleStyle.teal, title: "Dashboard",
                        body: "Widgets your agents build and keep fresh from a prompt, a script, a URL or another app.",
                        link: ("Open Dashboard", go(.dashboard))),
            ]),
            FeatureSection(title: "Privacy and control", features: [
                Feature(symbol: "lock.shield", tint: AppleStyle.indigo, title: "Access",
                        body: "Live macOS permissions, which apps agents may script, the shell sandbox and every folder they touched.",
                        link: ("Open Access", go(.settings, .permissions))),
                Feature(symbol: "key", tint: AppleStyle.indigo, title: "Vault",
                        body: "Passwords, keys and cards stay in the Keychain. Agents fill them into fields or commands without ever seeing them.",
                        link: ("Open Vault", go(.vault))),
                Feature(symbol: "eye.slash", tint: AppleStyle.indigo, title: "Hide from screen sharing",
                        body: "Keep \(Brand.appName)'s windows out of screen shares and recordings. Background Mode stops pop-ups while you focus.",
                        keys: "⌃⌥H"),
                Feature(symbol: "checkmark.shield", tint: AppleStyle.indigo, title: "Audit and usage",
                        body: "Every action agents took, and what each one cost.",
                        link: ("Open Audit", go(.audit))),
            ]),
            FeatureSection(title: "Extend", features: [
                Feature(symbol: "puzzlepiece.extension", tint: AppleStyle.yellow, title: "Extensions",
                        body: "Add MCP servers, skills and plugins, including the ones you already use with Claude.",
                        link: ("Open Extensions", go(.extensions))),
                Feature(symbol: "link", tint: AppleStyle.yellow, title: "Shortcuts and links",
                        body: "Run \(Brand.appName) from Shortcuts, Siri or any app with friday:// links. Other agents can drive it over the local API or MCP."),
            ]),
        ]
    }
}

struct FeaturesPage: View {
    @State private var query = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom) {
                    PageTitle(eyebrow: "Features & Shortcuts", title: "Everything \(Brand.appName) can do.",
                              subtitle: "A crew of agents that works in your apps, learns by watching and can undo what it did.")
                    Spacer(minLength: 24)
                    search.frame(width: 260).padding(.bottom, 4)
                }
                .padding(.top, 56)

                if q.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                        ForEach(FeatureCatalog.highlights) { HighlightCard(feature: $0) }
                    }
                    .padding(.top, 32)
                }

                ForEach(sections) { s in
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: s.title)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 2), spacing: 16) {
                            ForEach(s.features) { FeatureCard(feature: $0) }
                        }
                    }
                    .padding(.top, 44)
                }

                if !shortcutGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        SectionTitle(title: "Keyboard Shortcuts and Commands")
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 24) { ForEach(column(0)) { ShortcutGroupView(group: $0) } }
                            VStack(spacing: 24) { ForEach(column(1)) { ShortcutGroupView(group: $0) } }
                        }
                    }
                    .padding(.top, 52)
                }

                if sections.isEmpty && shortcutGroups.isEmpty {
                    Text("Nothing matches “\(query)”.").font(.system(size: 15)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(.horizontal, 40).padding(.bottom, 56)
            .frame(maxWidth: AppleStyle.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var q: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(.secondary)
            TextField("Search", text: $query).textFieldStyle(.plain).font(.system(size: 14))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).frame(height: 34)
        .appleCard(radius: 10)
    }

    private func matches(_ texts: String...) -> Bool { q.isEmpty || texts.contains { $0.lowercased().contains(q) } }

    private var sections: [FeatureSection] {
        let all = q.isEmpty ? FeatureCatalog.sections : [FeatureSection(title: "Highlights", features: FeatureCatalog.highlights)] + FeatureCatalog.sections
        return all.compactMap { s in
            let f = s.features.filter { matches($0.title, $0.body, $0.keys ?? "", s.title) }
            return f.isEmpty ? nil : FeatureSection(title: s.title, features: f)
        }
    }

    private var shortcutGroups: [ShortcutCatalog.Group] {
        ShortcutCatalog.groups.compactMap { g in
            let items = g.items.filter { matches($0.name, $0.keys, g.title) }
            return items.isEmpty ? nil : ShortcutCatalog.Group(title: g.title, note: g.note, items: items)
        }
    }

    /// Two balanced columns: the long "In the window" group on the right, the rest on the left.
    private func column(_ i: Int) -> [ShortcutCatalog.Group] {
        let gs = shortcutGroups
        guard gs.count > 1 else { return i == 0 ? gs : [] }
        var cols: [[ShortcutCatalog.Group]] = [[], []]
        var heights = [0, 0]
        for g in gs.sorted(by: { $0.items.count > $1.items.count }) {
            let c = heights[0] <= heights[1] ? 0 : 1
            cols[c].append(g); heights[c] += g.items.count + 2
        }
        let order = gs.map(\.title)
        return cols[i].sorted { order.firstIndex(of: $0.title)! < order.firstIndex(of: $1.title)! }
    }
}

private struct HighlightCard: View {
    let feature: Feature
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Image(systemName: feature.symbol).font(.system(size: 30, weight: .regular)).foregroundStyle(feature.tint)
                Spacer()
                if let k = feature.keys { KeyCombo(keys: k) }
            }
            .frame(height: 36, alignment: .top)
            Text(feature.title).font(.system(size: 21, weight: .bold)).kerning(-0.3).padding(.top, 18)
            Text(feature.body).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            Spacer(minLength: 16)
            if let l = feature.link { LinkButton(title: l.0, action: l.1) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 268, alignment: .topLeading)
        .appleCard(radius: 22)
    }
}

private struct FeatureCard: View {
    let feature: Feature
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.symbol).font(.system(size: 20, weight: .regular)).foregroundStyle(feature.tint)
                .frame(width: 28, alignment: .center).padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(feature.title).font(.system(size: 15, weight: .semibold))
                    Spacer(minLength: 8)
                    if let k = feature.keys { KeyCombo(keys: k) }
                }
                Text(feature.body).font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                if let l = feature.link { LinkButton(title: l.0, action: l.1).padding(.top, 4) }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appleCard()
    }
}

/// A grouped list in the System Settings style: caption above, rows on one card, hairlines between.
struct ShortcutGroupView: View {
    let group: ShortcutCatalog.Group
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                if let n = group.note, !compact { Text(n).font(.system(size: 12)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { i, item in
                    HStack(spacing: 12) {
                        Text(item.name).font(.system(size: 13)).lineLimit(1)
                        Spacer(minLength: 8)
                        switch item.kind {
                        case .keys: KeyCombo(keys: item.keys)
                        case .command: Text(item.keys).font(.system(size: 12, design: .monospaced)).foregroundStyle(.primary.opacity(0.85))
                        case .phrase: Text(item.keys).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 14).frame(minHeight: compact ? 34 : 40)
                    if i < group.items.count - 1 { Divider().opacity(0.6).padding(.leading, 14) }
                }
            }
            .appleCard(radius: 12)
        }
    }
}
