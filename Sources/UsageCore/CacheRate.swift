import Foundation

public extension Summary {
    /// 輸入 token 裡從快取讀取的比例。各工具的 `input` 都不含快取，所以分母要三項相加。
    var cacheRate: Double? {
        let input = tokens.input + tokens.cache
        return input > 0 ? Double(tokens.cacheRead) / Double(input) : nil
    }
    // Table 排序用
    var cacheOrder: Double { cacheRate ?? -1 }
    var inputTotal: Int { tokens.input + tokens.cache }
}

/// 快取命中率，輸入量大的在前。
public struct CacheRates: Sendable {
    public var overall: Summary
    public var tools: [Summary]
    public var projects: [Summary]

    /// 紀錄裡沒有快取欄位的工具，算進去會被當成 0%。
    static let unreported: Set = ["vscode"]

    public init(rows: [UsageRow], roots: [String: String] = [:]) {
        let rows = rows.filter { !Self.unreported.contains($0.tool) }.mergingRepos(roots)
        func ranked(_ items: [Summary]) -> [Summary] { items.filter { $0.inputTotal > 0 }.sorted { ($0.inputTotal, $1.id) > ($1.inputTotal, $0.id) } }
        overall = rows.total()
        tools = ranked(rows.byTool())
        projects = ranked(rows.byProject())
    }

    /// 專案依 repo 合併。
    public static func load(_ rows: [UsageRow]) async -> CacheRates {
        CacheRates(rows: rows, roots: RepoLocator.roots(of: Set(rows.compactMap(\.project))))
    }
}
