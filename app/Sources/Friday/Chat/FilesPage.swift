import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Every file agents created or changed, newest first, grouped by day. Click one to see it in the canvas
/// beside the list; reveal it in Finder, open it in its own app, or jump to the chat that made it.
struct FilesPage: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var history = FileHistory.shared
    @ObservedObject var crew = Crew.shared
    @State private var query = ""
    @State private var agentFilter: String?
    @State private var newOnly = false

    private var filtered: [FileRecord] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return history.records.filter { r in
            (agentFilter == nil || r.agentID == agentFilter)
                && (!newOnly || r.created)
                && (q.isEmpty || r.path.lowercased().contains(q) || r.agentName.lowercased().contains(q)
                    || FileRowView.chatTitle(r).lowercased().contains(q))
        }
    }

    private var days: [(day: Date, records: [FileRecord])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: filtered) { cal.startOfDay(for: $0.lastAt) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.lastAt > $1.lastAt }) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.5)
                if filtered.isEmpty { empty } else { list }
            }
            .frame(minWidth: 440, maxWidth: .infinity)
            if controller.canvasVisible {
                Divider()
                CanvasView { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.canvasVisible = false } }
                    .frame(minWidth: 360, idealWidth: 560, maxWidth: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Files").font(.system(size: 20, weight: .semibold))
                    Text(history.backfilling ? "Finding files from earlier chats…" : "Everything your agents created or changed, with the chat it came from")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { controller.canvasVisible.toggle() } } label: {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(.borderless).help("Canvas")
            }
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("Search names, folders, chats", text: $query).textFieldStyle(.plain).font(.system(size: 12.5))
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
                .frame(maxWidth: 320)
                Menu {
                    Button("All agents") { agentFilter = nil }
                    Divider()
                    ForEach(crew.agents.filter { a in history.records.contains { $0.agentID == a.id } }) { a in
                        Button(a.name) { agentFilter = a.id }
                    }
                } label: {
                    Text(agentFilter.flatMap { id in crew.agents.first { $0.id == id }?.name } ?? "All agents").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton).fixedSize()
                Toggle("New files only", isOn: $newOnly).toggleStyle(.checkbox).font(.system(size: 12))
                Spacer()
                Text("\(filtered.count) file\(filtered.count == 1 ? "" : "s")").font(.system(size: 11.5)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 24).padding(.top, 40).padding(.bottom, 12)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.records) { r in
                            FileRowView(record: r, controller: controller, selected: CanvasModel.shared.current?.url.path == r.path && controller.canvasVisible)
                        }
                    } header: {
                        Text(Self.dayLabel(group.day)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                            .background(Color(white: 0.11))
                    }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 20)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 28)).foregroundStyle(.tertiary)
            Text(history.records.isEmpty ? "No files yet" : "Nothing matches").font(.system(size: 14, weight: .semibold))
            Text(history.records.isEmpty ? "Reports, documents, images, code — anything an agent writes shows up here." : "Try a different search or filter.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter()
        f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "EEEE, MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }
}

/// One file: icon, name, folder, who made it and in which chat, when; click to view in the canvas.
struct FileRowView: View {
    let record: FileRecord
    @ObservedObject var controller: ChatWindowController
    var selected = false
    var showChat = true
    var compact = false
    var onOpen: (() -> Void)? = nil      // after a click opens the file (closes a popover)
    var showAgent = false                // who made it, when the list mixes several agents' chats
    @State private var hovering = false

    var body: some View {
        let exists = record.exists
        HStack(spacing: 10) {
            Image(nsImage: Self.icon(record, exists: exists)).resizable().frame(width: compact ? 22 : 28, height: compact ? 22 : 28)
                .opacity(exists ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(record.name).font(.system(size: compact ? 12.5 : 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(exists ? .primary : .secondary)
                    if !exists { tag("Moved or deleted", Palette.amber) }
                    else if record.created { tag("New", Palette.mint) } else { tag("Edited", .secondary) }
                }
                Text((showAgent ? "\(record.agentName) · " : "") + record.folder).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if hovering && exists {
                HStack(spacing: 2) {
                    iconButton("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }
                    iconButton("arrow.up.forward.app", "Open in its app") { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }
                }
            }
            if showChat && !compact {
                VStack(alignment: .trailing, spacing: 2) {
                    if let a = Crew.shared.agents.first(where: { $0.id == record.agentID }) {
                        Button { controller.openChat(agentID: a.id, conversation: record.conversationID) } label: {
                            HStack(spacing: 5) {
                                Circle().fill(a.tint).frame(width: 6, height: 6)
                                Text(Self.chatTitle(record).isEmpty ? record.agentName : Self.chatTitle(record))
                                    .font(.system(size: 11.5)).lineLimit(1).frame(maxWidth: 220, alignment: .trailing)
                            }
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Open the chat with \(record.agentName) that made this")
                    }
                    Text(record.lastAt, format: .dateTime.hour().minute()).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            } else {
                Text(record.lastAt, style: .relative).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, compact ? 5 : 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.white.opacity(0.1) : hovering ? Color.white.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
        .onTapGesture(count: 2) { if exists { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)); onOpen?() } }
        .onTapGesture { if exists { CanvasModel.shared.open(record.path); onOpen?() } }
        .contextMenu {
            Button("Open in Canvas") { CanvasModel.shared.open(record.path) }.disabled(!exists)
            Button("Open in Its App") { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }.disabled(!exists)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }.disabled(!exists)
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(record.path, forType: .string) }
            if showChat {
                Button("Open Chat") { controller.openChat(agentID: record.agentID, conversation: record.conversationID) }
            }
            Divider()
            Button("Remove from List") { FileHistory.shared.remove(record.path) }
        }
        .help(record.path)
    }

    private func tag(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(c)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(c.opacity(0.14)))
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11.5)).frame(width: 24, height: 22) }
            .buttonStyle(.borderless).help(help)
    }

    static func icon(_ r: FileRecord, exists: Bool) -> NSImage {
        if exists { return NSWorkspace.shared.icon(forFile: r.path) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: (r.path as NSString).pathExtension) ?? .data)
    }

    @MainActor static func chatTitle(_ r: FileRecord) -> String {
        if let cid = r.conversationID, let m = ConversationStore.shared.list(r.agentID).first(where: { $0.id == cid }), !m.title.isEmpty { return m.title }
        return r.chatTitle
    }
}

/// The files of the open chat, from its header: always there, so every chat has a way to its files.
struct ChatFilesButton: View {
    @ObservedObject var controller: ChatWindowController
    let conversationIDs: [String]          // one chat, or every member's chat in a group
    @ObservedObject var history = FileHistory.shared
    @State private var open = false

    var body: some View {
        let count = history.records(conversations: conversationIDs).count
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.on.doc").font(.system(size: 11.5))
                Text("Files").font(.system(size: 12, weight: .medium))
                if count > 0 {
                    Text("\(count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Palette.mint.opacity(0.2))).foregroundStyle(Palette.mint)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(open ? 0.12 : 0.06)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain).help("Files from this chat")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ChatFilesList(controller: controller, conversationIDs: conversationIDs) { open = false }
        }
    }
}

/// The list inside the chat's Files button. Click a file to view it in the canvas; hover for Finder and its app.
struct ChatFilesList: View {
    @ObservedObject var controller: ChatWindowController
    let conversationIDs: [String]
    var close: () -> Void = {}
    @ObservedObject var history = FileHistory.shared

    var body: some View {
        let files = history.records(conversations: conversationIDs)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Files from this chat").font(.system(size: 12.5, weight: .semibold))
                if !files.isEmpty { Text("\(files.count)").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                Spacer()
                Button("All files") { close(); controller.go(.files) }.buttonStyle(.borderless).font(.system(size: 11.5))
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            if files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.doc").font(.system(size: 20)).foregroundStyle(.tertiary)
                    Text("No files yet").font(.system(size: 12.5, weight: .medium))
                    Text("Anything this chat creates or changes shows up here.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 22).padding(.horizontal, 16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(files) { FileRowView(record: $0, controller: controller, showChat: false, compact: true, onOpen: close,
                                                     showAgent: Set(files.map(\.agentName)).count > 1) }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
                .frame(maxHeight: 380)
                Text("Click to view · double-click to open in its app · right-click for more")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 12).padding(.bottom, 9)
            }
        }
        .frame(width: 400)
    }
}
