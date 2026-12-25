import Foundation

/// 使用者自己加的服務商。這裡只有設定，API key 在 Keychain（見 `KeyVault`）。
public struct CustomProvider: Codable, Hashable, Identifiable, Sendable {
    /// 餘額端點的格式。文件網址在 `BalanceAPI`。
    public enum Format: String, Codable, CaseIterable, Sendable {
        case openRouter, deepSeek, moonshot, siliconFlow, relay, relayAccount, custom
        public var name: String {
            switch self {
            case .openRouter: "OpenRouter"; case .deepSeek: "DeepSeek"; case .moonshot: "Moonshot / Kimi"; case .siliconFlow: "SiliconFlow"
            case .relay: "one-api / new-api"; case .relayAccount: "one-api / new-api (" + loc("Account") + ")"; case .custom: loc("Custom")
            }
        }
    }

    public var id = UUID()
    public var name = ""
    public var baseURL = ""
    /// nil 表示還沒決定，儲存前要先偵測。
    public var format: Format?
    /// new-api 舊版的 `/api/user/self` 需要。
    public var userID = ""
    /// 自訂格式：從主機根目錄起算的端點，以及 JSON 裡的欄位路徑，例如 `data.items.0.balance`。
    public var path = ""
    public var balanceField = ""
    public var totalField = ""
    public var currencyField = ""
    public init() {}

    /// 網址不能帶參數，那裡常常放憑證。
    var origin: Origin? { baseURL.contains("?") ? nil : Origin(baseURL) }
    public var host: String? { origin?.host }

    /// 去掉頭尾空白，沒寫 scheme 的補上 https。
    public func normalized() -> CustomProvider {
        var new = self
        for key in [\CustomProvider.name, \.baseURL, \.userID, \.path, \.balanceField, \.totalField, \.currencyField] {
            new[keyPath: key] = self[keyPath: key].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !new.baseURL.isEmpty, !new.baseURL.contains("://") { new.baseURL = "https://" + new.baseURL }
        return new
    }

    /// 欄位都填好了，而且網址可以用。
    public var isComplete: Bool {
        guard !name.isEmpty, origin != nil, userID.allSatisfy(\.isASCII), userID.allSatisfy(\.isNumber) else { return false }
        return format != .custom || (endpoint(path) != nil && !balanceField.isEmpty)
    }
    /// 存著的 key 還能不能用：主機換了就要重新輸入。
    public func sharesKey(with other: CustomProvider) -> Bool { origin != nil && origin == other.origin }
    /// 有沒有把 key 填錯欄位。這些欄位會寫進偏好設定。
    public func contains(key: String) -> Bool {
        !key.isEmpty && [name, baseURL, userID, path, balanceField, totalField, currencyField].contains { $0.contains(key) }
    }

    /// 同一個主機上的端點。`path` 從根目錄起算；算出來的主機不同就回傳 nil。
    func endpoint(_ path: String) -> URL? {
        guard let origin, path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("#"), !path.contains("\\"),
              let url = URL(string: origin.text + path), Origin(url) == origin else { return nil }
        return url
    }
    /// Base URL 的路徑，去掉 API 版本之類的結尾。中轉站可能裝在子目錄。
    func root(dropping suffixes: [String]) -> String {
        var path = URL(string: baseURL)?.path(percentEncoded: true) ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in suffixes where path.hasSuffix(suffix) { path.removeLast(suffix.count) }
        return path
    }

    /// 主機名稱就看得出是哪一家時，不必試。
    static func known(_ host: String?) -> Format? {
        guard let host else { return nil }
        func isPart(of domains: String...) -> Bool { domains.contains { host == $0 || host.hasSuffix("." + $0) } }
        if isPart(of: "openrouter.ai") { return .openRouter }
        if isPart(of: "deepseek.com") { return .deepSeek }
        if isPart(of: "moonshot.cn", "moonshot.ai", "kimi.com", "kimi.ai") { return .moonshot }
        if isPart(of: "siliconflow.cn", "siliconflow.com") { return .siliconFlow }
        return nil
    }
}

public extension [CustomProvider] {
    private static var key: String { "customProviders" }
    init(from defaults: UserDefaults) {
        self = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? []
    }
    func save(to defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

/// key 只能送到哪裡：scheme、主機與連接埠。一律 https，只有本機可以用 http。
struct Origin: Hashable, Sendable {
    let scheme, host: String
    let port: Int

    init?(_ text: String) {
        guard let url = URL(string: text) else { return nil }
        self.init(url)
    }
    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), let scheme = parts.scheme?.lowercased(),
              let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        (self.scheme, self.host, port) = (scheme, host, parts.port ?? (scheme == "https" ? 443 : 80))
        guard scheme == "https" || scheme == "http" && isLocal else { return nil }
    }
    var isLocal: Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) }
    var text: String { "\(scheme)://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host):\(port)" }
}
