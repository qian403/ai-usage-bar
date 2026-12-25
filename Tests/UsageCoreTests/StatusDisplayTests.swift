import Foundation
import Testing
@testable import UsageCore

struct StatusDisplayTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ name: String, active: Bool = false, age: TimeInterval = 60, _ windows: [(String, Double, TimeInterval?)]) -> Status.Item {
        Status.Item(id: name, name: name, provider: "claude", isActive: active, source: "即時", updatedAt: now - age,
                    windows: windows.map { .init(name: $0.0, usedPercent: $0.1, resetsAt: $0.2.map { now + $0 }) })
    }
    private func status(_ items: Status.Item...) -> Status {
        var status = Status(accounts: [], titles: [:], active: nil, block: nil)
        status.accounts = items
        return status
    }

    @Test func activeAccountComesFirstAndMonthlyOnlyIsLeftOut() {
        let status = status(item("a", [("5h", 1, 60)]), item("月", [("每月", 1, 60)]), item("b", active: true, [("每週", 1, 60)]))
        #expect(status.glance.map(\.name) == ["b", "a"])
    }

    @Test func exactWindowWinsOverModelWindow() {
        #expect(item("a", [("Fable 每週", 90, 60), ("每週", 5, 60)]).window("每週")?.usedPercent == 5)
        #expect(item("a", [("Gemini 5h", 10, 60), ("Claude/GPT 5h", 40, 60)]).window("5h")?.usedPercent == 40)
    }

    @Test func expiredReadingIsHiddenAndOldReadingHasAge() {
        let old = item("a", age: 7200, [("5h", 80, 60)])
        #expect(old.meter("5h", at: now)?.usedPercent == 80)
        #expect(old.meter("5h", at: now + 61) == nil)
        #expect(old.age(at: now) == 7200)
        #expect(item("a", [("5h", 80, 60)]).age(at: now) == nil)
    }

    @Test func onlyVisibleChangesCount() {
        let base = status(item("a", [("5h", 10.1, 60), ("每週", 0, 60)]))
        #expect(status(item("a", age: 0, [("5h", 10.2, 60), ("每週", 0, 90)])).looksSame(as: base))
        #expect(!status(item("a", [("5h", 11, 60), ("每週", 0, 60)])).looksSame(as: base))
        #expect(!status(item("a", [("5h", 10.1, 90), ("每週", 0, 60)])).looksSame(as: base))
        #expect(!base.looksSame(as: nil))
    }
}
