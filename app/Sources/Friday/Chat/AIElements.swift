import SwiftUI
import AppKit

// Chat building blocks in the spirit of Vercel's AI Elements (Reasoning, Tool, Chain of Thought, Shimmer, Actions),
// written natively in SwiftUI. Used by the chat transcript for both finished replies and the live run.

/// One step of an agent turn, from either a live `Step` or a saved `ChatItem.StepRecord`.
struct TraceStep: Identifiable, Equatable {
    enum State { case running, ok, failed, blocked }
    enum Kind { case tool, thought, note }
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
        kind = s.kind == .tool ? .tool : s.kind == .thought ? .thought : .note
        icon = s.icon; title = s.title; ms = s.ms; tool = s.tool; input = s.input; output = s.output; detail = s.detail
        switch s.state { case .running: state = .running; case .ok: state = .ok; case .failed: state = .failed; case .blocked: state = .blocked }
    }

    init(_ r: ChatItem.StepRecord, index: Int) {
        id = "r\(index)"
        kind = r.kind == "tool" ? .tool : r.kind == "thought" ? .thought : (r.kind == nil && r.input == nil ? .tool : .note)
        icon = r.icon; title = r.title; ms = r.ms; tool = r.tool; input = r.input; output = r.output; detail = r.detail
        state = r.blocked == true ? .blocked : r.ok ? .ok : .failed
    }
}

// MARK: - Chain of thought

/// The collapsible trace above a reply: reasoning blocks and tool calls on a timeline.
struct ChainOfThoughtView: View {
    let steps: [TraceStep]
    var live = false
    var seconds: Double = 0
    var costUSD: Double = 0
    var currentActivity: String = ""
    @State private var open: Bool? = nil

    private var isOpen: Bool { open ?? live }
    private var toolCount: Int { steps.filter { $0.kind == .tool }.count }
    private var failures: Int { steps.filter { $0.state == .failed }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { open = !isOpen } } label: { header }
                .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                        TimelineRow(step: s, isLast: i == steps.count - 1, live: live)
                    }
                }
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if live {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
                ShimmerText(text: currentActivity.isEmpty ? "Working…" : currentActivity, font: .system(size: 12, weight: .medium))
            } else {
                Image(systemName: "sparkles").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.cyan.opacity(0.85))
                Text(summary).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var summary: String {
        var parts: [String] = []
        parts.append(seconds >= 1 ? "Worked for \(Self.duration(seconds))" : "Worked")
        if toolCount > 0 { parts.append("\(toolCount) tool call\(toolCount == 1 ? "" : "s")") }
        if failures > 0 { parts.append("\(failures) failed") }
        if costUSD > 0 { parts.append(String(format: "$%.3f", costUSD)) }
        return parts.joined(separator: " · ")
    }

    static func duration(_ s: Double) -> String {
        s < 60 ? String(format: "%.0fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }
}

/// One row on the timeline: a status node, a connector line, and the step's content.
private struct TimelineRow: View {
    let step: TraceStep
    let isLast: Bool
    let live: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                StepNode(step: step)
                if !isLast {
                    Rectangle().fill(Color.white.opacity(0.09)).frame(width: 1).frame(maxHeight: .infinity)
                        .padding(.vertical, 3)
                }
            }
            .frame(width: 20)
            Group {
                switch step.kind {
                case .thought: ReasoningView(step: step)
                case .tool: ToolCallView(step: step)
                case .note:
                    Text(step.title).font(.system(size: 12)).foregroundStyle(step.state == .blocked ? Palette.amber : .secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                }
            }
            .padding(.bottom, isLast ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StepNode: View {
    let step: TraceStep
    var body: some View {
        ZStack {
            Circle().fill(fill).frame(width: 20, height: 20)
            if step.state == .running {
                ProgressView().controlSize(.mini).scaleEffect(0.62)
            } else {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(tint)
            }
        }
    }
    private var symbol: String {
        switch step.state {
        case .failed: return "xmark"
        case .blocked: return "hand.raised.fill"
        default: return step.kind == .thought ? "brain" : step.icon
        }
    }
    private var tint: Color {
        switch step.state {
        case .failed: return Palette.red
        case .blocked: return Palette.amber
        default: return step.kind == .thought ? Color(red: 0.68, green: 0.58, blue: 1.0) : .white.opacity(0.75)
        }
    }
    private var fill: Color {
        switch step.state {
        case .failed: return Palette.red.opacity(0.16)
        case .blocked: return Palette.amber.opacity(0.16)
        default: return Color.white.opacity(0.07)
        }
    }
}

// MARK: - Reasoning

/// "Thinking…" (shimmering, streaming the reasoning) → "Thought for 4s", expandable.
struct ReasoningView: View {
    let step: TraceStep
    @State private var open: Bool? = nil

    private var running: Bool { step.state == .running }
    private var text: String { (step.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isOpen: Bool { open ?? running }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open = !isOpen } } label: {
                HStack(spacing: 6) {
                    if running { ShimmerText(text: "Thinking…", font: .system(size: 12, weight: .medium)) }
                    else { Text(step.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary) }
                    if !text.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                }
                .padding(.top, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)
            if isOpen, !text.isEmpty {
                let shown = running ? String(text.suffix(900)) : text
                MarkdownView(text: shown, fontSize: 12)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(Color(red: 0.68, green: 0.58, blue: 1.0).opacity(0.35)).frame(width: 2) }
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Tool call

/// A tool call: name, status badge and duration; expands to its parameters and result.
struct ToolCallView: View {
    let step: TraceStep
    @State private var open = false
    @State private var hovering = false

    private var expandable: Bool { step.input != nil || step.output != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { if expandable { withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) { open.toggle() } } } label: {
                HStack(spacing: 8) {
                    Text(step.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(step.state == .failed ? Palette.red.opacity(0.95) : .primary.opacity(0.88))
                        .lineLimit(open ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let tool = step.tool {
                        Text(Self.toolLabel(tool))
                            .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    StatusBadge(state: step.state)
                    if let ms = step.ms, step.state != .running {
                        Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1fs", Double(ms) / 1000))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                            .frame(minWidth: 38, alignment: .trailing)
                    }
                    if expandable {
                        Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if let input = step.input { section("Parameters", input) }
                    if let output = step.output { section(step.state == .failed ? "Error" : "Result", output) }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(hovering || open ? 0.05 : 0.03)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(open ? 0.1 : 0.06), lineWidth: 1))
        .onHover { hovering = $0 }
    }

    @ViewBuilder private func section(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
            CodeBlockView(language: Self.looksJSON(text) ? "json" : "text", code: text, fontSize: 11)
                .frame(maxHeight: 260)
        }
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

private struct StatusBadge: View {
    let state: TraceStep.State
    var body: some View {
        let (label, color): (String, Color) = {
            switch state {
            case .running: return ("Running", Palette.cyan)
            case .ok: return ("Done", Palette.mint)
            case .failed: return ("Error", Palette.red)
            case .blocked: return ("Blocked", Palette.amber)
            }
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
                .opacity(state == .running ? 0.5 : 1)
                .animation(state == .running ? .easeInOut(duration: 0.7).repeatForever() : .default, value: state)
            Text(label).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(color.opacity(0.95))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

// MARK: - Message actions

/// Hover actions under a reply (Copy, Retry).
struct MessageActions: View {
    let text: String
    var onRetry: (() -> Void)? = nil
    @State private var copied = false

    var body: some View {
        HStack(spacing: 2) {
            action(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
            }
            if let onRetry { action("arrow.clockwise", "Retry", onRetry) }
        }
    }

    private func action(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }
}
