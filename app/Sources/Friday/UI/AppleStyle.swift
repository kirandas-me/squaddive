import AppKit
import SwiftUI

/// The quiet, Apple-like look used by the Dashboard and the Features page: plain page, flat cards with no borders,
/// large bold titles, one tint per label, and blue text links. Nothing glows.
enum AppleStyle {
    static let cardFill = Palette.card
    static let cardHover = Palette.cardHover
    static let radius: CGFloat = 18
    static let pageWidth: CGFloat = 1160

    static let blue = Color(nsColor: .systemBlue)
    static let green = Color(nsColor: .systemGreen)
    static let orange = Color(nsColor: .systemOrange)
    static let indigo = Color(nsColor: .systemIndigo)
    static let pink = Color(nsColor: .systemPink)
    static let purple = Color(nsColor: .systemPurple)
    static let teal = Color(nsColor: .systemTeal)
    static let red = Color(nsColor: .systemRed)
    static let yellow = Color(nsColor: .systemYellow)
}

extension View {
    /// A flat card: a slightly lighter surface, continuous corners, no stroke.
    func appleCard(radius: CGFloat = AppleStyle.radius, hover: Bool = false) -> some View {
        modifier(AppleCard(radius: radius, hover: hover))
    }
}

/// Flat card. In light mode a white card on the grey page with a whisper of shadow; in dark mode a lighter grey, no shadow.
struct AppleCard: ViewModifier {
    var radius: CGFloat
    var hover: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(hover ? AppleStyle.cardHover : AppleStyle.cardFill)
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.06), radius: 2, y: 1)
        )
    }
}

/// Large page title, the way Apple's own pages open: a quiet eyebrow, a bold headline, a calm sentence.
struct PageTitle: View {
    var eyebrow: String?
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let eyebrow { Text(eyebrow).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary) }
            Text(title).font(.system(size: 38, weight: .bold)).kerning(-0.6).lineLimit(1).minimumScaleFactor(0.7)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(2)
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
                Text(title).font(.system(size: 22, weight: .bold)).kerning(-0.3)
                if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary) }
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
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
                Text(title).font(.system(size: 13, weight: .medium))
                if symbol == nil { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
            }
            .foregroundStyle(tint)
            .underline(hover && symbol == nil, color: tint.opacity(0.6))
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
                    Text(k).font(.system(size: 11)).foregroundStyle(.tertiary).padding(.horizontal, 2)
                } else {
                    Text(k)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .padding(.horizontal, k.count > 1 ? 7 : 0)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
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
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}
