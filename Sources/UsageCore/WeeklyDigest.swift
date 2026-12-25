import Foundation

/// 上一個完整的週（週一到週日）和前一週的比較。
public struct WeeklyDigest: Sendable {
    public var usage: Summary
    public var previous: Summary
    /// 費用最高的專案，依 repo 合併；上週的用量都沒有專案時是 nil。
    public var topProject: Summary?
    /// token 增減的比例；前一週沒有用量就無法比較。
    public var change: Double? { previous.total > 0 ? Double(usage.total) / Double(previous.total) - 1 : nil }

    /// 上週沒有用量就是 nil。
    public init?(rows: [UsageRow], roots: [String: String] = [:], at now: Date) {
        func monday(_ weeksAgo: Int) -> String { Day.key(Day.calendar(.current).date(byAdding: .day, value: -7 * weeksAgo, to: Self.monday(of: now))!) }
        let (this, last, before) = (monday(0), monday(1), monday(2))
        let week = rows.filter { $0.day >= last && $0.day < this }
        usage = week.total()
        previous = rows.filter { $0.day >= before && $0.day < last }.total()
        topProject = week.mergingRepos(roots).byProject().first { !$0.id.isEmpty }
        if usage.total == 0 { return nil }
    }

    public static func load(_ rows: [UsageRow], at now: Date) async -> WeeklyDigest? {
        WeeklyDigest(rows: rows, roots: RepoLocator.roots(of: Set(rows.compactMap(\.project))), at: now)
    }

    public var changeText: String? {
        change.map { change in
            let percent = Int((abs(change) * 100).rounded())
            return percent == 0 ? loc("Same as the week before") : change > 0 ? loc("%@ more than the week before", "\(percent)%") : loc("%@ less than the week before", "\(percent)%")
        }
    }
    /// 通知內文。`project` 是 nil 時不提專案。
    public func message(cost: String, project: String?) -> String {
        [["\(usage.total.compact) tokens · \(cost)", changeText].compactMap(\.self).joined(separator: " · "), project.map { loc("Top project: %@", $0) }]
            .compactMap(\.self).joined(separator: "\n")
    }

    // MARK: 發送時間

    static func monday(of now: Date) -> Date { Day.calendar(.current).dateInterval(of: .weekOfYear, for: now)!.start }
    /// 這一週的代號，用來記錄發過了沒。
    public static func week(of now: Date) -> String { Day.key(monday(of: now)) }
    /// 週一早上九點之後，這週還沒發過。週一沒開機就在開機後補發。
    public static func isDue(at now: Date, lastSent: String?) -> Bool {
        now >= Day.calendar(.current).date(bySettingHour: 9, minute: 0, second: 0, of: monday(of: now))! && (lastSent ?? "") < week(of: now)
    }
    /// 資料要在這週更新過，上週的數字才完整。
    public static func isComplete(updatedAt: Date?, at now: Date) -> Bool { updatedAt.map { $0 >= monday(of: now) } ?? false }
}
