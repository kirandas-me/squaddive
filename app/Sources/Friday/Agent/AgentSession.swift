import AppKit
import SwiftUI

struct Step: Identifiable, Equatable {
    enum State { case running, ok, failed, blocked }
    let id = UUID()
    var icon: String
    var title: String
    var state: State
    var started = Date()
    var ms: Int? = nil
}

struct Approval: Equatable {
    let title: String
    let detail: String
}

/// One conversation with the agent. Follow-up commands within a few minutes continue it, JARVIS-style.
@MainActor
final class AgentSession: ObservableObject {
    enum Phase: Equatable { case idle, thinking, acting, awaitingApproval, done, failed }

    @Published var phase: Phase = .idle
    @Published var steps: [Step] = []
    @Published var note: String = ""          // latest progress update from the model
    @Published var finalText: String = ""
    @Published var approval: Approval?
    @Published var lastCommand: String = ""
    @Published var costUSD: Double = 0

    private var messages: [[String: Any]] = []
    private var lastActivity = Date.distantPast
    private var task: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private let client = AnthropicClient()
    var onPhaseChange: ((Phase) -> Void)?

    var isBusy: Bool { phase == .thinking || phase == .acting || phase == .awaitingApproval }

    func run(_ command: String) {
        guard !isBusy else { return }
        if Date().timeIntervalSince(lastActivity) > 300 { messages.removeAll(); costUSD = 0 }
        lastCommand = command
        steps.removeAll(); finalText = ""; note = ""
        setPhase(.thinking)
        task = Task { await self.loop(command) }
    }

    func cancel() {
        task?.cancel()
        resolveApproval(false)
        if isBusy { finalText = "Stopped."; setPhase(.failed) }
    }

    func reset() { cancel(); messages.removeAll(); steps.removeAll(); finalText = ""; note = ""; setPhase(.idle) }

    func resolveApproval(_ ok: Bool) {
        approval = nil
        approvalContinuation?.resume(returning: ok)
        approvalContinuation = nil
    }

    private func setPhase(_ p: Phase) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { phase = p }
        onPhaseChange?(p)
    }

    // MARK: Loop

    private func loop(_ command: String) async {
        let tKey = Date()
        let apiKey = Settings.shared.apiKey
        if ProcessInfo.processInfo.environment["FRIDAY_TRACE"] == "1" {
            print(String(format: "        · keychain read %.2fs", Date().timeIntervalSince(tKey))); fflush(stdout)
        }
        guard let key = apiKey else {
            finalText = "Add your Anthropic API key in Settings (menu bar ◉ › Settings…)."
            setPhase(.failed); return
        }
        let settings = Settings.shared
        messages.append(["role": "user", "content": [
            ["type": "text", "text": "<context>\n\(WorldState.shared.snapshot())\n</context>"],
            ["type": "text", "text": command],
        ]])
        WorldState.shared.reactivateUserApp()

        for _ in 0..<60 {
            if Task.isCancelled { return }
            setPhase(.thinking)
            let body: [String: Any] = [
                "model": settings.model,
                "max_tokens": 16000,
                "system": [["type": "text", "text": Prompt.system, "cache_control": ["type": "ephemeral"]]],
                "tools": Tools.definitions(screenshots: settings.allowScreenshots),
                "output_config": ["effort": settings.effort],
                "cache_control": ["type": "ephemeral"],
                "messages": messages,
            ]
            let resp: [String: Any]
            let tAPI = Date()
            do {
                resp = try await client.send(body, apiKey: key)
                if ProcessInfo.processInfo.environment["FRIDAY_TRACE"] == "1" {
                    let u = resp["usage"] as? [String: Any] ?? [:]
                    print(String(format: "        · model call %.2fs  in=%d cache_read=%d cache_write=%d out=%d", Date().timeIntervalSince(tAPI),
                                 u["input_tokens"] as? Int ?? 0, u["cache_read_input_tokens"] as? Int ?? 0,
                                 u["cache_creation_input_tokens"] as? Int ?? 0, u["output_tokens"] as? Int ?? 0)); fflush(stdout)
                }
            }
            catch {
                if Task.isCancelled { return }
                finalText = "Couldn't reach Claude — \(error.localizedDescription)"
                setPhase(.failed); return
            }
            lastActivity = Date()
            tallyCost(resp)

            let content = resp["content"] as? [[String: Any]] ?? []
            messages.append(["role": "assistant", "content": content])
            let stop = resp["stop_reason"] as? String ?? ""

            if stop == "refusal" {
                finalText = "Claude declined this request."
                setPhase(.failed); return
            }

            var toolUses: [[String: Any]] = []
            var texts: [String] = []
            for block in content {
                switch block["type"] as? String {
                case "thinking":
                    if let t = block["thinking"] as? String, !t.isEmpty { withAnimation(.easeOut(duration: 0.25)) { note = t } }
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty { texts.append(t) }
                case "tool_use":
                    toolUses.append(block)
                default: break
                }
            }

            if toolUses.isEmpty {
                if stop == "pause_turn" { continue }
                finalText = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if finalText.isEmpty { finalText = "Done." }
                note = ""
                setPhase(.done); return
            }
            if !texts.isEmpty { note = texts.joined(separator: " ") }

            setPhase(.acting)
            var results: [[String: Any]] = []
            var computerBatchFailed = false
            for use in toolUses {
                let id = use["id"] as? String ?? ""
                let name = use["name"] as? String ?? ""
                let toolset = use["toolset_name"] as? String
                var result: [String: Any] = ["type": "tool_result", "tool_use_id": id]
                if let toolset { result["toolset_name"] = toolset }

                if Task.isCancelled {
                    result["is_error"] = true; result["content"] = "Cancelled by user."
                    results.append(result); continue
                }
                if toolset != nil && computerBatchFailed {
                    result["is_error"] = true; result["content"] = "Not executed: an earlier computer action in this turn failed."
                    results.append(result); continue
                }

                let input = Tools.annotate(name, use["input"] as? [String: Any] ?? [:])
                switch Policy.check(tool: name, input: input, trust: settings.trust) {
                case .deny(let why):
                    addStep(icon: "hand.raised.fill", title: why, state: .blocked)
                    result["is_error"] = true; result["content"] = why
                    if toolset != nil { computerBatchFailed = true }
                    results.append(result); continue
                case .ask(let what):
                    let ok = await askApproval(Approval(title: what, detail: Self.describe(name, input)))
                    if !ok {
                        addStep(icon: "xmark.circle.fill", title: "Declined: \(what)", state: .blocked)
                        result["is_error"] = true
                        result["content"] = "The user declined this action. Do not retry it; continue another way or stop and explain."
                        if toolset != nil { computerBatchFailed = true }
                        results.append(result); continue
                    }
                    setPhase(.acting)
                case .allow: break
                }

                let stepIndex = addStep(icon: Self.icon(name), title: Self.pendingTitle(name, input), state: .running)
                let t0 = Date()
                let out = await Tools.run(name, input)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                updateStep(stepIndex, title: out.summary, state: out.isError ? .failed : .ok, ms: ms)
                result["content"] = out.content
                if out.isError { result["is_error"] = true; if toolset != nil { computerBatchFailed = true } }
                results.append(result)
            }
            messages.append(["role": "user", "content": results])
        }
        finalText = "Stopped after 60 steps — tell me how to continue."
        setPhase(.failed)
    }

    private func askApproval(_ a: Approval) async -> Bool {
        return await withCheckedContinuation { c in
            // Install the continuation and the approval *before* announcing the phase, so any observer
            // that reacts to .awaitingApproval (hotkeys, headless runner) can resolve it immediately.
            approvalContinuation = c
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { approval = a }
            setPhase(.awaitingApproval)
            NSSound(named: "Tink")?.play()
        }
    }

    @discardableResult
    private func addStep(icon: String, title: String, state: Step.State) -> Int {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            steps.append(Step(icon: icon, title: title, state: state))
        }
        return steps.count - 1
    }

    private func updateStep(_ i: Int, title: String, state: Step.State, ms: Int) {
        guard steps.indices.contains(i) else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            steps[i].title = title; steps[i].state = state; steps[i].ms = ms
        }
    }

    private func tallyCost(_ resp: [String: Any]) {
        guard let u = resp["usage"] as? [String: Any] else { return }
        let inTok = Double(u["input_tokens"] as? Int ?? 0)
        let outTok = Double(u["output_tokens"] as? Int ?? 0)
        let cacheW = Double(u["cache_creation_input_tokens"] as? Int ?? 0)
        let cacheR = Double(u["cache_read_input_tokens"] as? Int ?? 0)
        let (pin, pout, pcr): (Double, Double, Double) = switch Settings.shared.model {
        case let m where m.contains("haiku"): (0.10, 0.50, 0.01)
        case let m where m.contains("sonnet"): (2, 10, 0.10)
        default: (4, 20, 0.20)
        }
        costUSD += (inTok * pin + cacheW * pin * 1.25 + cacheR * pcr + outTok * pout) / 1_000_000
    }

    // MARK: Presentation helpers

    static func icon(_ tool: String) -> String {
        switch tool {
        case "run_shell": return "terminal"
        case "run_applescript": return "applescript"
        case "ax_snapshot": return "eye"
        case "ax_act": return "hand.tap"
        case "menu": return "menubar.rectangle"
        case "open": return "arrow.up.forward.app"
        case "clipboard": return "doc.on.clipboard"
        case "screenshot", "zoom": return "viewfinder"
        case "type": return "keyboard"
        case "key", "hold_key": return "command"
        case "scroll": return "scroll"
        default: return "cursorarrow.click.2"
        }
    }

    static func pendingTitle(_ tool: String, _ input: [String: Any]) -> String {
        switch tool {
        case "run_shell": return "$ " + String((input["command"] as? String ?? "").prefix(70))
        case "run_applescript": return "Scripting " + String((input["script"] as? String ?? "").split(separator: "\n").first?.prefix(50) ?? "")
        case "ax_snapshot": return "Reading \(input["app"] as? String ?? "window")…"
        case "menu": return "Menu › " + (input["path"] as? [String] ?? []).joined(separator: " › ")
        case "open": return "Opening \(input["target"] as? String ?? "")"
        case "screenshot": return "Looking at the screen…"
        default: return tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Exact payload shown on approval cards, so an injected prompt can't disguise what will actually run.
    static func describe(_ tool: String, _ input: [String: Any]) -> String {
        switch tool {
        case "run_shell": return input["command"] as? String ?? ""
        case "run_applescript": return input["script"] as? String ?? ""
        case "ax_act", "left_click", "double_click", "triple_click", "right_click", "middle_click":
            return "Target: \(input["_label"] as? String ?? "?")"
        case "menu": return (input["path"] as? [String] ?? []).joined(separator: " › ")
        case "key": return input["text"] as? String ?? ""
        default:
            let clean = input.filter { !$0.key.hasPrefix("_") }
            let data = (try? JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }
}
