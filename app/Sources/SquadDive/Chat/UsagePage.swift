import Charts
import SwiftUI

/// Spend by day, agent and model, with overall and per-agent budgets.
struct UsagePage: View {
    @ObservedObject var spend = Spend.shared
    @ObservedObject var crew = Crew.shared
    @State private var hovered: Date?

    var body: some View {
        PageScaffold(title: "Usage", subtitle: "What your agents spend on models, and the limits you set",
                     actions: {
                         // It is made with the first call to a model.
                         let log = Brand.dataDir.appendingPathComponent("spend.jsonl")
                         if FileManager.default.fileExists(atPath: log.path) { Button { NSWorkspace.shared.open(log) } label: { Label("Raw log", systemImage: "doc.text") } }
                     }) {
            tiles
            dailyChart
            perAgent
            budgets
            models
        }
    }

    private func usd(_ v: Double) -> String { v >= 100 ? String(format: "$%.0f", v) : String(format: "$%.2f", v) }

    // MARK: Headline numbers

    private var tiles: some View {
        let t = spend.monthTotals
        let cacheShare = t.input + t.cacheRead > 0 ? Double(t.cacheRead) / Double(t.input + t.cacheRead + t.cacheWrite) : 0
        return HStack(spacing: 12) {
            StatTile(label: "Today", value: usd(spend.today),
                     note: spend.dailyBudget > 0 ? "of \(usd(spend.dailyBudget)) daily budget" : "no daily budget")
            StatTile(label: "This month", value: usd(spend.thisMonth),
                     note: spend.monthlyBudget > 0 ? "of \(usd(spend.monthlyBudget)) budget" : "no monthly budget")
            StatTile(label: "Projected", value: usd(spend.projectedMonth), note: "by month end at this pace")
            StatTile(label: "Cache hits", value: "\(Int(cacheShare * 100))%", note: "\(t.calls) calls this month")
        }
    }

    // MARK: Daily chart (one series, so no legend; hover shows the value)

    private var dailyChart: some View {
        let data = spend.lastDays(30)
        let total = data.reduce(0) { $0 + $1.cost }
        let shown = hovered.flatMap { h in data.first { Calendar.current.isDate($0.day, inSameDayAs: h) } }
        return SettingsSection(title: "Last 30 days") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(usd(shown?.cost ?? total)).text(.number(26)).contentTransition(.numericText())
                    Text(shown.map { $0.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) } ?? "daily spend, 30 days")
                        .text(.caption, DS.ink3)
                    Spacer()
                }
                .animation(Motion.snap, value: shown?.day)
                Chart {
                    ForEach(data, id: \.day) { p in
                        let on = hovered.map { Calendar.current.isDate($0, inSameDayAs: p.day) } ?? Calendar.current.isDateInToday(p.day)
                        BarMark(x: .value("Day", p.day, unit: .day), y: .value("USD", p.cost), width: .ratio(0.55))
                            .foregroundStyle(on ? DS.accent : DS.accent.opacity(0.28))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    }
                    if spend.dailyBudget > 0 {
                        RuleMark(y: .value("Daily budget", spend.dailyBudget))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(DS.amber)
                            .annotation(position: .top, alignment: .leading) { Text("daily budget").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.amber) }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4])).foregroundStyle(DS.lineStrong)
                        AxisValueLabel { if let d = v.as(Double.self) { Text(usd(d)).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(DS.ink3) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(DS.ink3)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let pt):
                                    let x = pt.x - geo[proxy.plotFrame!].origin.x
                                    hovered = proxy.value(atX: x, as: Date.self)
                                case .ended: hovered = nil
                                }
                            }
                    }
                }
                .frame(height: 180)
            }
        }
    }

    // MARK: Per agent

    private var perAgent: some View {
        SettingsSection(title: "By agent · this month") {
            VStack(spacing: 12) {
                ForEach(crew.agents.filter { !$0.id.hasPrefix("plugin-") }) { a in AgentSpendRow(agent: a, spent: spend.month(agent: a.id).cost) }
                let dream = spend.month(agent: "dreaming").cost
                if dream > 0 {
                    HStack { Image(systemName: "moon").frame(width: 26); Text("Dreaming").font(.system(size: 13)); Spacer(); Text(usd(dream)).monospacedDigit().font(.system(size: 12.5)) }
                }
            }
        }
    }

    private var budgets: some View {
        SettingsSection(title: "Budgets") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 18) {
                    BudgetField(label: "Monthly", value: $spend.monthlyBudget)
                    BudgetField(label: "Daily", value: $spend.dailyBudget)
                    Spacer()
                }
                Toggle("Stop agents when a budget is reached (otherwise just notify)", isOn: $spend.hardStop)
                Hint("0 means no limit. You get a notification at 80% and at 100%. Per-agent budgets are set in the rows above; helpers and sub-agents count toward the agent that started them. Prices are estimates from published per-token rates; calls to a model with an unknown price aren't counted.")
            }
        }
    }

    private var models: some View {
        let m = spend.monthByModel.sorted { ($0.value, $1.key) > ($1.value, $0.key) }, unpriced = spend.monthTotals.unpriced ?? [:]
        return SettingsSection(title: "By model · this month") {
            VStack(spacing: 6) {
                if m.isEmpty { Hint("No calls yet this month.") }
                ForEach(m, id: \.key) { k, v in
                    HStack { Text(k).font(.system(size: 12, design: .monospaced)); Spacer(); Text(cost(k, v, unpriced[k] ?? 0)).monospacedDigit().font(.system(size: 12.5)) }
                }
            }
        }
    }

    /// A model on the user's own Mac is free; one whose price nobody told us says so instead of showing $0.
    private func cost(_ model: String, _ v: Double, _ unpriced: Int) -> String {
        if unpriced > 0 { return (v > 0 ? usd(v) + " + " : "") + "\(unpriced) call\(unpriced == 1 ? "" : "s"), price unknown" }
        if Settings.provider(of: model) == .chatgpt { return "Included in your plan" }
        return v == 0 && Settings.provider(of: model).isLocal ? "Free" : usd(v)
    }
}

struct StatTile: View {
    let label: String, value: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).text(.label, DS.ink2)
            Text(value).text(.number(28)).contentTransition(.numericText())
            Text(note).text(.caption, DS.ink3).lineLimit(1)
        }
        .board(padding: 16)
    }
}

struct BudgetField: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12.5))
            Text("$").foregroundStyle(DS.ink2)
            TextField("0", value: $value, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.tile).frame(width: 80)
        }
    }
}

/// One agent's month: spend, a meter against its budget (neutral until 80%, then a labelled warning), and the budget field.
struct AgentSpendRow: View {
    let agent: AgentProfile
    let spent: Double
    @State private var budget: Double

    init(agent: AgentProfile, spent: Double) {
        self.agent = agent; self.spent = spent
        _budget = State(initialValue: agent.budgetUSD ?? 0)
    }

    var body: some View {
        let cap = agent.budgetUSD ?? 0
        let frac = cap > 0 ? min(spent / cap, 1) : 0
        let state = cap <= 0 ? "" : spent >= cap ? "Over budget" : frac >= 0.8 ? "Near budget" : ""
        let color: Color = spent >= cap && cap > 0 ? DS.red : frac >= 0.8 ? DS.amber : DS.accent
        HStack(spacing: 12) {
            AgentAvatar(agent: agent, size: 26)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(agent.name).font(.system(size: 13, weight: .medium))
                    if !state.isEmpty { Label(state, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10.5, weight: .medium)).foregroundStyle(color) }
                    Spacer()
                    Text(String(format: "$%.2f", spent) + (cap > 0 ? String(format: " / $%.0f", cap) : "")).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                }
                if cap > 0 {
                    SegmentMeter(fraction: frac, segments: 24, tint: color, height: 6)
                }
            }
            HStack(spacing: 4) {
                Text("$").foregroundStyle(DS.ink2)
                TextField("no cap", value: $budget, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.tile).frame(width: 70)
                    .onSubmit { save() }
                    .onChange(of: budget) { _, _ in save() }
            }
            .help("Monthly budget for \(agent.name) (0 = no cap)")
        }
    }

    private func save() {
        guard var a = Crew.shared.agents.first(where: { $0.id == agent.id }) else { return }
        let v: Double? = budget > 0 ? budget : nil
        guard a.budgetUSD != v else { return }
        a.budgetUSD = v
        Crew.shared.save(a); Crew.shared.load()
    }
}
