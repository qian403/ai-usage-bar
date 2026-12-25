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
