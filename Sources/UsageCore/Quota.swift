import Foundation

/// 一個工具的官方額度，來自本機檔案裡最近一次的讀數。
public struct ToolQuota: Hashable, Sendable, Identifiable {
    public struct Window: Hashable, Sendable, Identifiable {
        public var name: String
        public var minutes: Int
        public var usedPercent: Double
        public var resetsAt: Date
        public var id: String { name }
    }
    public var tool: String
    public var updatedAt: Date
    public var windows: [Window]
    public var id: String { tool }

    /// 已過重置時間的讀數不再成立，不能顯示。
    public func current(at now: Date) -> ToolQuota? {
        let live = windows.filter { $0.resetsAt > now }
        return live.isEmpty ? nil : ToolQuota(tool: tool, updatedAt: updatedAt, windows: live)
    }
    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) > 86_400 }
}

public extension [ToolQuota] {
    func current(at now: Date) -> [ToolQuota] { compactMap { $0.current(at: now) } }
    func claudeFiveHour(at now: Date) -> Double? {
        first { $0.tool == "claude" && !$0.isStale(at: now) }?.current(at: now)?.windows.first { $0.name == "5h" }?.usedPercent
    }
    /// 同一個工具有兩個來源時，整組採用較新的。
    func merging(codex limits: [RateLimit]) -> [ToolQuota] {
        guard let updated = limits.map(\.observedAt).max(), updated > first(where: { $0.tool == "codex" })?.updatedAt ?? .distantPast else { return self }
        let codex = ToolQuota(tool: "codex", updatedAt: updated, windows: limits.map {
            .init(name: $0.windowMinutes == 10080 ? "每週" : "\($0.windowMinutes / 60)h", minutes: $0.windowMinutes,
                  usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
        })
        return filter { $0.tool != "codex" } + [codex]
    }
}

/// Orca 存在本機的額度讀數。這是 Orca 的內部檔案，格式可能改變，所以不符預期的一律略過。
public enum OrcaQuota {
    public static let file = URL.applicationSupportDirectory.appending(path: "orca/orca-usage-readings.json")

    private static let names: [String: [(key: String, name: String, minutes: Int)]] = [
        "claude": [("session", "5h", 300), ("weekly", "每週", 10080), ("fableWeekly", "Fable 每週", 10080)],
        "codex": [("session", "5h", 300), ("weekly", "每週", 10080)],
        "antigravity": [("gemini-5h", "Gemini 5h", 300), ("gemini-weekly", "Gemini 每週", 10080),
                        ("3p-5h", "其他 5h", 300), ("3p-weekly", "其他每週", 10080)],
    ]

    /// `series` 的每一點是 `[讀取時間, 已用百分比, 重置時間]`。只有數值改變才會多一點，
    /// 所以更新時間取同一工具所有序列裡最新的一點。
    public static func parse(_ data: Data, now: Date = Date()) -> [ToolQuota] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], root["version"] as? Int == 1,
              let series = root["series"] as? [String: Any] else { return [] }
        return ["claude", "codex", "antigravity"].compactMap { tool in
            var updated = Date.distantPast
            let windows = names[tool]!.compactMap { key, name, minutes -> ToolQuota.Window? in
                guard let entry = series["local|\(tool)|default|\(key)"] as? [String: Any], entry["windowMinutes"] as? Int == minutes,
                      let point = (entry["points"] as? [Any])?.last as? [Any], point.count >= 3,
                      let read = point[0] as? Double, let used = point[1] as? Double, (0...100).contains(used),
                      read <= now.timeIntervalSince1970 + 300 else { return nil }
                updated = max(updated, Date(timeIntervalSince1970: read))
                // 重置時間不可能比讀取時間晚超過一個區間。
                guard let reset = point[2] as? Double, reset > read, reset - read <= Double(minutes) * 60 + 3600 else { return nil }
                return .init(name: name, minutes: minutes, usedPercent: used, resetsAt: Date(timeIntervalSince1970: reset))
            }
            return windows.isEmpty ? nil : ToolQuota(tool: tool, updatedAt: updated, windows: windows)
        }
    }
}
