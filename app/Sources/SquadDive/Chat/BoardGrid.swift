import SwiftUI

/// Where widgets go: row by row, each in the first place it fits, so a small one fills the gap a wide one left.
enum BoardPacker {
    struct Span: Equatable, Hashable { var cols = 1, rows = 1 }
    struct Cell: Equatable { var col: Int, row: Int }

    static func place(_ spans: [Span], columns: Int) -> (cells: [Cell], rows: Int) {
        let columns = max(1, columns)
        var taken: [[Bool]] = [], out: [Cell] = [], rows = 0
        for s in spans {
            let w = min(max(1, s.cols), columns), h = max(1, s.rows)
            var row = 0
            search: while true {
                while taken.count < row + h { taken.append(Array(repeating: false, count: columns)) }
                for col in 0...(columns - w) where (row..<row + h).allSatisfy({ r in (col..<col + w).allSatisfy { !taken[r][$0] } }) {
                    for r in row..<row + h { for c in col..<col + w { taken[r][c] = true } }
                    out.append(Cell(col: col, row: row)); rows = max(rows, row + h)
                    break search
                }
                row += 1
            }
        }
        return (out, rows)
    }
}

/// The board's grid: four equal columns, rows of one height. A change of place is a slide.
struct BoardGrid: Layout {
    struct SpanKey: LayoutValueKey { static let defaultValue = BoardPacker.Span() }

    static let gap: CGFloat = 12
    static let row: CGFloat = 170
    /// Two columns in a window too narrow for four readable ones.
    static func columns(_ width: CGFloat) -> Int { width < 640 ? 2 : 4 }
    static func unit(_ width: CGFloat) -> CGFloat { let n = CGFloat(columns(width)); return (width - gap * (n - 1)) / n }
    static func length(_ n: Int, of unit: CGFloat) -> CGFloat { CGFloat(n) * unit + CGFloat(n - 1) * gap }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1000
        let rows = BoardPacker.place(subviews.map { $0[SpanKey.self] }, columns: Self.columns(width)).rows
        return CGSize(width: width, height: rows == 0 ? 0 : Self.length(rows, of: Self.row))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let n = Self.columns(b.width), unit = Self.unit(b.width), spans = subviews.map { $0[SpanKey.self] }
        for (i, cell) in BoardPacker.place(spans, columns: n).cells.enumerated() {
            let size = CGSize(width: Self.length(min(n, max(1, spans[i].cols)), of: unit), height: Self.length(max(1, spans[i].rows), of: Self.row))
            subviews[i].place(at: CGPoint(x: b.minX + CGFloat(cell.col) * (unit + Self.gap), y: b.minY + CGFloat(cell.row) * (Self.row + Self.gap)),
                              proposal: ProposedViewSize(size))
        }
    }
}

/// Live reorder while a widget is held over another; the order is saved as it changes.
struct WidgetDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    /// While widgets slide they pass under the pointer, which must not send them back.
    @MainActor private static var moved = Date.distantPast

    func dropEntered(info: DropInfo) { trade() }
    func dropUpdated(info: DropInfo) -> DropProposal? { trade(); return DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { let ours = dragging != nil; dragging = nil; return ours }
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    private func trade() {
        MainActor.assumeIsolated {
            guard let d = dragging, d != target, Date().timeIntervalSince(Self.moved) > 0.5,
                  let to = Dashboard.shared.widgets.firstIndex(where: { $0.id == target }) else { return }
            Self.moved = Date()
            withAnimation(Motion.allowed ? Motion.slide : nil) { Dashboard.shared.move(d, to: to) }
        }
    }
}

/// The corner to drag to make a widget wider or taller, in steps of the grid.
struct ResizeGrip: View {
    let widget: DashWidget
    let unit: CGFloat
    @State private var start: BoardPacker.Span?
    @State private var hover = false

    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(hover ? DS.ink : DS.ink3)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .onHover { h in hover = h; if h { NSCursor.crosshair.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { g in
                    let s = start ?? widget.span
                    if start == nil { start = s }
                    let to = BoardPacker.Span(cols: max(1, min(4, s.cols + Int((g.translation.width / (unit + BoardGrid.gap)).rounded()))),
                                              rows: max(1, min(4, s.rows + Int((g.translation.height / (BoardGrid.row + BoardGrid.gap)).rounded()))))
                    if to != widget.span { withAnimation(Motion.slide) { Dashboard.shared.update(widget.id) { $0.cols = to.cols; $0.rows = to.rows; $0.sized = true } } }
                }
                .onEnded { _ in start = nil })
            .help("Drag to resize")
            .accessibilityHidden(true)
    }
}
