// A small app for `bench.py` to put agents in front of. It writes every saved order to a file, so what an agent did on
// screen can be checked without asking the agent. Usage: Orders <state file> <window title> <x> [badge text]
import AppKit

let args = CommandLine.arguments
let state = URL(fileURLWithPath: args[1])

/// Text that is only drawn: nothing in the accessibility tree says what it is, so an agent has to look.
final class Badge: NSView {
    let text: String
    init(_ text: String) { self.text = text; super.init(frame: .zero); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 260, height: 70) }
    override func draw(_ r: NSRect) {
        NSColor.systemIndigo.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        text.draw(at: NSPoint(x: 20, y: 18), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 28, weight: .bold), .foregroundColor: NSColor.white])
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
    let customer = NSTextField(), quantity = NSTextField(), size = NSPopUpButton(), gift = NSButton(checkboxWithTitle: "Gift wrap", target: nil, action: nil)
    let status = NSTextField(labelWithString: "No orders yet"), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
    var saved = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        size.addItems(withTitles: ["Small", "Medium", "Large"])
        for (f, name) in [(customer, "Customer"), (quantity, "Quantity")] { f.placeholderString = name; f.setAccessibilityLabel(name); f.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        size.setAccessibilityLabel("Size")
        let save = NSButton(title: "Save order", target: self, action: #selector(add))
        var views: [NSView] = [customer, quantity, size, gift, save, status]
        if args.count > 4 { views.insert(Badge(args[4]), at: 0) }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 30, bottom: 20, right: 30)
        window.contentView = stack; window.title = args[2]
        window.setContentSize(stack.fittingSize)
        window.setFrameTopLeftPoint(NSPoint(x: Double(args[3]) ?? 60, y: (NSScreen.main?.visibleFrame.maxY ?? 800) - 60))
        window.orderFrontRegardless()
    }

    @objc func add() {
        let order: [String: Any] = ["customer": customer.stringValue, "quantity": quantity.stringValue, "size": size.titleOfSelectedItem ?? "", "gift": gift.state == .on]
        guard let line = try? JSONSerialization.data(withJSONObject: order, options: .sortedKeys) else { return }
        let old = (try? Data(contentsOf: state)) ?? Data()
        try? (old + line + Data("\n".utf8)).write(to: state, options: .atomic)
        saved += 1; status.stringValue = "\(saved) saved"
        customer.stringValue = ""; quantity.stringValue = ""; size.selectItem(at: 0); gift.state = .off
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = App()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
