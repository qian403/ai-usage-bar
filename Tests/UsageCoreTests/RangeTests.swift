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

@Suite("單日的每小時用量") struct DayHours {
    private typealias Event = (time: String, tool: String, tokens: Int)
    private func zone(_ id: String) -> TimeZone { TimeZone(identifier: id)! }

    /// 照 ccusage 的做法：把時間換成指定時區的日期，只留那天以後的。
    private func slots(_ day: String, _ id: String, _ events: [Event], now: String = "2030-01-01T00:00:00Z") -> [HourSlot] {
        let boundaries = HourSlot.boundaries(of: day, zone(id)), now = parseISO(now)!
        var since: [Int: [UsageRow]] = [:]
        for (index, boundary) in boundaries.enumerated() where boundary.date <= now {
            since[index] = events.filter { Day.key(parseISO($0.time)!, zone(boundary.zone)) >= boundary.day }
                .map { UsageRow(day: boundary.day, tool: $0.tool, session: $0.time, model: "m", tokens: Tokens(input: $0.tokens), cost: Double($0.tokens)) }
        }
        return HourSlot.slots(boundaries, since: since)
    }
    private func hours(_ slots: [HourSlot], _ id: String, tool: String? = nil) -> [String] {
        slots.byHour(tool: tool, timeZone: zone(id)).reversed().map { "\($0.label)=\($0.total)" }
    }

    /// 臺北的今天從 UTC 前一天 16:00 開始。
    @Test func splitsAtLocalMidnight() {
        let events: [Event] = [("2026-06-14T15:59:59Z", "claude", 1), ("2026-06-14T16:00:00Z", "claude", 2), ("2026-06-14T16:59:59Z", "codex", 4),
                               ("2026-06-15T15:59:59Z", "claude", 8), ("2026-06-15T16:00:00Z", "claude", 16)]
        let day = slots("2026-06-15", "Asia/Taipei", events)
        #expect(day.count == 24 && hours(day, "Asia/Taipei") == ["00:00=6", "23:00=8"])
        #expect(hours(day, "Asia/Taipei", tool: "codex") == ["00:00=4"] && day.byHour(timeZone: zone("Asia/Taipei")).map(\.cost) == [8, 6])
        #expect(hours(slots("2026-06-14", "Asia/Taipei", events), "Asia/Taipei") == ["23:00=1"])
        #expect(hours(slots("2026-06-16", "Asia/Taipei", events), "Asia/Taipei") == ["00:00=16"])
    }
    /// 差半小時或 45 分的時區，午夜前後的用量不能算到隔壁那天。
    @Test func halfHourTimeZones() {
        let events: [Event] = [("2026-06-14T18:14:59Z", "claude", 1), ("2026-06-14T18:29:59Z", "claude", 2), ("2026-06-14T18:30:00Z", "claude", 4),
                               ("2026-06-14T19:00:00Z", "claude", 8), ("2026-06-15T18:14:59Z", "claude", 16), ("2026-06-15T18:29:59Z", "claude", 32), ("2026-06-15T18:30:00Z", "claude", 64)]
        #expect(hours(slots("2026-06-15", "Asia/Kolkata", events), "Asia/Kolkata") == ["00:00=4", "00:30=8", "23:30=48"])
        #expect(hours(slots("2026-06-15", "Asia/Kathmandu", events), "Asia/Kathmandu") == ["00:00=6", "00:45=8", "23:45=16"])
    }
    @Test func daylightSavingDays() {
        #expect(slots("2026-03-08", "America/New_York", []).count == 23 && slots("2026-11-01", "America/New_York", []).count == 25)
        // 01:30 出現兩次，要分成兩段。
        let events: [Event] = [("2026-11-01T05:30:00Z", "claude", 1), ("2026-11-01T06:30:00Z", "claude", 2)]
        #expect(hours(slots("2026-11-01", "America/New_York", events), "America/New_York") == ["01:00=1", "01:00=2"])
    }
    @Test func todayStopsAtTheCurrentHour() {
        let events: [Event] = [("2026-06-15T02:10:00Z", "claude", 3)]
        let day = slots("2026-06-15", "Asia/Taipei", events, now: "2026-06-15T02:20:00Z")
        #expect(day.count == 11 && hours(day, "Asia/Taipei") == ["10:00=3"])
    }
    /// 剛過午夜，或今天還沒開始用。
    @Test func nothingUsedYet() {
        let events: [Event] = [("2026-06-14T15:59:00Z", "claude", 3)]
        let day = slots("2026-06-15", "Asia/Taipei", events, now: "2026-06-14T16:00:00Z")
        #expect(day.count == 1 && day.byHour().isEmpty)
        #expect(RangeSummary(rows: []).headline.total == 0 && RangeSummary(rows: []).tools.isEmpty)
    }
    @Test func afternoonUses24HourTime() {
        let events: [Event] = [("2026-06-15T05:00:00Z", "claude", 1)]
        #expect(hours(slots("2026-06-15", "Asia/Taipei", events), "Asia/Taipei") == ["13:00=1"])
        #expect(Day.time(parseISO("2026-06-15T16:00:00Z")!, zone("Asia/Taipei")) == "00:00")
    }
    @Test func unpricedUsageHasNoCost() {
        let row = UsageRow(day: "2026-06-15", tool: "claude", session: "s", model: "m", tokens: Tokens(output: 5), cost: nil)
        let slots = HourSlot.slots(Array(HourSlot.boundaries(of: "2026-06-15", zone("UTC")).prefix(2)), since: [0: [row]])
        #expect(slots.first?.rows.first?.cost == nil && slots.byHour().first?.hasPriced == false && slots.byHour().first?.total == 5)
    }
    @Test func rangeMovesOnAtMidnight() {
        let midnight = Day.date("2026-06-15"), rows = ["2026-06-14", "2026-06-15"].map { UsageRow(day: $0, tool: "claude", session: $0, model: "m", tokens: Tokens(input: 1), cost: 1) }
        func today(_ now: Date) -> [String] { let bounds = DateSpan.today.bounds(at: now); return rows.filtered(tool: nil, from: bounds.from, through: bounds.through).map(\.day) }
        #expect(today(midnight - 1) == ["2026-06-14"] && today(midnight) == ["2026-06-15"])
    }
    @Test func onlySingleDaysUseHours() {
        let now = Day.date("2026-06-15") + 43_200
        #expect(DateSpan.singleDay(DateSpan.today.bounds(at: now), at: now) == "2026-06-15")
        #expect([DateSpan.d3, .d7, .d30, .d90, .all].allSatisfy { DateSpan.singleDay($0.bounds(at: now), at: now) == nil })
        #expect(DateSpan.singleDay(("2026-06-01", "2026-06-01"), at: now) == "2026-06-01" && DateSpan.singleDay(("2026-06-15", "2026-06-15"), at: now) == "2026-06-15")
        #expect(DateSpan.singleDay(("2026-06-01", "2026-06-02"), at: now) == nil)
    }
    /// 00:30 時，今日只有半小時，24 小時還看得到整個昨天。
    @Test func rollingWindowCrossesMidnight() {
        let taipei = zone("Asia/Taipei"), now = parseISO("2026-06-14T16:30:00Z")!
        let today = HourWindow.day("2026-06-15").boundaries(at: now, taipei), rolling = HourWindow.last24Hours.boundaries(at: now, taipei)
        #expect(Day.time(today[0].date, taipei) == "00:00" && now.timeIntervalSince(today[0].date) == 1800)
        #expect(Day.key(rolling[0].date, taipei) == "2026-06-14" && Day.time(rolling[0].date, taipei) == "00:00")
        #expect(rolling.count == 26 && zip(rolling, rolling.dropFirst()).allSatisfy { $1.date.timeIntervalSince($0.date) == 3600 })
        // 兩個範圍的午夜是同一個分界，算好的小時才能共用。
        #expect(rolling[24].date == today[0].date && rolling[25].date == today[1].date)
    }
    /// 從 24 小時前所在的整點算起：14:00 看得到昨天 14:00 起，14:59 也是。
    @Test func rollingWindowStartsOnTheHour() {
        for (now, start) in [("2026-06-15T06:00:00Z", "2026-06-14T06:00:00Z"), ("2026-06-15T06:59:59Z", "2026-06-14T06:00:00Z"), ("2026-06-15T07:00:00Z", "2026-06-14T07:00:00Z")] {
            let range = HourWindow.last24Hours.range(at: parseISO(now)!)
            #expect(range.lowerBound == parseISO(start)! && range.upperBound == parseISO(start)! + 25 * 3600)
        }
    }
    /// 沿用的小時不讀；少一段時，那段的頭尾都要讀。還沒到的分界不讀。
    @Test func onlyMissingHoursAreRead() {
        let now = parseISO("2026-06-15T06:30:00Z")!, boundaries = HourWindow.last24Hours.boundaries(at: now)
        func kept(_ range: Range<Int>) -> [Date: HourSlot] { Dictionary(uniqueKeysWithValues: range.map { (boundaries[$0].date, HourSlot(start: boundaries[$0].date, end: boundaries[$0 + 1].date, rows: [])) }) }
        #expect(HourSlot.unread(boundaries, kept: [:], at: now) == Array(0...24))
        #expect(HourSlot.unread(boundaries, kept: kept(0..<23), at: now) == [23, 24])
        #expect(HourSlot.unread(boundaries, kept: kept(10..<23), at: now) == Array(0...10) + [23, 24])
    }
    @Test func only24HoursNeedsHourlyUsage() {
        #expect(!DateSpan.days.contains(.h24) && DateSpan.days.count == DateSpan.allCases.count - 1)
        #expect(Page.usage.hasLast24Hours && Page.allCases.filter(\.hasLast24Hours).allSatisfy(\.isFilterable))
    }
    /// 自行解析的工具直接用每則回應的時間分組。
    @Test func recordsCanBeGroupedByHour() {
        let json = #"{"requests":[{"timestamp":1000,"modelId":"m","result":{"usage":{"promptTokens":1,"completionTokens":2}}},{"timestamp":3600000,"modelId":"m","result":{"usage":{"promptTokens":4,"completionTokens":0}}}]}"#
        let rows = VSCodeChat.parse(Data(json.utf8), session: "s", project: nil) { String(Int($0.timeIntervalSince1970) / 3600) }
        #expect(Dictionary(uniqueKeysWithValues: rows.map { ($0.day, $0.tokens.total) }) == ["0": 3, "1": 4])
    }
}
