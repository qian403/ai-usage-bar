import Foundation

/// 登入憑證。只存在記憶體：不是 Codable，印出來也只會看到遮罩。
struct Secret: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String
    init?(_ value: String?) {
        guard let value, !value.isEmpty else { return nil }
        self.value = value
    }
    /// 只給組 HTTP 標頭用。
    func reveal() -> String { value }
    var description: String { "•••" }
    var debugDescription: String { "•••" }
    var customMirror: Mirror { Mirror(self, children: []) }
}

public enum Provider: String, Sendable, CaseIterable {
    case claude, codex, copilot, cursor, antigravity, ollama, opencodeGo, kilo, windsurf
    public var name: String {
        switch self {
        case .claude: "Claude"; case .codex: "Codex / ChatGPT"; case .copilot: "GitHub Copilot"; case .cursor: "Cursor"
        case .antigravity: "Antigravity"; case .ollama: "Ollama Cloud"; case .opencodeGo: "OpenCode Go"
        case .kilo: "Kilo"; case .windsurf: "Windsurf"
        }
    }
}

public struct Meter: Hashable, Sendable, Identifiable {
    public var name: String
    public var usedPercent: Double
    public var resetsAt: Date?
    /// 來源有給區間起點時才有，否則由名稱推算長度。
    var startsAt: Date?
    /// 來源沒給重置時間時，讀數最多能用到什麼時候。
    var validUntil: Date?
    public var id: String { name }

    func isValid(at now: Date) -> Bool { (resetsAt ?? validUntil).map { $0 > now } ?? true }

    init?(_ name: String, used: Double?, resetsAt: Date?, startsAt: Date? = nil, validUntil: Date? = nil) {
        self.startsAt = startsAt
        self.validUntil = validUntil
        guard let used, used.isFinite, used >= 0 else { return nil }
        (self.name, usedPercent, self.resetsAt) = (name, used, resetsAt)
    }
}

/// 供應商回報的內容。
struct Report: Equatable {
    var identity: String?
    var plan: String?
    var meters: [Meter] = []
    var credits: String?
}

/// 一個帳號。同一個人在同一個組織的登入可能散在好幾個工具，這裡只算一個。
public struct Account: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case ready
        /// 在 Keychain 裡，要擁有者按下授權才會讀。
        case needsAuthorization
        case needsLogin
        case outdated
        case failed(String)
    }
    public var id: String
    public var provider: Provider
    /// email 或帳號名稱。
    public var identity: String?
    public var organization: String?
    var organizationID: String?
    public var plan: String?
    /// 團隊方案的席位等級，價格不同。
    var seat: String?
    public var meters: [Meter] = []
    public var credits: String?
    /// 登入所在的工具，可能不只一個。
    public var origins: [String]
    public var updatedAt: Date?
    public var source = QuotaSource.live
    public var state: State
    /// 所有登入都已到期時，最晚到期的那一筆。伺服器拒絕的不算到期。
    var loginExpiredAt: Date?
    /// 按下授權後沒有完全成功的原因。
    public var notice: String?
    /// 工具預設使用的那個帳號，本機快照指的就是它。
    var isPrimary = false
    /// Keychain 項目上次更新的時間。Claude Code 每次換 token 都會更新它。
    public var loginUpdatedAt: Date?
    /// 找不到設定資料夾，而且很久沒更新的登入。
    public var isUnused = false

    mutating func apply(_ report: Report, at date: Date) {
        identity = report.identity ?? identity
        plan = report.plan ?? plan
        (meters, credits, updatedAt, state) = (report.meters, report.credits, date, .ready)
        source = .live
    }

    /// 只看 email 不夠：同一個 email 可以同時有團隊與個人方案，額度是分開的。
    static func key(_ provider: Provider, identity: String?, organizationID: String?, fallback: String) -> String {
        guard let identity else { return "\(provider.rawValue)|\(organizationID ?? fallback)" }
        return "\(provider.rawValue)|\(identity.lowercased())|\(organizationID ?? "")"
    }
}

public extension [Account] {
    /// 即時查得到的額度，給選單列用。
    var liveQuotas: [ToolQuota] {
        filter { $0.isPrimary && $0.source == .live }.compactMap { account in
            guard let date = account.updatedAt, !account.meters.isEmpty else { return nil }
            return ToolQuota(tool: account.provider.rawValue, source: .live, updatedAt: date, windows: account.meters)
        }
    }
    /// 即時查不到時，改顯示工具自己的快照或其他 app 的快取，並標明來源。
    /// 有組織 ID 的讀數只給同組織的帳號，其餘的指的是工具的預設帳號。
    func filling(from quotas: [ToolQuota]) -> [Account] {
        map { account in
            guard account.meters.isEmpty, let quota = quotas.first(where: {
                $0.tool == account.provider.rawValue && ($0.organizationID.map { $0 == account.organizationID } ?? account.isPrimary)
            }) else { return account }
            var account = account
            (account.meters, account.updatedAt, account.source) = (quota.windows, quota.updatedAt, quota.source)
            return account
        }
    }
    /// 主標題：自訂名稱，其次是 email 或帳號名稱。同一家有兩個一樣的才加上組織名稱。
    /// 隱藏個人資訊時改用編號，自訂名稱仍然顯示。
    func title(of account: Account, names: [String: String] = [:], isPrivate: Bool = false) -> String {
        if let name = names[account.id], !name.isEmpty { return name }
        guard let identity = account.identity else { return account.provider.name }
        let peers = filter { $0.provider == account.provider }
        if isPrivate {
            guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == account.id }) else { return account.provider.name }
            return "\(account.provider.name) \(index + 1)"
        }
        let isShared = peers.filter { $0.identity?.lowercased() == identity.lowercased() }.count > 1
        return isShared ? "\(identity) · \(account.organization ?? loc("Personal"))" : identity
    }
}

public extension [Account] {
    /// 目前帳號的 5h 用到 80% 或每週用到 90% 時，同一家剩餘額度最多的帳號。
    func alternative(to current: Account, at now: Date) -> (account: Account, remaining: Double)? {
        func remaining(_ account: Account) -> Double? {
            guard let updated = account.updatedAt, now.timeIntervalSince(updated) < 21_600 || account.id == current.id else { return nil }
            // 5h 和每週都要有餘裕才用得了，所以看比較緊的那個。
            let used = account.meters.filter { ["5h", "每週"].contains($0.name) && $0.isValid(at: now) }.map(\.usedPercent)
            return used.max().map { 100 - $0 }
        }
        let isTight = current.meters.contains { $0.isValid(at: now) && ($0.name == "5h" && $0.usedPercent >= 80 || $0.name == "每週" && $0.usedPercent >= 90) }
        guard isTight, let own = remaining(current) else { return nil }
        let best = filter { $0.provider == current.provider && $0.id != current.id }
            .compactMap { account in remaining(account).map { (account: account, remaining: $0) } }.max { $0.remaining < $1.remaining }
        return best.flatMap { $0.remaining > own + 10 ? $0 : nil }
    }
}

extension [Account] {
    /// 有些帳號要查過才知道是誰，所以查完再合併一次，留狀態最好的，來源則全部保留。
    func deduplicated() -> [Account] {
        func rank(_ account: Account) -> Int {
            switch account.state { case .ready: 0; case .failed: 1; case .outdated: 2; case .needsAuthorization: 3; case .needsLogin: 4 }
        }
        var merged: [String: Account] = [:], order: [String] = []
        for account in self {
            let key = Account.key(account.provider, identity: account.identity, organizationID: account.organizationID, fallback: account.id)
            guard let old = merged[key] else { merged[key] = account; order.append(key); continue }
            var best = rank(account) < rank(old) ? account : old
            best.origins = old.origins + account.origins.filter { !old.origins.contains($0) }
            best.isPrimary = old.isPrimary || account.isPrimary
            merged[key] = best
        }
        return order.compactMap { merged[$0] }
    }
}
