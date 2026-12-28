import AppKit

/// Someone the user told SquadDive about: friends, family, colleagues.
struct Person: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var name: String
    var relation: String = ""          // "sister", "best friend", "manager"…
    var details: String = ""           // anything the user wants SquadDive to know
    var aliases: [String] = []
    var birthday: String? = nil        // "1994-03-12" or "03-12"
    var phone: String? = nil
    var email: String? = nil
    var handles: [String: String] = [:] // telegram, instagram, x…
    var photos: [String] = []          // file names in the person's folder; the last one is their picture
    var created = Date()
    var updated = Date()
}

extension Person: Kept {
    static var blank: Self { .init(name: "") }
    static var needs: [String] { ["id", "name"] }
}

/// The user's people, stored locally in ~/.squaddive/people (nothing leaves the Mac).
@MainActor
final class People: ObservableObject {
    static let shared = People()
    @Published private(set) var people: [Person] = []
    var dir: URL { Brand.dataDir.appendingPathComponent("people", isDirectory: true) }
    private var file: URL { dir.appendingPathComponent("people.json") }

    func load() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        people = SafeStore.list(file)
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        SafeStore.write(try? enc.encode(people), to: file)
        chmod(file.path, 0o600)
    }

    func folder(_ p: Person) -> URL { dir.appendingPathComponent(p.id, isDirectory: true) }
    func photoURL(_ p: Person, _ name: String) -> URL { folder(p).appendingPathComponent(name) }

    func find(_ q: String) -> Person? {
        let n = q.lowercased().trimmingCharacters(in: .whitespaces)
        return people.first { $0.id == n || $0.name.lowercased() == n || $0.aliases.map { $0.lowercased() }.contains(n) }
            ?? people.first { $0.name.lowercased().hasPrefix(n) }
    }

    @discardableResult
    func upsert(_ p: Person) -> Person {
        var p = p
        p.updated = Date()
        if let i = people.firstIndex(where: { $0.id == p.id }) {
            if people[i].name != p.name { MemoryStore.shared.rename(people[i].name, to: p.name) }
            people[i] = p
        } else { people.append(p) }
        save()
        syncToGraph(p)
        return p
    }

    func remove(_ id: String) {
        guard let p = people.first(where: { $0.id == id }) else { return }
        try? FileManager.default.trashItem(at: folder(p), resultingItemURL: nil)
        people.removeAll { $0.id == id }
        save()
        MemoryStore.shared.forget(p.name)
    }

    /// Mirrors the person into the knowledge graph so every agent's recall finds them.
    private func syncToGraph(_ p: Person) {
        var attrs: [String: Any] = [:]
        if !p.relation.isEmpty { attrs["relation"] = p.relation }
        if let b = p.birthday { attrs["birthday"] = b }
        let me = AgentProfile(id: "people", name: "People", color: "#FFFFFF", icon: "person", role: "")
        var rels: [[String: Any]] = []
        if !p.relation.isEmpty { rels.append(["from": p.name, "relation": "is the user's \(p.relation)", "to": "user", "exclusive": false]) }
        _ = MemoryStore.shared.upsert(entities: [["name": p.name, "type": "person", "summary": [p.relation, p.details].filter { !$0.isEmpty }.joined(separator: " — "),
                                                  "attrs": attrs, "aliases": p.aliases]],
                                      relations: rels, by: me)
    }

    /// Copies an image in as the person's picture. Returns an error, or nil.
    @discardableResult
    func setPhoto(_ id: String, from url: URL) -> String? {
        guard var p = people.first(where: { $0.id == id }) else { return "No such person." }
        guard let img = Self.loadImage(url), let jpeg = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            return "Couldn't read that image."
        }
        let name = "\(Int(Date().timeIntervalSince1970))-\(p.photos.count).jpg"
        do {
            try FileManager.default.createDirectory(at: folder(p), withIntermediateDirectories: true)
            try jpeg.write(to: photoURL(p, name))
        } catch { return error.localizedDescription }
        p.photos.append(name)
        upsert(p)
        return nil
    }

    nonisolated static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// One-line people list for the system prompt.
    var promptSummary: String {
        people.prefix(40).map { p in
            "- \(p.name)\(p.relation.isEmpty ? "" : " (\(p.relation))")\(p.details.isEmpty ? "" : ": \(p.details.replacingOccurrences(of: "\n", with: " ").prefix(140))")"
        }.joined(separator: "\n")
    }

    func describe(_ p: Person) -> String {
        var s = "\(p.name) [\(p.id)]"
        if !p.relation.isEmpty { s += " — \(p.relation)" }
        if !p.aliases.isEmpty { s += "\naka: \(p.aliases.joined(separator: ", "))" }
        if let b = p.birthday { s += "\nbirthday: \(b)" }
        if let v = p.phone { s += "\nphone: \(v)" }
        if let v = p.email { s += "\nemail: \(v)" }
        if !p.handles.isEmpty { s += "\n" + p.handles.map { "\($0): \($1)" }.joined(separator: ", ") }
        if !p.details.isEmpty { s += "\n\(p.details)" }
        return s
    }
}

// MARK: - The `people` tool

extension Tools {
    static var peopleDefinition: [String: Any] {
        tool("people",
             "The user's people — friends, family, colleagues — with what the user told you about them. Use it to know who someone is and how to reach them. Everything stays on this Mac.",
             ["action": ["type": "string", "enum": ["list", "get", "add", "update", "remove"]],
              "name": ["type": "string", "description": "person's name or id"],
              "relation": ["type": "string"], "details": ["type": "string"],
              "append_details": ["type": "string", "description": "add a line to details"],
              "aliases": ["type": "array", "items": ["type": "string"]],
              "birthday": ["type": "string"], "phone": ["type": "string"], "email": ["type": "string"],
              "handles": ["type": "object", "description": "e.g. {\"instagram\": \"@x\"}"],
              "path": ["type": "string", "description": "add/update: an image file to use as their picture"]],
             required: ["action"])
    }

    @MainActor
    static func runPeople(_ input: [String: Any], ctx: ToolContext?) async -> Outcome {
        let ps = People.shared
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "People · \(s.prefix(50))") }
        let name = (input["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch input["action"] as? String ?? "list" {
        case "list":
            let t = ps.people.isEmpty ? "No people yet. The user can add them in Memory › People, or tell you about them." : ps.people.map { ps.describe($0) }.joined(separator: "\n\n")
            return Outcome(content: t, summary: "People · \(ps.people.count)")
        case "get":
            guard let p = ps.find(name) else { return fail("No one called \(name).") }
            return Outcome(content: ps.describe(p), summary: "People · \(p.name)")
        case "add", "update":
            var p = ps.find(name) ?? Person(name: name)
            if input["action"] as? String == "add", name.isEmpty { return fail("Give a name.") }
            if input["action"] as? String == "update", ps.find(name) == nil { return fail("No one called \(name).") }
            if let v = input["relation"] as? String { p.relation = v }
            if let v = input["details"] as? String { p.details = v }
            if let v = input["append_details"] as? String, !v.isEmpty { p.details += (p.details.isEmpty ? "" : "\n") + v }
            if let v = input["aliases"] as? [String] { p.aliases = v }
            if let v = input["birthday"] as? String { p.birthday = v }
            if let v = input["phone"] as? String { p.phone = v }
            if let v = input["email"] as? String { p.email = v }
            if let v = input["handles"] as? [String: Any] { for (k, x) in v { p.handles[k] = "\(x)" } }
            p = ps.upsert(p)
            var msg = "Saved \(p.name)."
            if let path = input["path"] as? String, let err = ps.setPhoto(p.id, from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) { msg += " Picture not set: \(err)" }
            return Outcome(content: msg, summary: "People · saved \(p.name)")
        case "remove":
            guard let p = ps.find(name) else { return fail("No one called \(name).") }
            ps.remove(p.id)
            return Outcome(content: "Removed \(p.name).", summary: "People · removed \(p.name)")
        default:
            return fail("Unknown action.")
        }
    }
}
