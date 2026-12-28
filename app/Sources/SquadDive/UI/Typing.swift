import AppKit

/// Whether the user is in the middle of writing something in one of the app's own windows. Nothing that comes in by itself
/// changes the page or takes the keyboard then: the rest of the sentence would go somewhere else.
@MainActor
final class Typing {
    static let shared = Typing()
    private(set) var last = Date.distantPast
    private var watch: NSObjectProtocol?

    func start() {
        guard watch == nil else { return }
        // Only what is typed says so; text put in by the app doesn't.
        watch = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { if (n.object as? NSText)?.isEditable == true { Typing.shared.last = Date() } }
        }
    }

    /// Half a sentence keeps its place for a while; a box that was sent or emptied doesn't.
    static func isBusy(text: String?, since last: Date, now: Date = Date()) -> Bool {
        text?.isEmpty == false && now.timeIntervalSince(last) < 30
    }

    var isNow: Bool {
        guard NSApp?.isActive == true, let t = NSApp.keyWindow?.firstResponder as? NSText, t.isEditable else { return false }
        return Self.isBusy(text: t.string, since: last)
    }
}
