import AppKit
import SwiftUI

/// Where an agent was just let go, for the note at the bottom: "On it, in Deal Room".
@MainActor
final class DropNotes {
    static let shared = DropNotes()
    private var places: [String: (name: String, at: Date)] = [:]
    func landed(_ a: AgentProfile, in t: DropTarget) { places[a.id] = (t.name, Date()) }
    /// The place, for as long as the note shows.
    func place(_ agentID: String, for seconds: Double = 3) -> String? {
        places[agentID].flatMap { $0.at.timeIntervalSinceNow > -seconds ? $0.name : nil }
    }
}

/// The faces of the agents working in a window, a file or a folder, on it for as long as they do.
@MainActor
final class WorkBadges {
    static let shared = WorkBadges()

    final class Model: ObservableObject {
        @Published var members: [AgentProfile] = []
        @Published var shown = false
    }

    private final class Badge {
        let model = Model(), panel: HUDPanel, target: DropTarget, since = Date()
        let session: (AgentProfile) -> AgentSession?
        var begun: Set<String> = []
        /// The window it is on, and where it is in it. No window: it's on the desktop.
        var window: CGWindowID?, offset = CGPoint.zero, spot = CGPoint.zero
        init(panel: (Model) -> HUDPanel, target: DropTarget, session: @escaping (AgentProfile) -> AgentSession?) {
            self.panel = panel(model); self.target = target; self.session = session
        }
    }

    private var badges: [Badge] = []
    private var timer: Timer?

    /// Where the badge's corner goes, from the top left of the screen: next to a file's icon, or in the end of a window's title bar.
    static func spot(on frame: CGRect, faces: Int) -> CGPoint {
        let width = 28 + CGFloat(max(0, faces - 1)) * 19
        return min(frame.width, frame.height) < 160 ? CGPoint(x: frame.midX + 12, y: frame.minY + 4) : CGPoint(x: frame.maxX - 12 - width, y: frame.minY + 7)
    }

    /// `session` finds each agent's run on this. Whoever has finished leaves the badge.
    func show(_ members: [AgentProfile], on target: DropTarget, session: @escaping (AgentProfile) -> AgentSession?) {
        guard target.frame.width > 1, !members.isEmpty, !BackgroundMode.shared.isOn else { return }
        let b = Badge(panel: { m in
            let p = PanelFactory.make(HUDPanel.self, root: BadgeView(model: m), size: NSSize(width: 60, height: 60))
            p.ignoresMouseEvents = true
            p.level = .floating
            return p
        }, target: target, session: session)
        b.model.members = members
        b.spot = Self.spot(on: target.frame, faces: members.count)
        let all = Self.windows(), home = all.first { $0.id == target.windowID } ?? all.first { $0.frame.contains(b.spot) }
        b.window = home?.id
        b.offset = CGPoint(x: b.spot.x - (home?.frame.minX ?? 0), y: b.spot.y - (home?.frame.minY ?? 0))
        badges.append(b)
        look()
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in Task { @MainActor in WorkBadges.shared.look() } } }
    }

    private static func windows() -> [(id: CGWindowID, frame: CGRect)] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let n = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = (w[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }) else { return nil }
            return (n, b)
        }
    }

    private func look() {
        let all = Self.windows()
        for b in badges {
            let left = b.model.members.filter { a in
                let busy = b.session(a)?.isBusy ?? false
                if busy { b.begun.insert(a.id) }
                return busy || !b.begun.contains(a.id) && b.since.timeIntervalSinceNow > -6
            }
            if left.map(\.id) != b.model.members.map(\.id) { withAnimation(Motion.snap) { b.model.members = left } }
            if left.isEmpty {
                withAnimation(.easeOut(duration: 0.2)) { b.model.shown = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { b.panel.orderOut(nil) }
                continue
            }
            var at = b.spot
            if let id = b.window, let w = all.first(where: { $0.id == id }) { at = CGPoint(x: w.frame.minX + b.offset.x, y: w.frame.minY + b.offset.y) }
            // Only while what it is on can be seen there.
            let top = all.first { $0.frame.contains(CGPoint(x: at.x + 14, y: at.y + 14)) }?.id, seen = top == b.window
            if seen {
                let size = b.panel.contentView?.fittingSize ?? NSSize(width: 60, height: 60), r = CGRect(origin: at, size: size).cocoaRect
                b.panel.setFrame(r.offsetBy(dx: -BadgeView.margin, dy: BadgeView.margin), display: true)
                if !b.panel.isVisible { b.panel.orderFrontRegardless() }
            }
            if b.model.shown != seen { withAnimation(seen ? Motion.bump : .easeOut(duration: 0.15)) { b.model.shown = seen } }
        }
        badges.removeAll { $0.model.members.isEmpty }
        if badges.isEmpty { timer?.invalidate(); timer = nil }
    }
}

struct BadgeView: View {
    static let margin: CGFloat = 12
    @ObservedObject var model: WorkBadges.Model
    var body: some View {
        HStack(spacing: -9) {
            ForEach(model.members) { a in AgentAvatar(agent: a, phase: .acting, size: 28).transition(.scale(scale: 0.4).combined(with: .opacity)) }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.3), radius: 3, y: 3)
        .scaleEffect(model.shown ? 1 : 0.4).opacity(model.shown ? 1 : 0)
        .padding(Self.margin)
        .fixedSize()
    }
}
