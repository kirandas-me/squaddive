import AppKit
import SwiftUI

/// The marks agents draw on the user's screen to show where something is. One per agent, in its cursor's colour with the
/// cursor's white edge. They only draw: clicks go straight through to the app underneath.
@MainActor
final class PointMarks {
    static let shared = PointMarks()
    /// A mark nobody clicks goes away by itself after this long.
    nonisolated static let lasts: TimeInterval = 45

    enum Shape: String { case point, circle, highlight, arrow }
    enum End { case clicked, closed, replaced, expired }

    private var marks: [String: Mark] = [:]
    private var timer: Timer?
    private var monitors: [Any] = []

    func isUp(_ hand: String) -> Bool { marks[hand] != nil }

    @discardableResult
    func show(_ hand: Hand, _ shape: Shape, frame: CGRect, element: AXUIElement?, pid: pid_t, window: CGWindowID?, label: String) -> Mark {
        clear(hand.key)
        let m = Mark(hand: hand, shape: shape, frame: frame, element: element, pid: pid, window: window, label: label)
        marks[hand.key] = m
        AgentCursors.shared.hold(hand, at: m.tip, pid: pid, label: label)
        watch()
        return m
    }

    func clear(_ hand: String, _ why: End = .replaced) {
        guard let m = marks.removeValue(forKey: hand) else { return }
        m.end(why)
        AgentCursors.shared.release(hand)
        if marks.isEmpty {
            timer?.invalidate(); timer = nil
            monitors.forEach(NSEvent.removeMonitor); monitors = []
        }
    }

    /// Only while a mark is up: the user's clicks, and where the marked elements are now.
    private func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in Task { @MainActor in PointMarks.shared.tick() } }
        let down: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: down, handler: { e in
            guard e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Input.marker, let p = e.cgEvent?.location else { return }
            Task { @MainActor in PointMarks.shared.clicked(at: p) }
        }) { monitors.append(m) }
    }

    func clicked(at p: CGPoint) {
        for (hand, m) in marks where m.frame.insetBy(dx: -4, dy: -4).contains(p) { clear(hand, .clicked) }
    }

    private func tick() {
        for (hand, m) in marks {
            if Date() >= m.until { clear(hand, .expired); continue }
            if let w = m.window, !AppWindows.isOpen(w, pid: m.pid) { clear(hand, .closed); continue }
            m.follow()
            AgentCursors.shared.move(hand, to: m.tip, hidden: m.hidden)
        }
    }

    // MARK: One mark

    @MainActor
    final class Mark {
        let hand: Hand, shape: Shape, pid: pid_t, window: CGWindowID?
        private let element: AXUIElement?
        private(set) var frame: CGRect
        let until = Date().addingTimeInterval(PointMarks.lasts)
        private var panel: HUDPanel?
        private let model: MarkModel
        private var ending: End?
        private var waiting: [CheckedContinuation<End, Never>] = []

        init(hand: Hand, shape: Shape, frame: CGRect, element: AXUIElement?, pid: pid_t, window: CGWindowID?, label: String) {
            self.hand = hand; self.shape = shape; self.frame = frame; self.element = element; self.pid = pid; self.window = window
            let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY).cocoa) } ?? NSScreen.main
            let bounds = screen.map { s in CGRect(x: s.frame.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - s.frame.maxY, width: s.frame.width, height: s.frame.height) } ?? frame
            model = MarkModel(shape: shape, tint: Color(hex: hand.color) ?? Palette.cyan, layout: MarkLayout(shape: shape, target: frame.size, side: MarkLayout.side(of: frame, in: bounds)))
            guard shape != .point else { return }
            let p = PanelFactory.make(HUDPanel.self, root: MarkView(m: model), size: model.layout.size)
            p.ignoresMouseEvents = true
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.sharingType = ScreenPrivacy.shared.hideFromCapture ? .none : .readOnly
            p.setAccessibilityElement(false)
            panel = p
            place()
            p.orderFrontRegardless()
            DispatchQueue.main.async { self.model.shown = true }
        }

        /// Where the agent's cursor stands: on the target itself, or at the end of what it drew.
        var tip: CGPoint {
            let o = origin
            return CGPoint(x: o.x + model.layout.tip.x, y: o.y + model.layout.tip.y)
        }
        var hidden: Bool { model.hidden }
        private var origin: CGPoint { CGPoint(x: frame.minX - model.layout.target.minX, y: frame.minY - model.layout.target.minY) }

        private func place() {
            let s = model.layout.size
            panel?.setFrame(NSRect(origin: CGPoint(x: origin.x, y: origin.y + s.height).cocoa, size: s), display: true)
        }

        /// The element moved (its window was dragged, its page scrolled): the mark goes with it.
        func follow() {
            let sight = WindowSight.look(pid: pid, at: CGPoint(x: frame.midX, y: frame.midY), window: window)
            let hide = window != nil && !sight.onScreen || sight.covered
            if model.hidden != hide { model.hidden = hide }
            guard let element, let now = AX.frame(of: element), now != frame else { return }
            if now.size != frame.size { model.layout = MarkLayout(shape: shape, target: now.size, side: model.layout.side) }
            frame = now
            place()
        }

        func ended() async -> End {
            if let ending { return ending }
            // Stopping the agent takes the mark away, which ends the wait.
            return await withTaskCancellationHandler { await withCheckedContinuation { waiting.append($0) } }
                onCancel: { Task { @MainActor in PointMarks.shared.clear(self.hand.key) } }
        }

        func end(_ why: End) {
            ending = why
            waiting.forEach { $0.resume(returning: why) }; waiting = []
            model.shown = false
            guard let p = panel else { return }
            panel = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { p.orderOut(nil); p.contentView = nil }
        }
    }
}

/// Where everything goes inside a mark's panel (origin top-left).
struct MarkLayout: Equatable {
    /// Which side of the target has room for an arrow.
    enum Side { case left, right, above, below }
    static let margin: CGFloat = 16, reach: CGFloat = 92

    let shape: PointMarks.Shape, side: Side
    let size: CGSize
    let target: CGRect
    let tip: CGPoint
    /// The arrow: from its tail over a bend to its head.
    let line: (from: CGPoint, bend: CGPoint, to: CGPoint)

    static func == (a: MarkLayout, b: MarkLayout) -> Bool { a.shape == b.shape && a.side == b.side && a.target == b.target }

    init(shape: PointMarks.Shape, target t: CGSize, side: Side) {
        self.shape = shape; self.side = side
        // Room around the target for the ellipse, the outline and the shadow.
        let e = Self.ellipse(around: t)
        let dx = (e.width - t.width) / 2 + Self.margin, dy = (e.height - t.height) / 2 + Self.margin
        guard shape == .arrow else {
            target = CGRect(x: dx, y: dy, width: t.width, height: t.height)
            size = CGSize(width: t.width + dx * 2, height: t.height + dy * 2)
            line = (.zero, .zero, .zero)
            tip = switch shape {
            case .circle: CGPoint(x: target.midX + e.width / 2 * 0.707, y: target.midY + e.height / 2 * 0.707)
            case .highlight: CGPoint(x: target.maxX + 1, y: target.maxY + 1)
            // On the target, but off the words in the middle of it.
            default: CGPoint(x: target.midX + min(40, t.width * 0.3), y: target.midY + min(12, t.height * 0.25))
            }
            return
        }
        let r = Self.reach + Self.margin
        let frame = CGRect(x: r, y: r, width: t.width, height: t.height)
        target = frame
        size = CGSize(width: t.width + r * 2, height: t.height + r * 2)
        let gap: CGFloat = 5, far = Self.reach, drop: CGFloat = 38
        let (to, from): (CGPoint, CGPoint) = switch side {
        case .right: (CGPoint(x: frame.maxX + gap, y: frame.midY), CGPoint(x: frame.maxX + far, y: frame.midY + drop))
        case .left: (CGPoint(x: frame.minX - gap, y: frame.midY), CGPoint(x: frame.minX - far, y: frame.midY + drop))
        case .above: (CGPoint(x: frame.midX, y: frame.minY - gap), CGPoint(x: frame.midX + drop, y: frame.minY - far))
        case .below: (CGPoint(x: frame.midX, y: frame.maxY + gap), CGPoint(x: frame.midX + drop, y: frame.maxY + far))
        }
        // It leaves sideways and arrives straight at the target, like a drawn arrow.
        let bend = side == .left || side == .right ? CGPoint(x: (from.x + to.x) / 2, y: to.y) : CGPoint(x: to.x, y: (from.y + to.y) / 2)
        line = (from, bend, to)
        tip = from
    }

    /// The ellipse that goes around a box without cutting its corners, and without towering over a wide one.
    static func ellipse(around s: CGSize) -> CGSize {
        let a = max(s.width / 2, 14), b = max(s.height / 2, 10)
        let wide = a + 6 + min(a, b) * 0.5
        let tall = b / sqrt(max(0.05, 1 - (a / wide) * (a / wide))) + 2
        return CGSize(width: wide * 2, height: tall * 2)
    }

    static func side(of f: CGRect, in screen: CGRect) -> Side {
        // The label sits beside the arrow's tail, so right and left need the most room.
        let room: [(Side, CGFloat)] = [(.right, screen.maxX - f.maxX - 260), (.left, f.minX - screen.minX - 260), (.below, screen.maxY - f.maxY - 60), (.above, f.minY - screen.minY - 60)]
        return room.first { $0.1 > reach && f.midY + 60 < screen.maxY }?.0 ?? room.max { $0.1 < $1.1 }!.0
    }
}

@MainActor
private final class MarkModel: ObservableObject {
    let shape: PointMarks.Shape, tint: Color
    @Published var layout: MarkLayout
    @Published var shown = false
    @Published var hidden = false
    init(shape: PointMarks.Shape, tint: Color, layout: MarkLayout) { self.shape = shape; self.tint = tint; self.layout = layout }
}

private struct MarkView: View {
    @ObservedObject var m: MarkModel
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let l = m.layout, drawn: CGFloat = m.shown || still ? 1 : 0
        ZStack(alignment: .topLeading) {
            switch m.shape {
            case .point: EmptyView()
            case .circle:
                let e = MarkLayout.ellipse(around: l.target.size)
                line(Ellipse().path(in: CGRect(x: l.target.midX - e.width / 2, y: l.target.midY - e.height / 2, width: e.width, height: e.height)), drawn)
            case .highlight:
                let r = l.target.insetBy(dx: -4, dy: -4), box = RoundedRectangle(cornerRadius: min(9, r.height / 3), style: .continuous).path(in: r)
                box.fill(m.tint.opacity(0.22))
                line(box, drawn)
            case .arrow:
                let shaft = Path { p in p.move(to: l.line.from); p.addQuadCurve(to: l.line.to, control: l.line.bend) }
                line(shaft, drawn)
                line(Self.head(at: l.line.to, from: l.line.bend), drawn == 1 ? 1 : 0).animation(.easeOut(duration: 0.15).delay(still ? 0 : 0.3), value: m.shown)
            }
        }
        .frame(width: l.size.width, height: l.size.height, alignment: .topLeading)
        .shadow(color: .black.opacity(0.25), radius: 2.5, y: 1.5)
        .opacity(m.hidden || !m.shown ? 0 : 1)
        .animation(still ? nil : .easeInOut(duration: 0.4), value: m.shown)
        .animation(.easeOut(duration: 0.2), value: m.hidden)
    }

    /// The cursor's look: its colour with a white edge.
    private func line(_ p: Path, _ drawn: CGFloat) -> some View {
        ZStack {
            p.trim(from: 0, to: drawn).stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            p.trim(from: 0, to: drawn).stroke(m.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
    }

    private static func head(at p: CGPoint, from b: CGPoint) -> Path {
        let a = atan2(b.y - p.y, b.x - p.x), n: CGFloat = 13
        return Path { h in
            h.move(to: CGPoint(x: p.x + cos(a - 0.55) * n, y: p.y + sin(a - 0.55) * n))
            h.addLine(to: p)
            h.addLine(to: CGPoint(x: p.x + cos(a + 0.55) * n, y: p.y + sin(a + 0.55) * n))
        }
    }
}
