import AppKit
import SwiftUI

// What is on the screen while agents are carried: their face under the pointer, the outline of what would take them, and one line
// about ⇧ at the bottom.

final class GhostModel: ObservableObject {
    @Published var grouping = false
    @Published var target: DropTarget?
    /// What letting go would do, when that isn't a target: "Group with Juno".
    @Published var label: String?
}

/// The faces that travel with the pointer, and under them the name of what they are over.
struct Carried: View {
    static let size = NSSize(width: 340, height: 170)
    let members: [AgentProfile]
    @ObservedObject var model: GhostModel
    @State private var up = false

    var body: some View {
        let text = model.grouping ? nil : model.label ?? model.target?.name
        VStack(spacing: 8) {
            HStack(spacing: -13) {
                ForEach(members) { a in
                    AgentAvatar(agent: a, size: 50).background(Circle().fill(.white).padding(-3))
                }
            }
            .scaleEffect(up ? 1 : 0.84)
            if let text {
                Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260).fixedSize()
                    .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 5)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.accent))
                    .id(text)
                    .transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(up ? 0.35 : 0), radius: 10, y: 8)
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { withAnimation(Motion.hover) { up = true } }
    }
}

final class HighlightModel: ObservableObject {
    @Published var tint: Color = DS.accent
    @Published var radius: CGFloat = 16
    /// A file or folder rather than a window.
    @Published var item = false
    @Published var visible = false
}

/// The outline of what would take the agents: round a window, or behind a file or folder.
struct TargetHighlight: View {
    static let margin: CGFloat = 10
    @ObservedObject var model: HighlightModel
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.radius, style: .continuous)
        Group {
            if model.item { shape.fill(DS.accentSoft).overlay(shape.strokeBorder(model.tint, lineWidth: 2)) }
            else {
                shape.inset(by: -7).strokeBorder(DS.accentSoft, lineWidth: 7)
                    .overlay(shape.inset(by: -2.5).strokeBorder(model.tint, lineWidth: 2.5))
            }
        }
        .padding(Self.margin)
        .opacity(model.visible ? 1 : 0)
    }
}

/// What the line at the bottom says while an agent is carried.
@MainActor enum DragHint {
    static func text(grouping: Bool, name: String, tray: [String]) -> String {
        !grouping ? "Hold to bring more than one" : tray.isEmpty ? "Let go here, then bring another" : tray.contains(name) ? "\(name) is already here" : "Let go to add \(name) to \(GroupChats.list(tray))"
    }
}

/// The ⇧ key and what it does, at the bottom of the screen.
@MainActor
final class HintBar: ObservableObject {
    @Published var text = ""
    @Published var down = false
    @Published var visible = false
    private var panel: HUDPanel?

    func show(_ text: String, down: Bool, near m: NSPoint) {
        if self.text != text { self.text = text }
        if self.down != down { withAnimation(.easeOut(duration: 0.15)) { self.down = down } }
        guard !visible else { return }
        let p = panel ?? {
            let p = PanelFactory.make(HUDPanel.self, root: HintBarView(model: self), size: NSSize(width: 300, height: 90))
            p.ignoresMouseEvents = true
            PanelFactory.onContentSize(p) { [weak self] _ in self?.place() }
            panel = p
            return p
        }()
        screen = NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main
        place()
        p.orderFrontRegardless()
        withAnimation(down ? nil : Motion.curve(0.25, 1.2, 0.4, 1, 0.35)) { visible = true }
    }

    func hide() {
        guard visible else { return }
        withAnimation(.easeOut(duration: 0.15)) { visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in if self?.visible == false { self?.panel?.orderOut(nil) } }
    }

    private var screen: NSScreen?
    var frame: NSRect { panel?.frame ?? .zero }
    private func place() {
        guard let p = panel, let vf = screen?.visibleFrame, let s = p.contentView?.fittingSize else { return }
        p.setFrame(NSRect(x: vf.midX - s.width / 2, y: vf.minY + 40 - HintBarView.margin, width: s.width, height: s.height), display: true)
    }
}

private struct HintBarView: View {
    static let margin: CGFloat = 26
    @ObservedObject var model: HintBar
    var body: some View {
        HStack(spacing: 11) {
            Text("⇧").font(.system(size: 15, weight: .semibold)).foregroundStyle(model.down ? .white : DS.ink)
                .frame(width: 32, height: 29)
                .background {
                    let key = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    if model.down { key.fill(DS.accent) }
                    else { key.fill(DS.lineStrong).offset(y: 2); key.fill(DS.tile); key.strokeBorder(DS.lineStrong, lineWidth: 0.5) }
                }
                .offset(y: model.down ? 2 : 0)
            Text(model.text).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink).lineLimit(1).fixedSize()
        }
        .padding(.leading, 9).padding(.trailing, 20).frame(height: 46)
        .glass(Capsule(style: .continuous))
        .modifier(FromBelow(shown: model.visible))
        .padding(Self.margin)
        .fixedSize()
    }
}

/// Notes and bars at the bottom of the screen rise into place, and only fade when they go.
struct FromBelow: ViewModifier {
    var shown: Bool
    func body(content: Content) -> some View {
        let still = shown || !Motion.allowed
        content.scaleEffect(still ? 1 : 0.9).offset(y: still ? 0 : 22).opacity(shown ? 1 : 0)
    }
}

/// Panels open out of the thing that opened them.
struct PanelPop: ViewModifier {
    var shown: Bool
    var anchor: UnitPoint = .leading
    func body(content: Content) -> some View {
        let still = shown || !Motion.allowed
        content.scaleEffect(x: still ? 1 : 0.3, y: still ? 1 : 0.5, anchor: anchor).opacity(shown ? 1 : 0)
    }
}

/// The icon of what agents were given: the app a window belongs to, or a file or folder.
struct TargetIcon: View {
    let target: DropTarget
    var size: CGFloat = 16
    var body: some View {
        if let app = target.appIcon {
            Image(nsImage: app).resizable().interpolation(.high).frame(width: size * 1.12, height: size * 1.12).frame(width: size, height: size)
        } else {
            LineIcon(target.isFolder ? .folder : .doc, size: size - 1)
        }
    }
}

extension DropTarget {
    /// What people call it: the file, the folder, the site or the window's title.
    var name: String {
        switch kind {
        case .folder, .file, .desktop, .dropped: return shortLabel
        case .web: return title.isEmpty ? shortLabel : title
        case .app: return title.isEmpty ? appName : title
        }
    }

    var isFolder: Bool { kind == .folder || kind == .desktop || symbol == "folder.fill" }

    /// The icon of the app whose window it is.
    var appIcon: NSImage? {
        guard kind == .app || kind == .web, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: app.path)
    }
}

/// One soft ring where agents land.
enum Ripple {
    @MainActor
    static func play(at p: NSPoint, tint: NSColor) {
        let size: CGFloat = 140
        let panel = PanelFactory.make(HUDPanel.self, root: RippleView(tint: Color(nsColor: tint.carryingWhite), size: size), size: NSSize(width: size, height: size))
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.setFrameOrigin(NSPoint(x: p.x - size / 2, y: p.y - size / 2))
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { panel.orderOut(nil) }
    }
}

struct RippleView: View {
    var tint: Color
    var size: CGFloat
    @State private var go = false
    var body: some View {
        Circle().fill(tint.opacity(0.16)).overlay(Circle().strokeBorder(tint, lineWidth: 2))
            .scaleEffect(go ? 1 : 0.2).opacity(go ? 0 : 1)
            .frame(width: size, height: size)
            .onAppear { withAnimation(.easeOut(duration: 0.5)) { go = true } }
    }
}
