import CryptoKit
import Foundation

/// 給終端機狀態列讀的檔案。只有名稱與百分比，沒有憑證。
public struct Status: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var name: String
        public var usedPercent: Double
        public var resetsAt: Date?
    }
    public struct Item: Codable, Equatable, Sendable {
        /// 帳號的代號，用來比對是不是同一個帳號。是雜湊值，看不出 email。
        public var id: String?
        public var name: String
        public var provider: String
        public var isActive: Bool
        public var source: String
        public var updatedAt: Date?
        public var windows: [Window]
        /// 目前 5 小時區間的本機估算費用。
        public var blockCostUSD: Double?
        public var blockEndsAt: Date?
    }
    public var accounts: [Item]
    /// app 選的語言，`aiusage` 與小工具照著用；nil 是跟隨系統。
    public var language: String?

    public static let file = URL.applicationSupportDirectory.appending(path: "AIUsageBar/status.json")

    public init(accounts: [Account], titles: [String: String], active: String?, block: Block?, language: String? = nil) {
        self.language = language
        self.accounts = accounts.filter { !$0.meters.isEmpty || $0.id == active }.map { account in
            let isActive = account.id == active
            return Item(id: Self.id(account.id), name: titles[account.id] ?? account.provider.name, provider: account.provider.rawValue, isActive: isActive,
                        source: account.source.label, updatedAt: account.updatedAt,
                        windows: account.meters.map { Window(name: $0.name, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt) },
                        blockCostUSD: isActive ? block?.costUSD : nil, blockEndsAt: isActive ? block?.endTime : nil)
        }
    }

    public func write(to file: URL = Self.file) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: file, options: .atomic)
    }
    public static func read(from file: URL = Self.file) -> Status? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Status.self, from: $0) }
    }

    /// 一行精簡文字，例如「you@ 5h 42% · wk 51%」。預設只輸出正在使用的帳號。
    public func line(all: Bool = false, at now: Date) -> String {
        let shown = all ? accounts : accounts.filter(\.isActive)
        return shown.compactMap { item -> String? in
            // 讀數超過一天就不輸出，免得狀態列顯示過時的數字。
            let isFresh = item.updatedAt.map { now.timeIntervalSince($0) < 86_400 } ?? false
            var parts = isFresh ? item.windows.filter { $0.resetsAt.map { $0 > now } ?? true && ["5h", "每週"].contains($0.name) }
                .map { "\($0.name == "每週" ? loc("wk") : $0.name) \(Int($0.usedPercent.rounded()))%" } : []
            if parts.isEmpty, let cost = item.blockCostUSD, let end = item.blockEndsAt, end > now { parts = ["5h $" + String(format: "%.2f", cost)] }
            guard !parts.isEmpty else { return nil }
            let age = item.updatedAt.map { now.timeIntervalSince($0) } ?? 0
            return Self.short(item.name) + " " + parts.joined(separator: " · ") + (isFresh && age > 3600 ? loc(" (%@ ago)", shortDuration(age)) : "")
        }.joined(separator: " | ")
    }
    /// 除了呼叫的 Claude Code 或 Codex 工作階段所用的帳號以外，全部列出。
    /// 判斷不出是哪個帳號時，改為略過 app 認定正在使用的帳號。
    public func othersLine(environment: [String: String], at now: Date) -> String { line(excluding: CurrentCodex.owner(environment: environment) ?? CurrentClaude.owner(environment: environment), at: now) }

    func line(excluding owner: ClaudeAttribution.Owner, at now: Date) -> String {
        var others = self
        others.accounts.removeAll { item in
            switch owner {
            case .account(let key): item.id == Self.id(key)
            case .unknown: item.isActive
            case .other: false
            }
        }
        return others.line(all: true, at: now)
    }
    static func id(_ key: String) -> String { SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

    static func short(_ name: String) -> String {
        guard let at = name.firstIndex(of: "@"), at != name.startIndex, !name[..<at].contains(" ") else { return name }
        return String(name[...at])
    }
}
