import Foundation
import Testing
@testable import UsageCore

@Suite struct Ranges {
    private let now = Day.date("2026-06-15") + 43_200
    private func row(_ day: String, _ tool: String, _ tokens: Int) -> UsageRow {
        UsageRow(day: day, tool: tool, session: day + tool, model: "m", tokens: Tokens(input: tokens), cost: Double(tokens))
    }
    private var rows: [UsageRow] {
        [row("2026-06-15", "claude", 1), row("2026-06-13", "claude", 2), row("2026-06-12", "codex", 4), row("2026-06-09", "claude", 8),
         row("2026-06-08", "codex", 16), row("2026-05-17", "claude", 32), row("2026-05-16", "opencode", 64), row("2025-01-01", "opencode", 128)]
    }
    private func summary(_ span: DateSpan) -> RangeSummary {
        let bounds = span.bounds(at: now)
        return RangeSummary(rows: rows.filtered(tool: nil, from: bounds.from, through: bounds.through))
    }

    /// 擁有者回報的問題：切換 3d、7d、30d，最顯眼的數字完全一樣。
    @Test func headlineFollowsTheRange() {
        #expect([DateSpan.d3, .d7, .d30, .all].map { summary($0).headline.total } == [3, 15, 63, 255])
    }
    @Test func toolBreakdownFollowsTheRange() {
        #expect(summary(.d3).tools.map(\.id) == ["claude"])
        #expect(summary(.d7).tools.map(\.total) == [11, 4] && summary(.d30).tools.map(\.total) == [43, 20])
    }
    @Test func boundsIncludeToday() {
        #expect(DateSpan.today.bounds(at: now).from == "2026-06-15" && DateSpan.d3.bounds(at: now).from == "2026-06-13" && DateSpan.d30.bounds(at: now).from == "2026-05-17")
        #expect(DateSpan.thisWeek.bounds(at: now).from == "2026-06-15" && DateSpan.thisMonth.bounds(at: now).from == "2026-06-01")
    }
}
