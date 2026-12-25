import Foundation

/// 額度數字的來源，依優先順序排列。
public enum QuotaSource: Hashable, Sendable {
    /// 用工具自己的登入向它的供應商查詢。
    case live
    /// 工具自己留在本機的快照。
    case snapshot(String)
    /// 其他 app 的快取，只當備援。
    case cache(String)

    public var label: String {
        switch self { case .live: loc("Live"); case .snapshot(let name): loc("%@ snapshot", name); case .cache(let name): loc("%@ cache", loc(name)) }
    }
    /// 超過這個時間就改用下一層。
    var freshFor: TimeInterval { self == .live ? 3600 : 86_400 }
}

/// 一個工具的官方額度。
public struct ToolQuota: Hashable, Sendable, Identifiable {
    public var tool: String
    public var source: QuotaSource
    public var updatedAt: Date
    public var windows: [Meter]
    /// 知道讀數屬於哪個組織時才有，只能給同組織的帳號用。
    var organizationID: String?
    public var id: String { tool }
    public var isForOneAccount: Bool { organizationID != nil }

    public init(tool: String, source: QuotaSource, updatedAt: Date, windows: [Meter]) {
        self.init(tool: tool, source: source, updatedAt: updatedAt, windows: windows, organizationID: nil)
    }
    init(tool: String, source: QuotaSource, updatedAt: Date, windows: [Meter], organizationID: String?) {
        (self.tool, self.source, self.updatedAt, self.windows, self.organizationID) = (tool, source, updatedAt, windows, organizationID)
    }

    /// 已過重置時間的讀數不再成立，不能顯示。
    public func current(at now: Date) -> ToolQuota? {
        let live = windows.filter { $0.isValid(at: now) }
        return live.isEmpty ? nil : ToolQuota(tool: tool, source: source, updatedAt: updatedAt, windows: live, organizationID: organizationID)
    }
    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) > 86_400 }

    /// 依序選第一個還新鮮的來源；都不新鮮就用最新的一筆，由畫面標成舊資料。
    public static func resolve(_ candidates: [ToolQuota], at now: Date) -> [ToolQuota] {
        ["claude", "codex", "antigravity"].compactMap { tool in
            let usable = candidates.filter { $0.tool == tool && $0.organizationID == nil }.compactMap { $0.current(at: now) }
            return usable.first { now.timeIntervalSince($0.updatedAt) <= $0.source.freshFor } ?? usable.max { $0.updatedAt < $1.updatedAt }
        }
    }
}

public extension [ToolQuota] {
    func current(at now: Date) -> [ToolQuota] { compactMap { $0.current(at: now) } }
    func claudeFiveHour(at now: Date) -> Double? {
        first { $0.tool == "claude" && !$0.isStale(at: now) }?.current(at: now)?.windows.first { $0.name == "5h" }?.usedPercent
    }
}

/// 不需要憑證的來源。每個都可有可無，檔案不存在就略過。
public struct LocalQuotas: Sendable {
    private static let claudeFile = URL(filePath: expand("~/.claude.json"))
    private static let orcaFile = URL.applicationSupportDirectory.appending(path: "orca/orca-usage-readings.json")
    private static let desktopFile = URL.applicationSupportDirectory.appending(path: "Claude/plan-usage-history.json")
    private var claude: (date: Date, quota: ToolQuota?)?
    private var orca: (date: Date, quotas: [ToolQuota])?

    private var desktop: (date: Date, quotas: [ToolQuota])?

    public init() {}

    /// Claude 桌面版的讀數，附組織 ID。
    public mutating func readDesktop() -> [ToolQuota] {
        let date = modified(URL(filePath: Self.desktopFile.path))
        if desktop?.date != date { desktop = (date, (try? Data(contentsOf: Self.desktopFile)).map(ClaudeDesktopQuota.parse) ?? []) }
        return desktop?.quotas ?? []
    }

    /// 依優先順序：工具自己的快照在前，其他 app 的快取在後。檔案沒變就不重讀。
    public mutating func read(codex: [RateLimit]) -> [ToolQuota] {
        let claudeDate = modified(URL(filePath: Self.claudeFile.path)), orcaDate = modified(URL(filePath: Self.orcaFile.path))
        if claude?.date != claudeDate { claude = (claudeDate, (try? Data(contentsOf: Self.claudeFile)).flatMap(ClaudeSnapshot.parse)) }
        if orca?.date != orcaDate { orca = (orcaDate, (try? Data(contentsOf: Self.orcaFile)).map { OrcaQuota.parse($0) } ?? []) }
        return [claude?.quota].compactMap(\.self) + CodexLimits.quotas(codex) + (orca?.quotas ?? [])
    }
}

/// Claude 桌面版的 `plan-usage-history.json`。`fh` 是 5 小時、`sd` 是 7 天，已用同組織帳號的即時查詢核對。
/// 檔案沒有重置時間，所以超過一個區間的讀數就不採用。
enum ClaudeDesktopQuota {
    static func parse(_ data: Data) -> [ToolQuota] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["version"] as? Int == 2,
              let samples = json["samples"] as? [[String: Any]] else { return [] }
        let readings = samples.compactMap { sample -> ToolQuota? in
            guard let time = sample["t"] as? Double, let organization = sample["org"] as? String, let used = sample["u"] as? [String: Any] else { return nil }
            let date = Date(timeIntervalSince1970: time / 1000)
            let windows = [("5h", "fh", 18_000.0), ("每週", "sd", 604_800.0)].compactMap { name, key, length -> Meter? in
                guard let percent = used[key] as? Double, (0...100).contains(percent) else { return nil }
                return Meter(name, used: percent, resetsAt: nil, validUntil: date + length)
            }
            return windows.isEmpty ? nil : ToolQuota(tool: "claude", source: .cache(locKey("Claude Desktop")), updatedAt: date, windows: windows, organizationID: organization)
        }
        return Dictionary(grouping: readings) { $0.organizationID }.values.compactMap { $0.max { $0.updatedAt < $1.updatedAt } }
    }
}

/// Claude Code 自己存在 `~/.claude.json` 的最近一次額度回應，格式和 API 相同。
enum ClaudeSnapshot {
    static func parse(_ data: Data) -> ToolQuota? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cached = json["cachedUsageUtilization"] as? [String: Any], let fetched = cached["fetchedAtMs"] as? Double,
              let usage = cached["utilization"] as? [String: Any], let report = QuotaAPI.claude(usage), !report.meters.isEmpty else { return nil }
        return ToolQuota(tool: "claude", source: .snapshot("Claude Code"), updatedAt: Date(timeIntervalSince1970: fetched / 1000), windows: report.meters)
    }
}

extension CodexLimits {
    static func quotas(_ limits: [RateLimit]) -> [ToolQuota] {
        Dictionary(grouping: limits, by: \.organizationID).map { organization, limits in
            ToolQuota(tool: "codex", source: .snapshot("Codex"), updatedAt: limits.map(\.observedAt).max()!, windows: limits.compactMap {
                Meter($0.windowMinutes == 10080 ? "每週" : "\($0.windowMinutes / 60)h", used: $0.usedPercent, resetsAt: $0.resetsAt)
            }, organizationID: organization)
        }
    }
}

/// Orca 存在本機的額度讀數。這是 Orca 的內部檔案，格式可能改變，所以不符預期的一律略過。
enum OrcaQuota {
    private static let names: [String: [(key: String, name: String, minutes: Int)]] = [
        "claude": [("session", "5h", 300), ("weekly", "每週", 10080), ("fableWeekly", "Fable 每週", 10080)],
        "codex": [("session", "5h", 300), ("weekly", "每週", 10080)],
        "antigravity": [("gemini-weekly", "Gemini 每週", 10080), ("gemini-5h", "Gemini 5h", 300),
                        ("3p-weekly", "Claude/GPT 每週", 10080), ("3p-5h", "Claude/GPT 5h", 300)],
    ]

    /// `series` 的每一點是 `[讀取時間, 已用百分比, 重置時間]`。只有數值改變才會多一點，
    /// 所以更新時間取同一工具所有序列裡最新的一點。
    static func parse(_ data: Data, now: Date = Date()) -> [ToolQuota] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], root["version"] as? Int == 1,
              let series = root["series"] as? [String: Any] else { return [] }
        return ["claude", "codex", "antigravity"].compactMap { tool in
            var updated = Date.distantPast
            let windows = names[tool]!.compactMap { key, name, minutes -> Meter? in
                guard let entry = series["local|\(tool)|default|\(key)"] as? [String: Any], entry["windowMinutes"] as? Int == minutes,
                      let point = (entry["points"] as? [Any])?.last as? [Any], point.count >= 3,
                      let read = point[0] as? Double, let used = point[1] as? Double, (0...100).contains(used),
                      read <= now.timeIntervalSince1970 + 300 else { return nil }
                updated = max(updated, Date(timeIntervalSince1970: read))
                // 重置時間不可能比讀取時間晚超過一個區間。
                guard let reset = point[2] as? Double, reset > read, reset - read <= Double(minutes) * 60 + 3600 else { return nil }
                return Meter(name, used: used, resetsAt: Date(timeIntervalSince1970: reset))
            }
            return windows.isEmpty ? nil : ToolQuota(tool: tool, source: .cache("Orca"), updatedAt: updated, windows: windows)
        }
    }
}

public extension Meter {
    /// 區間長度；不知道週期的額度沒有。
    var length: TimeInterval? {
        if let startsAt, let resetsAt, resetsAt > startsAt { return resetsAt.timeIntervalSince(startsAt) }
        if name.hasSuffix("5h") { return 18_000 }
        if name.hasSuffix("每日") { return 86_400 }
        if name.hasSuffix("每週") { return 604_800 }
        // 每個月長短不同，要從重置時間往回算。
        return name.hasSuffix("每月") ? resetsAt.map { $0.timeIntervalSince(Self.monthBefore($0)) } : nil
    }
    internal static func monthBefore(_ date: Date) -> Date {
        Day.calendar(TimeZone(identifier: "UTC")!).date(byAdding: .month, value: -1, to: date)!
    }
    /// 平均節奏。一天以內的區間太短，看節奏沒有意義。
    func pace(at now: Date) -> Double? { (length ?? 0) >= 86_400 ? elapsedFraction(at: now) : nil }
    /// 區間已經過了多少，也就是平均分配時此刻該用掉的比例。
    func elapsedFraction(at now: Date) -> Double? {
        guard let length, let resetsAt, resetsAt > now else { return nil }
        return min(1, max(0, 1 - resetsAt.timeIntervalSince(now) / length))
    }
}

/// 照目前速度，到重置時會用到多少。
public struct Forecast: Equatable, Sendable {
    public var projectedPercent: Double
    /// 會在重置前用完時才有。
    public var runsOutAt: Date?

    /// 區間剛開始時速度還沒有意義，過了 5% 才估。
    public init?(_ meter: Meter, at now: Date) {
        guard let length = meter.length, let fraction = meter.elapsedFraction(at: now), fraction >= 0.05, meter.usedPercent > 0 else { return nil }
        let elapsed = length * fraction
        projectedPercent = meter.usedPercent * length / elapsed
        if projectedPercent > 100, meter.usedPercent < 100 {
            runsOutAt = now + elapsed * (100 - meter.usedPercent) / meter.usedPercent
        }
    }
}
