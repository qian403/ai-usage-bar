import Foundation
import Testing
@testable import UsageCore

@Suite struct QuotaPaces {
    private func meters(_ provider: Provider, _ json: String) -> [String: Meter] {
        Dictionary(uniqueKeysWithValues: (QuotaAPI.parse(provider, Data(json.utf8))?.meters ?? []).map { ($0.name, $0) })
    }
    private func pace(_ meter: Meter?, _ time: String) -> Double? { meter?.pace(at: parseISO(time)!).map { ($0 * 1000).rounded() / 1000 } }

    @Test func copilotIsACalendarMonth() {
        let june = meters(.copilot, #"{"quota_reset_date_utc":"2026-07-01T00:00:00.000Z","quota_snapshots":{"premium_interactions":{"percent_remaining":40},"chat":{"unlimited":true}}}"#)
        #expect(june.count == 1 && pace(june["Premium"], "2026-06-16T00:00:00Z") == 0.5) // 30 天
        #expect(Forecast(june["Premium"]!, at: parseISO("2026-06-16T00:00:00Z")!)?.runsOutAt == parseISO("2026-06-26T00:00:00Z"))
        let february = meters(.copilot, #"{"quota_reset_date":"2026-03-01","quota_snapshots":{"chat":{"percent_remaining":40}}}"#)
        #expect(pace(february["Chat"], "2026-02-15T00:00:00Z") == 0.5) // 28 天
    }
    @Test func cursorFollowsTheBillingCycle() {
        let known = meters(.cursor, #"{"membershipType":"pro","billingCycleStart":"2026-06-10T00:00:00.000Z","billingCycleEnd":"2026-06-20T00:00:00.000Z","individualUsage":{"plan":{"totalPercentUsed":10,"apiPercentUsed":5}}}"#)
        #expect(pace(known["每月"], "2026-06-15T00:00:00Z") == 0.5 && pace(known["API"], "2026-06-15T00:00:00Z") == 0.5)
        let unknown = meters(.cursor, #"{"membershipType":"pro","billingCycleEnd":"2026-07-10T00:00:00.000Z","individualUsage":{"plan":{"totalPercentUsed":10}}}"#)
        #expect(pace(unknown["每月"], "2026-06-25T00:00:00Z") == 0.5)
    }
    @Test func antigravityHasAWeekAndShortWindowsHaveNone() {
        let found = meters(.antigravity, #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.5,"reset_time":"2026-06-15T00:00:00Z"},{"window":"5h","remaining_fraction":1,"reset_time":"2026-06-10T00:00:00Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":1}]}]}}}"#)
        #expect(pace(found["Gemini 每週"], "2026-06-11T12:00:00Z") == 0.5)
        #expect(pace(found["Gemini 5h"], "2026-06-09T22:00:00Z") == nil && pace(found["Claude/GPT 每週"], "2026-06-11T12:00:00Z") == nil) // 還沒開始計時
    }
    @Test func otherProviders() {
        let ollama = meters(.ollama, #"{"included":{"balance_usd":50,"allowance_usd":100,"period":{"from":"2026-06-01T00:00:00Z","until":"2026-06-05T00:00:00Z"}}}"#)
        #expect(pace(ollama["每月"], "2026-06-02T00:00:00Z") == 0.25)
        let go = meters(.opencodeGo, #"{"usage":{"rolling":{"usagePercent":1,"resetsAt":"2026-06-16T03:00:00Z"},"monthly":{"usagePercent":20,"resetsAt":"2026-07-01T00:00:00Z"}}}"#)
        #expect(pace(go["每月"], "2026-06-16T00:00:00Z") == 0.5 && pace(go["5h"], "2026-06-16T00:00:00Z") == nil)
        let codex = meters(.codex, #"{"plan_type":"free","rate_limit":{"primary_window":{"limit_window_seconds":2592000,"used_percent":3,"reset_at":1782864000}}}"#)
        #expect(pace(codex["30d"], "2026-06-16T00:00:00Z") == 0.5)
        let windsurf = meters(.windsurf, #"{"planName":"Pro","startTimestamp":1780272000000,"endTimestamp":1782864000000,"usage":{"messages":10,"usedMessages":1}}"#)
        #expect(pace(windsurf["Messages"], "2026-06-16T00:00:00Z") == 0.5)
    }
    @Test func mostAheadComesFirst() {
        let now = parseISO("2026-06-16T00:00:00Z")!
        func account(_ id: String, _ used: Double, _ name: String = "每月", age: TimeInterval = 0) -> Account {
            Account(id: id, provider: .cursor, meters: [Meter(name, used: used, resetsAt: parseISO("2026-07-01T00:00:00Z"))!], origins: [], updatedAt: now - age, state: .ready)
        }
        var unused = account("unused", 99)
        unused.isUnused = true
        let list = [account("behind", 20), account("ahead", 70), account("unknown", 90, "額外用量"), account("old", 90, age: 90_000), unused].paces(at: now)
        #expect(list.map(\.account.id) == ["ahead", "behind"] && list.map { $0.ahead.rounded() } == [20, -30])
    }
}
