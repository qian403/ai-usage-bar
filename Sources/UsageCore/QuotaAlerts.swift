import Foundation

/// 額度通知的判斷。每個門檻在同一個區間只提醒一次，用到門檻以上的額度重置時再提醒一次。
public struct QuotaAlerts: Codable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case reached(Int), reset }
    public struct Alert: Equatable, Sendable {
        public var account: Account
        public var meter: Meter
        public var kind: Kind
    }
    private struct Mark: Codable, Equatable { var level: Int; var resetsAt: Date? }
    static let levels = [95, 80]
    private var told: [String: Mark] = [:]

    public init() {}

    public mutating func check(_ accounts: [Account], at now: Date) -> [Alert] {
        var alerts: [Alert] = []
        for account in accounts {
            // 舊讀數不能拿來提醒。
            guard let updated = account.updatedAt, now.timeIntervalSince(updated) < 3600 else { continue }
            for meter in account.meters where meter.isValid(at: now) {
                let key = "\(account.id)|\(meter.name)", level = Self.levels.first { meter.usedPercent >= Double($0) } ?? 0
                if let mark = told[key], mark.resetsAt.map({ updated >= $0 }) ?? (level == 0) {
                    told[key] = nil
                    if level == 0 { alerts.append(Alert(account: account, meter: meter, kind: .reset)) }
                }
                if level > told[key]?.level ?? 0 {
                    told[key] = Mark(level: level, resetsAt: meter.resetsAt)
                    alerts.append(Alert(account: account, meter: meter, kind: .reached(level)))
                }
            }
        }
        return alerts
    }
}
