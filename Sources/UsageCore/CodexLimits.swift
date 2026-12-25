import Foundation

/// Codex 寫在 session 紀錄裡的額度快照（`token_count` 事件的 `rate_limits`）。
public struct RateLimit: Codable, Hashable, Sendable, Identifiable {
    public var windowMinutes: Int
    public var usedPercent: Double
    public var resetsAt: Date
    public var observedAt: Date
    /// 屬於預設登入以外的帳號時才有。
    var organizationID: String?
    public var id: String { "\(organizationID ?? "")|\(windowMinutes)" }
}

enum CodexLimits {
    /// 每個帳號最近一次的讀數。`~/.codex` 可能混有好幾個帳號的紀錄。
    static func latest(_ attribution: CodexAttribution) -> [RateLimit] {
        let primary = attribution.logins.first { $0.origin == "Codex" }?.accountID
        var found: [String?: [RateLimit]] = [:]
        let recent = files(in: "~/.codex/sessions", extension: "jsonl").map { ($0, modified($0)) }
            .sorted { $0.1 > $1.1 }.prefix(20)
        for (url, _) in recent {
            let owner = (attribution.threads[Codex.stem(url.path)] ?? CodexAttribution.header(url))?.accountID, account = owner == primary ? nil : owner
            if found[account] != nil { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 1 << 20 ? size - 1 << 20 : 0)
            if let data = try? handle.readToEnd(), let limits = parse(data) {
                found[account] = limits.map { var limit = $0; limit.organizationID = account; return limit }
            }
        }
        return found.values.flatMap(\.self)
    }

    static func parse(_ data: Data) -> [RateLimit]? {
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = json["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any],
                  let observed = (json["timestamp"] as? String).flatMap(parseISO) else { continue }
            let found = ["primary", "secondary"].compactMap { key -> RateLimit? in
                guard let window = limits[key] as? [String: Any],
                      let minutes = window["window_minutes"] as? Int, let used = window["used_percent"] as? Double,
                      let reset = window["resets_at"] as? Double else { return nil }
                return RateLimit(windowMinutes: minutes, usedPercent: used,
                                 resetsAt: Date(timeIntervalSince1970: reset), observedAt: observed)
            }
            if !found.isEmpty { return found }
        }
        return nil
    }
}
