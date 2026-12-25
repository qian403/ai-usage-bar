import Foundation

/// 一天的用量。
public struct DayUse: Hashable, Sendable {
    public var tokens = 0
    public var cost = 0.0
    public init(tokens: Int = 0, cost: Double = 0) { (self.tokens, self.cost) = (tokens, cost) }
    public func value(_ metric: Metric) -> Double { metric == .cost ? cost : Double(tokens) }
}

public extension Sequence where Element == UsageRow {
    /// 每天的用量。只有 Claude 分得出帳號：token 數來自逐則回應，費用依該帳號當天的 token 比例分攤。
    func daily(tool: String?, account: String?, hours: [HourBucket]) -> [String: DayUse] {
        var days: [String: DayUse] = [:]
        for row in self where account != nil ? row.tool == "claude" : tool == nil || row.tool == tool {
            days[row.day, default: DayUse()].tokens += row.tokens.total
            days[row.day, default: DayUse()].cost += row.cost ?? 0
        }
        guard let account else { return days }
        var all: [String: Int] = [:], own: [String: Int] = [:]
        for bucket in hours where bucket.tool == "claude" {
            let day = Day.key(bucket.date)
            all[day, default: 0] += bucket.tokens
            if bucket.account == account { own[day, default: 0] += bucket.tokens }
        }
        return own.reduce(into: [:]) { result, item in
            guard item.value > 0 else { return }
            result[item.key] = DayUse(tokens: item.value, cost: (days[item.key]?.cost ?? 0) * Double(item.value) / Double(all[item.key]!))
        }
    }
}

public extension Day {
    /// 最近幾週，每週從週一開始，最後一週只到今天。
    static func weeks(_ count: Int, through today: String) -> [[String]] {
        guard count > 0 else { return [] }
        let first = calendar(.current).date(byAdding: .day, value: -7 * (count - 1), to: date(Period.week.start(of: today)))!
        let days = range(from: key(first), through: today)
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<Swift.min($0 + 7, days.count)]) }
    }
}

/// 熱力圖的深淺，0 到 1。以第 95 百分位當最深，單一極端的日子才不會讓其他格子都看起來一樣淡；
/// 開根號讓低用量之間也分得出來。
public struct HeatScale: Sendable {
    private let top: Double
    public init(_ values: some Sequence<Double>) {
        let used = values.filter { $0 > 0 }.sorted()
        top = used.isEmpty ? 1 : used[Int(Double(used.count - 1) * 0.95)]
    }
    public func level(_ value: Double) -> Double { value <= 0 ? 0 : min(1, 0.15 + 0.85 * (value / top).squareRoot()) }
}
