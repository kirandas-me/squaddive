import AppKit
import SwiftUI
import ThinkingOrbsKit

/// An agent's face: its avatar image or animated GIF when set, otherwise the animated orb.
/// A tinted ring pulses around a picture avatar while the agent works.
struct AgentAvatar: View {
    let agent: AgentProfile
    var phase: AgentSession.Phase = .idle
    var size: CGFloat = 30
    var colored: Bool = true
    /// While the agent works, play the orb animation around its face (the dock). Elsewhere a thin arc turns.
    var orbMotion: Bool = false

    var body: some View {
        if let path = agent.avatar, FileManager.default.fileExists(atPath: path) {
            let busy = phase == .thinking || phase == .acting || phase == .awaitingApproval
            AnimatedImage(path: path)
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(agent.tint.opacity(busy ? 0.95 : 0.35), lineWidth: max(1, size / 22)))
                .shadow(color: agent.tint.opacity(busy ? 0.7 : 0), radius: busy ? size / 5 : 0)
                .modifier(Pulse(active: busy))
                .overlay { if orbMotion { HUDRings(size: size, active: busy, tint: phase == .awaitingApproval ? DS.amber : agent.tint) } }
        } else if size <= 40 {
            AgentMonogram(agent: agent, phase: phase, size: size, orbMotion: orbMotion)
        } else {
            SquadDiveOrb(phase: phase, size: size, tint: agent.tint, colored: colored)
        }
    }

    private struct Pulse: ViewModifier {
        let active: Bool
        @State private var on = false
        func body(content: Content) -> some View {
            content.scaleEffect(active && on ? 1.06 : 1)
                .animation(active ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: on)
                .onAppear { on = active }
                .onChange(of: active) { _, now in on = now }
        }
    }
}

/// A small agent face: the first letter on a soft wash of the agent's colour. A ring turns while it works.
struct AgentMonogram: View {
    let agent: AgentProfile
    var phase: AgentSession.Phase = .idle
    var size: CGFloat = 20
    var orbMotion: Bool = false
    @Environment(\.colorScheme) private var scheme

    private var orbState: OrbState {
        switch phase {
        case .thinking: return .solving
        case .awaitingApproval: return .connecting
        default: return .working
        }
    }

    var body: some View {
        let busy = phase == .thinking || phase == .acting || phase == .awaitingApproval
        let live = phase == .awaitingApproval ? DS.amber : agent.tint
        ZStack {
            Circle().fill(LinearGradient(colors: [agent.tint.opacity(0.30), agent.tint.opacity(0.16)], startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(agent.tint.opacity(0.35), lineWidth: 0.8)
            if busy && orbMotion {
                // The orb's particles move behind the letter, so the face stays readable.
                ThinkingOrb(state: orbState, size: .px64, theme: .dark, displaySize: Double(size * 0.94))
                    .colorMultiply(live)
                    .opacity(scheme == .dark ? 0.6 : 0.32)
                    .transition(.opacity)
            }
            if agent.isChief, agent.name == Brand.appName {
                // SquadDive's own initial is the app's mark.
                SquadDiveMarkView(size: size * 0.62, flat: agent.tint)
            } else {
                Text(String(agent.name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(agent.tint)
            }
            if orbMotion {
                HUDRings(size: size, active: busy, tint: live)
            } else if busy {
                TimelineView(.animation) { ctx in
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(live, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate * 300))
                        .padding(-2)
                }
            }
        }
        .frame(width: size, height: size)
        .background {
            if busy && orbMotion {
                Circle()
                    .fill(RadialGradient(stops: [.init(color: .clear, location: 0.58), .init(color: live.opacity(0.5), location: 0.72), .init(color: .clear, location: 1)],
                                         center: .center, startRadius: 0, endRadius: size * 0.7))
                    .frame(width: size * 1.4, height: size * 1.4)
                    .blur(radius: 3)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: phase)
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
              "Set an agent's avatar (shown in the dock, chat and HUD instead of the orb) from an image or animated GIF file. Use when the user asks to change how an agent looks — generate or find the image first. path empty = back to the orb.",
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
