import Charts
import SwiftUI

/// Spend by day, agent and model, with overall and per-agent budgets.
struct UsagePage: View {
    @ObservedObject var spend = Spend.shared
    @ObservedObject var crew = Crew.shared
    @State private var hovered: Date?

    var body: some View {
        PageScaffold(title: "Usage", subtitle: "What the crew spends on Claude, and the limits you set",
                     actions: {
                         Button { NSWorkspace.shared.open(Brand.dataDir.appendingPathComponent("spend.jsonl")) } label: { Label("Raw log", systemImage: "doc.text") }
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
        return SettingsSection(title: "Last 30 days") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let h = hovered, let p = data.first(where: { Calendar.current.isDate($0.day, inSameDayAs: h) }) {
                        Text("\(p.day.formatted(.dateTime.month(.abbreviated).day())) · \(usd(p.cost))").font(.system(size: 12, weight: .medium)).monospacedDigit()
                    } else {
                        Text("Daily spend").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Chart {
                    ForEach(data, id: \.day) { p in
                        BarMark(x: .value("Day", p.day, unit: .day), y: .value("USD", p.cost), width: .ratio(0.7))
                            .foregroundStyle(hovered.map { Calendar.current.isDate($0, inSameDayAs: p.day) } == true ? Palette.accent : Palette.accent.opacity(0.65))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                    }
                    if spend.dailyBudget > 0 {
                        RuleMark(y: .value("Daily budget", spend.dailyBudget))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary)
                            .annotation(position: .top, alignment: .leading) { Text("daily budget").font(.system(size: 10)).foregroundStyle(.secondary) }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine().foregroundStyle(Color.primary.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text(usd(d)).font(.system(size: 10)) } } } }
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(.system(size: 10)) } }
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
                .frame(height: 170)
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
                Hint("0 means no limit. You get a notification at 80% and at 100%. Per-agent budgets are set in the rows above; helpers and sub-agents count toward the agent that started them. Prices are estimates from published per-token rates.")
            }
        }
    }

    private var models: some View {
        let m = spend.monthByModel.sorted { $0.value > $1.value }
        return SettingsSection(title: "By model · this month") {
            VStack(spacing: 6) {
                if m.isEmpty { Hint("No calls yet this month.") }
                ForEach(m, id: \.key) { k, v in
                    HStack { Text(k).font(.system(size: 12, design: .monospaced)); Spacer(); Text(usd(v)).monospacedDigit().font(.system(size: 12.5)) }
                }
            }
        }
    }
}

struct StatTile: View {
    let label: String, value: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.8).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
    }
}

struct BudgetField: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12.5))
            Text("$").foregroundStyle(.secondary)
            TextField("0", value: $value, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.roundedBorder).frame(width: 80)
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
        let color: Color = spent >= cap && cap > 0 ? Palette.red : frac >= 0.8 ? Palette.amber : Color.primary.opacity(0.55)
        HStack(spacing: 12) {
            AgentAvatar(agent: agent, size: 26)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(agent.name).font(.system(size: 13, weight: .medium))
                    if !state.isEmpty { Label(state, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10.5, weight: .medium)).foregroundStyle(color) }
                    Spacer()
                    Text(String(format: "$%.2f", spent) + (cap > 0 ? String(format: " / $%.0f", cap) : "")).font(.system(size: 12.5)).monospacedDigit()
                }
                if cap > 0 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.07))
                            Capsule().fill(color).frame(width: max(4, g.size.width * frac))
                        }
                    }.frame(height: 5)
                }
            }
            HStack(spacing: 4) {
                Text("$").foregroundStyle(.secondary)
                TextField("no cap", value: $budget, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 70)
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
