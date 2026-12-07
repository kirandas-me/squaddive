import AppKit
import AVFoundation
import Vision

/// Someone the user told Friday about: friends, family, colleagues. Recognised by face from photos the user provides.
struct Person: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var name: String
    var relation: String = ""          // "sister", "best friend", "manager"…
    var details: String = ""           // anything the user wants Friday to know
    var aliases: [String] = []
    var birthday: String? = nil        // "1994-03-12" or "03-12"
    var phone: String? = nil
    var email: String? = nil
    var handles: [String: String] = [:] // telegram, instagram, x…
    var photos: [String] = []          // file names in the person's folder
    var faces: [Data] = []             // archived face feature prints, one per usable photo
    var created = Date()
    var updated = Date()
}

/// The user's people, stored locally in ~/.friday/people (photos and face prints never leave the Mac).
@MainActor
final class People: ObservableObject {
    static let shared = People()
    @Published private(set) var people: [Person] = []
    var dir: URL { Brand.dataDir.appendingPathComponent("people", isDirectory: true) }
    private var file: URL { dir.appendingPathComponent("people.json") }

    func load() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: file), let p = try? dec.decode([Person].self, from: d) { people = p }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        try? enc.encode(people).write(to: file, options: .atomic)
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
        if let i = people.firstIndex(where: { $0.id == p.id }) { people[i] = p } else { people.append(p) }
        save()
        syncToGraph(p)
        return p
    }

    func remove(_ id: String) {
        guard let p = people.first(where: { $0.id == id }) else { return }
        try? FileManager.default.trashItem(at: folder(p), resultingItemURL: nil)
        people.removeAll { $0.id == id }
        save()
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

    // MARK: Faces

    /// Adds a photo of `person`: copies it in and learns their face. Returns a message.
    func addPhoto(_ id: String, from url: URL) async -> String {
        guard var p = people.first(where: { $0.id == id }) else { return "No such person." }
        guard let img = Self.loadImage(url) else { return "Couldn't read that image." }
        let faces = await Self.faces(in: img)
        guard !faces.isEmpty else { return "No face found in \(url.lastPathComponent)." }
        // With several faces, keep the largest (the photo is "of" this person).
        let best = faces.max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }!
        guard let print = best.print, let data = try? NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true) else {
            return "Couldn't read the face in \(url.lastPathComponent)."
        }
        try? FileManager.default.createDirectory(at: folder(p), withIntermediateDirectories: true)
        let name = "\(Int(Date().timeIntervalSince1970))-\(p.photos.count).jpg"
        if let jpeg = NSBitmapImageRep(cgImage: best.crop ?? img).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            try? jpeg.write(to: photoURL(p, name))
            p.photos.append(name)
        }
        p.faces.append(data)
        upsert(p)
        return "Learned \(p.name)'s face from \(url.lastPathComponent)\(faces.count > 1 ? " (used the largest of \(faces.count) faces)" : "") — \(p.faces.count) photo\(p.faces.count == 1 ? "" : "s") now."
    }

    struct Match { let box: CGRect; let person: Person?; let distance: Float; let confidence: String }

    /// Finds faces in an image and matches each against known people.
    func identify(_ img: CGImage) async -> [Match] {
        let faces = await Self.faces(in: img)
        let known: [(Person, [VNFeaturePrintObservation])] = people.compactMap { p in
            let prints = p.faces.compactMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0) }
            return prints.isEmpty ? nil : (p, prints)
        }
        return faces.map { f in
            guard let fp = f.print else { return Match(box: f.box, person: nil, distance: .infinity, confidence: "unreadable") }
            var scored: [(Person, Float)] = []
            for (p, prints) in known {
                let ds = prints.compactMap { k -> Float? in var d: Float = 0; return (try? fp.computeDistance(&d, to: k)) != nil ? d : nil }
                if let m = ds.min() { scored.append((p, m)) }
            }
            scored.sort { $0.1 < $1.1 }
            guard let top = scored.first else { return Match(box: f.box, person: nil, distance: .infinity, confidence: "no one known") }
            let gap = scored.count > 1 ? scored[1].1 - top.1 : 1
            // Feature prints aren't a dedicated face-ID model, so be explicit about certainty.
            let conf: String
            if top.1 < 0.45 && gap > 0.08 { conf = "high" }
            else if top.1 < 0.6 && gap > 0.04 { conf = "medium" }
            else if top.1 < 0.75 { conf = "low" }
            else { return Match(box: f.box, person: nil, distance: top.1, confidence: "unknown face") }
            return Match(box: f.box, person: top.0, distance: top.1, confidence: conf)
        }
    }

    struct Face { let box: CGRect; let crop: CGImage?; let print: VNFeaturePrintObservation? }

    /// Detects faces (Vision) and computes a feature print for each, on a padded crop.
    nonisolated static func faces(in img: CGImage) async -> [Face] {
        await Task.detached(priority: .userInitiated) {
            let req = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
            let W = CGFloat(img.width), H = CGFloat(img.height)
            return (req.results ?? []).filter { $0.boundingBox.width * W >= 40 }.map { o in
                let b = o.boundingBox
                // Vision boxes are normalised with a bottom-left origin; pad 25% around the face.
                var r = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
                r = r.insetBy(dx: -r.width * 0.25, dy: -r.height * 0.25).intersection(CGRect(x: 0, y: 0, width: W, height: H))
                let crop = img.cropping(to: r.integral)
                var print: VNFeaturePrintObservation?
                if let crop {
                    let fpReq = VNGenerateImageFeaturePrintRequest()
                    fpReq.imageCropAndScaleOption = .scaleFill
                    try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([fpReq])
                    print = fpReq.results?.first
                }
                return Face(box: b, crop: crop, print: print)
            }
        }.value
    }

    nonisolated static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2400,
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
        s += "\n\(p.faces.count) face photo\(p.faces.count == 1 ? "" : "s")"
        return s
    }
}

/// Grabs one frame from the Mac's camera.
enum Camera {
    static func snap() async throws -> CGImage {
        let ok = await AVCaptureDevice.requestAccess(for: .video)
        guard ok else { throw NSError(domain: "Friday", code: 1, userInfo: [NSLocalizedDescriptionKey: "Camera access is off for Friday (System Settings › Privacy & Security › Camera)."]) }
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else {
            throw NSError(domain: "Friday", code: 2, userInfo: [NSLocalizedDescriptionKey: "No camera found."])
        }
        let session = AVCaptureSession()
        session.sessionPreset = .high
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        guard session.canAddInput(input), session.canAddOutput(output) else { throw NSError(domain: "Friday", code: 3, userInfo: [NSLocalizedDescriptionKey: "Camera busy."]) }
        session.addInput(input); session.addOutput(output)
        let grabber = FrameGrabber()
        output.setSampleBufferDelegate(grabber, queue: grabber.queue)
        session.startRunning()
        defer { session.stopRunning() }
        return try await grabber.frame()
    }

    private final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "friday.camera")
        private var cont: CheckedContinuation<CGImage, Error>?
        private var frames = 0

        func frame() async throws -> CGImage {
            try await withCheckedThrowingContinuation { c in
                queue.async {
                    self.cont = c
                    self.queue.asyncAfter(deadline: .now() + 6) {
                        self.cont?.resume(throwing: NSError(domain: "Friday", code: 4, userInfo: [NSLocalizedDescriptionKey: "Camera timed out."])); self.cont = nil
                    }
                }
            }
        }

        func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
            frames += 1
            // Skip the first frames while exposure settles.
            guard frames > 8, let c = cont, let px = CMSampleBufferGetImageBuffer(sb) else { return }
            let ci = CIImage(cvPixelBuffer: px)
            guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { return }
            cont = nil
            c.resume(returning: cg)
        }
    }
}

// MARK: - The `people` tool

extension Tools {
    static var peopleDefinition: [String: Any] {
        tool("people",
             "The user's people — friends, family, colleagues — with what the user told you about them, and face recognition from photos the user provided. Use it to know who someone is (\"my sister\", \"Arjun\"), and to recognise who's in a photo, on screen (e.g. a video call) or in front of the camera. Actions: list, get, add, update, remove, add_photo (learn a face from an image file), identify (source: a file path, \"screen\" or \"camera\"). Everything stays on this Mac. Never guess identities beyond the confidence it returns.",
             ["action": ["type": "string", "enum": ["list", "get", "add", "update", "remove", "add_photo", "identify"]],
              "name": ["type": "string", "description": "person's name or id"],
              "relation": ["type": "string"], "details": ["type": "string"],
              "append_details": ["type": "string", "description": "add a line to details"],
              "aliases": ["type": "array", "items": ["type": "string"]],
              "birthday": ["type": "string"], "phone": ["type": "string"], "email": ["type": "string"],
              "handles": ["type": "object", "description": "e.g. {\"instagram\": \"@x\"}"],
              "path": ["type": "string", "description": "image path for add_photo / identify"],
              "source": ["type": "string", "description": "identify: \"screen\", \"camera\" or omit to use `path`"]],
             required: ["action"])
    }

    @MainActor
    static func runPeople(_ input: [String: Any], ctx: ToolContext?) async -> Outcome {
        let ps = People.shared
        func fail(_ s: String) -> Outcome { Outcome(content: s, isError: true, summary: "People · \(s.prefix(50))") }
        let name = (input["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch input["action"] as? String ?? "list" {
        case "list":
            let t = ps.people.isEmpty ? "No people yet. The user can add them on the People page, or tell you about them." : ps.people.map { ps.describe($0) }.joined(separator: "\n\n")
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
            if let path = input["path"] as? String { msg += " " + (await ps.addPhoto(p.id, from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))) }
            return Outcome(content: msg, summary: "People · saved \(p.name)")
        case "remove":
            guard let p = ps.find(name) else { return fail("No one called \(name).") }
            ps.remove(p.id)
            return Outcome(content: "Removed \(p.name).", summary: "People · removed \(p.name)")
        case "add_photo":
            guard let p = ps.find(name) else { return fail("No one called \(name) — add them first.") }
            guard let path = input["path"] as? String else { return fail("Give path.") }
            let r = await ps.addPhoto(p.id, from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            return Outcome(content: r, isError: !r.hasPrefix("Learned"), summary: "People · \(p.name) photo")
        case "identify":
            let img: CGImage
            let src = (input["source"] as? String ?? "").lowercased()
            do {
                if src == "camera" { img = try await Camera.snap() }
                else if src == "screen" {
                    let shot = try await Screen.capture()
                    guard let d = Data(base64Encoded: shot.jpegBase64), let rep = NSBitmapImageRep(data: d), let cg = rep.cgImage else { return fail("Couldn't read the screen.") }
                    img = cg
                } else {
                    guard let path = input["path"] as? String, let cg = People.loadImage(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) else { return fail("Give a readable image path, or source \"screen\"/\"camera\".") }
                    img = cg
                }
            } catch { return fail(error.localizedDescription) }
            let matches = await ps.identify(img)
            guard !matches.isEmpty else { return Outcome(content: "No faces found.", summary: "Identify · no faces") }
            let lines = matches.enumerated().map { i, m -> String in
                let pos = m.box.midX < 0.33 ? "left" : m.box.midX > 0.66 ? "right" : "centre"
                if let p = m.person {
                    return "Face \(i + 1) (\(pos)): \(p.name)\(p.relation.isEmpty ? "" : " — \(p.relation)") · confidence \(m.confidence) (distance \(String(format: "%.2f", m.distance)))"
                }
                return "Face \(i + 1) (\(pos)): \(m.confidence)"
            }
            let names = matches.compactMap { $0.person?.name }
            return Outcome(content: lines.joined(separator: "\n") + (ps.people.allSatisfy { $0.faces.isEmpty } ? "\n(No face photos added yet — the user can add them on the People page.)" : ""),
                           summary: "Identify · \(names.isEmpty ? "\(matches.count) unknown" : names.joined(separator: ", "))")
        default:
            return fail("Unknown action.")
        }
    }
}
