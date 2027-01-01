import Foundation

/// 畫面上可以選的時間範圍。
public enum DateSpan: String, Codable, CaseIterable, Sendable {
    case today, h24, d3, d7, d30, d90, thisWeek, thisMonth, all

    /// 以日期為單位的範圍。「24 小時」要用每小時的用量，只有日期的地方不能選。
    public static let days = allCases.filter { $0 != .h24 }

    public var label: String {
        switch self {
        case .today: loc("Today"); case .h24: loc("24 hours"); case .d3: "3d"; case .d7: "7d"; case .d30: "30d"; case .d90: "90d"
        case .thisWeek: loc("This week"); case .thisMonth: loc("This month"); case .all: loc("All time")
        }
    }
    /// 起訖是同一天時回傳那一天，圖表改用小時。
    public static func singleDay(_ bounds: (from: String, through: String), at now: Date) -> String? {
        bounds.from == min(bounds.through, Day.key(now)) ? bounds.from : nil
    }
    /// 起訖日期（含）。「3d」是含今天在內的三天；「24 小時」只能給出碰到的日子。
    public func bounds(at now: Date) -> (from: String, through: String) {
        func back(_ days: Int) -> String { Day.key(Day.calendar(.current).date(byAdding: .day, value: 1 - days, to: now)!) }
        let today = Day.key(now)
        return switch self {
        case .today: (today, today); case .h24: (Day.key(now - 86_400), today); case .d3: (back(3), "9999"); case .d7: (back(7), "9999"); case .d30: (back(30), "9999"); case .d90: (back(90), "9999")
        case .thisWeek: (Period.week.start(of: today), "9999"); case .thisMonth: (Period.month.start(of: today), "9999"); case .all: ("0000", "9999")
        }
    }
}

/// 圖表以小時為單位時的範圍。
public enum HourWindow: Hashable, Sendable {
    /// 從當地的 0:00 到隔天的 0:00。
    case day(String)
    /// 從 24 小時前到現在。ccusage 只能從整點切，所以從 24 小時前所在的那個整點算起。
    case last24Hours

    func boundaries(at now: Date, _ timeZone: TimeZone = .current) -> [HourSlot.Boundary] {
        switch self {
        case .day(let day): return HourSlot.boundaries(of: day, timeZone)
        case .last24Hours:
            let hour = Int(now.timeIntervalSince1970 / 3600)
            return (hour - 24...hour + 1).map(HourSlot.Boundary.init(hour:))
        }
    }
    /// 圖表的頭尾。
    public func range(at now: Date) -> ClosedRange<Date> {
        let boundaries = boundaries(at: now)
        return boundaries.first!.date...boundaries.last!.date
    }
}

/// 用量頁最顯眼的數字。
public struct RangeSummary {
    public var headline: Summary
    public var tools: [Summary]

    /// `rows` 是範圍內的紀錄。這裡的每個數字都要跟著範圍走，否則切換範圍看起來會像沒有反應。
    public init(rows: [UsageRow]) {
        headline = rows.total()
        tools = rows.byTool().sorted { $0.total > $1.total }
    }
}
