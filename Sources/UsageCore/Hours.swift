import Foundation

/// 某小時、某工具（Claude 再細分到帳號）的 token 數。
public struct HourBucket: Codable, Hashable, Sendable {
    /// 自 1970 年起算的第幾個小時。
    public var hour: Int
    public var tool: String
    public var account: String?
    public var tokens: Int
    public var date: Date { Date(timeIntervalSince1970: Double(hour) * 3600) }
}

/// 用時區把 ccusage 的日報切成小時：某個時區的一天正好從想要的那個小時開始，
/// 「某時刻起的總量」相減就是每小時的量。去重與計價因此都和其他畫面一致。
enum HourMath {
    /// 讓指定的整點成為午夜的固定時區，以及那一天的日期。
    static func midnight(at hour: Int) -> (zone: String, day: String) {
        var offset = (24 - hour % 24) % 24
        if offset > 14 { offset -= 24 }
        return (zone(offset), Day.key(Date(timeIntervalSince1970: Double(hour + offset) * 3600), TimeZone(identifier: "UTC")!))
    }
    /// `Etc/GMT` 的正負號和一般寫法相反。
    static func zone(_ offset: Int) -> String { offset == 0 ? "Etc/GMT" : "Etc/GMT\(offset > 0 ? "-" : "+")\(abs(offset))" }
    /// 24 個時區，各自的午夜剛好涵蓋一天的每個整點。
    static let offsets = Array(-9...14)

    static func hour(day: String, offset: Int) -> Int {
        Int(Day.date(day, TimeZone(identifier: "UTC")!).timeIntervalSince1970 / 3600) - offset
    }
    /// `starting[h]` 是從 h 開始那 24 小時的量，換算成每小時的量。
    static func hourly<Value: SignedNumeric & Comparable>(_ starting: [Int: Value], through now: Int) -> [Int: Value] {
        guard let first = starting.keys.min() else { return [:] }
        var after: [Int: Value] = [:], result: [Int: Value] = [:]
        for hour in stride(from: now, through: first, by: -1) {
            after[hour] = (starting[hour] ?? 0) + (after[hour + 24] ?? 0)
            let value = after[hour]! - (after[hour + 1] ?? 0)
            if value > 0 { result[hour] = value }
        }
        return result
    }

    /// 只重讀 `first` 以後的小時：`since[h]` 是第 h 個小時到現在的總量，相鄰的相減就是那個小時的。
    /// `total` 是從 `old` 最早那個小時起的總量。和沿用的部分對不起來，代表更早的紀錄也變了，回傳 nil。
    static func extend(_ old: [HourBucket], from first: Int, since: [Int: [String: Int]], total: [String: Int]) -> [HourBucket]? {
        let kept = old.filter { $0.hour < first }, sums = kept.reduce(into: [String: Int]()) { $0[$1.tool, default: 0] += $1.tokens }
        let recent = since[first] ?? [:]
        guard Set(total.keys).union(sums.keys).union(recent.keys).allSatisfy({ total[$0, default: 0] - recent[$0, default: 0] == sums[$0, default: 0] }) else { return nil }
        return kept + since.flatMap { hour, tools in
            tools.compactMap { tool, tokens in
                let used = tokens - (since[hour + 1]?[tool] ?? 0)
                return used > 0 ? HourBucket(hour: hour, tool: tool, tokens: used) : nil
            }
        }
    }
}

/// 一個小時，以及那段時間的用量。
/// 時區和 UTC 差半小時的地方，第一段和最後一段只有半小時，其餘從半點開始，因為 ccusage 只能從整點時區的午夜切。
public struct HourSlot: Equatable, Sendable {
    public var start, end: Date
    public var rows: [UsageRow]
    public var id: String { String(Int(start.timeIntervalSince1970)) }
    public var middle: Date { start + end.timeIntervalSince(start) / 2 }

    /// 某個時刻，以及讓它成為午夜的時區與日期。
    struct Boundary: Equatable {
        var date: Date; var zone, day: String
        init(date: Date, zone: String, day: String) { (self.date, self.zone, self.day) = (date, zone, day) }
        /// 自 1970 年起算的第幾個小時。
        init(hour: Int) {
            (zone, day) = HourMath.midnight(at: hour)
            date = Date(timeIntervalSince1970: Double(hour) * 3600)
        }
    }

    /// 一天的每個分界，頭尾是當地的午夜。日光節約時間切換的那天會是 23 或 25 段。
    static func boundaries(of day: String, _ timeZone: TimeZone) -> [Boundary] {
        let start = Day.date(day, timeZone), next = Day.key(Day.calendar(timeZone).date(byAdding: .day, value: 1, to: start)!, timeZone)
        let end = Day.date(next, timeZone)
        let hours = (Int(start.timeIntervalSince1970 / 3600) + 1)..<Int((end.timeIntervalSince1970 / 3600).rounded(.up))
        return [Boundary(date: start, zone: timeZone.identifier, day: day)]
            + hours.map(Boundary.init(hour:))
            + [Boundary(date: end, zone: timeZone.identifier, day: next)]
    }

    /// `since[i]` 是第 i 個分界之後的全部用量，相鄰的相減就是那一段的用量。還沒到的分界沒有資料。
    /// `kept` 是沿用的小時，依開始時間找。
    static func slots(_ boundaries: [Boundary], since: [Int: [UsageRow]], kept: [Date: HourSlot] = [:]) -> [HourSlot] {
        zip(boundaries, boundaries.dropFirst()).enumerated().compactMap { index, pair in
            if let old = kept[pair.0.date], old.end == pair.1.date { return old }
            guard let from = since[index] else { return nil }
            return HourSlot(start: pair.0.date, end: pair.1.date, rows: subtract(since[index + 1] ?? [], from: from, day: Day.key(pair.0.date)))
        }
    }
    /// 已經開始、又沒有沿用的小時，頭尾的分界都要讀。
    static func unread(_ boundaries: [Boundary], kept: [Date: HourSlot], at now: Date) -> [Int] {
        let missing = boundaries.indices.dropLast().filter { kept[boundaries[$0].date]?.end != boundaries[$0 + 1].date }
        return Set(missing.flatMap { [$0, $0 + 1] }).filter { boundaries[$0].date <= now }.sorted()
    }

    private struct Key: Hashable { var tool, session, model: String }
    private static func subtract(_ later: [UsageRow], from rows: [UsageRow], day: String) -> [UsageRow] {
        func totals(_ rows: [UsageRow]) -> [Key: Summary] {
            rows.reduce(into: [:]) { $0[Key(tool: $1.tool, session: $1.session, model: $1.model), default: Summary(id: "", label: "")].add($1) }
        }
        let later = totals(later)
        return totals(rows).compactMap { key, total in
            let rest = later[key], tokens = total.tokens - (rest?.tokens ?? Tokens())
            let used = Tokens(input: max(0, tokens.input), output: max(0, tokens.output), cacheWrite: max(0, tokens.cacheWrite), cacheRead: max(0, tokens.cacheRead))
            guard used.total > 0 else { return nil }
            return UsageRow(day: day, tool: key.tool, session: key.session, model: key.model, tokens: used, cost: total.hasPriced ? max(0, total.cost - (rest?.cost ?? 0)) : nil, lastActivity: total.lastActivity)
        }
    }
}

public extension Sequence where Element == HourSlot {
    /// 有用量的小時，由新到舊。
    func byHour(tool: String? = nil, timeZone: TimeZone = .current) -> [Summary] {
        compactMap { slot in
            let rows = slot.rows.filter { tool == nil || $0.tool == tool }
            guard !rows.isEmpty else { return nil }
            return rows.reduce(into: Summary(id: slot.id, label: Day.time(slot.start, timeZone))) { $0.add($1) }
        }.sorted { $0.id > $1.id }
    }
}

public extension Sequence where Element == HourBucket {
    /// 星期（0 是週一）乘小時的總量。
    func heatmap(tool: String?, account: String?, from: String, through: String, timeZone: TimeZone = .current) -> [[Int]] {
        let calendar = Day.calendar(timeZone)
        var grid = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        for bucket in self where (tool == nil || bucket.tool == tool) && (account == nil || bucket.account == account) {
            let day = Day.key(bucket.date, timeZone)
            guard day >= from, day <= through else { continue }
            let parts = calendar.dateComponents([.weekday, .hour], from: bucket.date)
            grid[(parts.weekday! + 5) % 7][parts.hour!] += bucket.tokens
        }
        return grid
    }
}

/// 一個工作階段在這個小時的消耗遠高於平常。
public struct Spike: Equatable, Sendable {
    public var tool: String
    public var session: String
    public var project: String?
    public var cost: Double
    /// 同一工具每個工作階段每小時的中位數。
    public var typical: Double
}

/// 「平常」是最近 14 天同一工具每個工作階段每小時的費用。
/// 門檻取第 95 百分位的兩倍：這樣一般的重度使用不會觸發，只有明顯離群的才會。
struct SpikeBaseline: Codable, Equatable {
    static let days = 14, minimumSamples = 50, minimumCost = 1.0
    struct Sample: Codable, Equatable { var hour: Int; var tool: String; var cost: Double }
    /// 已經算到哪個小時（不含）。
    var through: Int?
    var samples: [Sample] = []

    mutating func prune(before hour: Int) { samples.removeAll { $0.hour < hour } }

    func limit(for tool: String) -> (threshold: Double, typical: Double)? {
        let costs = samples.filter { $0.tool == tool }.map(\.cost).sorted()
        guard costs.count >= Self.minimumSamples else { return nil }
        return (Swift.max(costs[Int(Double(costs.count) * 0.95)] * 2, Self.minimumCost), costs[costs.count / 2])
    }
}
