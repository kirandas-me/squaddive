import AppKit
import SwiftUI

/// Every keyboard shortcut and command SquadDive has, in one place. Settings › Advanced › Shortcuts lists them.
enum ShortcutCatalog {
    enum Kind { case keys, command, phrase }
    struct Item: Identifiable { let name: String; let keys: String; var kind: Kind = .keys; var id: String { name + keys } }
    struct Group: Identifiable { let title: String; let note: String?; let items: [Item]; var id: String { title } }

    @MainActor static var groups: [Group] {
        [
            Group(title: "Anywhere on your Mac", note: "These work from any app.", items: [
                Item(name: "Ask \(Crew.shared.chief.name)", keys: "⌥Space or ⌃⌥Space"),
                Item(name: "Talk", keys: "hold Right ⌥"),
                Item(name: "Live mode — always listening, acts as you talk", keys: "⌃⌥L"),
                Item(name: "Stop everything (agents and Live mode)", keys: "Esc Esc"),
                Item(name: "Open the \(Brand.appName) window", keys: "⌃⌥F"),
                Item(name: "Watch and learn / done watching", keys: "⌃⌥W"),
                Item(name: "Undo the last agent action", keys: "⌃⌥Z"),
                Item(name: "Tasks", keys: "⌃⌥T"),
                Item(name: "Show or hide the rail on the desktop", keys: "⌃⌥D"),
                Item(name: "Hide from screen sharing", keys: "⌃⌥H"),
                Item(name: "Background Mode (no pop-ups)", keys: "⌃⌥B"),
            ]),
            Group(title: "While agents work", note: "Active only while an agent is waiting or running.", items: [
                Item(name: "Approve the staged action", keys: "⌥↩"),
                Item(name: "Deny, or stop the run", keys: "⌥Esc"),
            ]),
            Group(title: "In the \(Brand.appName) window", note: nil, items: [
                Item(name: "Board", keys: "⌘0"),
                Item(name: "Chat", keys: "⌘1"),
                Item(name: "In the background", keys: "⌘2"),
                Item(name: "Connectors", keys: "⌘3"),
                Item(name: "Tasks", keys: "⌘4"),
                Item(name: "Memory", keys: "⌘5"),
                Item(name: "Activity", keys: "⌘6"),
                Item(name: "About this agent", keys: "⌘I"),
                Item(name: "Settings", keys: "⌘,"),
                Item(name: "New agent", keys: "⌘N"),
                Item(name: "Start fresh", keys: "⌥⌘N"),
                Item(name: "New task", keys: "⇧⌘N"),
                Item(name: "Send a message", keys: "↩"),
                Item(name: "Steer a running task", keys: "⌘↩"),
                Item(name: "Toggle the canvas", keys: "⌥⌘C"),
            ]),
            Group(title: "Commands", note: "Type them in the command bar or a chat. Type / to see them all.", items: [
                Item(name: "Work until it's verifiably done", keys: "/goal <objective>", kind: .command),
                Item(name: "Add a task", keys: "/task <title>", kind: .command),
                Item(name: "Open Tasks", keys: "/tasks", kind: .command),
                Item(name: "Repeat on an interval", keys: "/every 30m <task>", kind: .command),
                Item(name: "Repeat every day", keys: "/daily 09:00 <task>", kind: .command),
                Item(name: "Undo the last agent action", keys: "/undo", kind: .command),
                Item(name: "Consolidate memory now", keys: "/dream", kind: .command),
                Item(name: "Start a fresh conversation", keys: "/new", kind: .command),
                Item(name: "Run a saved skill", keys: "/<skill name>", kind: .command),
            ]),
            Group(title: "Say it", note: "Hold Right ⌥, or turn on the wake word in Settings › Voices.", items: [
                Item(name: "Wake word", keys: "“Hey \(Crew.shared.chief.name), …”", kind: .phrase),
                Item(name: "Do one thing now, with no model", keys: "“Scroll down” · “Open Safari”", kind: .phrase),
                Item(name: "Talk to one agent", keys: "“\(Crew.shared.exampleName ?? "Name"), …”", kind: .phrase),
                Item(name: "Gather a group", keys: "“Put \(Crew.shared.exampleName ?? "Name") and … in the basket”", kind: .phrase),
                Item(name: "Send them to what you point at", keys: "“Drop them on this and …”", kind: .phrase),
                Item(name: "Give each their own part", keys: "“\(Crew.shared.exampleName ?? "Name"), … . \(Crew.shared.chief.name), …”", kind: .phrase),
                Item(name: "Start teaching", keys: "“Watch this and learn”", kind: .phrase),
                Item(name: "Finish and name it", keys: "“Done, call it Weekly report”", kind: .phrase),
                Item(name: "Stop talking / stop the task", keys: "“Stop” · “Cancel”", kind: .phrase),
            ]),
        ]
    }
}

/// A grouped list in the System Settings style: caption above, rows on one card, hairlines between.
struct ShortcutGroupView: View {
    let group: ShortcutCatalog.Group
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink2)
                if let n = group.note, !compact { Text(n).font(.system(size: 12)).foregroundStyle(DS.ink3) }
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
                        case .phrase: Text(item.keys).font(.system(size: 13)).foregroundStyle(DS.ink2).lineLimit(1)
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
