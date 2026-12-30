import Foundation

/// 發布版檢查 GitHub 上有沒有新的 Release。只讀版本號，下載與安裝由使用者自己來。
public struct ReleaseUpdate: Sendable {
    private enum Failure: LocalizedError {
        case status(Int), unrecognized
        var errorDescription: String? {
            switch self {
            case .status(let code): "HTTP \(code)"
            case .unrecognized: "unrecognized format"
            }
        }
    }
    static let endpoint = URL(string: "https://api.github.com/repos/qian403/ai-usage-bar/releases/latest")!
    /// 固定的網址，不用回應裡的連結。
    public static let page = URL(string: "https://github.com/qian403/ai-usage-bar/releases/latest")!

    let version: String
    private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)

    /// 只有發布版的版本是 1.2.3 這種格式（`scripts/build.sh` 依 tag 寫入），其他的回傳 nil。
    public init?(info: [String: Any]) {
        let session = URLSession(configuration: .private, delegate: NoRedirects(), delegateQueue: nil)
        self.init(info: info) { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
    init?(info: [String: Any], fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        guard info["SourceFolder"] == nil, let version = info["CFBundleShortVersionString"] as? String, Self.numbers(version) != nil else { return nil }
        (self.version, self.fetch) = (version, fetch)
    }

    /// 比這個 app 新的版本號，沒有就是 nil。
    public func newerVersion() async throws -> String? {
        let (data, status) = try await fetch(ServiceStatusStore.request(Self.endpoint))
        guard status == 200 else { throw Failure.status(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String,
              tag.hasPrefix("v"), let latest = Self.numbers(String(tag.dropFirst())), let current = Self.numbers(version) else { throw Failure.unrecognized }
        return current.lexicographicallyPrecedes(latest) ? String(tag.dropFirst()) : nil
    }

    /// 逐段比數字，1.10.0 才會比 1.9.0 新。
    static func numbers(_ version: String) -> [Int]? {
        guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return nil }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        return parts.count == 3 ? parts : nil
    }
}
