import Foundation

/// 畫面上可以選的時間範圍。
public enum DateSpan: String, Codable, CaseIterable, Sendable {
    case today, d3, d7, d30, d90, thisWeek, thisMonth, all

    public var label: String {
        switch self {
        case .today: loc("Today"); case .d3: "3d"; case .d7: "7d"; case .d30: "30d"; case .d90: "90d"
        case .thisWeek: loc("This week"); case .thisMonth: loc("This month"); case .all: loc("All time")
        }
    }
    /// 起訖是同一天時回傳那一天，圖表改用小時。
    public static func singleDay(_ bounds: (from: String, through: String), at now: Date) -> String? {
        bounds.from == min(bounds.through, Day.key(now)) ? bounds.from : nil
    }
    /// 起訖日期（含）。「3d」是含今天在內的三天。
    public func bounds(at now: Date) -> (from: String, through: String) {
        func back(_ days: Int) -> String { Day.key(Day.calendar(.current).date(byAdding: .day, value: 1 - days, to: now)!) }
        let today = Day.key(now)
        return switch self {
        case .today: (today, today); case .d3: (back(3), "9999"); case .d7: (back(7), "9999"); case .d30: (back(30), "9999"); case .d90: (back(90), "9999")
        case .thisWeek: (Period.week.start(of: today), "9999"); case .thisMonth: (Period.month.start(of: today), "9999"); case .all: ("0000", "9999")
        }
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
