import Foundation

/// 各家讀取額度的端點與回應格式。端點與欄位參考 CodexBar（MIT，見 README），並以實際回應核對。
enum QuotaAPI {
    /// 網址寫死，憑證只會送到發行它的那一家。
    static func endpoint(_ provider: Provider) -> URL? {
        switch provider {
        case .claude: URL(string: "https://api.anthropic.com/api/oauth/usage")
        case .codex: URL(string: "https://chatgpt.com/backend-api/wham/usage")
        case .copilot: URL(string: "https://api.github.com/copilot_internal/user")
        case .cursor: URL(string: "https://cursor.com/api/usage-summary")
        case .ollama: URL(string: "https://ollama.com/api/balance")
        case .opencodeGo: URL(string: "https://opencode.ai/zen/go/v1/usage")
        case .kilo: URL(string: "https://app.kilo.ai/api/trpc/user.getCreditBlocks,kiloPass.getState?batch=1&input=%7B%220%22:%7B%22json%22:null%7D,%221%22:%7B%22json%22:null%7D%7D")
        case .antigravity, .windsurf: nil
        }
    }

    static func request(_ login: Login) -> URLRequest? {
        guard let url = endpoint(login.provider) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsageBar", forHTTPHeaderField: "User-Agent")
        let token = login.token.reveal()
        switch login.provider {
        case .cursor:
            guard let user = login.accountID else { return nil }
            request.setValue("WorkosCursorSessionToken=\(user)%3A%3A\(token)", forHTTPHeaderField: "Cookie")
        default:
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if login.provider == .claude { request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta") }
        if login.provider == .codex, let id = login.accountID { request.setValue(id, forHTTPHeaderField: "ChatGPT-Account-Id") }
        return request
    }

    /// nil 表示格式不認得。
    static func parse(_ provider: Provider, _ data: Data) -> Report? {
        let root = try? JSONSerialization.jsonObject(with: data)
        if provider == .kilo { return kilo(root as? [[String: Any]]) }
        guard let json = root as? [String: Any] else { return nil }
        switch provider {
        case .claude: return claude(json)
        case .codex: return codex(json)
        case .copilot: return copilot(json)
        case .cursor: return cursor(json)
        case .ollama: return ollama(json)
        case .opencodeGo: return openCodeGo(json)
        case .antigravity: return antigravity(json)
        case .windsurf: return windsurf(json)
        case .kilo: return nil
        }
    }

    private static func dict(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String { return parseISO(text) ?? (text.count == 10 ? parseISO(text + "T00:00:00Z") : nil) }
        return (value as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }
    private static func remaining(_ value: Any?) -> Double? { (value as? Double).map { 100 - $0 } }

    static func claude(_ json: [String: Any]) -> Report? {
        guard json["five_hour"] != nil || json["seven_day"] != nil else { return nil }
        func meter(_ name: String, _ key: String) -> Meter? {
            Meter(name, used: dict(json[key])["utilization"] as? Double, resetsAt: date(dict(json[key])["resets_at"]))
        }
        let scoped = (json["limits"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "weekly_scoped" }.compactMap { limit -> Meter? in
            guard let model = dict(dict(limit["scope"])["model"])["display_name"] as? String else { return nil }
            return Meter("\(model) 每週", used: limit["percent"] as? Double, resetsAt: date(limit["resets_at"]))
        }
        var meters = [meter("5h", "five_hour"), meter("每週", "seven_day"), meter("Opus 每週", "seven_day_opus"),
                      meter("Sonnet 每週", "seven_day_sonnet")].compactMap(\.self)
        for item in scoped where !meters.contains(where: { $0.name == item.name }) { meters.append(item) }
        let extra = dict(json["extra_usage"])
        if extra["is_enabled"] as? Bool == true, let item = Meter("額外用量", used: extra["utilization"] as? Double, resetsAt: nil) { meters.append(item) }
        return Report(meters: meters)
    }

    private static func codex(_ json: [String: Any]) -> Report? {
        guard json["plan_type"] != nil || json["rate_limit"] != nil else { return nil }
        func windows(_ limit: [String: Any], prefix: String = "") -> [Meter] {
            ["primary_window", "secondary_window"].compactMap { key in
                let window = dict(limit[key])
                guard let seconds = window["limit_window_seconds"] as? Double else { return nil }
                let name = seconds == 604_800 ? "每週" : seconds > 604_800 ? "\(Int(seconds / 86_400))d" : "\(Int(seconds / 3600))h"
                let reset = date(window["reset_at"])
                return Meter(prefix + name, used: window["used_percent"] as? Double, resetsAt: reset, startsAt: reset.map { $0 - seconds })
            }
        }
        let extra = (json["additional_rate_limits"] as? [[String: Any]] ?? []).flatMap {
            windows(dict($0["rate_limit"]), prefix: ($0["limit_name"] as? String).map { $0 + " " } ?? "")
        }
        let credits = dict(json["credits"])
        return Report(identity: json["email"] as? String, plan: (json["plan_type"] as? String)?.capitalized,
                      meters: windows(dict(json["rate_limit"])) + extra,
                      credits: credits["has_credits"] as? Bool == true ? (credits["balance"] as? String).map { "點數 \($0)" } : nil)
    }

    private static func copilot(_ json: [String: Any]) -> Report? {
        guard let snapshots = json["quota_snapshots"] as? [String: Any] else { return nil }
        let reset = date(json["quota_reset_date_utc"]) ?? date(json["quota_reset_date"])
        // 官方文件：所有方案都在每月 1 日 00:00 UTC 重置。
        let start = reset.map(Meter.monthBefore)
        let meters = [("Premium", "premium_interactions"), ("Chat", "chat"), ("Completions", "completions")].compactMap { name, key -> Meter? in
            let item = dict(snapshots[key])
            guard item["unlimited"] as? Bool != true, item["has_quota"] as? Bool != false else { return nil }
            return Meter(name, used: remaining(item["percent_remaining"]), resetsAt: reset, startsAt: start)
        }
        let plan = (json["access_type_sku"] as? String)?.contains("free") == true ? "Free" : (json["copilot_plan"] as? String)?.capitalized
        return Report(identity: json["login"] as? String, plan: plan, meters: meters)
    }

    private static func cursor(_ json: [String: Any]) -> Report? {
        guard json["membershipType"] != nil || json["individualUsage"] != nil else { return nil }
        let usage = dict(json["individualUsage"]), plan = dict(usage["plan"]), demand = dict(usage["onDemand"])
        let reset = date(json["billingCycleEnd"]), start = date(json["billingCycleStart"]) ?? reset.map(Meter.monthBefore)
        func ratio(_ item: [String: Any]) -> Double? {
            guard let used = item["used"] as? Double, let limit = item["limit"] as? Double, limit > 0 else { return nil }
            return used / limit * 100
        }
        return Report(plan: (json["membershipType"] as? String)?.capitalized, meters: [
            Meter("每月", used: plan["totalPercentUsed"] as? Double ?? ratio(plan), resetsAt: reset, startsAt: start),
            Meter("Auto", used: plan["autoPercentUsed"] as? Double, resetsAt: reset, startsAt: start),
            Meter("API", used: plan["apiPercentUsed"] as? Double, resetsAt: reset, startsAt: start),
            demand["enabled"] as? Bool == true ? Meter("隨用隨付", used: ratio(demand), resetsAt: reset, startsAt: start) : nil,
        ].compactMap(\.self))
    }

    /// 官方文件：https://docs.ollama.com/api/balance
    private static func ollama(_ json: [String: Any]) -> Report? {
        guard let included = json["included"] as? [String: Any] else { return nil }
        let session = dict(included["session"]), weekly = dict(included["weekly"])
        var meters = [Meter("Session", used: remaining(session["remaining_percent"]), resetsAt: date(session["resets_at"])),
                      Meter("每週", used: remaining(weekly["remaining_percent"]), resetsAt: date(weekly["resets_at"]))].compactMap(\.self)
        let period = dict(included["period"])
        let allowance = included["allowance_usd"] as? Double, balance = included["balance_usd"] as? Double
        if let allowance, let balance, allowance > 0,
           let item = Meter("每月", used: (allowance - balance) / allowance * 100, resetsAt: date(period["until"]), startsAt: date(period["from"])) { meters.append(item) }
        let purchased = dict(json["purchased"])["balance_usd"] as? Double
        return Report(plan: meters.isEmpty ? "無內含額度" : nil, meters: meters, credits: purchased.map { "點數 " + dollars($0) })
    }

    private static func openCodeGo(_ json: [String: Any]) -> Report? {
        guard let usage = json["usage"] as? [String: Any] else { return nil }
        let meters = [("5h", "rolling"), ("每週", "weekly"), ("每月", "monthly")].compactMap { name, key -> Meter? in
            let item = dict(usage[key])
            let used = item["usagePercent"] as? Double ?? item["usedPercent"] as? Double ?? item["percent"] as? Double
            return Meter(name, used: used, resetsAt: date(item["resetsAt"]))
        }
        return meters.isEmpty ? nil : Report(plan: "Go", meters: meters)
    }

    private static func kilo(_ batch: [[String: Any]]?) -> Report? {
        guard let batch, batch.count == 2 else { return nil }
        func payload(_ entry: [String: Any]) -> [String: Any] {
            let data = dict(dict(entry["result"])["data"])
            return data["json"] as? [String: Any] ?? data
        }
        let blocks = payload(batch[0]), pass = payload(batch[1])
        guard let balance = blocks["totalBalance_mUsd"] as? Double else { return nil }
        let subscription = dict(pass["subscription"])
        let used = subscription["currentPeriodUsageUsd"] as? Double, base = subscription["currentPeriodBaseCreditsUsd"] as? Double
        let monthly = used.flatMap { used in base.flatMap { $0 > 0 ? used / $0 * 100 : nil } }
        return Report(plan: monthly == nil ? nil : "Kilo Pass",
                      meters: [Meter("每月", used: monthly, resetsAt: date(subscription["nextBillingAt"]))].compactMap(\.self),
                      credits: "點數 " + dollars(balance / 1_000_000))
    }

    /// `agy usage --json`，Google 官方文件列出的指令。
    private static func antigravity(_ json: [String: Any]) -> Report? {
        guard json["status"] as? String == "SUCCESS",
              let groups = dict(dict(json["command"])["data"])["groups"] as? [[String: Any]] else { return nil }
        let meters = groups.flatMap { group -> [Meter] in
            let name = (group["name"] as? String ?? "").replacing(/\ models$/.ignoresCase(), with: "").replacing(" and ", with: "/")
            return (group["buckets"] as? [[String: Any]] ?? []).compactMap { bucket in
                let window = bucket["window"] as? String == "weekly" ? "每週" : bucket["window"] as? String ?? ""
                return Meter("\(name) \(window)", used: (bucket["remaining_fraction"] as? Double).map { (1 - $0) * 100 }, resetsAt: date(bucket["reset_time"]))
            }
        }
        return Report(meters: meters)
    }

    /// Windsurf 存在本機的方案快取，不需要憑證。
    private static func windsurf(_ json: [String: Any]) -> Report? {
        guard let plan = json["planName"] as? String else { return nil }
        let quota = dict(json["quotaUsage"]), usage = dict(json["usage"])
        func time(_ key: String) -> Date? { (json[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        let start = time("startTimestamp"), end = time("endTimestamp")
        func ratio(_ used: String, _ total: String) -> Double? {
            guard let used = usage[used] as? Double, let total = usage[total] as? Double, total > 0 else { return nil }
            return used / total * 100
        }
        let current = [Meter("每日", used: remaining(quota["dailyRemainingPercent"]), resetsAt: date(quota["dailyResetAtUnix"])),
                       Meter("每週", used: remaining(quota["weeklyRemainingPercent"]), resetsAt: date(quota["weeklyResetAtUnix"]))].compactMap(\.self)
        let legacy = [Meter("Messages", used: ratio("usedMessages", "messages"), resetsAt: end, startsAt: start),
                      Meter("Flow actions", used: ratio("usedFlowActions", "flowActions"), resetsAt: end, startsAt: start)].compactMap(\.self)
        return Report(plan: plan, meters: current.isEmpty ? legacy : current)
    }

    private static func dollars(_ value: Double) -> String { "$" + String(format: "%.2f", value) }
}
