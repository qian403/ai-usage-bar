import Foundation

/// 有官方公開狀態頁的服務。Antigravity 與 Ollama 沒有官方狀態頁，所以不在這裡。
public enum Service: String, CaseIterable, Sendable {
    case claude, openAI, github, cursor, grok, kilo, windsurf, openCode

    public var name: String {
        switch self {
        case .claude: "Claude"; case .openAI: "OpenAI"; case .github: "GitHub Copilot"; case .cursor: "Cursor"
        case .grok: "Grok"; case .kilo: "Kilo"; case .windsurf: "Windsurf"; case .openCode: "OpenCode"
        }
    }
    /// 給人看的狀態頁。
    public var page: URL {
        switch self {
        case .claude: URL(string: "https://status.claude.com")!
        case .openAI: URL(string: "https://status.openai.com")!
        case .github: URL(string: "https://www.githubstatus.com")!
        case .cursor, .grok: URL(string: "https://status.x.ai")!
        case .kilo: URL(string: "https://status.kilo.ai")!
        case .windsurf: URL(string: "https://status.windsurf.com")!
        case .openCode: URL(string: "https://status.opencode.ai")!
        }
    }
    var endpoint: URL {
        switch self {
        // Cursor 的狀態頁在 2026 年 10 月搬到 x.ai，這是 status.cursor.com 的 JSON 轉過去的位置。
        case .cursor, .grok: page.appending(path: "api/compat/summary.json")
        case .openCode: page.appending(path: "api/status")
        default: page.appending(path: "api/v2/summary.json")
        }
    }
    /// 只看和寫程式有關的項目，名稱開頭符合就算。狀態頁改名而全部對不到時，改看整頁。
    var watched: [String] {
        switch self {
        case .claude: ["Claude Code", "Claude API", "claude.ai"]
        case .openAI: ["Codex", "CLI", "VS Code extension", "Login"]
        case .github: ["Copilot"]
        case .cursor: ["IDE", "Grok Build: cursor.com", "Third-party Model Providers"]
        case .grok: ["Grok Build: Terminal UI"]
        case .kilo: ["Kilo Cloud Platform", "Kilo AI Gateway"]
        case .windsurf: ["Cascade", "Windsurf Tab"]
        case .openCode: ["inference", "go"]
        }
    }
    private var providers: [Provider] {
        switch self {
        case .claude: [.claude]; case .openAI: [.codex]; case .github: [.copilot]; case .cursor: [.cursor]
        case .grok: []; case .kilo: [.kilo]; case .windsurf: [.windsurf]; case .openCode: [.opencodeGo]
        }
    }
    private var tools: [String] {
        switch self {
        case .claude: ["claude", "claude-app"]; case .openAI: ["codex"]; case .github: ["copilot", "vscode"]
        case .grok: ["grok"]; case .kilo: ["kilo"]; case .cursor, .windsurf, .openCode: []
        }
    }

    /// 這台 Mac 用得到的服務：最近 30 天有用量，或有還能用的登入。
    public static func used(rows: [UsageRow], accounts: [Account], at now: Date) -> Set<Service> {
        let since = Day.key(now - 30 * 86_400), tools = Set(rows.lazy.filter { $0.day >= since }.map(\.tool))
        let providers = Set(accounts.filter { !$0.isUnused && $0.state != .needsLogin }.map(\.provider))
        return Set(allCases.filter { !tools.isDisjoint(with: $0.tools) || !providers.isDisjoint(with: $0.providers) })
    }
}

/// 要監測哪些服務。沒有特別選過的，跟著這台 Mac 用不用得到。
public struct ServiceSettings: Equatable, Sendable {
    public var isOn = true
    /// 使用者勾選或取消過的，以 `Service.rawValue` 為鍵。
    private var choices: [String: Bool] = [:]
    public init() {}

    public init(from defaults: UserDefaults) {
        isOn = defaults.object(forKey: "isWatchingServices") as? Bool ?? true
        choices = defaults.dictionary(forKey: "serviceChoices")?.compactMapValues { $0 as? Bool } ?? [:]
    }
    public func save(to defaults: UserDefaults) {
        defaults.set(isOn, forKey: "isWatchingServices")
        defaults.set(choices, forKey: "serviceChoices")
    }

    /// nil 表示使用者沒有選過。
    public subscript(service: Service) -> Bool? {
        get { choices[service.rawValue] }
        set { choices[service.rawValue] = newValue }
    }
    /// 有勾選的服務，不管總開關。
    public func selected(used: Set<Service>) -> Set<Service> { Set(Service.allCases.filter { self[$0] ?? used.contains($0) }) }
    /// 實際要監測的服務。
    public func watched(used: Set<Service>) -> Set<Service> { isOn ? selected(used: used) : [] }
}

public struct ServiceEvent: Hashable, Identifiable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case maintenance, degraded, outage
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    public var service: Service
    public var level: Level
    /// 狀態頁寫的事件名稱；沒有的話是受影響的項目。
    public var title: String
    public var id: Service { service }
}

/// 一家服務目前知道的狀況。
public struct ServiceReport: Hashable, Identifiable, Sendable {
    /// `failed` 是最近一次讀取失敗，`pending` 是還沒讀過或太久沒讀。兩者都不能當成正常。
    public enum State: Hashable, Sendable { case normal, event(ServiceEvent), failed, pending }
    public var service: Service
    public var state: State
    /// 最後一次成功檢查的時間。
    public var checkedAt: Date?
    /// 最近一次讀取失敗的原因，成功就是 nil。事件會先留著，所以可能和 `event` 同時成立。
    public var failure: String?
    public var isFailing: Bool { failure != nil }
    public var id: Service { service }
    public var event: ServiceEvent? { if case .event(let event) = state { event } else { nil } }
}

/// 一行摘要。每家只算在一種狀態裡，加起來等於監測的家數。
public struct ServiceSummary: Equatable, Sendable {
    public private(set) var normal = 0, affected = 0, failed = 0, pending = 0
    /// 讀得到的服務裡最舊的檢查時間，摘要整體至少新到這個時候。
    public private(set) var checkedAt: Date?

    public init(_ reports: [ServiceReport]) {
        for report in reports {
            switch report.state {
            case .normal: normal += 1
            case .event: affected += 1
            case .failed: failed += 1
            case .pending: pending += 1
            }
        }
        checkedAt = reports.filter { !$0.isFailing && $0.state != .pending }.compactMap(\.checkedAt).min()
    }
}

enum ServiceStatusAPI {
    enum Reading: Equatable { case normal, event(ServiceEvent) }

    /// nil 表示格式不認得。
    static func parse(_ service: Service, _ data: Data) -> Reading? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let components = json["components"] as? [[String: Any]] else { return nil }
        return service == .openCode ? openCode(components) : statuspage(service, components, incidents: json["incidents"] as? [[String: Any]] ?? [])
    }

    /// Atlassian Statuspage 的格式，OpenAI（incident.io）與 x.ai 也提供相容的版本。
    private static func statuspage(_ service: Service, _ components: [[String: Any]], incidents: [[String: Any]]) -> Reading? {
        func name(_ item: [String: Any]) -> String { item["name"] as? String ?? "" }
        func isWatched(_ item: [String: Any]) -> Bool { service.watched.contains { name(item).hasPrefix($0) } }
        let parts = components.filter { $0["group"] as? Bool != true }, known = parts.filter(isWatched)
        let affected = (known.isEmpty ? parts : known).compactMap { item in level(item["status"] as? String).map { (name: name(item), level: $0) } }
        // 沒寫影響哪些項目的事件，不知道有沒有關係，還是列出來。
        let open = incidents.filter { incident in
            let scope = incident["components"] as? [[String: Any]] ?? []
            return !["resolved", "postmortem", "completed"].contains(incident["status"] as? String) && (known.isEmpty || scope.isEmpty || scope.contains(where: isWatched))
        }
        let levels = affected.map(\.level) + open.map { $0["impact"] as? String == "critical" ? .outage : .degraded }
        guard let level = levels.max() else { return .normal }
        let title = open.map(name).first { !$0.isEmpty } ?? names(affected.filter { $0.level == level }.map(\.name))
        return .event(ServiceEvent(service: service, level: level, title: title))
    }
    private static func level(_ status: String?) -> ServiceEvent.Level? {
        switch status {
        case nil, "operational": nil
        case "under_maintenance": .maintenance
        case "major_outage", "full_outage": .outage
        default: .degraded
        }
    }

    /// https://opencode.ai/status 說明的公開 API。
    private static func openCode(_ components: [[String: Any]]) -> Reading? {
        let known = components.filter { Service.openCode.watched.contains($0["service"] as? String ?? "") }
        guard !known.isEmpty else { return nil }
        let affected = known.compactMap { item -> (name: String, level: ServiceEvent.Level)? in
            guard let status = item["status"] as? String, status != "operational" else { return nil }
            return (item["service"] as? String == "go" ? "Go" : "Inference API", status == "outage" ? .outage : .degraded)
        }
        guard let level = affected.map(\.level).max() else { return .normal }
        return .event(ServiceEvent(service: .openCode, level: level, title: names(affected.map(\.name))))
    }
    private static func names(_ names: [String]) -> String {
        names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
    }
}

/// 讀取各家的公開狀態頁。只送一般的 GET，不帶憑證、Cookie 或任何帳號與用量資料。
public actor ServiceStatusStore {
    private enum Failure: LocalizedError {
        case status(Int)
        var errorDescription: String? { switch self { case .status(let code): "HTTP \(code)" } }
    }
    static let interval: TimeInterval = 600
    /// 太久沒有確認的事件不再顯示。
    static let expiry: TimeInterval = 3600

    private var attemptedAt: [URL: Date] = [:]
    private var backoffs: [URL: Backoff] = [:]
    /// 最後一次成功讀到的內容，沒有事件就是正常。
    private var readings: [Service: (event: ServiceEvent?, readAt: Date)] = [:]
    /// 最近一次讀取失敗的服務與原因。
    private var failures: [Service: String] = [:]
    private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)

    public init() {
        let session = URLSession(configuration: .private, delegate: NoRedirects(), delegateQueue: nil)
        self.init { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
    init(fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) { self.fetch = fetch }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsageBar", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// 同一個網址最多每 10 分鐘讀一次，失敗時退避到最長 1 小時。
    @discardableResult
    public func refresh(_ services: Set<Service>, at now: Date = .now) async -> [ServiceEvent] {
        // 同一頁的服務一起記下來，之後才勾選的不必等下一次讀取。
        let wanted = Set(services.map(\.endpoint)), due = Dictionary(grouping: Service.allCases.filter { wanted.contains($0.endpoint) }, by: \.endpoint).filter { url, _ in
            now.timeIntervalSince(attemptedAt[url] ?? .distantPast) >= Self.interval - 10 && backoffs[url, default: Backoff()].until <= now
        }
        for url in due.keys { attemptedAt[url] = now }
        await withTaskGroup(of: (URL, Result<Data, any Error>).self) { tasks in
            for url in due.keys {
                tasks.addTask { [fetch] in
                    do {
                        let (data, status) = try await fetch(Self.request(url))
                        return (url, status == 200 ? .success(data) : .failure(Failure.status(status)))
                    } catch { return (url, .failure(error)) }
                }
            }
            for await (url, answer) in tasks {
                let results = due[url]!.map { service in (service, (try? answer.get()).flatMap { ServiceStatusAPI.parse(service, $0) }) }
                if results.contains(where: { $0.1 == nil }) { backoffs[url, default: Backoff()].fail(at: now, retryAfter: nil) } else { backoffs[url] = nil }
                for (service, reading) in results {
                    switch reading {
                    case .normal: readings[service] = (nil, now)
                    case .event(let event): readings[service] = (event, now)
                    case nil:
                        failures[service] = if case .failure(let error) = answer { error.localizedDescription } else { "unrecognized format" }
                        continue
                    }
                    failures[service] = nil
                }
            }
        }
        return events(of: services, at: now)
    }

    /// 已經讀到的事件，不連線。
    public func events(of services: Set<Service>, at now: Date = .now) -> [ServiceEvent] {
        reports(of: services, at: now).compactMap(\.event)
    }

    /// 每家目前的狀況，不連線。
    public func reports(of services: Set<Service>, at now: Date = .now) -> [ServiceReport] {
        Service.allCases.filter(services.contains).map { service in
            let reading = readings[service], failure = failures[service]
            let current = reading.flatMap { now.timeIntervalSince($0.readAt) < Self.expiry ? $0 : nil }
            let state: ServiceReport.State = if let event = current?.event { .event(event) } else if failure != nil { .failed } else if current != nil { .normal } else { .pending }
            return ServiceReport(service: service, state: state, checkedAt: reading?.readAt, failure: failure)
        }
    }
}
