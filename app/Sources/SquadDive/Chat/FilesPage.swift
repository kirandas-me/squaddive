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

    private func days(_ records: [FileRecord]) -> [(day: Date, records: [FileRecord])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: records) { cal.startOfDay(for: $0.lastAt) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.lastAt > $1.lastAt }) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                let records = filtered   // filter once per redraw, not once per use
                header(count: records.count)
                if records.isEmpty { empty } else { list(records) }
            }
            .frame(minWidth: 440, maxWidth: .infinity)
            if controller.canvasVisible {
                CanvasView { withAnimation(Motion.soft) { controller.canvasVisible = false } }
                    .background(DS.tile)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.07), radius: 24, x: -4, y: 8)
                    .padding(.vertical, 10).padding(.trailing, 10)
                    .frame(minWidth: 380, idealWidth: 560, maxWidth: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Activity").text(.title)
                    Text(history.backfilling ? "Finding files from earlier chats…" : "Everything your agents created or changed, with the chat it came from")
                        .text(.body, DS.ink2)
                }
                Spacer()
                if !controller.canvasVisible {
                    Button { withAnimation(Motion.soft) { controller.canvasVisible = true } } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .buttonStyle(.icon(28)).help("Show canvas")
                }
                ActivityTabs(controller: controller)
            }
            HStack(spacing: 8) {
                SearchField(prompt: "Search names, folders, chats", text: $query).frame(maxWidth: 320)
                Menu {
                    Button("All agents") { agentFilter = nil }
                    Divider()
                    ForEach(crew.agents.filter { a in history.records.contains { $0.agentID == a.id } }) { a in
                        Button(a.name) { agentFilter = a.id }
                    }
                } label: {
                    Text(agentFilter.flatMap { id in crew.agents.first { $0.id == id }?.name } ?? "All agents").font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton).fixedSize()
                PillTabs(selection: $newOnly, options: [(false, "All"), (true, "New only")], small: true)
                Spacer()
                Text("\(count) file\(count == 1 ? "" : "s")").font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3)
            }
        }
        .padding(.horizontal, 32).padding(.top, 44).padding(.bottom, 10)
        .frame(maxWidth: DS.column + 64).frame(maxWidth: .infinity)
    }

    private func list(_ records: [FileRecord]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(days(records), id: \.day) { group in
                    Section {
                        ForEach(group.records) { r in
                            FileRowView(record: r, controller: controller, selected: CanvasModel.shared.current?.url.path == r.path && controller.canvasVisible)
                        }
                    } header: {
                        Text(Self.dayLabel(group.day)).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 6)
                            .background(DS.page)
                    }
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 20)
            .frame(maxWidth: DS.column + 64).frame(maxWidth: .infinity)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            IconTile(symbol: "folder", size: 40)
            Text(history.records.isEmpty ? "No files yet" : "Nothing matches").text(.headline)
            Text(history.records.isEmpty ? "Reports, documents, images, code — anything an agent writes shows up here." : "Try a different search or filter.")
                .font(.system(size: 12)).foregroundStyle(DS.ink2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static let thisYear: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEEMMMd"); return f }()
    private static let otherYear: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMdyyyy"); return f }()

    static func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return (cal.isDate(d, equalTo: Date(), toGranularity: .year) ? thisYear : otherYear).string(from: d)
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
                    if !exists { tag("Moved or deleted", DS.amber) }
                    else if record.created { tag("New", DS.green) } else { tag("Edited", DS.ink2) }
                }
                Text((showAgent ? "\(record.agentName) · " : "") + record.folder).font(.system(size: 11)).foregroundStyle(DS.ink2).lineLimit(1).truncationMode(.middle)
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
                                AgentAvatar(agent: a, size: 14)
                                Text(Self.chatTitle(record).isEmpty ? record.agentName : Self.chatTitle(record))
                                    .font(.system(size: 11.5)).lineLimit(1).frame(maxWidth: 220, alignment: .trailing)
                            }
                        }
                        .buttonStyle(.plain).foregroundStyle(DS.ink2)
                        .help("Open the chat with \(record.agentName) that made this")
                    }
                    Text(record.lastAt, format: .dateTime.hour().minute()).font(.system(size: 10.5)).foregroundStyle(DS.ink3)
                }
            } else {
                Text(record.lastAt, style: .relative).font(.system(size: 10.5)).foregroundStyle(DS.ink3).lineLimit(1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, compact ? 5 : 7)
        .background {
            if selected { RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).fill(DS.tile).overlay(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).strokeBorder(DS.line)) }
            else if hovering { RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).fill(DS.board) }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
        .onTapGesture(count: 2) { if exists { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)); onOpen?() } }
        .onTapGesture { if exists { CanvasModel.shared.open(record.path); onOpen?() } }
        .contextMenu {
            Button("Open in Canvas") { CanvasModel.shared.open(record.path) }.disabled(!exists)
            Button("Open in Its App") { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }.disabled(!exists)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }.disabled(!exists)
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(record.path, forType: .string) }
            if showChat, Crew.shared.agents.contains(where: { $0.id == record.agentID }) {
                Button("Open Chat") { controller.openChat(agentID: record.agentID, conversation: record.conversationID) }
            }
            Divider()
            Button("Remove from List") { FileHistory.shared.remove(record.path) }
        }
        .help(record.path)
    }

    private func tag(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 10, weight: .medium)).foregroundStyle(c)
            .padding(.horizontal, 6).frame(height: 17)
            .background(Capsule(style: .continuous).fill(c.opacity(0.11)))
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.icon(26)).help(help)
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

/// A chat's files, in the canvas beside it. Click a file to view it; hover for Finder and its app.
struct ChatFilesList: View {
    @ObservedObject var controller: ChatWindowController
    let conversationIDs: [String]
    var embedded = false                 // filling the canvas rather than a popover
    var close: () -> Void = {}
    @ObservedObject var history = FileHistory.shared

    var body: some View {
        let files = history.records(conversations: conversationIDs)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Files from this chat").font(.system(size: 12.5, weight: .medium))
                if !files.isEmpty { Text("\(files.count)").font(.system(size: 11.5)).foregroundStyle(DS.ink2) }
                Spacer()
                Button("All files") { close(); controller.goFiles() }.buttonStyle(.borderless).font(.system(size: 11.5))
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            if files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.doc").font(.system(size: 20)).foregroundStyle(DS.ink3)
                    Text("No files yet").font(.system(size: 12.5, weight: .medium))
                    Text("Anything this chat creates or changes shows up here.")
                        .font(.system(size: 11.5)).foregroundStyle(DS.ink2).multilineTextAlignment(.center)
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
                .frame(maxHeight: embedded ? .infinity : 380)
                Text("Click to view · double-click to open in its app · right-click for more")
                    .font(.system(size: 10.5)).foregroundStyle(DS.ink3)
                    .padding(.horizontal, 12).padding(.bottom, 9)
            }
        }
        .frame(width: embedded ? nil : 400)
        .frame(maxWidth: .infinity, maxHeight: embedded ? .infinity : nil, alignment: .top)
    }
}
