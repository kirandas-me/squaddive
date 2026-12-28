import AppKit
import SwiftUI

/// The outline of glass on its way from a small round place (an agent in the dock) to a panel. It swells there, stretches into
/// a drop, breaks off and opens into the panel. Going back is the same thing in reverse.
struct PourForm: Equatable {
    var source: CGPoint
    var radius: CGFloat
    var target: CGRect
    var corner: CGFloat

    /// 0 is the drop still in its place, 1 is exactly the panel.
    func path(_ g: Double) -> Path {
        let g = min(max(g, 0), 1), full = Path(roundedRect: target, cornerRadius: min(corner, min(target.width, target.height) / 2), style: .continuous)
        if g >= 1 { return full }
        let travel = Self.ease(g, 0, 0.86), grow = Self.ease(g, 0.26, 1), small = radius * 2.1
        let w = small + (target.width - small) * grow, h = small + (target.height - small) * grow
        let c = CGPoint(x: source.x + (target.midX - source.x) * travel, y: source.y + (target.midY - source.y) * travel)
        let round = min(w, h) / 2
        let bend = min(round, corner * grow + round * (1 - grow))
        var out = Path(roundedRect: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), cornerRadius: bend, style: .continuous)
        // What stays behind shrinks into the dock.
        let left = radius * (g < 0.12 ? 0.8 + 0.35 * g / 0.12 : 1.15 * (1 - Self.ease(g, 0.12, 0.7)))
        if left > 1 { out = out.union(Path(ellipseIn: CGRect(x: source.x - left, y: source.y - left, width: left * 2, height: left * 2))) }

        // The neck between the two gets thinner as it gets longer, breaks, and each end pulls back.
        // It starts as wide as the drop's near end is round, so one outline runs into the other without a corner.
        let thick = min(bend, radius * 2.2)
        let hub = CGPoint(x: min(max(source.x, c.x - w / 2 + bend), c.x + w / 2 - bend), y: min(max(source.y, c.y - h / 2 + bend), c.y + h / 2 - bend))
        let far = hypot(hub.x - source.x, hub.y - source.y), gap = far - max(0, bend - thick)
        guard gap > 2 else { return out }
        let u = CGPoint(x: (hub.x - source.x) / far, y: (hub.y - source.y) / far)
        let join = CGPoint(x: source.x + u.x * gap, y: source.y + u.y * gap)
        let cap: CGFloat = 130, away = Self.ease(Double(gap), Double(cap), Double(cap) * 2)
        let hold = 1 - Self.ease(g, 0.36, 0.68), reach = min(gap / 2, cap) * hold
        // Never thinner than a bead, so the ends stay round like a liquid's instead of turning into needles.
        let waist = min(left, thick, radius) * max(0.85 * (1 - Self.ease(g, 0, 0.46)) * (1 - away), 0.2 * hold)
        if left > 1 { out = out.union(Self.taper(from: source, along: u, base: left, length: reach, tip: waist)) }
        return out.union(Self.taper(from: join, along: CGPoint(x: -u.x, y: -u.y), base: thick, length: reach, tip: waist))
    }

    /// Half a neck: wide where it leaves, narrowing smoothly to its round tip.
    private static func taper(from p: CGPoint, along u: CGPoint, base: CGFloat, length: CGFloat, tip: CGFloat) -> Path {
        guard length > 1 else { return Path() }
        func at(_ along: CGFloat, _ side: CGFloat) -> CGPoint { CGPoint(x: p.x + u.x * along - u.y * side, y: p.y + u.y * along + u.x * side) }
        var out = Path()
        out.move(to: at(0, base))
        out.addCurve(to: at(length, tip), control1: at(length * 0.35, base), control2: at(length * 0.45, tip))
        out.addCurve(to: at(length + tip, 0), control1: at(length + tip * 0.55, tip), control2: at(length + tip, tip * 0.55))
        out.addCurve(to: at(length, -tip), control1: at(length + tip, -tip * 0.55), control2: at(length + tip * 0.55, -tip))
        out.addCurve(to: at(0, -base), control1: at(length * 0.45, -tip), control2: at(length * 0.35, -base))
        out.closeSubpath()
        return out
    }

    /// 0 before `a`, 1 after `b`, smooth between.
    static func ease(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

private struct PourShape: InsettableShape {
    var form: PourForm
    var g: Double
    func path(in rect: CGRect) -> Path { form.path(g) }
    func inset(by amount: CGFloat) -> PourShape { self }
}

/// Pours glass out of the dock into whatever opens, and back when it closes. The glass has a click-through panel of its own, so
/// what opens can take the keyboard at once and only has to show itself when the glass arrives.
@MainActor
final class Pour {
    static let shared = Pour()

    /// Where something sits in the dock, on screen: an agent by id, or a button as "tool.<name>". Nil while there is no dock.
    var spout: (String) -> NSRect? = { _ in nil }
    var dockWindow: () -> Int? = { nil }
    /// False when macOS is set to reduce motion.
    var allowed: () -> Bool = { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static let outTime = 0.68, backTime = 0.54
    /// When what opens starts to show, and when the glass has the panel's exact shape. The glass clears after that.
    nonisolated static let landing = 0.76, arrival = 0.86

    @MainActor fileprivate final class Flow {
        let panel: HUDPanel, source: NSRect, target: () -> NSRect, corner: CGFloat, tint: Color
        var out: Bool, turn = 0
        private(set) var progress: Double
        private var last: Date?
        /// Called once each, when the glass gets that far: opening, when it is time to show the panel; closing, when the glass covers it.
        var landed: (() -> Void)?, done: (() -> Void)?

        init(panel: HUDPanel, source: NSRect, target: @escaping () -> NSRect, corner: CGFloat, tint: Color, out: Bool) {
            self.panel = panel; self.source = source; self.target = target; self.corner = corner; self.tint = tint
            self.out = out; progress = out ? 0 : 1
        }

        /// Moves on to this frame. Time starts with the first frame on screen, and a frame that comes late makes the glass wait
        /// rather than jump, so nothing the app is busy with shows as a skip.
        func frame(_ now: Date) -> Double {
            guard panel.isVisible else { return progress }
            let d = last.map { min(max(0, now.timeIntervalSince($0)), 1.0 / 40) } ?? 0
            last = now
            progress = out ? min(1, progress + d / Pour.outTime) : max(0, progress - d / Pour.backTime)
            if landed != nil, out ? progress >= Pour.landing : progress <= Pour.arrival { land() }
            if done != nil, progress == (out ? 1 : 0) { finish() }
            return progress
        }

        func land() { if let f = landed { landed = nil; DispatchQueue.main.async(execute: f) } }
        func finish() { land(); if let f = done { done = nil; DispatchQueue.main.async(execute: f) } }

        var remaining: TimeInterval { out ? (1 - progress) * Pour.outTime : progress * Pour.backTime }

        /// In the panel's own coordinates, which start at its top left.
        var form: PourForm {
            let f = panel.frame, t = target()
            return PourForm(source: CGPoint(x: source.midX - f.minX, y: f.maxY - source.midY), radius: source.width / 2,
                            target: CGRect(x: t.minX - f.minX, y: f.maxY - t.maxY, width: t.width, height: t.height), corner: corner)
        }
    }

    private var flows: [String: Flow] = [:]

    func isPouring(_ key: String) -> Bool { flows[key] != nil }

    /// How long until glass going back to this place has arrived, so what comes out next can wait for it.
    func busy(at source: NSRect) -> TimeInterval { flows.values.filter { !$0.out && $0.source == source }.map(\.remaining).max() ?? 0 }

    /// Pours from `source` to `target` (both on screen; the target is read again as it goes, so it may still be laying out) and
    /// calls `landed` when it is time to show what is there. Returns false, without calling it, when there is nothing to pour.
    @discardableResult
    func out(_ key: String, from source: NSRect?, to target: @escaping () -> NSRect, corner: CGFloat, tint: Color, landed: @escaping () -> Void) -> Bool {
        guard allowed(), let source, target().width > 1 else { drop(key); return false }
        start(key, source, target, corner, tint, out: true, landed: landed)
        return true
    }

    /// The way back. The caller hides its panel; the glass takes its place, calls `covered` when it has, and `home` when it is back.
    @discardableResult
    func back(_ key: String, from target: NSRect, to source: NSRect?, corner: CGFloat, tint: Color, covered: (() -> Void)? = nil, home: (() -> Void)? = nil) -> Bool {
        guard allowed(), let source, target.width > 1 else { drop(key); return false }
        start(key, source, { target }, corner, tint, out: false, landed: covered, home: home)
        return true
    }

    private func drop(_ key: String) {
        guard let old = flows.removeValue(forKey: key) else { return }
        old.turn += 1; old.landed = nil; old.done = nil
        old.panel.orderOut(nil)
    }

    private func start(_ key: String, _ source: NSRect, _ target: @escaping () -> NSRect, _ corner: CGFloat, _ tint: Color, out: Bool, landed: (() -> Void)?, home: (() -> Void)? = nil) {
        let flow: Flow
        if let f = flows[key], f.out != out, f.source == source {
            // Closed while opening, or the other way round: it turns around where it is.
            f.out = out; f.turn += 1
            flow = f
        } else {
            drop(key)
            // What opens may still be laying out, so there is room for it to grow.
            let room: CGFloat = out ? 260 : 60
            let area = source.insetBy(dx: -60, dy: -60).union(target().insetBy(dx: -room, dy: -room))
            let panel = PanelFactory.make(HUDPanel.self, root: EmptyView(), size: area.size)
            panel.ignoresMouseEvents = true
            panel.sharingType = ScreenPrivacy.shared.hideFromCapture ? .none : .readOnly
            flow = Flow(panel: panel, source: source, target: target, corner: corner, tint: tint, out: out)
            let host = NSHostingView(rootView: PourView(flow: flow))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(area, display: true)
            flows[key] = flow
            // Behind the dock, so the glass comes out from under the agent instead of covering it.
            if let dock = dockWindow() { panel.order(.below, relativeTo: dock) } else { panel.orderFrontRegardless() }
        }
        let turn = flow.turn
        flow.landed = landed.map { f in { if flow.turn == turn { f() } } }
        flow.done = { [weak self] in
            guard flow.turn == turn, self?.flows[key] === flow else { return }
            self?.flows[key] = nil
            flow.panel.orderOut(nil); flow.panel.contentView = nil
            home?()
        }
        // No frames come while the screen sleeps. What was asked for shows all the same.
        DispatchQueue.main.asyncAfter(deadline: .now() + flow.remaining + 0.6) { if flow.turn == turn { flow.finish() } }
    }
}

private struct PourView: View {
    let flow: Pour.Flow

    var body: some View {
        TimelineView(.animation) { now in
            let p = flow.frame(now.date), g = min(1, p / Pour.arrival)
            let shape = PourShape(form: flow.form, g: g), color = 0.6 * (1 - PourForm.ease(g, 0.1, 0.52))
            // It leaves in the agent's colour and clears to plain glass while it is still small.
            Color.clear.modifier(GlassSurface(shape: shape))
                .overlay { if color > 0 { shape.fill(flow.tint.opacity(color)) } }
                .opacity(1 - PourForm.ease(p, Pour.arrival, 1))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
