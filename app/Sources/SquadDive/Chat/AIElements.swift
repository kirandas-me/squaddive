import SwiftUI
import AppKit

// Chat building blocks in the spirit of Vercel's AI Elements (Reasoning, Tool, Shimmer, Actions), laid out like the
// Claude app's chat: each agent turn reads top to bottom in the order it happened — "Thought for 4s", compact tool
// rows you can expand, the agent's in-between messages, then the answer.

private let reasoningTint = DS.ink2

/// One step of an agent turn, from either a live `Step` or a saved `ChatItem.StepRecord`.
struct TraceStep: Identifiable, Equatable {
    enum State { case running, ok, failed, blocked }
    enum Kind { case tool, thought, note, text }
    var id: String
    var kind: Kind
    var icon: String
    var title: String
    var state: State
    var ms: Int?
    var tool: String?
    var input: String?
    var output: String?
    var detail: String?

    init(_ s: Step) {
        id = s.id.uuidString
        switch s.kind { case .tool: kind = .tool; case .thought: kind = .thought; case .note: kind = .note; case .text: kind = .text }
        icon = s.icon; title = s.title; ms = s.ms; tool = s.tool; input = s.input; output = s.output; detail = s.detail
        switch s.state { case .running: state = .running; case .ok: state = .ok; case .failed: state = .failed; case .blocked: state = .blocked }
    }

    init(_ r: ChatItem.StepRecord, index: Int) {
        id = "r\(index)"
        switch r.kind {
        case "tool": kind = .tool
        case "thought": kind = .thought
        case "text": kind = .text
        case "note": kind = .note
        default: kind = .tool          // older transcripts: steps were (almost all) tool calls
        }
        icon = r.icon; title = r.title; ms = r.ms; tool = r.tool; input = r.input; output = r.output; detail = r.detail
        state = r.blocked == true ? .blocked : r.ok ? .ok : .failed
    }
}

// MARK: - A whole agent turn

/// An agent's turn, inline and in order: thoughts, tool calls, in-between messages, then the answer.
/// While it runs every step shows, joined by a thin rail. Once it's done, a turn with several steps folds into one
/// summary line ("Worked for 12s · 3 tools") that opens back into the full chain.
struct TurnView: View {
    let steps: [TraceStep]
    let text: String
    var live = false
    var failed = false
    /// How long the whole turn took, when known (otherwise the steps' own times are summed).
    var seconds: Double = 0
    @State private var open = false

    private var visible: [TraceStep] { steps.filter { !($0.kind == .text && ($0.detail ?? "").isEmpty) } }
    private var folds: Bool { !live && visible.filter { $0.kind != .text }.count >= 3 }

    var body: some View {
        let v = visible
        VStack(alignment: .leading, spacing: 4) {
            if folds {
                TurnSummary(steps: v, seconds: seconds, open: open) { withAnimation(Motion.soft) { open.toggle() } }
            }
            if !folds || open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(v.enumerated()), id: \.element.id) { i, step in
                        StepLine(step: step, live: live)
                            .background(alignment: .topLeading) {
                                // The rail joins this step's glyph to the next one's, when both are steps (not prose).
                                if step.kind != .text, i + 1 < v.count, v[i + 1].kind != .text {
                                    Rectangle().fill(DS.line).frame(width: 1)
                                        .padding(.top, 23).padding(.bottom, -7)
                                        .offset(x: 9.5)
                                }
                            }
                            .transition(.asymmetric(insertion: .blurFade.animation(Motion.soft.delay(folds ? Double(i) * 0.025 : 0)),
                                                    removal: .opacity))
                    }
                }
                .padding(.leading, folds ? 2 : 0)
            }
            if !text.isEmpty {
                MarkdownView(text: text)
                    .foregroundStyle(failed ? DS.red : DS.ink)
                    .padding(.top, steps.isEmpty ? 0 : 6)
                    .transition(.blurFade)
            }
        }
        .animation(Motion.soft, value: v.count)
    }
}

/// The folded header of a finished turn: how long it worked, what it touched, and the tools' marks in a row.
private struct TurnSummary: View {
    let steps: [TraceStep]
    var seconds: Double = 0
    let open: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let tools = steps.filter { $0.kind == .tool }
        let failed = steps.contains { $0.state == .failed }
        let ms = seconds > 0 ? Int(seconds * 1000) : steps.compactMap(\.ms).reduce(0, +)
        let icons = Array(NSOrderedSet(array: tools.map(\.icon)).compactMap { $0 as? String }.prefix(5))
        Button(action: toggle) {
            HStack(spacing: 8) {
                HStack(spacing: -5) {
                    ForEach(icons, id: \.self) { sym in
                        Image(systemName: sym).font(.system(size: 8.5, weight: .medium)).foregroundStyle(DS.ink2)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(DS.page)).overlay(Circle().strokeBorder(DS.line, lineWidth: 1))
                    }
                    if icons.isEmpty { StepGlyph(symbol: "sparkle") }
                }
                Text(ms >= 1000 ? "Worked for \(MessageActions.duration(Double(ms) / 1000))" : "Worked through it")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.ink2)
                Text([tools.isEmpty ? nil : "\(tools.count) \(tools.count == 1 ? "action" : "actions")",
                      steps.contains { $0.kind == .thought } ? "reasoning" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(DS.ink3)
                if failed { Chip(text: "had errors", dot: DS.red, tint: DS.red) }
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(hover ? DS.ink2 : DS.ink3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// One step, rendered by kind.
private struct StepLine: View {
    let step: TraceStep
    let live: Bool
    var body: some View {
        switch step.kind {
        case .text: MarkdownView(text: step.detail ?? step.title).padding(.vertical, 2)
        case .thought: ReasoningView(step: step)
        case .tool: ToolCallView(step: step)
        case .note:
            HStack(alignment: .center, spacing: 8) {
                StepGlyph(symbol: step.state == .blocked ? "hand.raised" : step.icon, tint: step.state == .blocked ? DS.amber : DS.ink2)
                Text(step.title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(step.state == .blocked ? DS.amber : DS.ink2)
        }
    }
}

/// The small round mark that leads each step: the tool's symbol, or a turning arc while it runs.
struct StepGlyph: View {
    var symbol: String
    var running = false
    var tint: Color = DS.ink2
    /// Running thoughts show a dot wave instead of the turning arc.
    var thinking = false

    var body: some View {
        ZStack {
            Circle().fill(DS.page)
            Circle().strokeBorder(running ? DS.accent.opacity(0.25) : DS.line, lineWidth: 1)
            if running, thinking {
                DotWave(size: 10)
            } else if running {
                TimelineView(.animation) { ctx in
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(DS.accent, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate * 360))
                }
                .padding(0.7)
            } else {
                Image(systemName: symbol).font(.system(size: 9, weight: .medium)).foregroundStyle(tint)
            }
        }
        .frame(width: 20, height: 20)
    }
}

// MARK: - Reasoning

/// "Thinking…" (shimmering, streaming the reasoning) → "Thought for 4s", expandable.
struct ReasoningView: View {
    let step: TraceStep
    @State private var open: Bool? = nil
    @State private var started = Date()

    private var running: Bool { step.state == .running }
    private var text: String { (step.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isOpen: Bool { open ?? running }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open = !isOpen } } label: {
                HStack(spacing: 8) {
                    StepGlyph(symbol: "sparkle", running: running, tint: DS.ink2, thinking: true)
                    if running {
                        ShimmerText(text: "Thinking", font: .system(size: 12.5, weight: .medium), base: DS.ink3).fixedSize()
                        ElapsedLabel(since: started)
                    } else { Text(step.title).font(.system(size: 12.5)).foregroundStyle(DS.ink2) }
                    if !text.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(DS.ink3)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)
            if isOpen, !text.isEmpty {
                MarkdownView(text: running ? String(text.suffix(900)) : text, fontSize: 12.5)
                    .foregroundStyle(DS.ink3)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Capsule().fill(DS.line).frame(width: 2) }
                    .padding(.leading, 9)
                    .transition(.blurFade)
            }
        }
    }
}

// MARK: - Tool call

/// A compact tool row (icon, what it did, duration); expands to IN / OUT like the Claude app.
struct ToolCallView: View {
    let step: TraceStep
    @State private var open = false
    @State private var hovering = false

    private var expandable: Bool { step.input != nil || step.output != nil }
    private var running: Bool { step.state == .running }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { if expandable { withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { open.toggle() } } } label: {
                HStack(spacing: 8) {
                    StepGlyph(symbol: step.state == .failed ? "exclamationmark" : step.state == .blocked ? "hand.raised" : step.icon,
                              running: running, tint: tint)
                    if running { ShimmerText(text: step.title, font: titleFont, base: DS.ink3) }
                    else {
                        Text(step.title).font(titleFont).foregroundStyle(tint).lineLimit(1).truncationMode(.middle)
                    }
                    if expandable, hovering || open {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(DS.ink3)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    Spacer(minLength: 8)
                    if let tool = step.tool, hovering || open {
                        Text(Self.toolLabel(tool)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink3).lineLimit(1)
                    }
                    if let ms = step.ms, !running, ms >= 1000 || hovering {
                        Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1fs", Double(ms) / 1000))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink3)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        if let tool = step.tool { Text(Self.toolLabel(tool)).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(DS.ink2) }
                        Spacer()
                        switch step.state {
                        case .running: Chip(text: "Running", dot: DS.accent, pulse: true)
                        case .ok: Chip(text: "Done", dot: DS.green)
                        case .failed: Chip(text: "Failed", dot: DS.red, tint: DS.red)
                        case .blocked: Chip(text: "Blocked", dot: DS.amber, tint: DS.amber)
                        }
                    }
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                    if let input = step.input { io("IN", input) }
                    if step.input != nil, step.output != nil { Hairline().padding(.horizontal, 10) }
                    if let output = step.output { io(step.state == .failed ? "ERR" : "OUT", output) }
                }
                .background(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).fill(DS.board))
                .overlay(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).strokeBorder(DS.line, lineWidth: 1))
                .padding(.leading, 28)
                .transition(.blurFade)
            }
        }
    }

    private var tint: Color {
        switch step.state {
        case .failed: return DS.red
        case .blocked: return DS.amber
        default: return DS.ink2
        }
    }

    /// Shell commands and paths read better in mono.
    private var titleFont: Font {
        step.title.contains(" $ ") || step.title.hasPrefix("$ ") ? .system(size: 11.5, design: .monospaced) : .system(size: 12.5)
    }

    @ViewBuilder private func io(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(DS.ink3)
                .frame(width: 26, alignment: .leading).padding(.top, 1)
            ScrollView([.vertical, .horizontal]) {
                Text(Self.looksJSON(text) ? MD.highlighted(text, fence: "json", size: 11) : MD.highlighted(text, fence: "text", size: 11))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            CopyButton(text: text)
        }
        .padding(10)
    }

    static func looksJSON(_ s: String) -> Bool {
        guard let f = s.first, f == "{" || f == "[" else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) != nil
    }

    /// `mcp__linear__list_issues` → `linear · list_issues`
    static func toolLabel(_ t: String) -> String {
        guard t.hasPrefix("mcp__") else { return t }
        let parts = t.dropFirst(5).components(separatedBy: "__")
        return parts.count >= 2 ? "\(parts[0]) · \(parts[1...].joined(separator: "_"))" : t
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10))
        }
        .buttonStyle(.plain).foregroundStyle(copied ? DS.green : DS.ink2).help("Copy")
    }
}

// MARK: - Message actions

/// Hover actions under a reply: Copy, plus how long it took and what it cost.
struct MessageActions: View {
    let text: String
    var seconds: Double = 0
    var costUSD: Double = 0
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)).frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.icon(24)).foregroundStyle(copied ? DS.green : DS.ink2).help("Copy")
            if seconds >= 1 || costUSD > 0 {
                Text([seconds >= 1 ? Self.duration(seconds) : nil, costUSD > 0 ? String(format: "$%.3f", costUSD) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(DS.ink3)
            }
        }
    }

    static func duration(_ s: Double) -> String {
        s < 60 ? String(format: "%.0fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }
}

// MARK: - Live indicators

/// A 3×3 grid of dots with a diagonal wave running through it: the "thinking" mark.
struct DotWave: View {
    var size: CGFloat = 14
    var tint: Color = DS.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dot = size / 5
        TimelineView(.animation(paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            VStack(spacing: dot) {
                ForEach(0..<3, id: \.self) { r in
                    HStack(spacing: dot) {
                        ForEach(0..<3, id: \.self) { c in
                            // The wavefront travels from the top-left corner to the bottom-right.
                            let w = (sin((t * 5.2) - Double(r + c) * 0.9) + 1) / 2
                            Circle().fill(tint)
                                .frame(width: dot, height: dot)
                                .opacity(0.2 + 0.8 * w)
                                .scaleEffect(0.75 + 0.35 * w)
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Seconds since a moment, ticking: "2.4s".
struct ElapsedLabel: View {
    let since: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
            let s = max(0, ctx.date.timeIntervalSince(since))
            Text(s < 60 ? String(format: "%.1fs", s) : MessageActions.duration(s))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(DS.ink3)
                .monospacedDigit()
        }
    }
}

/// The agent-is-working line above the composer: the dot wave, a shimmering label and a timer.
struct AgentThinking: View {
    var label: String
    var since: Date
    var tint: Color = DS.accent
    var body: some View {
        HStack(spacing: 9) {
            DotWave(size: 13, tint: tint)
                .frame(width: 20, height: 20)
            ShimmerText(text: label, font: .system(size: 12.5, weight: .medium), base: DS.ink3).fixedSize()
            ElapsedLabel(since: since)
        }
        .transition(.blurFade)
    }
}

/// A band of light that travels the rim of a shape while an agent works (the composer's "loading" edge).
struct IridescentRim<S: InsettableShape>: View {
    var shape: S
    var active: Bool
    var lap: Double = 4.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !active || reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((t / lap * 360).truncatingRemainder(dividingBy: 360))
            let band = AngularGradient(gradient: Gradient(stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .clear, location: 0.62),
                .init(color: DS.accent.opacity(0.9), location: 0.74),
                .init(color: Color(red: 0.62, green: 0.45, blue: 1).opacity(0.9), location: 0.82),
                .init(color: Color(red: 0.35, green: 0.85, blue: 1).opacity(0.85), location: 0.9),
                .init(color: .clear, location: 1.0),
            ]), center: .center, angle: angle)
            ZStack {
                shape.strokeBorder(band, lineWidth: 6).blur(radius: 8).opacity(0.35)   // inward bloom
                shape.strokeBorder(band, lineWidth: 1.2)
            }
        }
        .opacity(active ? 1 : 0)
        .animation(.easeInOut(duration: 0.5), value: active)
        .allowsHitTesting(false)
    }
}
