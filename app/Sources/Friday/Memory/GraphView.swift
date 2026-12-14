import SwiftUI
import WebKit

/// The knowledge graph as an interactive map. Rendering is sigma.js on the GPU (WebGL) with a ForceAtlas2 layout in a
/// Web Worker, so it stays smooth with tens of thousands of nodes; it's bundled in Resources/MemoryGraph (source in
/// app/Web/memory-graph). Hover shows a node's neighbourhood, click opens what's known now and what used to be true,
/// drag pins a node, the legend hides types.
struct KnowledgeGraphView: View {
    @ObservedObject var memory = MemoryStore.shared
    var filter: String = ""
    @State private var selected: String?

    static func color(_ type: String) -> Color {
        switch type.lowercased() {
        case "person", "people": return Color(nsColor: .systemBlue)
        case "place", "city", "location": return Color(nsColor: .systemGreen)
        case "org", "organisation", "organization", "company": return Color(nsColor: .systemOrange)
        case "project", "task", "goal": return Color(nsColor: .systemPurple)
        case "preference", "taste", "routine", "habit": return Color(nsColor: .systemPink)
        case "event", "trip", "meeting", "flight": return Color(nsColor: .systemYellow)
        default: return Color(nsColor: .systemTeal)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MemoryGraphWeb(payload: payload, filter: filter, selected: $selected)
                .frame(minHeight: 380)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.22)))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            if let s = selected, let n = memory.nodes.first(where: { $0.key == s }) {
                NodeDetail(node: n) { k in selected = k; MemoryGraphWeb.focus(k) }
                    .frame(width: 260)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: selected)
    }

    /// Every live node and every edge (past ones flagged), as the JSON the page expects.
    private var payload: MemoryGraphWeb.Payload {
        let nodes = memory.nodes.filter { $0.archived != true }
        let keys = Set(nodes.map(\.key))
        let edges = memory.edges.filter { keys.contains($0.from) && keys.contains($0.to) }
        let sig = "\(nodes.count)|\(edges.count)|\(nodes.map(\.updated).max()?.timeIntervalSince1970 ?? 0)|\(edges.filter { !$0.isCurrent }.count)"
        return .init(signature: sig, build: {
            let n = nodes.map { n -> [String: Any] in
                ["key": n.key, "name": n.name, "type": n.type, "summary": String(n.summary.prefix(300)), "weight": min(3, n.weight),
                 "confidence": n.confidence ?? 0.8]
            }
            let e = edges.map { ["from": $0.from, "to": $0.to, "relation": $0.relation, "past": !$0.isCurrent] as [String: Any] }
            return ["nodes": n, "edges": e, "emptyText": "The graph grows as you talk to your agents."]
        })
    }
}

/// WKWebView host for the bundled graph page.
struct MemoryGraphWeb: NSViewRepresentable {
    struct Payload { var signature: String; var build: () -> [String: Any] }
    var payload: Payload
    var filter: String
    @Binding var selected: String?

    /// The live page, so the detail panel can fly the camera to a node.
    @MainActor private static weak var current: WKWebView?
    @MainActor static func focus(_ key: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: [key], options: .fragmentsAllowed), let arr = String(data: data, encoding: .utf8) else { return }
        current?.evaluateJavaScript("window.FridayGraph && FridayGraph.focus(\(arr)[0])")
    }

    /// Bundled copy first; the source tree's copy when running a dev build that hasn't packaged resources.
    static var pageURL: URL? {
        let fm = FileManager.default
        if let r = Bundle.main.resourceURL?.appendingPathComponent("MemoryGraph/index.html"), fm.fileExists(atPath: r.path) { return r }
        if let project = Bundle.main.object(forInfoDictionaryKey: "FridayProjectDir") as? String {
            let u = URL(fileURLWithPath: project).appendingPathComponent("app/Resources/MemoryGraph/index.html")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "friday")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        context.coordinator.web = web
        Self.current = web
        if let url = Self.pageURL { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { web.loadHTMLString("<body style='color:#aaa;font:13px -apple-system;display:grid;place-items:center;height:90vh;background:transparent'>Memory graph files are missing from this build.</body>", baseURL: nil) }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        Self.current = web
        c.push()
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "friday")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: MemoryGraphWeb
        weak var web: WKWebView?
        private var ready = false
        private var sentSignature = ""
        private var sentFilter = ""
        init(_ p: MemoryGraphWeb) { parent = p }

        func push() {
            guard ready, let web else { return }
            if parent.payload.signature != sentSignature {
                sentSignature = parent.payload.signature
                if let data = try? JSONSerialization.data(withJSONObject: parent.payload.build()), let json = String(data: data, encoding: .utf8) {
                    web.evaluateJavaScript("FridayGraph.setData(\(json))")
                }
            }
            if parent.filter != sentFilter {
                sentFilter = parent.filter
                let q = (try? JSONSerialization.data(withJSONObject: [parent.filter])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
                web.evaluateJavaScript("FridayGraph.search(\(q)[0])")
            }
        }

        nonisolated func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            let key = body["key"] as? String
            MainActor.assumeIsolated {
                switch type {
                case "ready": ready = true; sentSignature = ""; sentFilter = ""; push()
                case "select": parent.selected = key
                default: break
                }
            }
        }
    }
}

private struct NodeDetail: View {
    let node: KGNode
    let select: (String) -> Void
    @ObservedObject var memory = MemoryStore.shared

    var body: some View {
        let (cur, past) = memory.relations(of: node.key, viewer: nil)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(KnowledgeGraphView.color(node.type)).frame(width: 8, height: 8)
                    Text(node.name).font(.system(size: 13.5, weight: .semibold))
                }
                Text([node.type, node.confidence.map { "confidence \(Int($0 * 100))%" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                if !node.summary.isEmpty { Text(node.summary).font(.system(size: 12)).textSelection(.enabled) }
                if let a = node.aliases, !a.isEmpty { Text("aka " + a.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary) }
                ForEach(node.attrs.sorted { $0.key < $1.key }, id: \.key) { k, v in
                    HStack(alignment: .top) { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing) }.font(.system(size: 11))
                }
                if !cur.isEmpty {
                    Text("Now").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(cur.indices, id: \.self) { i in relationRow(cur[i], past: false) }
                }
                if !past.isEmpty {
                    Text("Used to be").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(past.indices, id: \.self) { i in relationRow(past[i], past: true) }
                }
                Text("Learned from \(node.sources.joined(separator: ", ")) · updated \(node.updated.formatted(.relative(presentation: .named)))")
                    .font(.system(size: 10)).foregroundStyle(.tertiary).padding(.top, 4)
            }
            .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }

    private func relationRow(_ e: KGEdge, past: Bool) -> some View {
        let other = e.from == node.key ? e.to : e.from
        let text = e.from == node.key ? "\(e.relation) → \(memory.name(of: e.to))" : "\(memory.name(of: e.from)) \(e.relation) →"
        return Button { select(other) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(.system(size: 11.5)).strikethrough(past).foregroundStyle(past ? .secondary : .primary)
                if past, let u = e.until { Text("until \(u.formatted(date: .abbreviated, time: .omitted))").font(.system(size: 9.5)).foregroundStyle(.tertiary) }
                else if let s = e.since { Text("since \(s.formatted(date: .abbreviated, time: .omitted))").font(.system(size: 9.5)).foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

/// The graph's change log: what was learned, updated, superseded or faded, and by whom.
struct GraphHistoryView: View {
    @ObservedObject var memory = MemoryStore.shared
    var body: some View {
        let items = Array(memory.history.suffix(60).reversed())
        if items.isEmpty {
            Text("No changes yet.").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(c.op).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(c.op == "superseded" || c.op == "ended" ? Palette.amber : c.op == "faded" || c.op == "removed" ? Color.secondary : Palette.accent)
                            .frame(width: 70, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.subject).font(.system(size: 12))
                            if !c.detail.isEmpty { Text(c.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        Text("\(c.by) · \(c.date.formatted(.relative(presentation: .named)))").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}
