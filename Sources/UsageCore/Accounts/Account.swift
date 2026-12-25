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
    public var id: String { name }

    init?(_ name: String, used: Double?, resetsAt: Date?) {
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
    public var identity: String?
    public var plan: String?
    public var meters: [Meter] = []
    public var credits: String?
    /// 憑證或資料的來源，例如檔案路徑。
    public var origin: String
    public var updatedAt: Date?
    public var source = QuotaSource.live
    public var state: State
    /// 工具預設使用的那個帳號，本機快照指的就是它。
    var isPrimary = false

    mutating func apply(_ report: Report, at date: Date) {
        identity = report.identity ?? identity
        plan = report.plan ?? plan
        (meters, credits, updatedAt, state) = (report.meters, report.credits, date, .ready)
        source = .live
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
    func filling(from quotas: [ToolQuota]) -> [Account] {
        map { account in
            guard account.isPrimary, account.meters.isEmpty, let quota = quotas.first(where: { $0.tool == account.provider.rawValue && $0.source != .live }) else { return account }
            var account = account
            (account.meters, account.updatedAt, account.source) = (quota.windows, quota.updatedAt, quota.source)
            return account
        }
    }
}

extension [Account] {
    /// 同一家的同一個帳號可能登入在好幾個工具裡，只留狀態最好的一筆。
    func deduplicated() -> [Account] {
        func rank(_ account: Account) -> Int {
            switch account.state { case .ready: 0; case .failed: 1; case .outdated: 2; case .needsAuthorization: 3; case .needsLogin: 4 }
        }
        var best: [String: Account] = [:], order: [String] = []
        for account in self {
            let key = account.identity.map { "\(account.provider.rawValue)|\($0.lowercased())" } ?? account.id
            if let old = best[key] { if rank(account) < rank(old) { best[key] = account } }
            else { best[key] = account; order.append(key) }
        }
        return order.compactMap { best[$0] }
    }
}
