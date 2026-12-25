import Foundation
import Testing
@testable import UsageCore

/// 堆疊圖的上下順序不能隨重畫或資料更新改變。
@Suite struct ChartOrderTests {
    private func row(_ tool: String, _ day: String = "2026-06-15", cost: Double = 1) -> UsageRow {
        UsageRow(day: day, tool: tool, session: "s", model: "m", tokens: Tokens(input: 1), cost: cost)
    }

    @Test func toolsKeepTheirOrder() {
        let expected = ["codex", "claude", "opencode", "vscode", "aaa", "zzz"]
        for round in 0..<50 {
            // 資料順序和用量大小都不影響。
            let rows = expected.flatMap { [row($0, cost: .random(in: 0...100)), row($0, "2026-06-16")] }.shuffled()
            let stacked = rows.stacked(by: .day)
            #expect(stacked.map(\.tool) == expected, "\(round)")
            #expect(stacked.allSatisfy { $0.items.map(\.id) == ["2026-06-16", "2026-06-15"] })
        }
    }
    /// 少了或多了工具，其他工具的先後不變。
    @Test func newToolsDoNotReorderTheOthers() {
        #expect([row("claude"), row("codex")].stacked(by: .week).map(\.tool) == ["codex", "claude"])
        #expect([row("pi"), row("claude"), row("new"), row("codex")].stacked(by: .week).map(\.tool) == ["codex", "claude", "pi", "new"])
        #expect(Set(toolOrder).inToolOrder() == toolOrder && Set<String>().inToolOrder().isEmpty)
    }
    /// 用量相同時，清單的先後也固定。
    @Test func tiesKeepTheirOrder() {
        for _ in 0..<50 {
            let rows = ["pi", "codex", "omp", "claude"].map { row($0) }.shuffled()
            #expect(rows.byTool().map(\.id) == ["claude", "codex", "omp", "pi"] && RangeSummary(rows: rows).tools.map(\.id) == ["claude", "codex", "omp", "pi"])
        }
    }
    /// 不同帳號的區間常在同一個整點開始，會疊在同一根。
    @Test func blocksStartingTogetherKeepTheirOrder() {
        func block(_ account: String?, _ hour: Double, _ id: String = "") -> Block {
            let start = Date(timeIntervalSince1970: hour * 3600)
            return Block(id: "\(account ?? "")|\(hour)\(id)", startTime: start, endTime: start + 18_000, isActive: false, isGap: false, costUSD: 1, totalTokens: 1, account: account)
        }
        let expected = [block("b", 1), block("a", 2), block("b", 2), block("gone", 2), block(nil, 2, "x"), block(nil, 2, "y"), block("a", 3)]
        for _ in 0..<50 { #expect(expected.shuffled().ordered(accounts: ["a", "b", "gone"]) == expected) }
    }
}
