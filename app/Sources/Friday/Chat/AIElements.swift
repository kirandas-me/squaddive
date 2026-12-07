import SwiftUI
import AppKit

// Chat building blocks in the spirit of Vercel's AI Elements (Reasoning, Tool, Shimmer, Actions), laid out like the
// Claude app's chat: each agent turn reads top to bottom in the order it happened — "Thought for 4s", compact tool
// rows you can expand, the agent's in-between messages, then the answer.

private let reasoningTint = Color(red: 0.68, green: 0.58, blue: 1.0)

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
struct TurnView: View {
    let steps: [TraceStep]
    let text: String
    var live = false
    var failed = false
    @State private var showAll = false

    /// Finished turns with many steps fold the middle ones away.
    private var rows: (head: [TraceStep], hidden: Int, tail: [TraceStep]) {
        let visible = steps.filter { !($0.kind == .text && ($0.detail ?? "").isEmpty) }
        guard !live, !showAll, visible.count > 12 else { return (visible, 0, []) }
        return (Array(visible.prefix(3)), visible.count - 9, Array(visible.suffix(6)))
    }

    var body: some View {
        let r = rows
        VStack(alignment: .leading, spacing: 6) {
            ForEach(r.head) { StepLine(step: $0, live: live) }
            if r.hidden > 0 {
                Button { withAnimation(.easeOut(duration: 0.2)) { showAll = true } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).frame(width: 16)
                        Text("Show \(r.hidden) more steps").font(.system(size: 12.5))
                    }
                    .foregroundStyle(.secondary).padding(.vertical, 2).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                ForEach(r.tail) { StepLine(step: $0, live: live) }
            }
            if !text.isEmpty {
                MarkdownView(text: text)
                    .foregroundStyle(failed ? Palette.red.opacity(0.9) : .primary)
                    .padding(.top, steps.isEmpty ? 0 : 4)
            }
        }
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
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: step.state == .blocked ? "hand.raised" : step.icon)
                    .font(.system(size: 10.5)).frame(width: 16)
                Text(step.title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(step.state == .blocked ? Palette.amber : .secondary)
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
                    Image(systemName: "brain").font(.system(size: 10.5)).frame(width: 16)
                        .foregroundStyle(running ? reasoningTint : .secondary)
                    if running { ShimmerText(text: "Thinking…", font: .system(size: 12.5)) }
                    else { Text(step.title).font(.system(size: 12.5)).foregroundStyle(.secondary) }
                    if !text.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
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
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(reasoningTint.opacity(0.35)).frame(width: 2) }
                    .padding(.leading, 7)
                    .transition(.opacity)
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
                HStack(spacing: 6) {
                    ZStack {
                        if running { ProgressView().controlSize(.mini).scaleEffect(0.7) }
                        else {
                            Image(systemName: step.state == .failed ? "exclamationmark.triangle" : step.state == .blocked ? "hand.raised" : step.icon)
                                .font(.system(size: 10.5))
                        }
                    }
                    .frame(width: 16)
                    .foregroundStyle(tint)
                    if running { ShimmerText(text: step.title, font: .system(size: 12.5)) }
                    else {
                        Text(step.title).font(.system(size: 12.5)).foregroundStyle(tint).lineLimit(1).truncationMode(.middle)
                    }
                    if expandable, hovering || open {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    Spacer(minLength: 8)
                    if let tool = step.tool, hovering || open {
                        Text(Self.toolLabel(tool)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    if let ms = step.ms, !running, ms >= 1000 || hovering {
                        Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1fs", Double(ms) / 1000))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    if let input = step.input { io("IN", input) }
                    if step.input != nil, step.output != nil { Divider().opacity(0.5) }
                    if let output = step.output { io(step.state == .failed ? "ERR" : "OUT", output) }
                }
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.22)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .padding(.leading, 22)
                .transition(.opacity)
            }
        }
    }

    private var tint: Color {
        switch step.state {
        case .failed: return Palette.red.opacity(0.95)
        case .blocked: return Palette.amber
        default: return .secondary
        }
    }

    @ViewBuilder private func io(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(.tertiary)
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
        .buttonStyle(.plain).foregroundStyle(copied ? Palette.mint : .secondary).help("Copy")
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
            .buttonStyle(.plain).foregroundStyle(copied ? Palette.mint : .secondary).help("Copy")
            if seconds >= 1 || costUSD > 0 {
                Text([seconds >= 1 ? Self.duration(seconds) : nil, costUSD > 0 ? String(format: "$%.3f", costUSD) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
            }
        }
    }

    static func duration(_ s: Double) -> String {
        s < 60 ? String(format: "%.0fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }
}
