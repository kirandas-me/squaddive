import AppKit
import AVKit
import PDFKit
import QuickLookUI
import SwiftUI
import WebKit

/// Something open in the canvas: a file, a web page, or an artifact an agent made.
struct CanvasItem: Identifiable, Equatable {
    enum Kind: String { case pdf, image, video, audio, web, markdown, text, code, table, doc, document }
    let id = UUID()
    var title: String
    var url: URL
    var kind: Kind
    /// What was there when it was last opened. Opened again after a change, it is read again.
    var version = ""

    /// A file by when and how big it was saved, so it stays where the reader was while it is the same; a page always anew.
    static func version(of url: URL) -> String {
        guard url.isFileURL else { return UUID().uuidString }
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a?[.size] as? Int ?? 0)"
    }

    static func kind(for url: URL) -> Kind {
        if !url.isFileURL { return .web }
        switch url.pathExtension.lowercased() {
        case "pdf": return .pdf
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp", "svg", "ico": return url.pathExtension.lowercased() == "svg" ? .web : .image
        case "mp4", "mov", "m4v", "avi", "mkv", "webm": return .video
        case "mp3", "wav", "m4a", "aac", "aiff", "aif", "flac": return .audio
        case "html", "htm": return .web
        case "md", "markdown": return .markdown
        case "csv", "tsv", "xlsx", "xlsm": return .table
        case "docx", "doc", "rtf", "rtfd", "odt": return .doc
        case "json", "yaml", "yml", "xml", "swift", "py", "js", "ts", "tsx", "jsx", "sh", "zsh", "rb", "go",
             "rs", "c", "h", "cpp", "m", "java", "kt", "css", "scss", "sql", "toml", "ini", "plist": return .code
        case "txt", "log", "env", "gitignore", "text": return .text
        default: return .document
        }
    }
}

@MainActor
final class CanvasModel: ObservableObject {
    static let shared = CanvasModel()
    @Published var items: [CanvasItem] = []
    @Published var selected: UUID?
    /// Counts up each time something is opened, so the canvas turns to it even when it was open already.
    @Published private(set) var opened = 0
    /// Called when something is shown; `reveal` = bring the window forward (false in background mode).
    var onShow: ((Bool) -> Void)?

    var current: CanvasItem? { items.first { $0.id == selected } ?? items.last }

    /// Opens a path or URL; re-selects it if already open.
    @discardableResult
    func open(_ raw: String, title: String? = nil, reveal: Bool = true) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if s.hasPrefix("http://") || s.hasPrefix("https://") || s.hasPrefix("file://") {
            guard let u = URL(string: s) else { return "Error: bad URL" }
            url = u
        } else {
            let path = (s as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return "Error: \(path) doesn't exist" }
            url = URL(fileURLWithPath: path)
        }
        let version = CanvasItem.version(of: url)
        if let i = items.firstIndex(where: { $0.url == url }) { items[i].version = version; selected = items[i].id }
        else {
            let item = CanvasItem(title: title ?? (url.isFileURL ? url.lastPathComponent : (url.host ?? s)), url: url, kind: CanvasItem.kind(for: url), version: version)
            items.append(item); selected = item.id
        }
        opened += 1
        onShow?(reveal && !BackgroundMode.shared.isOn)
        return "Showing \(url.isFileURL ? url.lastPathComponent : s) in the canvas."
    }

    func close(_ id: UUID) {
        items.removeAll { $0.id == id }
        if selected == id { selected = items.last?.id }
    }

    /// Writes an artifact (HTML, Markdown or SVG) under ~/.squaddive/artifacts and opens it.
    func createArtifact(title: String, kind: String, content: String, reveal: Bool = true) -> String {
        let dir = Brand.dataDir.appendingPathComponent("artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce("") { $0 + String($1) }
            .split(separator: "-").prefix(6).joined(separator: "-")
        let ext = ["markdown": "md", "md": "md", "svg": "svg"][kind.lowercased()] ?? "html"
        let url = dir.appendingPathComponent("\(slug.isEmpty ? "artifact" : slug)-\(UUID().uuidString.prefix(4).lowercased()).\(ext)")
        do { try content.write(to: url, atomically: true, encoding: .utf8) } catch { return "Error: \(error.localizedDescription)" }
        open(url.path, title: title, reveal: reveal)
        return "Created artifact at \(url.path) and opened it in the canvas."
    }
}

// MARK: Canvas view

struct CanvasView: View {
    @ObservedObject var model = CanvasModel.shared
    @ObservedObject var history = FileHistory.shared
    /// The chat beside the canvas (one, or each member's in a group): its files are a click away here.
    var conversationIDs: [String] = []
    var controller: ChatWindowController? = nil
    var onClose: () -> Void
    @State private var filesOpen = false

    var body: some View {
        let files = conversationIDs.isEmpty ? [] : history.records(conversations: conversationIDs)
        // The chat's files show when asked for, and in place of an empty canvas.
        let showFiles = !conversationIDs.isEmpty && (filesOpen || (model.current == nil && !files.isEmpty))
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if !conversationIDs.isEmpty {
                    Button { filesOpen = !showFiles } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc").font(.system(size: 10.5, weight: .medium))
                            Text("Files").font(.system(size: 11.5, weight: .medium))
                            if !files.isEmpty { Text("\(files.count)").font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3) }
                        }
                        .foregroundStyle(showFiles ? DS.ink : DS.ink2)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule(style: .continuous).fill(showFiles ? DS.board : .clear))
                        .overlay(Capsule(style: .continuous).strokeBorder(showFiles ? .clear : DS.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain).hint(showFiles ? "Back to what's open" : "Files from this chat", edge: .trailing)
                    .zIndex(1)
                    if !model.items.isEmpty { Hairline(vertical: true).frame(height: 14) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(model.items) { item in
                            let on = item.id == model.current?.id && !showFiles
                            HStack(spacing: 6) {
                                Image(systemName: symbol(item.kind)).font(.system(size: 10, weight: .medium)).foregroundStyle(DS.ink3)
                                Text(item.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(on ? DS.ink : DS.ink2).lineLimit(1)
                                Button { model.close(item.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)).frame(width: 14, height: 14).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).foregroundStyle(DS.ink3).help("Close \(item.title)")
                            }
                            .padding(.leading, 10).padding(.trailing, 6).frame(height: 26)
                            .background(Capsule(style: .continuous).fill(on ? DS.board : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { model.selected = item.id; filesOpen = false }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Kept out of the tabs' scroll row and at a fixed size, so their hover hints land on them.
                HStack(spacing: 2) {
                    if let c = model.current, !showFiles {
                        Button { if c.url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([c.url]) } else { NSWorkspace.shared.open(c.url) } } label: {
                            Image(systemName: c.url.isFileURL ? "folder" : "safari")
                        }.buttonStyle(.icon(26)).hint(c.url.isFileURL ? "Show in Finder" : "Open in browser", edge: .leading).accessibilityLabel(c.url.isFileURL ? "Show in Finder" : "Open in browser")
                        Button { NSWorkspace.shared.open(c.url) } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(.icon(26)).hint("Open in default app", edge: .leading).accessibilityLabel("Open in default app")
                    }
                    Button(action: onClose) { Image(systemName: "xmark") }.buttonStyle(.icon(26)).hint("Hide canvas", edge: .leading).accessibilityLabel("Hide canvas")
                }
                .fixedSize()
            }
            .padding(.horizontal, 10).frame(height: 44)
            Hairline()
            Group {
                if showFiles, let controller {
                    ChatFilesList(controller: controller, conversationIDs: conversationIDs, embedded: true) { filesOpen = false }
                } else if let item = model.current { CanvasContent(item: item).id("\(item.id) \(item.version)") }
                else {
                    VStack(spacing: 10) {
                        IconTile(symbol: "rectangle.on.rectangle", size: 40)
                        Text("Canvas").text(.headline)
                        Text("Files, pages and artifacts agents open or create show up here.\nDrop a file here to view it.\(conversationIDs.isEmpty ? "" : "\nFiles this chat makes are listed under Files.")")
                            .font(.system(size: 11.5)).foregroundStyle(DS.ink2).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: model.opened) { _, _ in filesOpen = false }
        .dropDestination(for: URL.self) { urls, _ in urls.forEach { model.open($0.isFileURL ? $0.path : $0.absoluteString) }; return !urls.isEmpty }
    }

    private func symbol(_ k: CanvasItem.Kind) -> String {
        switch k {
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .video: return "play.rectangle"
        case .audio: return "waveform"
        case .web: return "globe"
        case .markdown: return "doc.text"
        case .text: return "text.alignleft"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .table: return "tablecells"
        case .doc: return "doc.text"
        case .document: return "doc"
        }
    }
}

struct CanvasContent: View {
    let item: CanvasItem
    var body: some View {
        switch item.kind {
        case .pdf: PDFFileViewer(url: item.url)
        case .image: ImageFileViewer(url: item.url)
        case .video: MediaFileViewer(url: item.url, audio: false)
        case .audio: MediaFileViewer(url: item.url, audio: true)
        case .table: TableFileViewer(url: item.url)
        case .doc: DocumentViewer(url: item.url)
        case .code: CodeFileViewer(url: item.url)
        case .web: WebViewer(url: item.url)
        case .markdown: MarkdownDocView(url: item.url)
        case .text: TextViewer(url: item.url)
        case .document: QuickLookViewer(url: item.url)
        }
    }
}

// MARK: Viewers

struct MediaViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = AVPlayer(url: url)
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause() }
}

struct TextViewer: View {
    let url: URL
    @State private var text: String?
    var body: some View {
        Group {
            if let text { PlainText(text: text) } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: url) {
            let u = url
            text = await Task.detached { TextFile.read(u)?.shown ?? "(not a text file)" }.value
        }
    }
}

private struct PlainText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = .labelColor
        tv.textContainerInset = NSSize(width: 12, height: 12)
        tv.string = text
        scroll.drawsBackground = false
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

struct QuickLookViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = true
        v.previewItem = url as NSURL
        return v
    }
    func updateNSView(_ v: QLPreviewView, context: Context) {}
}
