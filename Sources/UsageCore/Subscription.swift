import Foundation

/// 各方案的公開月費（美元、月繳、每人）。2026-12-25 查證：
/// https://claude.com/pricing 、 https://learn.chatgpt.com/docs/pricing
public enum PlanPrice {
    public static func monthly(_ account: Account) -> Double? {
        let plan = account.plan?.lowercased() ?? ""
        switch account.provider {
        case .claude:
            if plan == "team" { return ["team_standard": 25, "team_tier_1": 125][account.seat ?? ""] }
            return ["free": 0, "pro": 20, "max": 100, "ultra": 200][plan]
        case .codex:
            // Pro 有 $100、$200、$500 三級，登入資料分不出是哪一級，所以不帶預設值。
            return ["free": 0, "go": 8, "plus": 20, "business": 25][plan]
        default: return nil
        }
    }
}

/// 本月的 API 等值費用與月費的比較。
public struct Worth: Equatable, Sendable {
    public var cost: Double
    public var fee: Double?
    public var multiple: Double? { fee.flatMap { $0 > 0 ? cost / $0 : nil } }
    /// 付了月費卻幾乎沒用。月初資料太少，過了一週才判斷。
    public var isIdle: Bool

    public init?(cost: Double?, fee: Double?, dayOfMonth: Int) {
        guard let cost, cost > 0 || (fee ?? 0) > 0 else { return nil }
        (self.cost, self.fee) = (cost, fee)
        isIdle = dayOfMonth >= 7 && (fee ?? 0) > 0 && cost < (fee ?? 0) * 0.1
    }
}

public extension Snapshot {
    /// 本月用掉的 API 等值費用；nil 表示本機紀錄無法對應到這個帳號。
    func monthCost(of account: Account, at now: Date) -> Double? {
        let month = Day.key(now).prefix(7)
        switch account.provider {
        case .claude:
            guard blocksPerAccount == true else { return nil }
            return blocks.filter { $0.account == account.id && Day.key($0.startTime).hasPrefix(month) }.reduce(0) { $0 + $1.costUSD }
        case .codex:
            guard let codexOwners, let owner = account.organizationID else { return nil }
            // 名稱帶供應商前綴的模型是經由其他服務使用的，不算在 ChatGPT 訂閱裡。
            return rows.filter { $0.tool == "codex" && $0.day.hasPrefix(month) && !$0.model.contains("/") && codexOwners[Codex.stem($0.session)] == owner }
                .reduce(0) { $0 + ($1.cost ?? 0) }
        default: return nil
        }
    }
}
