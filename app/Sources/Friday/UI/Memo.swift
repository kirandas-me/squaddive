import Foundation

/// A small thread-safe memo for pure, repeatable work done while drawing (parsing a message, finding file paths).
/// SwiftUI recomputes `body` often (hover, scrolling, a parent publishing), so results are kept by input.
final class Memo<Value>: @unchecked Sendable {
    private var store: [String: Value] = [:]
    private var order: [String] = []
    private let lock = NSLock()
    private let limit: Int

    init(limit: Int = 300) { self.limit = limit }

    func value(for key: String, _ make: () -> Value) -> Value {
        if let v = lock.withLock({ store[key] }) { return v }
        let v = make()
        lock.withLock {
            if store[key] == nil { order.append(key) }
            store[key] = v
            if order.count > limit { store.removeValue(forKey: order.removeFirst()) }
        }
        return v
    }
}
