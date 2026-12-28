import SwiftUI
import WebKit

/// A web view for pages agents make, shown the way a browser shows them. A page that only thought about light mode gets
/// the white paper it was written for, and one that can't be read in dark mode is shown in light.
final class WebPage: WKWebView, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    /// Hears where a file somebody downloaded has gone, or nil when that failed.
    var onDownload: ((URL?) -> Void)?
    private var goes: [ObjectIdentifier: URL] = [:]
    /// When the user last clicked or typed in it. A page asks and downloads only for them, never by itself.
    private var touched = Date.distantPast
    private var forUser: Bool { Date().timeIntervalSince(touched) < 10 }
    /// A bare snippet sits on the card around it, so it has no paper of its own while it can be read there.
    private let snippet: Bool
    /// Made by an agent for a card, not a page somebody is browsing.
    private let widget: Bool
    private var settled = false

    init(snippet: Bool = false, widget: Bool = false, store: WKWebsiteDataStore = .default()) {
        self.snippet = snippet; self.widget = widget
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.userContentController.addUserScript(WKUserScript(source: Self.watchCanvasText, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        super.init(frame: .zero, configuration: cfg)
        navigationDelegate = self; uiDelegate = self
        if snippet { setValue(false, forKey: "drawsBackground") }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(html: String, base: URL? = nil) {
        settled = false; appearance = nil
        if snippet { setValue(false, forKey: "drawsBackground") }
        loadHTMLString(html, baseURL: base)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The app switched between light and dark: what was decided for the other one no longer holds.
        guard settled, appearance == nil else { return }
        check(after: 0.3)
    }

    /// A link somebody clicks on a widget opens in their browser; the widget stays what it is.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return forUser ? .download : .cancel }
        guard let url = action.request.url, let out = Self.leaves(url, clicked: action.navigationType == .linkActivated, newWindow: action.targetFrame == nil, widget: widget) else { return .allow }
        NSWorkspace.shared.open(out)
        return .cancel
    }

    // MARK: What a page asks of its browser

    override func mouseDown(with event: NSEvent) { touched = Date(); super.mouseDown(with: event) }
    override func keyDown(with event: NSEvent) { touched = Date(); super.keyDown(with: event) }

    /// Something that can't be shown is a file to keep.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : forUser ? .download : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return nil }
        let to = Self.free(suggestedFilename, in: dir)
        goes[ObjectIdentifier(download)] = to
        return to
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard var to = goes.removeValue(forKey: ObjectIdentifier(download)) else { return }
        // Marked as from the web, as a browser does, so macOS looks at it before it is opened.
        var v = URLResourceValues(); v.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
        try? to.setResourceValues(v)
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: to.path)
        onDownload?(to)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        goes[ObjectIdentifier(download)] = nil
        onDownload?(nil)
    }

    /// A name nothing in the folder has yet: "report.pdf", then "report 2.pdf".
    static func free(_ name: String, in dir: URL) -> URL {
        var name = (name as NSString).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty || name == "/" { name = "Download" }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var to = dir.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: to.path) { to = dir.appendingPathComponent("\(base) \(n)\(ext.isEmpty ? "" : "." + ext)"); n += 1 }
        return to
    }

    private func ask(_ message: String, cancel: Bool, field: NSTextField? = nil) async -> Bool {
        guard forUser, let window else { return false }
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        if cancel { a.addButton(withTitle: "Cancel") }
        if let field { a.accessoryView = field; a.window.initialFirstResponder = field }
        let ok = await a.beginSheetModal(for: window) == .alertFirstButtonReturn
        touched = Date()
        return ok
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { _ = await ask(message, cancel: false) }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { await ask(message, cancel: true) }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = defaultText ?? ""
        return await ask(prompt, cancel: true, field: f) ? f.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard forUser, let window else { return nil }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories; p.canChooseFiles = true
        return await p.beginSheetModal(for: window) == .OK ? p.urls : nil
    }

    /// The address to open outside, or nil when the page itself should go there.
    static func leaves(_ url: URL, clicked: Bool, newWindow: Bool, widget: Bool) -> URL? {
        guard clicked, widget || newWindow, ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        settled = true
        guard appearance == nil else { return }
        check(after: 0.05)
        check(after: 0.9)   // charts often draw a moment later
    }

    private func check(after s: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self, self.appearance == nil else { return }
            let dark = self.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            guard dark || self.snippet else { return }
            let card = self.snippet ? (dark ? [27, 27, 28] : [243, 243, 241]) : nil
            self.evaluateJavaScript("(\(Self.unreadable))(\(card.map { "\($0)" } ?? "null"))") { r, _ in
                guard let share = r as? Double, share > 0.15, self.appearance == nil else { return }
                self.appearance = NSAppearance(named: .aqua)
                self.setValue(true, forKey: "drawsBackground")
                // Scripts that asked for the colour scheme while loading asked too early.
                if self.snippet { self.evaluateJavaScript("document.body.style.padding = '10px 12px'") } else { self.reload() }
            }
        }
    }

    /// Text drawn on a canvas leaves no trace in the page, so its colours are noted as it's drawn.
    private static let watchCanvasText = """
    (() => { const p = CanvasRenderingContext2D.prototype, draw = p.fillText;
      p.fillText = function(t) { const c = this.canvas; (c.__ink ??= []).push([this.fillStyle, String(t).trim().length]); if (c.__ink.length > 400) c.__ink.shift();
        return draw.apply(this, arguments); }; })()
    """

    /// The share of a page's visible text that is too close to what's behind it (contrast under 2.5).
    /// `card` is the colour behind a snippet; a page without one has the browser's own paper.
    private static let unreadable = """
    (card) => {
      const px = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
      const rgba = c => { px.clearRect(0, 0, 1, 1); px.fillStyle = '#000'; px.fillStyle = c; px.fillRect(0, 0, 1, 1); const d = px.getImageData(0, 0, 1, 1).data; return [d[0], d[1], d[2], d[3] / 255]; };
      const over = (a, b) => [0, 1, 2].map(i => a[i] * a[3] + b[i] * (1 - a[3]));
      const lum = c => { const f = c.map(v => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }); return 0.2126 * f[0] + 0.7152 * f[1] + 0.0722 * f[2]; };
      const contrast = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
      const scheme = getComputedStyle(document.documentElement).colorScheme;
      const paper = card ?? (/dark/.test(scheme) && (!/light/.test(scheme) || matchMedia('(prefers-color-scheme: dark)').matches) ? [30, 30, 30] : [255, 255, 255]);
      const behind = e => {
        const stack = [];
        for (let n = e; n && n.nodeType === 1; n = n.parentElement) {
          const s = getComputedStyle(n);
          if (s.backgroundImage !== 'none') return null;
          const b = rgba(s.backgroundColor);
          if (b[3] > 0) stack.push(b);
          if (b[3] === 1) break;
        }
        return stack.reverse().reduce((under, b) => over(b, under), paper);
      };
      let all = 0, bad = 0;
      // Text without a colour is hidden on purpose, like the mark in a box nobody ticked yet.
      const count = (ink, back, n) => { const c = rgba(ink); if (!back || !n || c[3] < 0.05) return; all += n; if (contrast(over(c, back), back) < 2.5) bad += n; };
      const walk = document.createTreeWalker(document.body ?? document.documentElement, NodeFilter.SHOW_TEXT);
      for (let i = 0; i < 4000 && walk.nextNode(); i++) {
        const n = walk.currentNode.textContent.trim().length, e = walk.currentNode.parentElement;
        if (!n || !e || /^(script|style|noscript|title|template)$/i.test(e.tagName)) continue;
        const r = e.getBoundingClientRect(), s = getComputedStyle(e);
        if (!r.width || !r.height || s.visibility === 'hidden' || +s.opacity === 0) continue;
        count(e instanceof SVGElement ? s.fill : s.color, behind(e), n);
      }
      for (const c of document.querySelectorAll('canvas')) { const back = behind(c); for (const [ink, n] of c.__ink ?? []) if (typeof ink === 'string') count(ink, back, n); }
      return all < 1 ? 0 : bad / all;
    }
    """
}

/// A file or address in the canvas.
struct WebViewer: View {
    let url: URL
    @State private var file: URL?
    @State private var failed = false
    var body: some View {
        WebFrame(url: url) { to in withAnimation(Motion.soft) { file = to; failed = to == nil } }
            .overlay(alignment: .bottom) {
                if file != nil || failed {
                    HStack(spacing: 10) {
                        Text(file.map { "\($0.lastPathComponent) is in Downloads" } ?? "The download failed").font(.system(size: 12)).foregroundStyle(DS.ink).lineLimit(1).truncationMode(.middle)
                        if let file { Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.buttonStyle(.pill(.secondary, small: true)) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(DS.tile).shadow(color: .black.opacity(0.12), radius: 6, y: 2).overlay(Capsule().strokeBorder(DS.line, lineWidth: 0.5)))
                    .padding(14).transition(.riseUp)
                    .task(id: file) { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { withAnimation(Motion.soft) { file = nil; failed = false } } }
                }
            }
    }
}

private struct WebFrame: NSViewRepresentable {
    let url: URL
    var onDownload: (URL?) -> Void
    func makeNSView(context: Context) -> WebPage {
        let v = WebPage()
        v.onDownload = onDownload
        if url.isFileURL { v.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { v.load(URLRequest(url: url)) }
        return v
    }
    func updateNSView(_ v: WebPage, context: Context) {}
}
