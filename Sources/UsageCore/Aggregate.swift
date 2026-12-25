import Foundation

/// 一組紀錄的合計。
public struct Summary: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var tool: String?
    public var project: String?
    public var tokens = Tokens()
    public var cost = 0.0
    public var hasPriced = false
    public var hasUnpriced = false
    public var lastActivity: Date?

    init(id: String, label: String, tool: String? = nil, project: String? = nil) {
        (self.id, self.label, self.tool, self.project) = (id, label, tool, project)
    }
    mutating func add(_ row: UsageRow) {
        tokens = tokens + row.tokens
        if let value = row.cost { cost += value; hasPriced = true } else { hasUnpriced = true }
        if let date = row.lastActivity { lastActivity = max(lastActivity ?? date, date) }
    }
    // Table 排序用
    public var total: Int { tokens.total }
    public var activity: Date { lastActivity ?? .distantPast }
}

public enum Period: String, CaseIterable, Sendable {
    case day, week, month
    public var component: Calendar.Component { switch self { case .day: .day; case .week: .weekOfYear; case .month: .month } }
    public func start(of day: String) -> String {
        switch self {
        case .day: day
        case .week: Day.key(Day.calendar(.current).dateInterval(of: .weekOfYear, for: Day.date(day))!.start)
        case .month: day.prefix(7) + "-01"
        }
    }
}

/// 工具在圖表裡的固定順序，也決定顏色。堆疊由下往上、圖例由左往右都照這個順序。
public let toolOrder = ["codex", "claude", "opencode", "omp", "kilo", "antigravity", "vscode", "pi"]

public extension Set<String> {
    /// 沒列在 `toolOrder` 的工具依代號排在後面。
    func inToolOrder() -> [String] {
        let known = toolOrder.filter(contains)
        return known + subtracting(known).sorted()
    }
}

public extension Sequence where Element == Block {
    /// 依開始時間排列；同時開始的照 `accounts` 的順序，不明的帳號在最後。
    func ordered(accounts: [String]) -> [Block] {
        func rank(_ block: Block) -> Int { block.account.flatMap(accounts.firstIndex) ?? accounts.count }
        return sorted { ($0.startTime, rank($0), $0.id) < ($1.startTime, rank($1), $1.id) }
    }
}

public extension Sequence where Element == UsageRow {
    /// 堆疊圖的資料：每個工具各期間的用量，工具的順序固定。
    func stacked(by period: Period) -> [(tool: String, items: [Summary])] {
        let groups = Dictionary(grouping: self, by: \.tool)
        return Set(groups.keys).inToolOrder().map { ($0, groups[$0]!.by(period)) }
    }
    func filtered(tool: String?, from: String, through: String) -> [UsageRow] {
        filter { (tool == nil || $0.tool == tool) && $0.day >= from && $0.day <= through }
    }
    func total() -> Summary { reduce(into: Summary(id: "total", label: loc("Total"))) { $0.add($1) } }

    func grouped(_ make: (UsageRow) -> Summary) -> [Summary] {
        var groups: [String: Summary] = [:]
        for row in self {
            let empty = make(row)
            groups[empty.id, default: empty].add(row)
        }
        // 先依代號排，之後依用量排時，同分的先後才固定。
        return groups.values.sorted { $0.id < $1.id }
    }
    func by(_ period: Period) -> [Summary] {
        grouped { let start = period.start(of: $0.day); return Summary(id: start, label: period == .month ? String(start.prefix(7)) : start) }.sorted { $0.id > $1.id }
    }
    func byTool() -> [Summary] {
        grouped { Summary(id: $0.tool, label: toolName($0.tool), tool: $0.tool) }.sorted { ($0.cost, $0.total) > ($1.cost, $1.total) }
    }
    func byModel() -> [Summary] {
        grouped { let name = Pricing.bareName($0.model); return Summary(id: name, label: name == "未標示" ? loc("Unlabeled") : name) }
            .sorted { ($0.cost, $0.total) > ($1.cost, $1.total) }
    }
    func byProject() -> [Summary] {
        grouped {
            let path = $0.project ?? ""
            return Summary(id: path, label: path.isEmpty ? loc("Unknown") : (path as NSString).abbreviatingWithTildeInPath)
        }.sorted { ($0.cost, $0.total) > ($1.cost, $1.total) }
    }
    func bySession() -> [Summary] {
        grouped {
            Summary(id: $0.tool + "/" + $0.session, label: String($0.session.split(separator: "/").last?.suffix(8) ?? ""),
                    tool: $0.tool, project: $0.project.map { ($0 as NSString).lastPathComponent })
        }.sorted { $0.activity > $1.activity }
    }
}
