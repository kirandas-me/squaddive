import AppKit
import SwiftUI

/// The quiet, Apple-like look used by the Dashboard and the Features page: plain page, flat cards with no borders,
/// large bold titles, one tint per label, and blue text links. Nothing glows.
enum AppleStyle {
    static let cardFill = Palette.card
    static let cardHover = Palette.cardHover
    static let radius: CGFloat = DS.rBoard
    static let pageWidth: CGFloat = 1160

    // One accent; status colours only where they carry meaning. The old per-label tints collapse to quiet ink so
    // headers stop reading as a rainbow.
    static let blue = DS.accent
    static let green = DS.green
    static let orange = DS.amber
    static let indigo = DS.ink2
    static let pink = DS.ink2
    static let purple = DS.ink2
    static let teal = DS.ink2
    static let red = DS.red
    static let yellow = DS.amber
}

extension View {
    /// A flat card: a slightly lighter surface, continuous corners, no stroke.
    func appleCard(radius: CGFloat = AppleStyle.radius, hover: Bool = false) -> some View {
        modifier(AppleCard(radius: radius, hover: hover))
    }
}

/// A board: soft grey, continuous corners, no stroke and no shadow.
struct AppleCard: ViewModifier {
    var radius: CGFloat
    var hover: Bool
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? DS.boardHover : DS.board))
    }
}

/// Large page title, the way Apple's own pages open: a quiet eyebrow, a bold headline, a calm sentence.
struct PageTitle: View {
    var eyebrow: String?
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let eyebrow { Text(eyebrow).text(.label, DS.ink3) }
            Text(title).text(.display).lineLimit(1).minimumScaleFactor(0.7)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 15)).foregroundStyle(DS.ink2).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Section header: a bold title with an optional blue accessory on the right.
struct SectionTitle<Accessory: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).text(.heading)
                if let subtitle { Text(subtitle).text(.caption, DS.ink3) }
            }
            Spacer()
            accessory()
        }
    }
}

extension SectionTitle where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

/// A blue text link with a chevron ("Learn more ›").
struct LinkButton: View {
    var title: String
    var symbol: String? = nil
    var tint: Color = AppleStyle.blue
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12.5, weight: .medium))
                if symbol == nil { Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).offset(x: hover ? 2 : 0) }
            }
            .foregroundStyle(hover ? tint : tint.opacity(0.9))
            .animation(Motion.snap, value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Keys drawn the way macOS menus show them: each key on its own small cap.
struct KeyCombo: View {
    var keys: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Self.split(keys).enumerated()), id: \.offset) { _, k in
                if ["·", "or", "then", "hold"].contains(k) {
                    Text(k).font(.system(size: 11)).foregroundStyle(DS.ink3).padding(.horizontal, 2)
                } else {
                    Text(k)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DS.ink)
                        .padding(.horizontal, k.count > 1 ? 7 : 0)
                        .frame(minWidth: 22, minHeight: 22)
                        .tile(radius: 6)
                }
            }
        }
    }

    /// "⌃⌥W" → ["⌃","⌥","W"]; words stay whole ("Space", "hold Right ⌥" → ["hold", "Right ⌥"]).
    static func split(_ s: String) -> [String] {
        var out: [String] = []
        for word in s.split(separator: " ").map(String.init) {
            if ["or", "·", "then", "hold", "Right"].contains(word) { out.append(word); continue }
            var buf = ""
            for ch in word {
                if "⌘⌥⌃⇧".contains(ch) {
                    if !buf.isEmpty { out.append(buf); buf = "" }
                    out.append(String(ch))
                } else { buf.append(ch) }
            }
            if !buf.isEmpty { out.append(buf) }
        }
        // "Right" + "⌥" read better as one cap.
        var merged: [String] = []
        for k in out {
            if let last = merged.last, last == "Right", k == "⌥" { merged[merged.count - 1] = "Right ⌥" } else { merged.append(k) }
        }
        return merged
    }
}

/// Behind-window vibrancy, the frosted glass macOS uses for sidebars: the desktop shows through, blurred.
struct WindowGlass: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active      // stays glass behind another window, instead of turning into a flat grey
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}
