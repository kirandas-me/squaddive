import SwiftUI

/// A live map of the knowledge graph: force-directed layout, nodes sized by weight and coloured by type.
/// Click a node to see what's known now and what used to be true.
struct KnowledgeGraphView: View {
    @ObservedObject var memory = MemoryStore.shared
    var filter: String = ""
    @State private var positions: [String: CGPoint] = [:]
    @State private var selected: String?
    @State private var layoutKey = ""

    static func color(_ type: String) -> Color {
        switch type.lowercased() {
        case "person", "people": return Palette.accent
        case "place", "city", "location": return Palette.mint
        case "org", "organisation", "organization", "company": return Palette.amber
        case "project", "task", "goal": return Color(red: 0.72, green: 0.6, blue: 1)
        case "preference", "taste", "routine", "habit": return Color(red: 1, green: 0.55, blue: 0.75)
        case "event", "trip", "meeting", "flight": return Color(red: 0.98, green: 0.85, blue: 0.45)
        default: return Color.white.opacity(0.6)
        }
    }

    private var shown: [KGNode] {
        let all = memory.nodes.filter { $0.archived != true }
        let f = filter.lowercased()
        let base = f.isEmpty ? all : all.filter { $0.name.lowercased().contains(f) || $0.summary.lowercased().contains(f) || $0.type.lowercased().contains(f) }
        var keys = Set(base.sorted { $0.weight > $1.weight }.prefix(90).map(\.key))
        // Pull in direct neighbours of filtered nodes so the matches have context.
        if !f.isEmpty { for e in memory.edges where e.isCurrent && (keys.contains(e.from) || keys.contains(e.to)) { keys.insert(e.from); keys.insert(e.to) } }
        return all.filter { keys.contains($0.key) }.prefix(130).map { $0 }
    }

    var body: some View {
        let nodes = shown
        let keys = Set(nodes.map(\.key))
        let edges = memory.edges.filter { $0.isCurrent && keys.contains($0.from) && keys.contains($0.to) }
        let key = "\(nodes.map(\.key).joined(separator: ","))|\(edges.count)"
        HStack(alignment: .top, spacing: 12) {
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    Canvas { ctx, sz in
                        func pt(_ k: String) -> CGPoint? { positions[k].map { CGPoint(x: $0.x * sz.width, y: $0.y * sz.height) } }
                        for e in edges {
                            guard let a = pt(e.from), let b = pt(e.to) else { continue }
                            var path = Path(); path.move(to: a); path.addLine(to: b)
                            let hot = selected == e.from || selected == e.to
                            ctx.stroke(path, with: .color(hot ? Palette.accent.opacity(0.7) : Color.white.opacity(0.10)), lineWidth: hot ? 1.4 : 0.8)
                            if hot {
                                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                                ctx.draw(Text(e.relation).font(.system(size: 9)).foregroundColor(.white.opacity(0.75)), at: mid)
                            }
                        }
                        for n in nodes {
                            guard let p = pt(n.key) else { continue }
                            let r = 3.5 + min(9, n.weight * 4) + (n.type == "person" ? 2 : 0)
                            let c = Self.color(n.type)
                            let isSel = selected == n.key
                            if isSel { ctx.fill(Path(ellipseIn: CGRect(x: p.x - r - 6, y: p.y - r - 6, width: (r + 6) * 2, height: (r + 6) * 2)), with: .color(c.opacity(0.18))) }
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(c.opacity(isSel ? 1 : 0.85)))
                            if r > 6.5 || isSel || nodes.count < 30 || (selected.map { s in edges.contains { ($0.from == s && $0.to == n.key) || ($0.to == s && $0.from == n.key) } } ?? false) {
                                ctx.draw(Text(n.name).font(.system(size: 10, weight: isSel ? .semibold : .regular)).foregroundColor(.white.opacity(isSel ? 1 : 0.7)),
                                         at: CGPoint(x: p.x, y: p.y + r + 8))
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { v in
                        let hit = nodes.min { a, b in dist(a.key, v.location, size) < dist(b.key, v.location, size) }
                        if let h = hit, dist(h.key, v.location, size) < 22 { withAnimation(.easeOut(duration: 0.2)) { selected = h.key } } else { selected = nil }
                    })
                    if nodes.isEmpty {
                        Text(filter.isEmpty ? "The graph grows as you talk to your agents." : "No matches.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 380)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .task(id: key) { await relayout(nodes, edges) }

            if let s = selected, let n = memory.nodes.first(where: { $0.key == s }) {
                NodeDetail(node: n) { selected = $0 }
                    .frame(width: 250)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func dist(_ k: String, _ p: CGPoint, _ size: CGSize) -> CGFloat {
        guard let q = positions[k] else { return .infinity }
        return hypot(q.x * size.width - p.x, q.y * size.height - p.y)
    }

    /// Fruchterman–Reingold in a unit square, seeded from previous positions so the map doesn't jump around.
    private func relayout(_ nodes: [KGNode], _ edges: [KGEdge]) async {
        let keys = nodes.map(\.key)
        let prev = positions
        let links = edges.map { ($0.from, $0.to) }
        let result: [String: CGPoint] = await Task.detached(priority: .userInitiated) {
            var pos: [String: CGPoint] = [:]
            var rng = SystemRandomNumberGenerator()
            for (i, k) in keys.enumerated() {
                if let p = prev[k] { pos[k] = p; continue }
                let a = Double(i) * 2.399963, r = 0.35 * sqrt(Double(i + 1) / Double(max(keys.count, 1)))
                pos[k] = CGPoint(x: 0.5 + r * cos(a) + Double.random(in: -0.01...0.01, using: &rng), y: 0.5 + r * sin(a))
            }
            let n = Double(max(keys.count, 1))
            let k = sqrt(1.0 / n) * 0.9
            var temp = 0.1
            for _ in 0..<220 {
                var disp: [String: CGVector] = [:]
                for a in keys {
                    var d = CGVector.zero
                    let pa = pos[a]!
                    for b in keys where b != a {
                        let pb = pos[b]!
                        var dx = pa.x - pb.x, dy = pa.y - pb.y
                        var dd = sqrt(dx * dx + dy * dy)
                        if dd < 0.0001 { dx = 0.001; dy = 0.001; dd = 0.0015 }
                        let f = k * k / dd
                        d.dx += dx / dd * f; d.dy += dy / dd * f
                    }
                    // Gentle pull to the centre keeps disconnected nodes on screen.
                    d.dx += (0.5 - pa.x) * 0.6 * k; d.dy += (0.5 - pa.y) * 0.6 * k
                    disp[a] = d
                }
                for (a, b) in links {
                    guard let pa = pos[a], let pb = pos[b] else { continue }
                    let dx = pa.x - pb.x, dy = pa.y - pb.y
                    let dd = max(0.0001, sqrt(dx * dx + dy * dy))
                    let f = dd * dd / k
                    disp[a]!.dx -= dx / dd * f; disp[a]!.dy -= dy / dd * f
                    disp[b]!.dx += dx / dd * f; disp[b]!.dy += dy / dd * f
                }
                for a in keys {
                    let d = disp[a]!
                    let len = max(0.0001, sqrt(d.dx * d.dx + d.dy * d.dy))
                    var p = pos[a]!
                    p.x += d.dx / len * min(len, temp); p.y += d.dy / len * min(len, temp)
                    p.x = min(0.92, max(0.08, p.x)); p.y = min(0.93, max(0.05, p.y))
                    pos[a] = p
                }
                temp *= 0.975
            }
            return pos
        }.value
        withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) { positions = result }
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
