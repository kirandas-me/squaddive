import AppKit
import SwiftUI

// The app's movements, one name per kind, so the same thing always moves the same way. docs/DESIGN.md says where each is used.

extension Motion {
    /// Popovers, panels and the tray: out of the thing that opened them, a little past their size and back.
    static let pop = curve(0.25, 1.25, 0.4, 1, 0.42)
    /// The details sheet, from the right.
    static let sheet = curve(0.2, 1, 0.3, 1, 0.42)
    /// A step of the first run, a widget as the board opens.
    static let settle = curve(0.2, 1, 0.3, 1, 0.55)
    /// A new message or row.
    static let row = curve(0.2, 1, 0.3, 1, 0.45)
    /// The voice bar and short notes at the bottom of the screen.
    static let up = curve(0.25, 1.2, 0.4, 1, 0.45)
    /// Widgets sliding to their new places.
    static let slide = curve(0.2, 1.1, 0.3, 1, 0.62)
    /// A widget that starts being made.
    static let grow = curve(0.25, 1.3, 0.4, 1, 0.48)
    /// A made widget taking the place of its maker.
    static let reveal = curve(0.2, 1, 0.3, 1, 0.56)
    /// A face under the pointer.
    static let hover = curve(0.3, 1.5, 0.5, 1, 0.25)
    /// Something landed: a file in a folder, an agent in the tray.
    static let bump = curve(0.3, 1.6, 0.5, 1, 0.5)
    /// The window growing out of the rail.
    static let window = curve(0.3, 0.9, 0.25, 1, 0.5)
    /// An agent's face flying from the middle of the screen into the rail.
    static let home = curve(0.6, -0.05, 0.2, 1, 0.75)
    static func curve(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ seconds: Double) -> Animation {
        .timingCurve(a, b, c, d, duration: seconds)
    }

    /// Off when macOS is set to reduce motion.
    static var allowed: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The delay before a widget rises as the board opens: the first five follow each other.
    static func stagger(_ i: Int) -> Double { min(Double(i), 4) * 0.05 }
}

private struct Arrival: ViewModifier {
    var x: CGFloat = 0, y: CGFloat = 0, scaleX: CGFloat = 1, scaleY: CGFloat = 1, blur: CGFloat = 0, opacity: Double = 1, anchor: UnitPoint = .center
    func body(content: Content) -> some View {
        content.scaleEffect(x: scaleX, y: scaleY, anchor: anchor).blur(radius: blur).offset(x: x, y: y).opacity(opacity)
    }
}

extension AnyTransition {
    private static func arrival(_ from: Arrival) -> AnyTransition {
        guard Motion.allowed else { return .opacity }
        return .asymmetric(insertion: .modifier(active: from, identity: Arrival(anchor: from.anchor)), removal: .opacity)
    }

    /// Popovers and panels, out of `anchor`.
    static func pop(_ anchor: UnitPoint = .leading) -> AnyTransition {
        arrival(Arrival(x: anchor.x < 0.5 ? -30 : anchor.x > 0.5 ? 30 : 0, scaleX: 0.3, scaleY: 0.5, opacity: 0, anchor: anchor))
    }
    /// The details sheet. It goes back the way it came.
    static var slideIn: AnyTransition {
        guard Motion.allowed else { return .opacity }
        return .modifier(active: Arrival(x: 36, scaleX: 0.97, scaleY: 0.97, opacity: 0), identity: Arrival())
    }
    /// A step of the first run: out of a blur, from just below.
    static var settle: AnyTransition { arrival(Arrival(y: 16, blur: 8, opacity: 0)) }
    /// A widget, a message, a row.
    static var riseUp: AnyTransition { arrival(Arrival(y: 18, scaleX: 0.97, scaleY: 0.97, opacity: 0)) }
    /// The voice bar and short notes at the bottom of the screen.
    static var fromBelow: AnyTransition { arrival(Arrival(y: 30, scaleX: 0.9, scaleY: 0.9, opacity: 0)) }
    /// Something an agent put into a document or list.
    static var placed: AnyTransition { arrival(Arrival(y: 10, scaleX: 0.95, scaleY: 0.95, opacity: 0)) }
    /// A face joining the tray.
    static var joins: AnyTransition { arrival(Arrival(x: -26, scaleX: 0.4, scaleY: 0.4, opacity: 0)) }
    /// A widget that starts being made.
    static var grow: AnyTransition { arrival(Arrival(scaleX: 0.7, scaleY: 0.7, opacity: 0)) }
    /// A made widget taking the place of its maker.
    static var reveal: AnyTransition { arrival(Arrival(scaleX: 0.96, scaleY: 0.96, blur: 10, opacity: 0.2)) }
}

/// Rises once, when it first shows.
struct RiseIn: ViewModifier {
    var delay: Double = 0
    var on = true
    @State private var up = false
    func body(content: Content) -> some View {
        let there = up || !on || !Motion.allowed
        content.opacity(there ? 1 : 0).offset(y: there ? 0 : 18).scaleEffect(there ? 1 : 0.97)
            .onAppear { withAnimation(Motion.settle.delay(delay)) { up = true } }
    }
}

extension View {
    func risesIn(_ delay: Double = 0, on: Bool = true) -> some View { modifier(RiseIn(delay: delay, on: on)) }
}

/// Words that land one after another, out of a blur: what you say as you say it, and what an agent answers.
struct LandingWords: View {
    var text: String
    /// Seconds between words. 0 when the words come in by themselves, as during live hearing.
    var pace: Double = 0
    /// Names in this text and the colour each has.
    var tints: [String: Color] = [:]
    var size: CGFloat = 16
    @State private var shown = 0

    var body: some View {
        let words = text.split(separator: " ").map(String.init)
        FlowText(spacing: size * 0.27, line: size * 0.32) {
            ForEach(Array(words.enumerated()), id: \.offset) { i, w in
                let name = tints[w.trimmingCharacters(in: .punctuationCharacters)]
                Text(w).font(.system(size: size, weight: name == nil ? .medium : .semibold)).tracking(-0.3)
                    .foregroundStyle(name ?? DS.ink)
                    .modifier(LandingWord(on: i < shown))
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
        .task(id: words.count) {
            if !Motion.allowed { shown = words.count; return }
            if shown > words.count { shown = 0 }
            while shown < words.count, !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.3)) { shown += 1 }
                if pace > 0 { try? await Task.sleep(for: .seconds(pace)) }
            }
        }
    }
}

private struct LandingWord: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View { content.opacity(on ? 1 : 0).blur(radius: on ? 0 : 5).offset(y: on ? 0 : 5) }
}

/// Lays words (or small pills) out in lines, like text.
struct FlowText: Layout {
    var spacing: CGFloat = 6
    var line: CGFloat = 6
    var centered = false

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] {
        var out: [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] = []
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if let last = out.last, last.width + spacing + s.width <= width + 0.5 {
                out[out.count - 1].items.append((i, s)); out[out.count - 1].width += spacing + s.width
                out[out.count - 1].height = max(last.height, s.height)
            } else { out.append(([(i, s)], s.width, s.height)) }
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(proposal.width ?? .infinity, subviews)
        return CGSize(width: r.map(\.width).max() ?? 0, height: r.map(\.height).reduce(0, +) + line * CGFloat(max(0, r.count - 1)))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for r in rows(b.width, subviews) {
            var x = centered ? b.midX - r.width / 2 : b.minX
            for (i, s) in r.items {
                subviews[i].place(at: CGPoint(x: x, y: y + (r.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += r.height + line
        }
    }
}
