import SwiftUI
import WebKit

/// A page an agent made, on a dashboard card. A snippet takes the card's own colours; a whole page is shown as one.
/// The page gets what its source fetched without being loaded again, and what the user does in it is kept.
struct HTMLWidget: NSViewRepresentable {
    let widget: DashWidget
    private var html: String { BoardData.text(widget.dataObject, "html") ?? "" }

    func makeNSView(context: Context) -> WebPage {
        let whole = html.lowercased().contains("<html")
        let v = WebPage(snippet: !whole, widget: true, store: .nonPersistent())
        context.coordinator.attach(v, widget.id)
        load(v, context.coordinator)
        return v
    }

    func updateNSView(_ v: WebPage, context: Context) {
        let c = context.coordinator
        if c.html != html { return load(v, c) }
        let data = Self.json(widget.dataObject["data"])
        guard c.data != data else { return }
        c.data = data
        v.evaluateJavaScript("window.squad && squad.__set(\(data))")
        c.fit()
    }

    static func dismantleNSView(_ v: WebPage, coordinator: Coord) { v.configuration.userContentController.removeScriptMessageHandler(forName: "squad") }

    func makeCoordinator() -> Coord { Coord() }

    private func load(_ v: WebPage, _ c: Coord) {
        c.html = html; c.data = Self.json(widget.dataObject["data"])
        let scripts = v.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: Self.bridge(data: c.data, state: Self.json(widget.dataObject["state"])), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        v.show(html: Self.page(html))
    }

    static func json(_ o: Any?) -> String {
        guard let o, let d = try? JSONSerialization.data(withJSONObject: o, options: [.fragmentsAllowed, .sortedKeys]) else { return "null" }
        // These two end a line in JavaScript, not in JSON.
        return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    static func page(_ html: String) -> String {
        html.lowercased().contains("<html") ? html : """
        <html><head><meta charset='utf-8'><style>:root{color-scheme:light dark;--ink:light-dark(#111113,#f4f4f2);--ink2:light-dark(#6b6b70,#a0a0a5);--line:light-dark(#0000001f,#ffffff24);--fill:light-dark(#0000000d,#ffffff14);--accent:light-dark(#1b6bf6,#3b8dff)}\
        *{box-sizing:border-box}body{margin:0;min-height:100vh;align-content:center;font:13px -apple-system;color:light-dark(#111113,#f4f4f2);background:transparent}\
        .big{font-size:29px;font-weight:500;letter-spacing:-1.1px;line-height:1.15;font-variant-numeric:tabular-nums}.big small{font-size:15px;letter-spacing:-.3px;color:var(--ink2)}\
        .note{font-size:12.5px;color:var(--ink2)}.rows{list-style:none;margin:0;padding:0}.rows>*{padding:8px 0;border-bottom:.5px solid var(--line)}.rows>:last-child{border:0}\
        button{font:500 12.5px -apple-system;color:var(--ink);background:var(--fill);border:0;border-radius:15px;height:30px;padding:0 15px}button.primary{background:var(--accent);color:#fff;font-weight:600}\
        svg text:not([fill]){fill:currentColor}</style></head><body>\(html)</body></html>
        """
    }

    /// `squad` in the page, and a localStorage that lasts (a page without an address has none of its own).
    static func bridge(data: String, state: String) -> String {
        """
        (() => {
          const kept = \(state) ?? {}, listeners = [];
          let timer = null, local = kept.local ?? {}, state = kept.page ?? null;
          const send = () => { timer = null; try { webkit.messageHandlers.squad.postMessage(JSON.stringify({ page: state, local })); } catch {} };
          const later = () => { timer ??= setTimeout(send, 120); };
          const call = (f, d) => { try { f(d); } catch (e) { console.error(e); } };
          window.squad = {
            data: \(data),
            get state() { return state; },
            save(s) { state = s; later(); },
            onData(f) { listeners.push(f); if (this.data !== null) queueMicrotask(() => call(f, this.data)); },
            __set(d) { this.data = d; for (const f of listeners) call(f, d); },
          };
          const store = new Proxy({
            getItem: k => Object.hasOwn(local, k) ? local[k] : null,
            setItem: (k, v) => { local[k] = String(v); later(); },
            removeItem: k => { delete local[k]; later(); },
            clear: () => { local = {}; later(); },
            key: i => Object.keys(local)[i] ?? null,
          }, {
            get: (t, k) => k === 'length' ? Object.keys(local).length : k in t ? t[k] : local[k],
            set: (t, k, v) => { t.setItem(k, v); return true; },
            deleteProperty: (t, k) => { t.removeItem(k); return true; },
          });
          try { Object.defineProperty(window, 'localStorage', { value: store, configurable: true }); } catch {}
          addEventListener('pagehide', () => { if (timer) send(); });
        })();
        """
    }

    /// The rows a card needs for a page this tall, three at most. A page may be shown a little smaller to do with one less.
    static func rows(for tall: Double) -> Int {
        let step = Double(BoardGrid.row + BoardGrid.gap), chrome = 58 + Double(BoardGrid.gap)
        return min(3, max(1, Int(((tall * 0.8 + chrome) / step).rounded(.up))))
    }

    /// How much smaller a page a little too tall for its card is shown, and whether it starts above the card's edge.
    static let measure = """
    (() => { let top = 0, end = 0; const e = document.querySelectorAll('body *'), h = innerHeight;
      for (let i = 0; i < e.length && i < 1500; i++) { const r = e[i].getBoundingClientRect(); if (!r.width || !r.height || getComputedStyle(e[i]).position === 'fixed') continue;
        top = Math.min(top, r.top + scrollY); end = Math.max(end, r.bottom + scrollY); }
      // What can be seen, without the boxes that only place it.
      let first = 1e9, last = 0;
      for (let i = 0; i < e.length && i < 1500; i++) { const n = e[i], pic = /^(svg|canvas|img|video)$/i.test(n.tagName);
        if (!pic && (n.closest('svg') || n.children.length && ![...n.childNodes].some(c => c.nodeType === 3 && c.textContent.trim()))) continue;
        const r = n.getBoundingClientRect(); if (r.width && r.height) { first = Math.min(first, r.top + scrollY); last = Math.max(last, r.bottom + scrollY); } }
      return [top, end, h, last > first ? last - first : 0]; })()
    """

    @MainActor final class Coord: NSObject, WKScriptMessageHandler {
        var html = "", data = "null"
        private var id = ""
        private weak var page: WebPage?
        private var loading: NSKeyValueObservation?
        private var fitting: Task<Void, Never>?

        func attach(_ v: WebPage, _ id: String) {
            self.id = id; page = v
            v.configuration.userContentController.add(self, name: "squad")
            v.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: v)
            loading = v.observe(\.isLoading) { [weak self] v, _ in MainActor.assumeIsolated { if !v.isLoading { self?.fit() } } }
        }

        @objc private func resized() { fit() }

        /// A page a bit taller than its card is shown a little smaller, one much taller scrolls from its top.
        func fit() {
            fitting?.cancel()
            fitting = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let v = self?.page, !v.isLoading else { return }
                v.pageZoom = 1
                guard let m = try? await v.evaluateJavaScript(HTMLWidget.measure) as? [Double], m.count == 4, m[2] > 40 else { return }
                self?.takeRoom(m[3])
                let tall = m[1] - m[0]
                if tall > m[2] + 2, tall <= m[2] * 1.5 { v.pageZoom = max(0.66, m[2] / tall * 0.99) }
                else if m[0] < -2 { _ = try? await v.evaluateJavaScript("(() => { const s = document.createElement('style'); s.textContent = 'html,body{height:auto!important;min-height:100%!important;overflow:auto!important}'; document.head.append(s); })()") }
            }
        }

        /// The card is as tall as what is on it, until the user gives it a size.
        private func takeRoom(_ tall: Double) {
            guard tall > 0, let w = Dashboard.shared.widget(id), w.sized != true else { return }
            let rows = HTMLWidget.rows(for: tall)
            if rows != w.span.rows { withAnimation(Motion.slide) { Dashboard.shared.update(id) { $0.rows = rows } } }
        }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let text = m.body as? String, text.utf8.count < 200_000, let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            Dashboard.shared.patchData(id, ["state": o])
        }
    }
}
