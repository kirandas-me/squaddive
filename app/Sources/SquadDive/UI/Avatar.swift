import AppKit
import SwiftUI

/// An agent's face: its avatar image or animated GIF when set, otherwise its letter in pixels, which turns into the orb while
/// it works. An arc circles it then too.
struct AgentAvatar: View {
    let agent: AgentProfile
    var phase: AgentSession.Phase = .idle
    var size: CGFloat = 30
    var colored: Bool = true
    /// The dock's livelier face: see `AgentMonogram.orbMotion`.
    var orbMotion: Bool = false

    var body: some View {
        if let path = agent.avatar, FileManager.default.fileExists(atPath: path) {
            let busy = phase == .thinking || phase == .acting || phase == .awaitingApproval
            AnimatedImage(path: path)
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .overlay(WorkArc(active: busy, tint: phase == .awaitingApproval ? DS.amber : agent.face, width: size >= 32 ? 2 : 1.4, gap: size >= 32 ? 4 : 2.2))
        } else if size <= 64 {
            AgentMonogram(agent: agent, phase: phase, size: size, orbMotion: orbMotion)
        } else {
            SquadDiveOrb(phase: phase, size: size, tint: agent.tint, colored: colored)
        }
    }
}

extension NSColor {
    /// This colour, darkened just enough that a white letter on it is easy to read (contrast 3:1).
    var carryingWhite: NSColor {
        guard let c = usingColorSpace(.sRGB) else { return self }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // Pale colours need body before depth, or they turn grey on the way down.
        if s > 0.15 { s = max(s, 0.62) }
        var out = NSColor(hue: h, saturation: s, brightness: b, alpha: 1)
        while b > 0.3 {
            out = NSColor(hue: h, saturation: s, brightness: b, alpha: 1).usingColorSpace(.sRGB) ?? out
            let l = 0.2126 * linear(out.redComponent) + 0.7152 * linear(out.greenComponent) + 0.0722 * linear(out.blueComponent)
            if 1.05 / (l + 0.05) >= 3 { break }
            b -= 0.02
        }
        return out
    }

    /// This colour, lightened just enough to be easy to read on black (contrast 5:1).
    var glowingOnBlack: NSColor {
        guard let c = usingColorSpace(.sRGB) else { return self }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var mix: CGFloat = 0
        while mix < 1 {
            let r = c.redComponent + (1 - c.redComponent) * mix, g = c.greenComponent + (1 - c.greenComponent) * mix, b = c.blueComponent + (1 - c.blueComponent) * mix
            if (0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) + 0.05) / 0.06 >= 5 { return NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
            mix += 0.02
        }
        return .white
    }
}

/// Black and silver, like the logo. Everyone wears it at rest, so colour always means that someone is working or needs you.
enum Silver {
    static let disc = LinearGradient(colors: [Color(white: 0.20), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
    static let rim = LinearGradient(colors: [Color(white: 0.92), Color(white: 0.45), Color(white: 0.70)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let letter = LinearGradient(colors: [.white, Color(white: 0.74)], startPoint: .top, endPoint: .bottom)
    /// Glass on its way from someone who is not working.
    static let glass = Color(white: 0.72)
}

/// An agent's face: its initial in silver pixels on a black disc. While it works the pixels take its colour, the same as its
/// cursor's, and fly apart into the orb; they come back when it is done. Waiting for an answer shows the letter, still lit, so you
/// see who is asking.
struct AgentMonogram: View {
    let agent: AgentProfile
    var phase: AgentSession.Phase = .idle
    var size: CGFloat = 20
    /// Add a glow while working, and a small wave through the letter now and then (the dock).
    var orbMotion: Bool = false

    private var form: FaceForm {
        switch phase {
        case .thinking: return .orb(.solving)
        case .acting: return .orb(.working)
        default: return .letter(agent.name.uppercased().first ?? "?")
        }
    }

    var body: some View {
        let busy = phase == .thinking || phase == .acting || phase == .awaitingApproval
        let live = phase == .awaitingApproval ? DS.amber : agent.face
        ZStack {
            Circle().fill(Silver.disc)
                .overlay(Circle().strokeBorder(Silver.rim, lineWidth: size >= 32 ? 1 : 0.75))
            ZStack {
                Rectangle().fill(Silver.letter)
                Rectangle().fill(agent.lit).opacity(busy ? 1 : 0)
            }
            .mask { PixelFaceView(form: form, size: size, lively: orbMotion) }
            WorkArc(active: busy, tint: live, width: size >= 32 ? 2 : 1.4, gap: size >= 32 ? 4 : 2.2)
        }
        .frame(width: size, height: size)
        .background {
            if busy && orbMotion {
                Circle().fill(live.opacity(0.45)).padding(-size * 0.08).blur(radius: size * 0.2).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: phase)
    }
}

/// A short arc with a fading tail that circles whoever is working.
struct WorkArc: View {
    var active: Bool
    var tint: Color
    var width: CGFloat = 2
    var gap: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if active {
            TimelineView(.animation(paused: still)) { ctx in
                Circle()
                    .trim(from: 0, to: 0.6)
                    .stroke(AngularGradient(colors: [tint.opacity(0), tint], center: .center, startAngle: .degrees(0), endAngle: .degrees(216)),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees((ctx.date.timeIntervalSinceReferenceDate * 240).truncatingRemainder(dividingBy: 360)))
                    .padding(-gap)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

/// Faces side by side, overlapping. `fanned` spreads them out so each one can be pointed at.
struct AvatarStack: View {
    let members: [AgentProfile]
    var size: CGFloat = 30
    var fanned = false
    /// The surface behind, which shows as a thin gap between the faces.
    var surface: Color = DS.tile
    var phase: (AgentProfile) -> AgentSession.Phase = { _ in .idle }

    var body: some View {
        HStack(spacing: fanned ? 4 : -size * 0.13) {
            ForEach(Array(members.enumerated()), id: \.element.id) { i, a in
                AgentAvatar(agent: a, phase: phase(a), size: size)
                    .background(Circle().fill(surface).padding(-max(1.5, size / 16)))
                    .zIndex(Double(members.count - i))
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }
}

/// Shows an image (GIFs animate) filling a square, cropped to the center.
struct AnimatedImage: NSViewRepresentable {
    let path: String
    func makeNSView(context: Context) -> FillImageView { FillImageView() }
    func updateNSView(_ v: FillImageView, context: Context) { v.setPath(path) }

    final class FillImageView: NSView {
        private let iv = NSImageView()
        private var path = ""
        private static var cache: [String: NSImage] = [:]
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true; layer?.masksToBounds = true
            iv.imageScaling = .scaleAxesIndependently
            iv.animates = true
            iv.canDrawSubviewsIntoLayer = true
            addSubview(iv)
        }
        required init?(coder: NSCoder) { fatalError() }
        func setPath(_ p: String) {
            guard p != path else { return }
            path = p
            let mtime = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = "\(p)#\(mtime)"
            if Self.cache[key] == nil { Self.cache[key] = NSImage(contentsOfFile: p) }
            iv.image = Self.cache[key]
            needsLayout = true
        }
        override func layout() {
            super.layout()
            guard let img = iv.image, img.size.width > 0, img.size.height > 0 else { iv.frame = bounds; return }
            // Aspect-fill: scale the shorter side to the bounds and center.
            let s = max(bounds.width / img.size.width, bounds.height / img.size.height)
            let w = img.size.width * s, h = img.size.height * s
            iv.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        }
    }
}

extension Crew {
    /// Copies an image or GIF into the agent's folder and uses it as their avatar. Returns an error message on failure.
    @discardableResult
    func setAvatar(_ id: String, from source: String?) -> String? {
        guard var a = agents.first(where: { $0.id == id }) else { return "No agent \(id)." }
        guard !a.id.hasPrefix("plugin-") else { return "Plugin agents can't change their avatar." }
        let folder = dir.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("avatar.") {
            try? fm.removeItem(at: f)
        }
        if let source, !source.isEmpty {
            let src = URL(fileURLWithPath: (source as NSString).expandingTildeInPath)
            let ext = src.pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff"].contains(ext) else { return "Use a PNG, JPEG, GIF, HEIC or WebP image." }
            guard NSImage(contentsOf: src) != nil else { return "That file isn't a readable image." }
            let dest = folder.appendingPathComponent("avatar.\(ext)")
            do { try fm.copyItem(at: src, to: dest) } catch { return error.localizedDescription }
            a.avatar = dest.path
        } else {
            a.avatar = nil
        }
        save(a); load()
        return nil
    }

    /// Asks the chief to design an avatar from a description, then set it.
    func generateAvatar(for agent: AgentProfile, description: String) {
        let brief = """
        Design a new avatar for the agent "\(agent.name)" (role: \(agent.role); theme color \(agent.color)). The user's request: \(description.isEmpty ? "something that fits their personality" : description)
        Make a square image at least 512×512 — an animated GIF if the request asks for motion, otherwise a PNG. Use any image-generation tool or MCP server you have; \
        otherwise draw it yourself with code (e.g. an SVG or HTML/CSS scene rendered to PNG with the agent browser's browser_screenshot, or Python). \
        Keep it clean and iconic so it reads at 24px. Save it under \(Brand.dataPath)/scratch/avatars/, show it in the canvas, then call set_avatar with agent "\(agent.name)" and the file path.
        """
        session(for: chief).run(brief, origin: "Avatar", keepThread: false)
    }
}

extension Tools {
    static func avatarDefinitions() -> [[String: Any]] {
        [tool("set_avatar",
              "Set an agent's avatar (shown in the dock, chat and HUD instead of its letter) from an image or animated GIF file. Use when the user asks to change how an agent looks — generate or find the image first. path empty = back to its letter.",
              ["agent": ["type": "string", "description": "agent name; defaults to you"], "path": ["type": "string"]], required: ["path"])]
    }

    @MainActor
    static func runSetAvatar(_ input: [String: Any], ctx: ToolContext) -> Outcome {
        let who = (input["agent"] as? String).flatMap { Crew.shared.agent(named: $0) } ?? Crew.shared.agents.first { $0.id == (ctx.agent.parentID ?? ctx.agent.id) }
        guard let a = who else { return Outcome(content: "Unknown agent.", isError: true, summary: "Avatar failed") }
        if let err = Crew.shared.setAvatar(a.id, from: input["path"] as? String) { return Outcome(content: err, isError: true, summary: "Avatar failed") }
        return Outcome(content: "\(a.name)'s avatar is updated.", summary: "New avatar for \(a.name)")
    }
}
