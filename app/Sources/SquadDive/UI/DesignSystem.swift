import AppKit
import SwiftUI

// SquadDive's design system.
//
// Calm, neutral surfaces in the style of BoardUI: a quiet page, soft grey "board" cards with 20 pt corners, and white
// "tiles" with a hairline border inside them. Text is medium weight with tight tracking at display sizes; numbers are
// large and medium. One accent (blue) for selection, focus and live work. Amber means "needs you", red means failure,
// green means done. Agent colours are identity marks only: a dot, an avatar ring.
//
// Charts follow EvilCharts (thin rounded bars, duotone or hatched fills, soft glow under lines, monospaced axes).
// Detail panels float as inset sheets over a dimmed page (Kobra's sheet). Motion is short springs, and content that
// swaps cross-fades with a little blur (Transitions.dev) instead of popping.

enum DS {
    // MARK: Colour

    /// The window's page.
    static let page = Color(nsColor: pageNS)
    static let pageNS = NSColor.adaptive(light: NSColor(srgbRed: 0.988, green: 0.988, blue: 0.984, alpha: 1),
                                         dark: NSColor(srgbRed: 0.071, green: 0.071, blue: 0.075, alpha: 1))
    /// The sidebar column: a step down from the page.
    static let rail = Color.adaptive(light: NSColor(srgbRed: 0.957, green: 0.957, blue: 0.950, alpha: 1),
                                     dark: NSColor(srgbRed: 0.090, green: 0.090, blue: 0.094, alpha: 1))
    /// A board: the soft grey card that groups related content.
    static let board = Color.adaptive(light: NSColor(srgbRed: 0.953, green: 0.953, blue: 0.945, alpha: 1),
                                      dark: NSColor(srgbRed: 0.106, green: 0.106, blue: 0.110, alpha: 1))
    static let boardHover = Color.adaptive(light: NSColor(srgbRed: 0.937, green: 0.937, blue: 0.929, alpha: 1),
                                           dark: NSColor(srgbRed: 0.125, green: 0.125, blue: 0.130, alpha: 1))
    /// A tile: the raised surface inside a board (rows, chips, inputs).
    static let tile = Color.adaptive(light: NSColor.white,
                                     dark: NSColor(srgbRed: 0.149, green: 0.149, blue: 0.153, alpha: 1))
    static let tileHover = Color.adaptive(light: NSColor(srgbRed: 0.985, green: 0.985, blue: 0.980, alpha: 1),
                                          dark: NSColor(srgbRed: 0.175, green: 0.175, blue: 0.180, alpha: 1))
    /// A recessed well: code, payloads, tracks behind a thumb.
    static let well = Color.adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0.32))

    /// Hairlines.
    static let line = Color.adaptive(light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.075),
                                     dark: NSColor(white: 1, alpha: 0.075))
    static let lineStrong = Color.adaptive(light: NSColor(white: 0, alpha: 0.13), dark: NSColor(white: 1, alpha: 0.13))

    /// Ink: primary text, labels, and the quiet third tone. The quiet two are see-through, so they keep their contrast on
    /// glass whatever colour comes through it.
    static let ink = Color.adaptive(light: NSColor(srgbRed: 0.067, green: 0.067, blue: 0.075, alpha: 1),
                                    dark: NSColor(srgbRed: 0.957, green: 0.957, blue: 0.949, alpha: 1))
    static let ink2 = Color.adaptive(light: NSColor(srgbRed: 0.02, green: 0.02, blue: 0.05, alpha: 0.62),
                                     dark: NSColor(srgbRed: 0.98, green: 0.98, blue: 1, alpha: 0.64))
    static let ink3 = Color.adaptive(light: NSColor(srgbRed: 0.02, green: 0.02, blue: 0.05, alpha: 0.50),
                                     dark: NSColor(srgbRed: 0.98, green: 0.98, blue: 1, alpha: 0.50))

    /// The one accent.
    static let accent = Color(nsColor: accentNS)
    static let accentNS = NSColor.adaptive(light: NSColor(srgbRed: 0.106, green: 0.420, blue: 0.965, alpha: 1),
                                           dark: NSColor(srgbRed: 0.231, green: 0.553, blue: 1.0, alpha: 1))
    static let accentSoft = Color.adaptive(light: NSColor(srgbRed: 0.106, green: 0.420, blue: 0.965, alpha: 0.12),
                                           dark: NSColor(srgbRed: 0.231, green: 0.553, blue: 1.0, alpha: 0.18))
    static let amber = Color.adaptive(light: NSColor(srgbRed: 0.722, green: 0.373, blue: 0, alpha: 1),
                                      dark: NSColor(srgbRed: 1.0, green: 0.714, blue: 0.251, alpha: 1))
    static let green = Color.adaptive(light: NSColor(srgbRed: 0.086, green: 0.639, blue: 0.290, alpha: 1),
                                      dark: NSColor(srgbRed: 0.290, green: 0.871, blue: 0.502, alpha: 1))
    static let red = Color.adaptive(light: NSColor(srgbRed: 0.863, green: 0.149, blue: 0.149, alpha: 1),
                                    dark: NSColor(srgbRed: 0.973, green: 0.443, blue: 0.443, alpha: 1))

    // MARK: Shape

    static let rBoard: CGFloat = 20
    static let rTile: CGFloat = 12
    static let rControl: CGFloat = 9
    static let rChip: CGFloat = 7

    /// The column width of a reading page.
    static let column: CGFloat = 920
}

// MARK: Type

/// The type scale. Everything is medium or regular; nothing is bold. Display sizes get tight tracking.
enum TextRole {
    case display, title, heading, headline, body, bodyMedium, label, caption, micro, mono, number(CGFloat)

    var font: Font {
        switch self {
        case .display: return .system(size: 32, weight: .medium)
        case .title: return .system(size: 22, weight: .medium)
        case .heading: return .system(size: 16, weight: .medium)
        case .headline: return .system(size: 13.5, weight: .medium)
        case .body: return .system(size: 13)
        case .bodyMedium: return .system(size: 13, weight: .medium)
        case .label: return .system(size: 12.5, weight: .medium)
        case .caption: return .system(size: 11.5, weight: .medium)
        case .micro: return .system(size: 10.5, weight: .medium)
        case .mono: return .system(size: 11.5, design: .monospaced)
        case .number(let s): return .system(size: s, weight: .medium).monospacedDigit()
        }
    }

    var tracking: CGFloat {
        switch self {
        case .display: return -1.0
        case .title: return -0.5
        case .heading: return -0.2
        case .number(let s): return s >= 20 ? -s * 0.03 : 0
        case .micro: return 0.15
        default: return 0
        }
    }

    var color: Color {
        switch self {
        case .label, .caption, .micro: return DS.ink2
        default: return DS.ink
        }
    }
}

extension View {
    /// Applies a role from the type scale: font, tracking and its default ink.
    func text(_ role: TextRole) -> some View {
        font(role.font).tracking(role.tracking).foregroundStyle(role.color)
    }
    /// Same, with a different ink.
    func text(_ role: TextRole, _ ink: Color) -> some View {
        font(role.font).tracking(role.tracking).foregroundStyle(ink)
    }
}

// MARK: Surfaces

extension View {
    /// A board: soft grey, 20 pt corners, no border. Groups related content.
    func board(padding: CGFloat = 16, radius: CGFloat = DS.rBoard, hover: Bool = false) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? DS.boardHover : DS.board))
    }

    /// A tile: white (or raised grey in dark mode) with a hairline border. Sits on a board or on the page.
    func tile(radius: CGFloat = DS.rTile, hover: Bool = false, selected: Bool = false) -> some View {
        modifier(TileSurface(radius: radius, hover: hover, selected: selected))
    }

    /// A recessed well for code and payloads.
    func well(radius: CGFloat = DS.rControl) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(DS.well))
    }
}

struct TileSurface: ViewModifier {
    var radius: CGFloat
    var hover: Bool
    var selected: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(hover ? DS.tileHover : DS.tile)
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.035), radius: 1, y: 1))
            .overlay(shape.strokeBorder(selected ? DS.accent.opacity(0.7) : DS.line, lineWidth: selected ? 1.2 : 1))
    }
}

/// A hairline divider in the system's line colour.
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(DS.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

// MARK: Board card with a header

/// A board with a label row on top (and an optional accessory on the right), the way BoardUI's widgets open.
struct BoardCard<Accessory: View, Content: View>: View {
    var title: String
    var symbol: String? = nil
    var subtitle: String? = nil
    var padding: CGFloat = 16
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).text(.label)
                    if let subtitle, !subtitle.isEmpty { Text(subtitle).text(.caption, DS.ink3).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
        .board(padding: padding)
    }
}

extension BoardCard where Accessory == EmptyView {
    init(title: String, symbol: String? = nil, subtitle: String? = nil, padding: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, symbol: symbol, subtitle: subtitle, padding: padding, accessory: { EmptyView() }, content: content)
    }
}

/// A list of tiles inside a board, BoardUI-style: each row is its own white tile with a small gap.
struct TileList<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    var data: Data
    var spacing: CGFloat = 4
    @ViewBuilder var row: (Data.Element) -> Row

    var body: some View {
        VStack(spacing: spacing) {
            ForEach(data) { item in
                row(item)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tile(radius: 10)
            }
        }
    }
}

// MARK: Stat

/// A big number with a small unit and a label above it. Digits roll when the value changes.
struct Stat: View {
    var label: String
    var value: String
    var unit: String = ""
    var size: CGFloat = 26
    var ink: Color = DS.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).text(.label)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).text(.number(size), ink)
                    .contentTransition(.numericText())
                    .animation(Motion.soft, value: value)
                if !unit.isEmpty { Text(unit).text(.caption) }
            }
        }
    }
}

// MARK: Buttons

enum PillKind { case primary, secondary, ghost, danger, quiet }

/// The app's button. Primary is the accent pill; secondary is a white tile pill; ghost has no fill until hovered.
struct PillButtonStyle: ButtonStyle {
    var kind: PillKind = .secondary
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind, small: small)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let kind: PillKind
        let small: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = Capsule(style: .continuous)
            configuration.label
                .font(.system(size: small ? 11.5 : 12.5, weight: .medium))
                .labelStyle(PillLabelStyle())
                .lineLimit(1)
                .foregroundStyle(fg)
                .padding(.horizontal, small ? 10 : 13)
                .frame(height: small ? 24 : 30)
                .background(shape.fill(bg))
                .overlay(shape.strokeBorder(border, lineWidth: 1))
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(Motion.snap, value: configuration.isPressed)
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }

        private var fg: Color {
            switch kind {
            case .primary: return .white
            case .danger: return DS.red
            case .quiet: return DS.ink2
            default: return DS.ink
            }
        }
        private var bg: Color {
            switch kind {
            case .primary: return hover ? DS.accent.opacity(0.88) : DS.accent
            case .secondary: return hover ? DS.tileHover : DS.tile
            case .ghost, .quiet: return hover ? DS.ink.opacity(0.06) : .clear
            case .danger: return hover ? DS.red.opacity(0.12) : DS.red.opacity(0.07)
            }
        }
        private var border: Color {
            switch kind {
            case .secondary: return DS.lineStrong
            default: return .clear
            }
        }
    }
}

/// Icon and title close together, icon a touch lighter.
struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11, weight: .semibold)).imageScale(.small)
            configuration.title
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static func pill(_ kind: PillKind, small: Bool = false) -> PillButtonStyle { PillButtonStyle(kind: kind, small: small) }
}

/// A round icon-only button: no fill until hovered.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration, size: size, active: active)
    }

    private struct IconBody: View {
        let configuration: Configuration
        let size: CGFloat
        let active: Bool
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(active ? DS.accent : hover ? DS.ink : DS.ink2)
                .frame(width: size, height: size)
                .background(Circle().fill(active ? DS.accentSoft : hover ? DS.ink.opacity(0.07) : .clear))
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .animation(Motion.snap, value: configuration.isPressed)
                .onHover { hover = $0 }
                .animation(.easeOut(duration: 0.12), value: hover)
        }
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { IconButtonStyle() }
    static func icon(_ size: CGFloat, active: Bool = false) -> IconButtonStyle { IconButtonStyle(size: size, active: active) }
}

// MARK: Segmented pill tabs

/// Segmented control with a thumb that slides between options (Freefall's "Dry-run · Background · Drive").
struct PillTabs<T: Hashable>: View {
    @Binding var selection: T
    var options: [(T, String)]
    var small = false
    /// Without the trough behind it, on a surface that is one already.
    var flat = false
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                let on = opt.0 == selection
                Button { withAnimation(Motion.snap) { selection = opt.0 } } label: {
                    Text(opt.1)
                        .font(.system(size: small ? 11.5 : 12.5, weight: .medium))
                        .foregroundStyle(on ? DS.ink : DS.ink2)
                        .lineLimit(1)
                        .padding(.horizontal, small ? 9 : 12)
                        .frame(height: small ? 22 : 26)
                        .background {
                            if on {
                                Capsule(style: .continuous).fill(DS.tile)
                                    .overlay(Capsule(style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                                    .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(flat ? .clear : DS.well))
        .fixedSize()
    }
}

// MARK: Chips, dots, tiles

/// A small capsule label. With `dot`, a status dot leads (Freefall's "● Listening").
struct Chip: View {
    var text: String
    var dot: Color? = nil
    var tint: Color? = nil
    var symbol: String? = nil
    var pulse = false

    var body: some View {
        HStack(spacing: 5) {
            if let dot { StatusDot(color: dot, pulse: pulse, size: 6) }
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(tint ?? DS.ink2)
        .padding(.horizontal, 8).frame(height: 21)
        .background(Capsule(style: .continuous).fill(tint.map { $0.opacity(0.11) } ?? DS.ink.opacity(0.055)))
    }
}

/// A status dot that softly pulses while something is live.
struct StatusDot: View {
    var color: Color
    var pulse = false
    var size: CGFloat = 7
    @State private var on = false

    var body: some View {
        ZStack {
            if pulse {
                Circle().fill(color.opacity(0.35))
                    .frame(width: size, height: size)
                    .scaleEffect(on ? 2.4 : 1).opacity(on ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: on)
            }
            Circle().fill(color).frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .onAppear { if pulse { on = true } }
        .onChange(of: pulse) { _, p in on = p }
    }
}

/// A rounded-square tile holding a symbol, used to lead list rows (Freefall's state list).
struct IconTile: View {
    var symbol: String
    var tint: Color? = nil
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(tint ?? DS.ink2)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(tint.map { $0.opacity(0.12) } ?? DS.tile))
            .overlay(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).strokeBorder(tint == nil ? DS.line : .clear, lineWidth: 1))
    }
}

// MARK: Headers

/// A section header in the two-tone style: a short title in ink, then a quieter sentence that continues it.
struct SectionHeader<Accessory: View>: View {
    var title: String
    var detail: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            (Text(title).foregroundStyle(DS.ink) + Text(detail.map { "  " + $0 } ?? "").foregroundStyle(DS.ink3))
                .font(.system(size: 16, weight: .medium)).tracking(-0.2)
                .lineLimit(2)
            Spacer(minLength: 8)
            accessory()
        }
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(_ title: String, detail: String? = nil) { self.init(title: title, detail: detail) { EmptyView() } }
}

// MARK: Search field

extension Picker {
    /// A choice from a menu, drawn as one of our pills instead of the system's grey pop-up button.
    func pill(_ label: String = "") -> some View {
        HStack(spacing: 10) {
            if !label.isEmpty { Text(label) }
            self.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).font(.system(size: 12.5, weight: .medium)).tint(DS.ink).fixedSize()
                .padding(.leading, 6).padding(.trailing, 4).frame(height: 28)
                .background(Capsule(style: .continuous).fill(DS.tile))
                .overlay(Capsule(style: .continuous).strokeBorder(DS.line, lineWidth: 1))
        }
    }
}

private struct SearchSurface: ViewModifier {
    var onGlass: Bool, focused: Bool
    func body(content: Content) -> some View {
        if onGlass {
            content.background(Capsule(style: .continuous).fill(DS.ink.opacity(0.06)))
                .overlay(Capsule(style: .continuous).strokeBorder(focused ? DS.accent : DS.line, lineWidth: focused ? 1.5 : 1))
        } else { content.tile(radius: DS.rControl, selected: focused) }
    }
}

struct SearchField: View {
    var prompt: String = "Search"
    @Binding var text: String
    var shortcut: String? = nil
    /// In the sidebar the field is pressed into the glass instead of being a tile on it.
    var onGlass = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.ink3)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 12.5)).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(DS.ink3) }
                    .buttonStyle(.plain).transition(.opacity)
            } else if let shortcut {
                Text(shortcut).font(.system(size: 10.5, weight: .medium)).foregroundStyle(DS.ink3)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(DS.ink.opacity(0.06)))
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .modifier(SearchSurface(onGlass: onGlass, focused: focused))
        .animation(.easeOut(duration: 0.12), value: focused)
        // AppKit makes the first text field in a new window first responder; a search box shouldn't grab focus on open.
        .onAppear { DispatchQueue.main.async { focused = false } }
    }
}

// MARK: Empty state

struct EmptyState<Action: View>: View {
    var symbol: String
    var title: String
    var detail: String = ""
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 10) {
            IconTile(symbol: symbol, size: 40)
            Text(title).text(.headline)
            if !detail.isEmpty {
                Text(detail).text(.body, DS.ink2).multilineTextAlignment(.center).frame(maxWidth: 360)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action().padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

extension EmptyState where Action == EmptyView {
    init(symbol: String, title: String, detail: String = "") { self.init(symbol: symbol, title: title, detail: detail) { EmptyView() } }
}

// MARK: Motion

enum Motion {
    /// Controls: quick, no overshoot to speak of.
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.86)
    /// Content and layout.
    static let soft = Animation.spring(response: 0.42, dampingFraction: 0.9)
    /// Things that arrive (toasts, sheets, panels).
    static let arrive = Animation.spring(response: 0.48, dampingFraction: 0.82)
}

/// Opacity plus a little blur and scale: the swap Transitions.dev uses for text and icon state changes.
private struct BlurFade: ViewModifier {
    var on: Bool
    var scale: CGFloat
    func body(content: Content) -> some View {
        content.opacity(on ? 0 : 1).blur(radius: on ? 6 : 0).scaleEffect(on ? scale : 1)
    }
}

extension AnyTransition {
    /// Cross-fade with blur, for swapping text, icons and states.
    static var blurFade: AnyTransition {
        .modifier(active: BlurFade(on: true, scale: 0.97), identity: BlurFade(on: false, scale: 1))
    }
    /// Rises in from just below with blur: toasts, banners, new rows.
    static var rise: AnyTransition {
        .modifier(active: BlurFade(on: true, scale: 0.98), identity: BlurFade(on: false, scale: 1))
            .combined(with: .offset(y: 8))
    }
}

// MARK: Sheet

/// A floating inset sheet over a dimmed page, for detail and editing views (Kobra's sheet).
struct FloatingSheet<Body_: View>: ViewModifier {
    @Binding var isPresented: Bool
    var title: String
    var subtitle: String = ""
    var width: CGFloat = 440
    @ViewBuilder var sheet: () -> Body_

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    Color.black.opacity(0.18)
                        .background(.ultraThinMaterial.opacity(0.35))
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(Motion.arrive) { isPresented = false } }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .trailing) {
                if isPresented {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(title).text(.heading)
                                if !subtitle.isEmpty { Text(subtitle).text(.caption) }
                            }
                            Spacer()
                            Button { withAnimation(Motion.arrive) { isPresented = false } } label: { Image(systemName: "xmark") }
                                .buttonStyle(.icon(26)).keyboardShortcut(.cancelAction)
                        }
                        .padding(18)
                        ScrollView { sheet().padding(.horizontal, 18).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DS.page))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 30, x: -6, y: 10)
                    .padding(10)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(Motion.arrive, value: isPresented)
    }
}

extension View {
    func floatingSheet<S: View>(_ isPresented: Binding<Bool>, title: String, subtitle: String = "", width: CGFloat = 440,
                                @ViewBuilder content: @escaping () -> S) -> some View {
        modifier(FloatingSheet(isPresented: isPresented, title: title, subtitle: subtitle, width: width, sheet: content))
    }
}

// MARK: Charts

/// Diagonal hatching, for the "remaining" part of a bar or an empty segment (EvilCharts' hatched bars).
struct Hatch: View {
    var color: Color = DS.ink.opacity(0.14)
    var spacing: CGFloat = 5
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            ctx.stroke(p, with: .color(color), lineWidth: 1)
        }
    }
}

/// Thin rounded bars with a monospaced axis. `highlight` marks one bar in the accent; the rest are a soft accent tint.
struct BarChart: View {
    var values: [Double]
    var labels: [String] = []
    var highlight: Int? = nil
    var tint: Color = DS.accent
    var height: CGFloat = 110
    @State private var shown = false

    var body: some View {
        let top = max(values.max() ?? 1, 0.0001)
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(values.indices, id: \.self) { i in
                    let h = max(3, CGFloat(values[i] / top) * height)
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(DS.ink.opacity(0.04))
                            .overlay(Hatch(color: DS.ink.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous)))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(i == (highlight ?? values.count - 1)
                                  ? AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(tint.opacity(0.28)))
                            .frame(height: shown ? h : 3)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                }
            }
            if !labels.isEmpty {
                HStack(spacing: 6) {
                    ForEach(labels.indices, id: \.self) { i in
                        Text(labels[i]).font(.system(size: 10, design: .monospaced)).foregroundStyle(DS.ink3).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .onAppear { withAnimation(Motion.soft.delay(0.05)) { shown = true } }
    }
}

/// A line with a soft glow and a gradient area under it (EvilCharts' glowing line).
struct GlowLine: View {
    var values: [Double]
    var tint: Color = DS.accent
    var area = true

    var body: some View {
        GeometryReader { g in
            let pts = points(in: g.size)
            ZStack {
                if area, pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: g.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height))
                    }
                    .fill(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                }
                line(pts).stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)).blur(radius: 5).opacity(0.45)
                line(pts).stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func line(_ pts: [CGPoint]) -> Path {
        Path { p in
            guard let f = pts.first else { return }
            p.move(to: f)
            for i in 1..<max(1, pts.count) {
                let a = pts[i - 1], b = pts[i]
                let m = (a.x + b.x) / 2
                p.addCurve(to: b, control1: CGPoint(x: m, y: a.y), control2: CGPoint(x: m, y: b.y))
            }
        }
    }

    private func points(in s: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let span = max(hi - lo, 0.0001)
        return values.enumerated().map { i, v in
            CGPoint(x: s.width * CGFloat(i) / CGFloat(values.count - 1), y: 3 + (s.height - 6) * (1 - CGFloat((v - lo) / span)))
        }
    }
}

/// A segmented meter: filled segments in the tint, the rest hatched.
struct SegmentMeter: View {
    var fraction: Double
    var segments = 24
    var tint: Color = DS.accent
    var height: CGFloat = 8

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let on = Double(i) < fraction * Double(segments)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(on ? tint : DS.ink.opacity(0.08))
            }
        }
        .frame(height: height)
        .animation(Motion.soft, value: fraction)
    }
}

// MARK: Text fields

/// A text field drawn as a tile: hairline border, a blue ring while focused.
struct TileFieldStyle: TextFieldStyle {
    var height: CGFloat = 30
    func _body(configuration: TextField<Self._Label>) -> some View {
        TileField(configuration: configuration, height: height)
    }

    private struct TileField<Label: View>: View {
        let configuration: Label
        let height: CGFloat
        @FocusState private var focused: Bool
        var body: some View {
            configuration
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
                .padding(.horizontal, 10)
                .frame(minHeight: height)
                .tile(radius: DS.rControl, selected: focused)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

extension TextFieldStyle where Self == TileFieldStyle {
    static var tile: TileFieldStyle { TileFieldStyle() }
}
