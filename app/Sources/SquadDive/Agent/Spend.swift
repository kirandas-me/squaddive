import Foundation
import UserNotifications

extension Spend.Bucket: Kept {
    static var blank: Self { .init() }
    static var needs: [String] { [] }
}

/// Every model call's cost, by day, agent and model — and the budgets that cap it.
/// Totals live in ~/.squaddive/spend.json; each call is also appended to ~/.squaddive/spend.jsonl.
@MainActor
final class Spend: ObservableObject {
    static let shared = Spend()

    struct Bucket: Codable, Equatable {
        var cost = 0.0, calls = 0, input = 0, output = 0, cacheRead = 0, cacheWrite = 0, searches = 0
        var byModel: [String: Double] = [:]
        /// Calls to models whose price nobody told us, by model. Their cost is not in any total. Optional so older files still load.
        var unpriced: [String: Int]?
        mutating func add(_ b: Bucket) {
            cost += b.cost; calls += b.calls; input += b.input; output += b.output
            cacheRead += b.cacheRead; cacheWrite += b.cacheWrite; searches += b.searches
            for (m, c) in b.byModel { byModel[m, default: 0] += c }
            if let u = b.unpriced { unpriced = (unpriced ?? [:]).merging(u, uniquingKeysWith: +) }
        }
    }

    /// day ("2026-12-06") → agent id → bucket
    @Published private(set) var days: [String: [String: Bucket]] = [:]

    // Budgets (USD; 0 = none). Per-agent monthly budgets live on AgentProfile.budgetUSD.
    @Published var monthlyBudget: Double { didSet { d.set(monthlyBudget, forKey: "budgetMonthly") } }
    @Published var dailyBudget: Double { didSet { d.set(dailyBudget, forKey: "budgetDaily") } }
    /// true: stop agents when a budget is reached. false: only warn.
    @Published var hardStop: Bool { didSet { d.set(hardStop, forKey: "budgetHardStop") } }

    private let d = UserDefaults.standard
    private var file: URL { Brand.dataDir.appendingPathComponent("spend.json") }
    private var log: URL { Brand.dataDir.appendingPathComponent("spend.jsonl") }
    private var warned: Set<String> = []

    init() {
        monthlyBudget = d.double(forKey: "budgetMonthly")
        dailyBudget = d.double(forKey: "budgetDaily")
        hardStop = d.object(forKey: "budgetHardStop") as? Bool ?? true
        days = SafeStore.load(file) { $0.maps() } ?? [:]
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
    static var monthPrefix: String { String(dayKey().prefix(7)) }

    /// USD per million tokens: (input, output, cache read). Cache writes cost 1.25× input. nil when the price isn't known.
    static func prices(_ model: String) -> (Double, Double, Double)? {
        if Settings.provider(of: model).isOther { return ModelCatalog.shared.price(model) }
        switch model {
        // OpenAI list prices; cached input billed at 10% of input (assumed — the models page doesn't list it).
        case let m where m.contains("astra"): return (8, 40, 0.80)
        case let m where m.contains("gpt") && m.contains("sol"): return (2, 10, 0.20)
        case let m where m.contains("terra"): return (1, 5, 0.10)
        case let m where m.contains("luna"): return (0.10, 0.50, 0.01)
        case let m where m.hasPrefix("gpt"): return (2, 10, 0.20)
        case let m where m.contains("haiku"): return (0.10, 0.50, 0.01)
        case let m where m.contains("sonnet"): return (2, 10, 0.10)
        case let m where m.contains("fable"): return (8, 40, 0.20)
        default: return (4, 20, 0.20)
        }
    }

    /// Records one API response. Returns its cost.
    @discardableResult
    func record(_ resp: [String: Any], model: String, agentID: String, kind: String = "chat") -> Double {
        guard let u = resp["usage"] as? [String: Any] else { return 0 }
        let model = resp["_model"] as? String ?? model  // the model that actually ran (after key-based resolution)
        var b = Bucket()
        b.input = u["input_tokens"] as? Int ?? 0
        b.output = u["output_tokens"] as? Int ?? 0
        b.cacheWrite = u["cache_creation_input_tokens"] as? Int ?? 0
        b.cacheRead = u["cache_read_input_tokens"] as? Int ?? 0
        b.searches = (u["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int ?? 0
        if let charged = u["cost_usd"] as? Double {
            b.cost = charged   // the provider's own figure, searches included
        } else if let (pin, pout, pcr) = Self.prices(model) {
            b.cost = (Double(b.input) * pin + Double(b.cacheWrite) * pin * 1.25 + Double(b.cacheRead) * pcr + Double(b.output) * pout) / 1_000_000
                + Double(b.searches) * 0.01
        } else { b.unpriced = [model: 1] }
        b.calls = 1
        b.byModel[model] = b.cost
        let day = Self.dayKey()
        days[day, default: [:]][agentID, default: Bucket()].add(b)
        let line = ["t": ISO8601DateFormatter().string(from: Date()), "agent": agentID, "model": model, "kind": kind,
                    "cost": b.unpriced != nil ? NSNull() : (b.cost * 1_000_000).rounded() / 1_000_000, "in": b.input, "out": b.output, "cr": b.cacheRead, "cw": b.cacheWrite] as [String: Any]
        if let data = try? JSONSerialization.data(withJSONObject: line), let h = try? FileHandle(forWritingTo: log) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data + Data("\n".utf8)); try? h.close()
        } else if let data = try? JSONSerialization.data(withJSONObject: line) {
            try? (data + Data("\n".utf8)).write(to: log)
        }
        scheduleSave()
        warnIfNear(agentID)
        return b.cost
    }

    /// The totals file is small (one entry per day per agent), so it is written on every call: nothing is lost on quit.
    private func scheduleSave() {
        guard let data = try? JSONEncoder().encode(days) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Totals

    func total(day: String) -> Double { days[day]?.values.reduce(0) { $0 + $1.cost } ?? 0 }
    var today: Double { total(day: Self.dayKey()) }
    /// Calls today that no total includes because the model's price isn't known.
    var unpricedToday: Int { days[Self.dayKey()]?.values.reduce(0) { $0 + ($1.unpriced?.values.reduce(0, +) ?? 0) } ?? 0 }
    var thisMonth: Double { days.filter { $0.key.hasPrefix(Self.monthPrefix) }.values.flatMap(\.values).reduce(0) { $0 + $1.cost } }
    func month(agent: String) -> Bucket {
        var b = Bucket()
        for (day, agents) in days where day.hasPrefix(Self.monthPrefix) {
            for (id, x) in agents where id == agent || id.hasPrefix(agent + "-sub-") { b.add(x) }
        }
        return b
    }
    var monthByModel: [String: Double] {
        var out: [String: Double] = [:]
        for (day, agents) in days where day.hasPrefix(Self.monthPrefix) { for b in agents.values { for (m, c) in b.byModel { out[m, default: 0] += c } } }
        return out
    }
    var monthTotals: Bucket {
        var b = Bucket()
        for (day, agents) in days where day.hasPrefix(Self.monthPrefix) { agents.values.forEach { b.add($0) } }
        return b
    }
    /// Straight-line projection of this month's spend.
    var projectedMonth: Double {
        let cal = Calendar.current
        let day = Double(cal.component(.day, from: Date()))
        let daysInMonth = Double(cal.range(of: .day, in: .month, for: Date())?.count ?? 30)
        return day > 0 ? thisMonth / day * daysInMonth : thisMonth
    }
    func lastDays(_ n: Int) -> [(day: Date, cost: Double)] {
        (0..<n).reversed().map { i in
            let date = Calendar.current.date(byAdding: .day, value: -i, to: Calendar.current.startOfDay(for: Date()))!
            return (date, total(day: Self.dayKey(date)))
        }
    }

    // MARK: Budgets

    /// Set while pictures of the app are taken with sample data, so nothing on screen can start real, paid work.
    var samplesOnly = false

    /// The budget an agent would exceed by working now, as a sentence; nil when it may run.
    func blocked(agentID: String) -> String? {
        if samplesOnly { return "Samples only: nothing here may reach a model." }
        guard hardStop else { return nil }
        if dailyBudget > 0, today >= dailyBudget { return String(format: "Daily budget reached ($%.2f of $%.2f).", today, dailyBudget) }
        if monthlyBudget > 0, thisMonth >= monthlyBudget { return String(format: "Monthly budget reached ($%.2f of $%.2f).", thisMonth, monthlyBudget) }
        let root = agentID.components(separatedBy: "-sub-").first ?? agentID
        if let a = Crew.shared.agents.first(where: { $0.id == root }), let cap = a.budgetUSD, cap > 0 {
            let spent = month(agent: root).cost
            if spent >= cap { return String(format: "%@'s monthly budget reached ($%.2f of $%.2f).", a.name, spent, cap) }
        }
        return nil
    }

    private func warnIfNear(_ agentID: String) {
        var checks: [(String, Double, Double)] = [("day-\(Self.dayKey())", today, dailyBudget), ("month-\(Self.monthPrefix)", thisMonth, monthlyBudget)]
        let root = agentID.components(separatedBy: "-sub-").first ?? agentID
        if let a = Crew.shared.agents.first(where: { $0.id == root }), let cap = a.budgetUSD, cap > 0 {
            checks.append(("\(root)-\(Self.monthPrefix)", month(agent: root).cost, cap))
        }
        for (key, spent, cap) in checks where cap > 0 && spent >= cap * 0.8 {
            let level = spent >= cap ? "over" : "near"
            guard warned.insert("\(key)-\(level)").inserted else { continue }
            let what = key.hasPrefix("day") ? "daily budget" : key.hasPrefix("month") ? "monthly budget" : "\(Crew.shared.agents.first { $0.id == root }?.name ?? root)'s budget"
            let body = String(format: "$%.2f of $%.2f %@ used.", spent, cap, what) + (level == "over" ? (hardStop ? " Agents are paused until it resets or you raise it." : "") : "")
            guard Brand.isTheApp else { continue }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            let content = UNMutableNotificationContent()
            content.title = level == "over" ? "Budget reached" : "80% of budget used"
            content.body = body
            if key.hasPrefix(root) { content.userInfo = ["agent": root] }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key + level, content: content, trigger: nil))
        }
    }
}
