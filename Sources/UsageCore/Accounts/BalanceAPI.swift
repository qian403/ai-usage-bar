import Foundation

/// 一種幣別的餘額。
public struct Balance: Hashable, Sendable {
    public var remaining: Double?
    public var used: Double?
    public var total: Double?
    /// ISO 代碼或服務商自己的單位；nil 表示來源沒說。
    public var currency: String?
    /// 只是這把 key 的上限，不是帳戶餘額。
    public var isKeyLimit = false

    init?(remaining: Double? = nil, used: Double? = nil, total: Double? = nil, currency: String? = nil, isKeyLimit: Bool = false) {
        guard remaining != nil || used != nil || total != nil else { return nil }
        (self.remaining, self.used, self.total, self.currency, self.isKeyLimit) = (remaining, used, total, currency, isKeyLimit)
    }
}

/// 查不到餘額的原因。只有代號，不帶伺服器的訊息或網址，因為那些可能含有 key。
public enum BalanceFailure: Error, Hashable, Sendable {
    case missingKey, needsAuthorization, rejectedKey, rateLimited, redirected, unrecognized, offline, http(Int), keychain(Int)
    public var message: String {
        switch self {
        case .missingKey: loc("API key required")
        case .needsAuthorization: loc("Access required")
        case .rejectedKey: loc("API key rejected")
        case .rateLimited: loc("Rate limited")
        case .redirected: loc("Redirect blocked")
        case .unrecognized: loc("No balance in the response")
        case .offline: loc("Couldn’t connect")
        case .http(let status): "HTTP \(status)"
        case .keychain(let status): loc("Access failed (%@)", "\(status)")
        }
    }
    /// 給診斷資訊用，不翻譯。
    public var code: String {
        switch self {
        case .http(let status): "HTTP \(status)"
        case .keychain(let status): "keychain \(status)"
        default: "\(self)"
        }
    }
}

/// 各家查餘額的端點與回應格式。
struct BalanceAPI: Sendable {
    /// 回應的內容、狀態碼與 `Retry-After`。
    struct Response: Sendable { var data: Data; var status: Int; var retryAfter: TimeInterval? }
    let send: @Sendable (URLRequest) async throws -> Response

    init(send: @escaping @Sendable (URLRequest) async throws -> Response) { self.send = send }
    init() {
        let remote = URLSession(configuration: .private, delegate: NoRedirects(), delegateQueue: nil)
        // 本機可以用 http，所以不能經過代理伺服器。
        let direct = URLSessionConfiguration.private
        direct.connectionProxyDictionary = [:]
        let local = URLSession(configuration: direct, delegate: NoRedirects(), delegateQueue: nil)
        self.init { request in
            let isLocal = request.url.flatMap { Origin($0) }?.isLocal == true
            let (data, response) = try await (isLocal ? local : remote).data(for: request)
            let http = response as? HTTPURLResponse
            return Response(data: data, status: http?.statusCode ?? 0, retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
    }

    /// 失敗原因，以及伺服器要求等多久。
    struct Failed: Error { var reason: BalanceFailure; var retryAfter: TimeInterval? }

    /// 唯一會把 key 放進請求的地方。網址不在 key 所屬的主機就不送。
    static func request(_ url: URL, key: StoredKey?, headers: [String: String] = [:]) -> URLRequest? {
        guard let origin = Origin(url) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsageBar", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let key {
            guard key.origin == origin.text else { return nil }
            request.setValue("Bearer \(key.secret.reveal())", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func get(_ url: URL?, key: StoredKey?, headers: [String: String] = [:]) async throws -> Any {
        guard let url, let request = Self.request(url, key: key, headers: headers) else { throw Failed(reason: .missingKey) }
        // 系統的錯誤帶有完整網址，所以不往外傳。
        guard let response = try? await send(request) else { throw Failed(reason: .offline) }
        switch response.status {
        case 200: break
        case 300..<400: throw Failed(reason: .redirected)
        case 401, 403: throw Failed(reason: .rejectedKey)
        case 429: throw Failed(reason: .rateLimited, retryAfter: response.retryAfter)
        default: throw Failed(reason: .http(response.status), retryAfter: response.retryAfter)
        }
        guard let json = try? JSONSerialization.jsonObject(with: response.data) else { throw Failed(reason: .unrecognized) }
        return json
    }

    func balances(of provider: CustomProvider, key: StoredKey) async throws -> [Balance] {
        func url(_ path: String, dropping suffixes: [String] = ["/chat/completions", "/v1"]) -> URL? { provider.endpoint(provider.root(dropping: suffixes) + path) }
        let found: [Balance]?
        switch provider.format {
        case nil: found = nil
        case .openRouter:
            let suffixes = ["/chat/completions", "/v1", "/api"]
            do { found = Self.openRouterCredits(try await get(url("/api/v1/credits", dropping: suffixes), key: key)) }
            // 一般的 key 可能不能查帳戶餘額，這時改查 key 自己的上限。
            catch let error as Failed where error.reason == .rejectedKey {
                found = Self.openRouterKey(try await get(url("/api/v1/key", dropping: suffixes), key: key))
            }
        case .deepSeek: found = Self.deepSeek(try await get(url("/user/balance", dropping: ["/chat/completions", "/v1", "/beta", "/anthropic"]), key: key))
        case .moonshot: found = Self.moonshot(try await get(url("/v1/users/me/balance"), key: key), host: provider.host ?? "")
        case .siliconFlow: found = Self.siliconFlow(try await get(url("/v1/user/info"), key: key))
        case .relay:
            let subscription = try await get(url("/v1/dashboard/billing/subscription"), key: key)
            guard Self.number("hard_limit_usd", in: subscription) != nil else { throw Failed(reason: .unrecognized) }
            let usage = try await get(url("/v1/dashboard/billing/usage"), key: key)
            // 公開的站台設定，不帶 key。讀不到就不標幣別。
            found = Self.relay(subscription, usage: usage, status: try? await get(url("/api/status"), key: nil))
        case .relayAccount:
            let headers = provider.userID.isEmpty ? [:] : ["New-Api-User": provider.userID]
            let account = try await get(url("/api/user/self"), key: key, headers: headers)
            // 登入失敗時也回 200。
            if Self.value("success", in: account) as? Bool == false { throw Failed(reason: .rejectedKey) }
            found = Self.relayAccount(account, status: try? await get(url("/api/status"), key: nil))
        case .custom: found = Self.custom(try await get(provider.endpoint(provider.path), key: key), provider)
        }
        guard let found, !found.isEmpty else { throw Failed(reason: .unrecognized) }
        return found
    }

    /// 找出格式：先看主機名稱，看不出來就在同一個主機上逐一試。
    func detect(_ provider: CustomProvider, key: StoredKey) async throws -> (format: CustomProvider.Format, balances: [Balance]) {
        var provider = provider, failure: Failed?
        let candidates = CustomProvider.known(provider.host).map { [$0] } ?? [.relay, .openRouter, .deepSeek, .siliconFlow, .moonshot]
        for format in candidates {
            provider.format = format
            do { return (format, try await balances(of: provider, key: key)) }
            catch let error as Failed {
                if candidates.count == 1 || [.offline, .rateLimited, .missingKey].contains(error.reason) { throw error }
                if failure == nil, error.reason == .rejectedKey { failure = error }
            }
        }
        throw failure ?? Failed(reason: .unrecognized)
    }

    // MARK: 解析。nil 表示格式不認得。

    /// 以 `.` 分段，數字是陣列的索引。
    static func value(_ path: String, in json: Any) -> Any? {
        path.split(separator: ".").reduce(json as Any?) { value, part in
            if let list = value as? [Any] { return Int(part).flatMap { list.indices.contains($0) ? list[$0] : nil } }
            return (value as? [String: Any])?[String(part)]
        }
    }
    /// 有些服務商用字串寫金額。true/false 不算數字。
    static func number(_ path: String, in json: Any) -> Double? {
        guard !path.isEmpty else { return nil }
        let number: Double? = switch value(path, in: json) {
        case let text as String: Double(text.trimmingCharacters(in: .whitespaces))
        case let value as NSNumber where CFGetTypeID(value) != CFBooleanGetTypeID(): value.doubleValue
        default: nil
        }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }
    private static func list(_ balance: Balance?) -> [Balance]? { balance.map { [$0] } }

    /// https://openrouter.ai/docs/api/api-reference/credits/get-credits ，單位是美元。
    static func openRouterCredits(_ json: Any) -> [Balance]? {
        guard let total = number("data.total_credits", in: json), let used = number("data.total_usage", in: json) else { return nil }
        return list(Balance(remaining: total - used, used: used, total: total, currency: "USD"))
    }
    /// https://openrouter.ai/docs/api/reference/limits 。上限會定期重置，`usage` 則是累計，所以有上限時已用量要用減的。
    static func openRouterKey(_ json: Any) -> [Balance]? {
        guard let usage = number("data.usage", in: json) else { return nil }
        guard let limit = number("data.limit", in: json), let remaining = number("data.limit_remaining", in: json) else {
            return list(Balance(used: usage, currency: "USD", isKeyLimit: true))
        }
        return list(Balance(remaining: remaining, used: limit - remaining, total: limit, currency: "USD", isKeyLimit: true))
    }
    /// https://api-docs.deepseek.com/api/get-user-balance ，每種幣別一筆。
    static func deepSeek(_ json: Any) -> [Balance]? {
        (value("balance_infos", in: json) as? [Any])?.compactMap { item in
            number("total_balance", in: item).flatMap { Balance(remaining: $0, currency: unit(value("currency", in: item))) }
        }
    }
    /// https://platform.kimi.ai/docs/api/balance 是美元，https://platform.kimi.com/docs/api/balance 是人民幣。回應裡沒有幣別。
    static func moonshot(_ json: Any, host: String) -> [Balance]? {
        let currency: String? = switch host { case "api.moonshot.ai": "USD"; case "api.moonshot.cn": "CNY"; default: nil }
        return number("data.available_balance", in: json).flatMap { list(Balance(remaining: $0, currency: currency)) }
    }
    /// https://docs.siliconflow.com/en/api-reference/userinfo/get-user-info 。文件沒有寫幣別，所以不標。
    static func siliconFlow(_ json: Any) -> [Balance]? {
        number("data.totalBalance", in: json).flatMap { list(Balance(remaining: $0)) }
    }
    /// 沒有文件，依據原始碼：one-api 與 new-api 的 `controller/billing.go`。
    /// 欄位名稱是 usd，實際單位看站台設定；用量是一百倍；沒有上限的 key 總額固定是一億。
    static func relay(_ subscription: Any, usage: Any, status: Any?) -> [Balance]? {
        guard let total = number("hard_limit_usd", in: subscription), let used = number("total_usage", in: usage).map({ $0 / 100 }) else { return nil }
        let currency = status.flatMap(relayCurrency)
        if total == 100_000_000 { return list(Balance(used: used, currency: currency)) }
        return list(Balance(remaining: total - used, used: used, total: total, currency: currency))
    }
    private static func relayCurrency(_ status: Any) -> String? {
        if let type = value("data.quota_display_type", in: status) as? String {
            switch type { case "CNY": return "CNY"; case "TOKENS": return "tokens"; default: return "USD" }
        }
        return (value("data.display_in_currency", in: status) as? Bool).map { $0 ? "USD" : "tokens" }
    }
    /// https://doc.newapi.pro/api/fei-user/ 。`quota` 是剩餘額度；換算比例由站台設定，讀不到就顯示原始數字。
    static func relayAccount(_ json: Any, status: Any?) -> [Balance]? {
        guard let quota = number("data.quota", in: json) else { return nil }
        let used = number("data.used_quota", in: json), unit = status.flatMap { number("data.quota_per_unit", in: $0) }.flatMap { $0 > 0 ? $0 : nil }
        let scale = unit ?? 1
        return list(Balance(remaining: quota / scale, used: used.map { $0 / scale }, total: used.map { (quota + $0) / scale }, currency: unit == nil ? "tokens" : "USD"))
    }
    static func custom(_ json: Any, _ provider: CustomProvider) -> [Balance]? {
        guard let remaining = number(provider.balanceField, in: json) else { return nil }
        let total = number(provider.totalField, in: json)
        return list(Balance(remaining: remaining, used: total.map { $0 - remaining }, total: total,
                            currency: provider.currencyField.isEmpty ? nil : unit(value(provider.currencyField, in: json))))
    }
    /// 只接受像幣別的短字，免得把伺服器回的其他內容顯示出來。
    static func unit(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), text.wholeMatch(of: /[A-Za-z]{1,8}|\p{Sc}/) != nil else { return nil }
        return Locale.commonISOCurrencyCodes.contains(text.uppercased()) ? text.uppercased() : text
    }
}
