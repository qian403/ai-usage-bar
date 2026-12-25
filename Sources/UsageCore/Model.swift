import Foundation

public struct Tokens: Codable, Hashable, Sendable {
    public var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) {
        (self.input, self.output, self.cacheWrite, self.cacheRead) = (input, output, cacheWrite, cacheRead)
    }
    public var total: Int { input + output + cacheWrite + cacheRead }
    public var cache: Int { cacheWrite + cacheRead }
    public static func + (a: Tokens, b: Tokens) -> Tokens {
        Tokens(input: a.input + b.input, output: a.output + b.output,
               cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead)
    }
    public static func - (a: Tokens, b: Tokens) -> Tokens {
        Tokens(input: a.input - b.input, output: a.output - b.output,
               cacheWrite: a.cacheWrite - b.cacheWrite, cacheRead: a.cacheRead - b.cacheRead)
    }
}

/// 所有工具共用的用量紀錄：某天、某工具、某 session、某模型。
public struct UsageRow: Codable, Hashable, Sendable {
    public var day: String
    public var tool: String
    public var session: String
    public var model: String
    public var project: String?
    public var tokens: Tokens
    /// nil 表示沒有公開價格可以估算。
    public var cost: Double?
    public var lastActivity: Date?

    public init(day: String, tool: String, session: String, model: String, project: String? = nil,
                tokens: Tokens, cost: Double?, lastActivity: Date? = nil) {
        (self.day, self.tool, self.session, self.model) = (day, tool, session, model)
        (self.project, self.tokens, self.cost, self.lastActivity) = (project, tokens, cost, lastActivity)
    }
}

/// 5 小時計費區間。
public struct Block: Codable, Hashable, Sendable, Identifiable {
    public struct BurnRate: Codable, Hashable, Sendable { public var costPerHour: Double; public var tokensPerMinute: Double }
    public struct Projection: Codable, Hashable, Sendable { public var totalCost: Double; public var totalTokens: Int }
    public var id: String
    public var startTime: Date
    public var endTime: Date
    public var isActive: Bool
    public var isGap: Bool
    public var costUSD: Double
    public var totalTokens: Int
    public var burnRate: BurnRate?
    public var projection: Projection?
    /// 帳號代號，和 `Account.id` 相同；nil 是無法歸屬。
    public var account: String?
    /// nil 是 Claude。
    public var tool: String?

    public func isCurrent(at now: Date) -> Bool { isActive && !isGap && endTime > now }
    public func elapsedFraction(at now: Date) -> Double {
        min(1, max(0, now.timeIntervalSince(startTime) / endTime.timeIntervalSince(startTime)))
    }
}

public enum Day {
    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        return calendar
    }
    public static func key(_ date: Date, _ timeZone: TimeZone = .current) -> String {
        let c = calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    /// 一律 24 小時制的「13:00」。系統格式拿掉上下午後，中文、韓文和英文會寫成「01:00」。
    public static func time(_ date: Date, _ timeZone: TimeZone = .current) -> String {
        let c = calendar(timeZone).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }
    public static func date(_ key: String, _ timeZone: TimeZone = .current) -> Date {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return .distantPast }
        return calendar(timeZone).date(from: DateComponents(year: p[0], month: p[1], day: p[2])) ?? .distantPast
    }
    public static func range(from: String, through: String) -> [String] {
        var result: [String] = [], day = date(from)
        let end = date(through)
        while day <= end, day > .distantPast {
            result.append(key(day))
            day = calendar(.current).date(byAdding: .day, value: 1, to: day)!
        }
        return result
    }
}

public func parseISO(_ text: String) -> Date? {
    (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        ?? (try? Date(text, strategy: .iso8601))
}
