import Foundation

/// 官方額度的歷史紀錄，一行一筆，只在數值改變時寫入。
public struct QuotaHistory: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var time: Date
        public var account: String
        public var meter: String
        public var used: Double
        public var resetsAt: Date?
        public var source: String
    }
    static let maxAge: TimeInterval = 180 * 86_400, maxCount = 50_000
    private let file: URL
    public private(set) var entries: [Entry] = []
    private var last: [String: Entry] = [:]

    public init(file: URL, now: Date = Date()) {
        self.file = file
        let decoder = JSONDecoder()
        let saved = ((try? Data(contentsOf: file)) ?? Data()).split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Entry.self, from: $0) }
        entries = Array(saved.filter { now.timeIntervalSince($0.time) < Self.maxAge }.suffix(Self.maxCount))
        for entry in entries { last[entry.account + "|" + entry.meter] = entry }
        if entries.count < saved.count { try? Self.lines(entries).write(to: file, options: .atomic) }
    }

    /// 回傳是否有新的紀錄。
    @discardableResult
    public mutating func record(_ accounts: [Account]) -> Bool {
        var added: [Entry] = []
        for account in accounts {
            guard let time = account.updatedAt else { continue }
            for meter in account.meters {
                let entry = Entry(time: time, account: account.id, meter: meter.name, used: meter.usedPercent, resetsAt: meter.resetsAt, source: account.source.label)
                let key = account.id + "|" + meter.name
                guard Self.isChange(from: last[key], to: entry) else { continue }
                last[key] = entry
                added.append(entry)
            }
        }
        guard !added.isEmpty else { return false }
        entries += added
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Self.lines(added))
        } else { try? Self.lines(added).write(to: file) }
        return true
    }

    private static func isChange(from old: Entry?, to new: Entry) -> Bool {
        guard let old else { return true }
        guard new.time > old.time else { return false }
        if abs(new.used - old.used) >= 0.5 { return true }
        // 沒在用的滾動區間，重置時間會一直往後移，那不算改變。
        guard new.used > 0, let before = old.resetsAt, let after = new.resetsAt else { return false }
        return abs(after.timeIntervalSince(before)) > 600
    }

    private static func lines(_ entries: [Entry]) -> Data {
        let encoder = JSONEncoder()
        return entries.reduce(into: Data()) { data, entry in
            if let line = try? encoder.encode(entry) { data += line + [UInt8(ascii: "\n")] }
        }
    }

    /// 畫得出曲線才回傳：至少 8 筆，而且跨越一天以上。
    public func curve(account: String, meter: String, since: Date) -> [Entry]? {
        let points = entries.filter { $0.account == account && $0.meter == meter && $0.time >= since }
        guard points.count >= 8, let first = points.first, let last = points.last, last.time.timeIntervalSince(first.time) >= 86_400 else { return nil }
        return points
    }
}
