import Foundation

/// 一個帳號的一項額度，和它的平均節奏相比。
public struct QuotaPace: Identifiable, Sendable {
    public var account: Account
    public var meter: Meter
    /// 平均分配時此刻該用掉的比例（0 到 1）。
    public var pace: Double
    /// 超前的百分點，負數是落後。
    public var ahead: Double { meter.usedPercent - pace * 100 }
    public var id: String { account.id + "|" + meter.name }
}

public extension [Account] {
    /// 超前最多的在前。超過一天的舊讀數不列入。
    func paces(at now: Date) -> [QuotaPace] {
        filter { account in !account.isUnused && account.updatedAt.map { now.timeIntervalSince($0) <= 86_400 } ?? false }
            .flatMap { account in account.meters.compactMap { meter in meter.pace(at: now).map { QuotaPace(account: account, meter: meter, pace: $0) } } }
            .sorted { ($0.ahead, $1.id) > ($1.ahead, $0.id) }
    }
}
