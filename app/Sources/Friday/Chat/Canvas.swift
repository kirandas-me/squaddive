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
        if let existing = items.first(where: { $0.url == url }) { selected = existing.id }
        else {
            let item = CanvasItem(title: title ?? (url.isFileURL ? url.lastPathComponent : (url.host ?? s)), url: url, kind: CanvasItem.kind(for: url))
            items.append(item); selected = item.id
        }
        onShow?(reveal && !BackgroundMode.shared.isOn)
        return "Showing \(url.isFileURL ? url.lastPathComponent : s) in the canvas."
    }

    func close(_ id: UUID) {
        items.removeAll { $0.id == id }
        if selected == id { selected = items.last?.id }
    }

    /// Writes an artifact (HTML, Markdown or SVG) under ~/.friday/artifacts and opens it.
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
                            Image(systemName: "doc.on.doc").font(.system(size: 11))
                            Text("Files").font(.system(size: 11.5, weight: .medium))
                            if !files.isEmpty { Text("\(files.count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.mint) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(showFiles ? Color.primary.opacity(0.12) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(showFiles ? 0 : 0.1)))
                    }
                    .buttonStyle(.plain).hint(showFiles ? "Back to what's open" : "Files from this chat", edge: .trailing)
                    .zIndex(1)
                    if !model.items.isEmpty { Divider().frame(height: 16).opacity(0.5) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(model.items) { item in
                            let on = item.id == model.current?.id && !showFiles
                            HStack(spacing: 5) {
                                Image(systemName: symbol(item.kind)).font(.system(size: 10))
                                Text(item.title).font(.system(size: 11.5)).lineLimit(1)
                                Button { model.close(item.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Close \(item.title)")
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.primary.opacity(0.12) : .clear))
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
                            Image(systemName: c.url.isFileURL ? "folder" : "safari").iconHitArea()
                        }.buttonStyle(.borderless).hint(c.url.isFileURL ? "Show in Finder" : "Open in browser", edge: .leading)
                        Button { NSWorkspace.shared.open(c.url) } label: { Image(systemName: "arrow.up.forward.app").iconHitArea() }
                            .buttonStyle(.borderless).hint("Open in default app", edge: .leading)
                    }
                    Button(action: onClose) { Image(systemName: "sidebar.right").iconHitArea() }.buttonStyle(.borderless).hint("Hide canvas", edge: .leading)
                }
                .fixedSize()
            }
            .padding(.horizontal, 10).frame(height: 38)
            Divider().opacity(0.5)
            Group {
                if showFiles, let controller {
                    ChatFilesList(controller: controller, conversationIDs: conversationIDs, embedded: true) { filesOpen = false }
                } else if let item = model.current { CanvasContent(item: item).id(item.id) }
                else {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.on.rectangle").font(.system(size: 26)).foregroundStyle(.tertiary)
                        Text("Canvas").font(.system(size: 13, weight: .semibold))
                        Text("Files, pages and artifacts agents open or create show up here.\nDrop a file here to view it.\(conversationIDs.isEmpty ? "" : "\nFiles this chat makes are listed under Files.")")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        case .web: WebViewer(url: item.url, html: nil)
        case .markdown: MarkdownDocView(url: item.url)
        case .text: TextViewer(url: item.url)
        case .document: QuickLookViewer(url: item.url)
        }
    }
}

// MARK: Viewers

struct PDFViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {}
}

struct ImageViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.1
        scroll.maxMagnification = 8
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        let iv = NSImageView()
        iv.image = NSImage(contentsOf: url)
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.animates = true
        let size = iv.image?.size ?? NSSize(width: 400, height: 300)
        iv.frame = NSRect(origin: .zero, size: size)
        scroll.documentView = iv
        DispatchQueue.main.async {
            let fit = min(scroll.bounds.width / max(size.width, 1), scroll.bounds.height / max(size.height, 1), 1)
            scroll.magnification = max(fit, 0.1)
        }
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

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

struct WebViewer: NSViewRepresentable {
    let url: URL
    let html: String?
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.isElementFullscreenEnabled = true
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.setValue(false, forKey: "drawsBackground")
        if let html { v.loadHTMLString(html, baseURL: url.deletingLastPathComponent()) }
        else if url.isFileURL { v.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { v.load(URLRequest(url: url)) }
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

struct TextViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = .labelColor
        tv.textContainerInset = NSSize(width: 12, height: 12)
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? "(not a UTF-8 text file)"
        if text.count > 400_000 { text = String(text.prefix(400_000)) + "\n…(truncated)" }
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

// MARK: Markdown → HTML (enough for agent notes, reports and READMEs)

enum Markdown {
    static func html(_ md: String, title: String) -> String {
        var out: [String] = []
        var inCode = false, inList: String? = nil
        var tableRows: [[String]] = []
        func flushTable() {
            guard !tableRows.isEmpty else { return }
            var html = "<table>"
            for (i, row) in tableRows.enumerated() {
                let tag = i == 0 ? "th" : "td"
                html += "<tr>" + row.map { "<\(tag)>\(inline($0))</\(tag)>" }.joined() + "</tr>"
            }
            out.append(html + "</table>"); tableRows = []
        }
        func closeList() { flushTable(); if let l = inList { out.append("</\(l)>"); inList = nil } }
        for raw in md.components(separatedBy: "\n") {
            let line = raw
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                closeList()
                out.append(inCode ? "</code></pre>" : "<pre><code>"); inCode.toggle(); continue
            }
            if inCode { out.append(escape(line)); continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { closeList(); continue }
            if let m = t.range(of: #"^#{1,6} "#, options: .regularExpression) {
                closeList()
                let level = t[m].filter { $0 == "#" }.count
                out.append("<h\(level)>\(inline(String(t[m.upperBound...])))</h\(level)>"); continue
            }
            if t.hasPrefix("- ") || t.hasPrefix("* ") {
                if inList != "ul" { closeList(); out.append("<ul>"); inList = "ul" }
                out.append("<li>\(inline(String(t.dropFirst(2))))</li>"); continue
            }
            if let m = t.range(of: #"^\d+\. "#, options: .regularExpression) {
                if inList != "ol" { closeList(); out.append("<ol>"); inList = "ol" }
                out.append("<li>\(inline(String(t[m.upperBound...])))</li>"); continue
            }
            if t.hasPrefix(">") { closeList(); out.append("<blockquote>\(inline(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)))</blockquote>"); continue }
            if t.hasPrefix("|") && t.hasSuffix("|") {
                if let l = inList { out.append("</\(l)>"); inList = nil }
                if t.replacingOccurrences(of: "|", with: "").allSatisfy({ "-: ".contains($0) }) { continue }
                tableRows.append(t.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) })
                continue
            }
            flushTable()
            if t == "---" || t == "***" { closeList(); out.append("<hr>"); continue }
            closeList()
            out.append("<p>\(inline(t))</p>")
        }
        closeList()
        if inCode { out.append("</code></pre>") }
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(escape(title))</title><style>
        :root { color-scheme: light dark; }
        body { font: 14px/1.6 -apple-system, system-ui, sans-serif; max-width: 760px; margin: 28px auto; padding: 0 22px; color: #e8e8ea; background: transparent; }
        h1,h2,h3 { line-height: 1.25; margin: 1.4em 0 .5em; } h1 { font-size: 1.7em; } h2 { font-size: 1.3em; }
        code { font: 12.5px ui-monospace, SFMono-Regular, monospace; background: rgba(255,255,255,.08); padding: 1px 5px; border-radius: 4px; }
        pre { background: rgba(255,255,255,.06); padding: 12px 14px; border-radius: 8px; overflow: auto; } pre code { background: none; padding: 0; }
        a { color: #66c7fa; } blockquote { margin: 0; padding-left: 12px; border-left: 3px solid rgba(255,255,255,.2); color: #b9b9be; }
        table { border-collapse: collapse; margin: 1em 0; } td, th { border: 1px solid rgba(255,255,255,.15); padding: 5px 12px; text-align: left; } th { background: rgba(255,255,255,.06); font-weight: 600; } hr { border: 0; border-top: 1px solid rgba(255,255,255,.15); }
        </style></head><body>\(out.joined(separator: "\n"))</body></html>
        """
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inline(_ s: String) -> String {
        var t = escape(s)
        t = t.replacingOccurrences(of: #"`([^`]+)`"#, with: "<code>$1</code>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![*\w])\*([^*]+)\*(?!\w)"#, with: "<em>$1</em>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\(([^)]+)\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
        return t
    }
}
