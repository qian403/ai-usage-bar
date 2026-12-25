import Foundation
import Testing
@testable import UsageCore

@Suite struct Weekly {
    // 2026-06-15 是週一
    private func time(_ day: String, _ hour: Double = 12) -> Date { Day.date(day) + hour * 3600 }
    private func row(_ day: String, _ project: String?, _ tokens: Int, _ cost: Double) -> UsageRow {
        UsageRow(day: day, tool: "claude", session: "s", model: "m", project: project, tokens: Tokens(input: tokens), cost: cost)
    }
    @Test func comparesTwoWholeWeeks() {
        let rows = [row("2026-05-31", "/x", 999, 99), row("2026-06-01", "/x", 60, 9), row("2026-06-07", "/x", 40, 9),
                    row("2026-06-08", "/app", 50, 2), row("2026-06-10", "/app/web", 50, 2), row("2026-06-12", nil, 10, 9), row("2026-06-14", "/other", 40, 3), row("2026-06-15", "/other", 999, 99)]
        for now in [time("2026-06-15"), time("2026-06-21", 23.9)] {
            let digest = WeeklyDigest(rows: rows, roots: ["/app": "/app", "/app/web": "/app"], at: now)
            #expect(digest?.usage.total == 150 && digest?.previous.total == 100 && digest?.usage.cost == 16)
            #expect(digest?.topProject?.id == "/app") // 合併後 4 美元，「未知」不算
            #expect(digest?.message(cost: "$16.00", project: "app") == "150 tokens · $16.00 · 50% more than the week before\nTop project: app")
            #expect(digest?.message(cost: "$16.00", project: nil).contains("Top project") == false)
        }
    }
    @Test func withoutSomethingToCompare() {
        #expect(WeeklyDigest(rows: [row("2026-06-15", nil, 1, 1)], at: time("2026-06-15")) == nil)
        let first = WeeklyDigest(rows: [row("2026-06-09", nil, 5, 1)], at: time("2026-06-15"))
        #expect(first?.change == nil && first?.topProject == nil && first?.message(cost: "$1.00", project: nil) == "5 tokens · $1.00")
        #expect(WeeklyDigest(rows: [row("2026-06-02", nil, 1000, 1), row("2026-06-09", nil, 1001, 1)], at: time("2026-06-15"))?.changeText == "Same as the week before")
        #expect(WeeklyDigest(rows: [row("2026-06-02", nil, 100, 1), row("2026-06-09", nil, 25, 1)], at: time("2026-06-15"))?.changeText == "75% less than the week before")
    }
    @Test func oncePerWeekFromMondayMorning() {
        #expect(!WeeklyDigest.isDue(at: time("2026-06-15", 8.9), lastSent: nil) && WeeklyDigest.isDue(at: time("2026-06-15", 9), lastSent: nil))
        let sent = WeeklyDigest.week(of: time("2026-06-15", 9))
        #expect(sent == "2026-06-15" && !WeeklyDigest.isDue(at: time("2026-06-15", 10), lastSent: sent) && !WeeklyDigest.isDue(at: time("2026-06-21", 23), lastSent: sent))
        #expect(!WeeklyDigest.isDue(at: time("2026-06-22", 8), lastSent: sent) && WeeklyDigest.isDue(at: time("2026-06-24"), lastSent: sent)) // 週一沒開機，週三補發
    }
    @Test func waitsForFreshData() {
        let now = time("2026-06-15", 9)
        #expect(!WeeklyDigest.isComplete(updatedAt: nil, at: now) && !WeeklyDigest.isComplete(updatedAt: time("2026-06-14", 23), at: now) && WeeklyDigest.isComplete(updatedAt: time("2026-06-15", 0.1), at: now))
    }
}
