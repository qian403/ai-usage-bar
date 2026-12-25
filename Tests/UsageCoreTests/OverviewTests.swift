import CoreGraphics
import Foundation
import Testing
@testable import UsageCore

@Suite("總覽版面") struct OverviewTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "test.overview.\(UUID())", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func savesAndLoads() {
        withDefaults { defaults in
            var layout = OverviewLayout.standard
            layout.sections[0].title = "我的用量"
            layout.sections[1].isCollapsed = true
            layout.sections[1].cards[0].tool = "codex"
            layout.sections[1].cards[0].metric = .tokens
            layout.save(to: defaults)
            #expect(OverviewLayout.load(from: defaults) == layout)
            OverviewLayout.reset(in: defaults)
            #expect(OverviewLayout.load(from: defaults).sections.map(\.title) == OverviewLayout.standard.sections.map(\.title))
        }
    }
    /// 舊版少了欄位、新版多了種類，都要保住其他卡片。
    @Test func migrates() {
        withDefaults { defaults in
            let json = #"{"version":99,"sections":[{"title":"A","cards":[{"kind":"usage"},{"kind":"未來的卡片","size":"small"},{"kind":"trend","size":"small","span":"d999","metric":"x"},{"kind":"models","size":"large","span":"d7"}]},{"title":"壞掉"},{"cards":[]}]}"#
            defaults.set(Data(json.utf8), forKey: "overview")
            let layout = OverviewLayout.load(from: defaults)
            #expect(layout.version == OverviewLayout.currentVersion && layout.sections.map(\.title) == ["A", ""])
            let cards = layout.sections[0].cards
            #expect(cards.map(\.kind) == [.usage, .trend, .models] && cards.map(\.size) == [.small, .wide, .large])
            #expect(cards.map(\.span) == [.d30, .d30, .d7] && cards[1].metric == .cost && Set(cards.map(\.id)).count == 3)
        }
    }
    @Test func fallsBackWhenUnreadable() {
        withDefaults { defaults in
            defaults.set(Data("壞掉".utf8), forKey: "overview")
            #expect(OverviewLayout.load(from: defaults).sections.count == OverviewLayout.standard.sections.count)
        }
    }
    @Test func moves() {
        var layout = OverviewLayout([OverviewSection("A", [.init(.lifetime), .init(.usage), .init(.tools)]), OverviewSection("B")])
        let ids = layout.sections[0].cards.map(\.id)
        layout.move(card: ids[0], onto: ids[2])
        #expect(layout.sections[0].cards.map(\.id) == [ids[1], ids[2], ids[0]])
        layout.move(card: ids[0], onto: ids[1])
        #expect(layout.sections[0].cards.map(\.id) == ids)
        layout.move(card: ids[0], by: 1)
        layout.move(card: ids[0], by: -1)
        layout.move(card: ids[0], by: -1)
        #expect(layout.sections[0].cards.map(\.id) == ids)
        layout.move(card: ids[1], onto: ids[1])
        layout.move(card: ids[1], toEndOf: layout.sections[1].id)
        #expect(layout.sections.map { $0.cards.map(\.id) } == [[ids[0], ids[2]], [ids[1]]])
        layout.move(card: ids[0], onto: ids[1])
        #expect(layout.sections[1].cards.map(\.id) == [ids[0], ids[1]])
        layout.remove(card: ids[1])
        layout.moveSection(layout.sections[0].id, by: 1)
        layout.moveSection(layout.sections[0].id, by: -1)
        #expect(layout.sections.map(\.title) == ["B", "A"] && layout.sections[0].cards.count == 1)
    }
    @Test func defaultsAreValid() {
        for card in OverviewLayout.standard.sections.flatMap(\.cards) { #expect(card.kind.sizes.contains(card.size)) }
    }
    /// 任何寬度、任何組合都不重疊、不超出，也保持順序。
    @Test func cardsNeverOverlapOrOverflow() {
        var random = SystemRandomNumberGenerator()
        for width in stride(from: 200.0, through: 2400, by: 37) {
            let sizes = (0..<12).map { _ in CardSize.allCases.randomElement(using: &random)! }
            let wanted = sizes.map { _ in Double.random(in: 60...400) }
            let frames = CardGrid.frames(sizes, width: width) { index, _ in wanted[index] }
            #expect(frames.count == sizes.count)
            for (index, frame) in frames.enumerated() {
                #expect(frame.minX >= 0 && frame.maxX <= width + 0.01 && frame.height >= wanted[index] && frame.width >= min(width, CardGrid.minimumColumn) - 0.01)
                for other in frames[..<index] {
                    #expect(!frame.insetBy(dx: 0.01, dy: 0.01).intersects(other))
                    #expect(other.minY < frame.minY || (other.minY == frame.minY && other.minX < frame.minX))
                }
            }
        }
        #expect(CardGrid.frames([], width: 800) { _, _ in 1 }.isEmpty)
    }
    @Test func fillsRowsLeftByWrapping() {
        let frames = CardGrid.frames([.wide, .large, .small], width: 750) { _, _ in 100 }
        #expect(frames[0].width == 750 && frames[1].width == 750 && frames[2].width < 260)
    }
}

@Suite("每日熱力圖") struct DailyTests {
    private func row(_ day: String, _ tool: String, _ tokens: Int, _ cost: Double?) -> UsageRow {
        UsageRow(day: day, tool: tool, session: "s", model: "m", tokens: Tokens(input: tokens), cost: cost)
    }
    @Test func sumsAndFilters() {
        let rows = [row("2026-06-01", "claude", 100, 10), row("2026-06-01", "codex", 50, nil), row("2026-06-02", "claude", 8, 1)]
        #expect(rows.daily(tool: nil, account: nil, hours: [])["2026-06-01"] == DayUse(tokens: 150, cost: 10))
        #expect(rows.daily(tool: "codex", account: nil, hours: []) == ["2026-06-01": DayUse(tokens: 50, cost: 0)])
        let noon = Int(Day.date("2026-06-01").timeIntervalSince1970 / 3600) + 12
        let hours = [HourBucket(hour: noon, tool: "claude", account: "a", tokens: 75), HourBucket(hour: noon + 1, tool: "claude", account: "b", tokens: 25),
                     HourBucket(hour: noon, tool: "codex", tokens: 50)]
        #expect(rows.daily(tool: nil, account: "a", hours: hours) == ["2026-06-01": DayUse(tokens: 75, cost: 7.5)])
    }
    @Test func weeksStartOnMonday() {
        // 2026-06-17 是週三。
        let weeks = Day.weeks(53, through: "2026-06-17")
        #expect(weeks.count == 53 && weeks.dropLast().allSatisfy { $0.count == 7 } && weeks.last == ["2026-06-15", "2026-06-16", "2026-06-17"])
        #expect(weeks[0][0] == "2025-06-16")
    }
    @Test func scaleIgnoresOneExtremeDay() {
        let scale = HeatScale(Array(repeating: 10.0, count: 99) + [1000])
        #expect(scale.level(10) == 1 && scale.level(1000) == 1 && scale.level(0) == 0 && scale.level(1) < 0.5 && scale.level(0.001) >= 0.15)
        #expect(HeatScale([Double]()).level(0) == 0)
    }
}
