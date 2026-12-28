import Foundation
import os

/// A record in one of SquadDive's files. `blank` fills in what an older file doesn't have, so adding a field to a type never
/// makes yesterday's file unreadable. A record without one of its `needs` is nothing to work with, and is left out.
protocol Kept: Codable {
    static var blank: Self { get }
    static var needs: [String] { get }
}

/// Reads and writes the JSON files the user's things are kept in. One bad record doesn't take the others with it, and nothing
/// that couldn't be read is ever written over: it is put aside first, as `<name>.corrupt-<date>`, and stays there for the user.
enum SafeStore {
    private static let log = Logger(subsystem: Brand.bundleID, category: "store")
    /// Files that couldn't be read or put aside: saving would destroy what is in them.
    private static let held = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    // MARK: Reading

    /// The file as it should be or, if it isn't, what `salvage` can still make of it. Nil when there is no file, or nothing of use in it.
    /// `aside: false` only looks.
    static func load<T: Decodable>(_ url: URL, aside: Bool = true, salvage: (Records) -> T?) -> T? {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            // It may be fine and only out of reach right now, so it is left where it is, and not saved over.
            log.error("can't read \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            if aside { held.withLock { _ = $0.insert(url.path) } }
            return nil
        }
        held.withLock { _ = $0.remove(url.path) }
        if let v = try? decoder.decode(T.self, from: data) { return v }
        let records = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)).map(Records.init)
        let value = records.flatMap(salvage)
        guard aside else { return value }
        if value == nil { putAside(url) }
        // The rest is still good, and the next save writes only that. The whole of it is kept beside it.
        else if let records, records.lost > 0 { putAside(url, copy: data) }
        return value
    }

    static func list<T: Kept>(_ url: URL, aside: Bool = true) -> [T] { load(url, aside: aside) { $0.list() } ?? [] }

    // MARK: Writing

    /// Writes the file in one go. Refused while what is there couldn't be read or put aside.
    @discardableResult
    static func write(_ data: Data?, to url: URL) -> Bool {
        guard let data else { return false }
        guard !held.withLock({ $0.contains(url.path) }) else {
            log.error("not saving over \(url.lastPathComponent, privacy: .public): what is in it couldn't be read")
            return false
        }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    // MARK: Putting aside

    /// Moves a file that can't be used out of the way or, when only part of it is bad, puts a copy beside it.
    static func putAside(_ url: URL, copy data: Data? = nil) {
        let fm = FileManager.default, folder = url.deletingLastPathComponent(), prefix = url.lastPathComponent + ".corrupt-"
        if let data, let before = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
           before.contains(where: { $0.lastPathComponent.hasPrefix(prefix) && (try? Data(contentsOf: $0)) == data }) { return }   // read again before it was saved
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        var to = folder.appendingPathComponent(prefix + f.string(from: Date())), n = 2
        while fm.fileExists(atPath: to.path) { to = folder.appendingPathComponent(prefix + f.string(from: Date()) + "-\(n)"); n += 1 }
        do {
            // Copying keeps the file's own permissions: some of these are for the user's eyes only.
            if data == nil { try fm.moveItem(at: url, to: to) } else { try fm.copyItem(at: url, to: to) }
            log.error("\(url.lastPathComponent, privacy: .public) couldn't be read; kept as \(to.lastPathComponent, privacy: .public)")
        } catch {
            held.withLock { _ = $0.insert(url.path) }
            log.error("couldn't put \(url.lastPathComponent, privacy: .public) aside: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Salvage

    /// A file that doesn't decode as a whole, taken apart record by record.
    final class Records {
        private let root: Any
        /// How many records couldn't be used.
        private(set) var lost = 0

        init(_ root: Any) { self.root = root }

        /// The records in the file, or under one of its keys. Nil when the file isn't of that shape; a missing key is an empty list.
        func list<T: Kept>(_ key: String? = nil) -> [T]? {
            guard let at = at(key) else { return key != nil && root is [String: Any] ? [] : nil }
            guard let all = at as? [Any] else { lost += 1; return key == nil ? nil : [] }
            return all.compactMap { one($0) }
        }

        func map<T: Kept>(_ key: String? = nil) -> [String: T]? {
            guard let all = at(key) as? [String: Any] else { return nil }
            return all.compactMapValues { one($0) }
        }

        /// Maps of maps, such as spending by day and then by agent.
        func maps<T: Kept>() -> [String: [String: T]]? {
            (root as? [String: Any])?.compactMapValues { v -> [String: T]? in
                guard let inner = v as? [String: Any] else { lost += 1; return nil }
                return inner.compactMapValues { one($0) }
            }
        }

        func record<T: Kept>(_ key: String? = nil) -> T? { at(key).flatMap { one($0) } }

        /// A plain value under a key. Nil when it isn't there or isn't one.
        func value<T: Decodable>(_ key: String) -> T? {
            guard let v = at(key) else { return nil }
            if let t: T = Self.decode(v) { return t }
            lost += 1
            return nil
        }

        private func at(_ key: String?) -> Any? {
            guard let key else { return root }
            return (root as? [String: Any])?[key].flatMap { $0 is NSNull ? nil : $0 }
        }

        private func one<T: Kept>(_ any: Any) -> T? {
            if let v: T = Self.decode(any) { return v }
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            if let has = (any as? [String: Any])?.filter({ !($0.value is NSNull) }), T.needs.allSatisfy({ has[$0] != nil }),
               let d = try? enc.encode(T.blank), let blank = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
               let v: T = Self.decode(blank.merging(has) { $1 }) { return v }
            lost += 1
            return nil
        }

        private static func decode<T: Decodable>(_ any: Any) -> T? {
            guard JSONSerialization.isValidJSONObject([any]), let d = try? JSONSerialization.data(withJSONObject: [any]) else { return nil }
            return (try? SafeStore.decoder.decode([T].self, from: d))?.first
        }
    }
}
