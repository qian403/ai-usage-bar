import Foundation

/// 最近的錯誤，只留在記憶體。
public struct ErrorLog: Sendable {
    public struct Entry: Equatable, Sendable { var date: Date; var source, message: String }
    public private(set) var entries: [Entry] = []
    public init() {}

    /// 同一來源重複同樣的錯誤只更新時間。
    public mutating func add(_ message: String, from source: String, at date: Date = .now) {
        entries.removeAll { $0.source == source && $0.message == message }
        entries.append(Entry(date: date, source: source, message: message))
        entries = entries.suffix(20)
    }
}

/// 可以貼給別人看的診斷文字。固定的欄位只取代號、狀態與時間；錯誤訊息來自外部，一律先經過 `Redactor`。
public struct Diagnostics: Sendable {
    public var version = "", commit: String?, system = "", language = ""
    public var updatedAt: Date?
    public var rows: [UsageRow] = []
    public var accounts: [Account] = []
    /// 自訂服務商只寫格式與狀態，不寫名稱與網址。
    public var customProviders: [(provider: CustomProvider, reading: BalanceReading?)] = []
    /// 這台 Mac 用得到的服務。
    public var services: Set<Service> = []
    public var serviceSettings = ServiceSettings()
    public var serviceReports: [ServiceReport] = []
    public var errors: [ErrorLog.Entry] = []
    public var settings: [(name: String, isOn: Bool)] = []
    /// 自訂的帳號名稱等，只用來遮蔽。
    public var privateNames: [String] = []
    public init() {}

    /// 要檢查哪些工具有安裝，會讀檔案系統。
    public func text(at now: Date = .now) -> String { text(at: now, installed: Set(adapters.filter(\.isInstalled).map(\.id))) }

    func text(at now: Date, installed: Set<String>) -> String {
        let redactor = Redactor(names: names)
        var lines = ["AI Usage Bar \(version) (\(commit.map { String($0.prefix(7)) } ?? "release"))", "macOS \(system)", "Language: \(language)",
                     "Now: \(Self.stamp(now))", "Usage updated: \(Self.stamp(updatedAt))"]

        lines += ["", "Tools"]
        let used = Dictionary(grouping: rows, by: \.tool), known = adapters.map(\.id)
        for id in known + used.keys.filter({ !known.contains($0) }).sorted() {
            guard let rows = used[id] else { lines.append("- \(id): \(installed.contains(id) ? "detected, no usage" : "not detected")"); continue }
            let last = rows.compactMap(\.lastActivity).max().map(Self.stamp) ?? rows.map(\.day).max() ?? "-"
            lines.append("- \(id): \(installed.contains(id) ? "detected" : "not detected"), last usage \(last)")
        }

        lines += ["", "Accounts"]
        for (index, account) in accounts.enumerated() {
            lines.append("- #\(index + 1) \(account.provider.rawValue): \(redactor.clean(account.stateCode)), "
                         + (account.updatedAt.map { "\(account.sourceCode), \(account.meters.count) meters, updated \(Self.stamp($0))" } ?? "no data")
                         + (account.isUnused ? ", unused" : ""))
        }
        if accounts.isEmpty { lines.append("- none") }

        if !customProviders.isEmpty { lines += ["", "Custom providers"] }
        for (index, item) in customProviders.enumerated() {
            let state = item.reading.map { $0.failure.map { "failed (\($0.code))" } ?? "ready" } ?? "not checked"
            lines.append("- #\(index + 1) \(item.provider.format?.rawValue ?? "unknown"): \(state), updated \(Self.stamp(item.reading?.updatedAt))")
        }

        lines += ["", "Services"]
        let watched = serviceSettings.watched(used: services)
        if !serviceSettings.isOn { lines.append("- monitoring off") }
        for service in Service.allCases where serviceSettings.isOn && (watched.contains(service) || services.contains(service)) {
            guard watched.contains(service) else { lines.append("- \(service.rawValue): not monitored"); continue }
            lines.append("- \(service.rawValue): \(serviceReports.first { $0.service == service }.map { Self.describe($0, redactor) } ?? "not checked yet")")
        }

        lines += ["", "Settings"] + settings.map { "- \($0.name): \($0.isOn ? "on" : "off")" }
        lines += ["", "Recent errors"] + errors.map { "- \(Self.stamp($0.date)) \($0.source): \(redactor.clean($0.message))" }
        if errors.isEmpty { lines.append("- none") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 狀態和畫面一致。失敗原因可能來自系統或網路，要先遮蔽。
    private static func describe(_ report: ServiceReport, _ redactor: Redactor) -> String {
        let state: String? = switch report.state {
        case .normal: "no known incident"
        case .event(let event): "\(event.level)"
        case .failed: nil
        case .pending: "not checked yet"
        }
        let failure = report.failure.map { "check failed (\(redactor.clean($0))), last checked \(stamp(report.checkedAt))" }
        return [state, failure].compactMap(\.self).joined(separator: ", ")
    }

    private var names: [String] {
        let people = accounts.flatMap { [$0.identity, $0.organization, $0.identity?.split(separator: "@").first.map(String.init)] }.compactMap(\.self)
        let projects = Set(rows.compactMap(\.project)).flatMap { [$0, ($0 as NSString).lastPathComponent] }
        let custom: [String] = customProviders.flatMap { item -> [String] in
            [item.provider.name, item.provider.baseURL, item.provider.host ?? "", item.provider.userID]
        }
        return privateNames + custom + people + projects + Set(rows.map(\.session)) + [NSUserName(), NSFullUserName()]
    }

    static func stamp(_ date: Date?) -> String { date?.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).appending("Z") ?? "never" }
}

private extension Account {
    var stateCode: String {
        switch state {
        case .ready: "ready"; case .needsAuthorization: "needs access"; case .needsLogin: "needs sign-in"
        case .outdated: "expired data"; case .failed(let message): "failed (\(message))"
        }
    }
    /// 快照與快取的名稱可能含有資料夾，所以只寫種類。
    var sourceCode: String { switch source { case .live: "live"; case .snapshot: "snapshot"; case .cache: "cache" } }
}

/// 遮掉錯誤訊息裡的個人資訊。寧可多遮：引號裡的內容、路徑、網址的細節與長字串一律不留。
struct Redactor {
    private let names: [String]
    private static let mask = "•••"

    /// 長的先遮，免得只遮到其中一段。
    init(names: [String]) { self.names = Set(names.filter { $0.count > 1 }).sorted { ($0.count, $0) > ($1.count, $1) } }

    func clean(_ message: String) -> String {
        // 外部工具的訊息可能接著輸出檔案內容，只取第一行。
        var text = String(message.split(whereSeparator: \.isNewline).first ?? "").prefix(300).description
        text.replace(/(https?:\/\/)(?:[^\/\s@]*@)?([^\/\s'":?#]+)[^\s'"]*/) { "\($0.1)\($0.2)/…" }
        for name in names { text = text.replacingOccurrences(of: name, with: Self.mask, options: .caseInsensitive) }
        text.replace(/"[^"]*("|$)|“[^”]*(”|$)|「[^」]*(」|$)|`[^`]*(`|$)/, with: "\"…\"")
        text.replace(/(^|[\s(:=])'(?!https?:)[^']*('|$)/) { "\($0.1)'…'" }
        text.replace(/[^\s@]+@[^\s@]+/, with: Self.mask)
        text.replace(/(?i)\b(authorization|cookie)\b.*/) { "\($0.1) \(Self.mask)" }
        text.replace(/(?i)\b(bearer|basic)\s+\S+/) { "\($0.1) \(Self.mask)" }
        text.replace(/(?i)([\w\-]*(?:token|key|secret|password|session))\s*[:=]\s*\S+/) { "\($0.1) \(Self.mask)" }
        // 路徑可能有空白，看不出在哪裡結束，所以後面整段都不留。
        text.replace(/(?:\/Users\/|\/home\/|~\/).*/, with: "~/…")
        text.replace(/(^|[\s(=:])\/[^\s\/]+\/.*/) { "\($0.1)/…" }
        // owner/repo 這類相對路徑，以及像憑證或代號的長字串。網址只剩主機名稱，不受影響。
        text.replace(/(^|[\s(])(?!'?https?:|~\/)[^\s\/]+\/\S+/) { "\($0.1)\(Self.mask)" }
        text.replace(/[A-Za-z0-9_\-+=]{20,}/, with: Self.mask)
        return text
    }
}
