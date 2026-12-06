import AppKit

/// Hold Right ⌥ to talk, release to send. A quick ⌥+key shortcut cancels, so normal Option shortcuts keep working.
@MainActor
final class PushToTalk {
    var onStart: (() -> Void)?
    var onStop: ((_ submit: Bool) -> Void)?

    private static let rightOption: UInt16 = 61
    private var monitors: [Any] = []
    private var holding = false
    private var active = false
    private var pending: DispatchWorkItem?

    func install() {
        let flags: (NSEvent) -> Void = { [weak self] e in self?.flagsChanged(e) }
        let keys: (NSEvent) -> Void = { [weak self] _ in self?.otherKeyPressed() }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { keys($0); return $0 }) { monitors.append(m) }
    }

    private func flagsChanged(_ e: NSEvent) {
        guard e.keyCode == Self.rightOption else { return }
        let down = e.modifierFlags.contains(.option)
        if down, !holding {
            holding = true
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.holding else { return }
                self.active = true
                self.onStart?()
            }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: w)
        } else if !down, holding {
            holding = false
            pending?.cancel()
            if active { active = false; onStop?(true) }
        }
    }

    private func otherKeyPressed() {
        guard holding else { return }
        pending?.cancel()
        holding = false
        if active { active = false; onStop?(false) }
    }
}
