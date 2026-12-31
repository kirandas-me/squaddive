import AppKit
import SwiftUI

/// Borderless floating panel that can take keyboard input without activating SquadDive,
/// so the user's app stays "frontmost" (like Spotlight / Raycast).
final class KeyPanel: NSPanel {
    /// macOS offers completions in a panel of its own, which can flash up empty beside the text as the field takes the keyboard.
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        (editor as? NSTextView)?.isAutomaticTextCompletionEnabled = false
        return editor
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Click-through-free, never-focused HUD panel.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Out of the way of an agent's pointer (see `OwnWindows`), whatever else it is asked meanwhile.
    var steppedAside: Bool {
        get { presses.steppedAside }
        set { presses.steppedAside = newValue; super.ignoresMouseEvents = presses.goThrough }
    }
    private var presses = Presses()
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { presses.wanted = newValue; super.ignoresMouseEvents = presses.goThrough }
    }

    /// Whether presses go through a panel: because it was asked to let them, or because it stepped aside for an agent.
    struct Presses {
        var wanted = false, steppedAside = false
        var goThrough: Bool { wanted || steppedAside }
    }
}

enum PanelFactory {
    static func make<P: NSPanel, V: View>(_ type: P.Type, root: V, size: NSSize) -> P {
        let p = P(contentRect: NSRect(origin: .zero, size: size),
                  styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                  backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.animationBehavior = .none
        let host = SizingHostingView(rootView: root)
        // Report the content's natural size, but never let the hosting view resize the window itself: it would keep the
        // window's bottom-left origin, which is what pushed panels into the screen's bottom-left corner.
        host.sizingOptions = [.intrinsicContentSize]
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        p.contentView = host
        return p
    }

    /// Calls `handler` with the content's natural size whenever it changes, so the controller can place the panel.
    @MainActor
    static func onContentSize(_ panel: NSPanel, _ handler: @escaping (CGSize) -> Void) {
        (panel.contentView as? SizeReporting)?.onSizeChange = handler
    }

    /// Keeps a panel fully inside the visible area of the screen it's mostly on.
    static func clamp(_ r: NSRect, margin: CGFloat = 4) -> NSRect {
        let screen = NSScreen.screens.max { $0.frame.intersection(r).area < $1.frame.intersection(r).area } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame.insetBy(dx: margin, dy: margin)
        var out = r
        out.size.width = min(r.width, vf.width); out.size.height = min(r.height, vf.height)
        out.origin.x = min(max(r.minX, vf.minX), vf.maxX - out.width)
        out.origin.y = min(max(r.minY, vf.minY), vf.maxY - out.height)
        return out
    }

    /// Top-center position on the screen with the mouse (where the user's attention is).
    static func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

/// Calls back when the user clicks anywhere outside a panel, so boxes that float over their work close the way menus do.
@MainActor
final class ClickAway {
    private var monitors: [Any] = []

    func watch(_ panel: NSPanel, _ away: @escaping @MainActor () -> Void) {
        stop()
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { _ in Task { @MainActor in away() } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak panel] e in
            if e.window !== panel { Task { @MainActor in away() } }
            return e
        }) { monitors.append(m) }
    }

    func stop() { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
}

@MainActor
protocol SizeReporting: AnyObject { var onSizeChange: ((CGSize) -> Void)? { get set } }

/// NSHostingView that tells its controller when the SwiftUI content's natural size changes.
final class SizingHostingView<V: View>: NSHostingView<V>, SizeReporting {
    var onSizeChange: ((CGSize) -> Void)? { didSet { last = .zero; report() } }
    private var last: CGSize = .zero

    required init(rootView: V) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.report() }
    }

    override func layout() {
        super.layout()
        report()
    }

    func report() {
        let s = fittingSize
        guard s.width > 1, s.height > 1, abs(s.width - last.width) > 0.5 || abs(s.height - last.height) > 0.5 else { return }
        last = s
        onSizeChange?(s)
    }
}

/// Lets SwiftUI content tell its panel how big it wants to be.
struct SizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension View {
    func reportSize(_ onChange: @escaping (CGSize) -> Void) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: SizeKey.self, value: g.size) })
            .onPreferenceChange(SizeKey.self, perform: onChange)
    }
}

extension NSRect { var area: CGFloat { isNull ? 0 : width * height } }
