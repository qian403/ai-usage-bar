import Foundation
import Security

/// 失敗後的等待時間：5、10、20、40、60 分鐘，或伺服器要求的更久。
struct Backoff: Equatable {
    private(set) var failures = 0
    private(set) var until = Date.distantPast
    mutating func fail(at now: Date, retryAfter: TimeInterval?) {
        failures += 1
        until = now + max(min(3600, 300 * pow(2, Double(failures - 1))), min(retryAfter ?? 0, 86_400))
    }
    mutating func succeed() { self = Backoff() }
}

/// 抓取各帳號額度。憑證只留在這個 actor 的記憶體。
public actor AccountStore {
    private var keychain: [String: Login] = [:]
    /// 讀不到的 Keychain 項目與原因。
    private var unread: [String: Account.State] = [:]
    private var backoffs: [String: Backoff] = [:]
    private var last: [String: Account] = [:]
    private var attemptedAt: [String: Date] = [:]
    /// 剛才用量有上升的帳號，更新間隔縮短一半。
    private var rising: Set<String> = []
    private let session = URLSession(configuration: .private, delegate: NoRedirects(), delegateQueue: nil)

    /// 正在等擁有者回應系統視窗的帳號。
    private var authorizing: Set<String> = []
    private let read: @Sendable (KeychainLogin, Bool) async -> KeychainLogin.Outcome

    public init() { self.init { await $0.read(interactive: $1) } }
    init(read: @escaping @Sendable (KeychainLogin, Bool) async -> KeychainLogin.Outcome) { self.read = read }

    /// 背景只查選單列用到、而且便宜的兩家；打開面板多查 Antigravity；打開分頁查全部。
    public enum Scope: Equatable, Sendable {
        case background, panel, all
        case only(Set<Provider>)
        func includes(_ provider: Provider) -> Bool {
            switch self {
            case .background: [.claude, .codex].contains(provider)
            case .panel: [.claude, .codex, .antigravity].contains(provider)
            case .all: true
            case .only(let providers): providers.contains(provider)
            }
        }
    }

    /// 一個帳號的所有登入，散在檔案與 Keychain。
    struct Group {
        var account: Account
        var files: [Login] = []
        var items: [KeychainLogin] = []
    }

    static func groups(files: [Login], items: [KeychainLogin], now: Date) -> [Group] {
        var groups: [String: Group] = [:], order: [String] = []
        func add(_ provider: Provider, _ identity: String?, _ organization: String?, _ organizationID: String?, _ plan: String?,
                 _ origin: String, _ fallback: String, _ change: (inout Group) -> Void) {
            let key = Account.key(provider, identity: identity, organizationID: organizationID, fallback: fallback)
            if groups[key] == nil {
                groups[key] = Group(account: Account(id: key, provider: provider, identity: identity, organization: organization,
                                                     organizationID: organizationID, origins: [], state: .needsLogin))
                order.append(key)
            }
            if !groups[key]!.account.origins.contains(origin) { groups[key]!.account.origins.append(origin) }
            groups[key]!.account.plan = groups[key]!.account.plan ?? plan
            change(&groups[key]!)
        }
        for login in files {
            add(login.provider, login.identity, login.organization, login.organizationID, login.plan, login.origin, login.origin) {
                $0.files.append(login)
                if login.provider == .codex && login.origin == "Codex" { $0.account.isPrimary = true }
            }
        }
        for item in items {
            add(item.provider, item.identity, item.organization, item.organizationID, item.plan, item.origin, item.id) {
                $0.items.append(item)
                if item.isPrimary { $0.account.isPrimary = true }
                $0.account.seat = $0.account.seat ?? item.seat
                $0.account.loginUpdatedAt = [$0.account.loginUpdatedAt, item.modified].compactMap(\.self).max()
                // 對不到資料夾不代表沒在用，還要很久沒更新才算。
                $0.account.isUnused = item.isOrphan && now.timeIntervalSince(item.modified ?? .distantPast) > 30 * 86_400
            }
        }
        return order.compactMap { groups[$0] }
    }

    /// 同一帳號自動更新至少隔 10 分鐘，用量正在上升的隔 5 分鐘，手動至少隔 1 分鐘。
    /// `isOpening` 是剛打開畫面，超過 2 分鐘的數字就先更新。
    public func refresh(_ scope: Scope, manual: Bool = false, isOpening: Bool = false) async -> [Account] {
        let now = Date()
        func isDue(_ id: String) -> Bool {
            let interval: TimeInterval = manual ? 60 : isOpening ? 120 : rising.contains(id) ? 290 : 590
            guard now.timeIntervalSince(attemptedAt[id] ?? .distantPast) > interval else { return false }
            attemptedAt[id] = now
            return true
        }
        let groups = Self.groups(files: LoginFiles.all().filter { scope.includes($0.provider) },
                                 items: KeychainLogin.list().filter { scope.includes($0.provider) }, now: now)
        let due = groups.filter { !authorizing.contains($0.account.id) && isDue($0.account.id) }
        let runAgy = scope.includes(.antigravity) && isDue("antigravity")
        await withTaskGroup(of: Void.self) { tasks in
            for group in due { tasks.addTask { await self.update(group, interactive: false) } }
            if runAgy { tasks.addTask { await self.antigravity() } }
        }
        if scope.includes(.windsurf) { windsurf(at: now) }
        let known = Set(groups.map(\.account.id)).union(["antigravity", "windsurf"])
        last = last.filter { known.contains($0.key) || !scope.includes($0.value.provider) }
        return visible(at: Date())
    }

    /// 擁有者按下授權。macOS 會自己跳視窗詢問。
    public func authorize(_ id: String) async -> [Account] {
        let groups = Self.groups(files: LoginFiles.all(), items: KeychainLogin.list(), now: Date())
        if let group = groups.first(where: { $0.account.id == id }) {
            backoffs[id] = nil
            authorizing.insert(id)
            await update(group, interactive: true)
            authorizing.remove(id)
        }
        return visible(at: Date())
    }

    /// 從最晚到期的登入開始試，成功就停，所以同一帳號通常只查一次。
    private func update(_ group: Group, interactive: Bool) async {
        let now = Date(), id = group.account.id
        var account = last[id] ?? group.account
        (account.origins, account.isPrimary, account.isUnused, account.loginUpdatedAt) =
            (group.account.origins, group.account.isPrimary, group.account.isUnused, group.account.loginUpdatedAt)
        var logins = group.files
        if interactive { account.notice = await unlock(group.items, at: now) }
        else { for item in group.items where keychain[item.id]?.isExpired(at: now) ?? true { await load(item, interactive: false) } }
        logins += group.items.compactMap { keychain[$0.id] }
        account.plan = logins.lazy.compactMap(\.plan).first ?? account.plan
        let usable = logins.filter { !$0.isExpired(at: now) }.sorted { $0.expires ?? .distantFuture > $1.expires ?? .distantFuture }
        account.loginExpiredAt = usable.isEmpty ? logins.compactMap(\.expires).max() : nil
        if usable.isEmpty {
            // 先前查到的數字留著，畫面會依時間標成舊資料或換下一層來源。
            account.state = group.items.contains { unread[$0.id] == .needsAuthorization } ? .needsAuthorization : .needsLogin
            if account.state == .needsLogin { account.meters = [] }
        } else if backoffs[id, default: Backoff()].until <= now {
            for login in usable {
                await fetch(login, into: &account, at: now)
                if account.state != .needsLogin { break }
                for item in group.items where item.origin == login.origin { keychain[item.id] = nil }
            }
        }
        last[id] = account
    }

    /// 請擁有者授權，回傳沒有完全成功的原因。同一帳號的登入可能有好幾份，從最近更新的開始問，
    /// 拿到能用的就停；其中一份讀不到就換下一份，擁有者按了拒絕則不再追問。
    func unlock(_ items: [KeychainLogin], at now: Date) async -> String? {
        var notice: String?
        for item in items.sorted(by: { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }) {
            switch await load(item, interactive: true) {
            case .denied(errSecUserCanceled): return loc("Canceled")
            case .denied(let code): notice = loc("Access failed (%@)", "\(code)")
            case .unusable: continue
            case .login(let login):
                if login.isExpired(at: now) { continue }
                // macOS 可能分兩個視窗詢問，少一個「永遠允許」，下次開啟就讀不到，所以當場確認。
                if case .denied = await read(item, false) { return loc("Allowed only once") }
                return nil
            }
        }
        return notice
    }

    @discardableResult private func load(_ item: KeychainLogin, interactive: Bool) async -> KeychainLogin.Outcome {
        let outcome = await read(item, interactive)
        (keychain[item.id], unread[item.id]) = (nil, nil)
        switch outcome {
        case .login(let login): keychain[item.id] = login
        case .denied: unread[item.id] = .needsAuthorization
        case .unusable: unread[item.id] = .needsLogin
        }
        return outcome
    }

    private func fetch(_ login: Login, into account: inout Account, at now: Date) async {
        let id = account.id
        guard let request = QuotaAPI.request(login) else { return }
        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if status == 200, let report = QuotaAPI.parse(login.provider, data) {
                let before = Dictionary(account.meters.map { ($0.name, $0.usedPercent) }) { $1 }
                if report.meters.contains(where: { $0.usedPercent >= (before[$0.name] ?? 100) + 1 }) { rising.insert(id) } else { rising.remove(id) }
                account.apply(report, at: now)
                backoffs[id] = nil
                return
            }
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
            switch status {
            case 401, 403: account.state = .needsLogin; account.meters = []
            case 429: account.state = .failed(locKey("Rate limited"))
            case 200: account.state = .failed(locKey("Response format changed"))
            default: account.state = .failed("HTTP \(status)")
            }
        } catch {
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: nil)
            account.state = .failed(locKey("Couldn’t connect"))
        }
    }

    /// Google 條款限制第三方直接使用 Antigravity 的憑證，所以請官方 CLI 回報，app 不接觸憑證。
    private func antigravity() async {
        let id = "antigravity", now = Date()
        let paths = ["~/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"].map(expand)
        guard let path = paths.first(where: FileManager.default.isExecutableFile), backoffs[id, default: Backoff()].until <= now else { return }
        var account = last[id] ?? Account(id: id, provider: .antigravity, origins: ["agy usage"], state: .ready, isPrimary: true)
        defer { last[id] = account }
        // PATH 不含 /usr/bin，沒登入時它也無法叫出瀏覽器。
        let environment = ["HOME": NSHomeDirectory(), "PATH": "/var/empty", "BROWSER": "/usr/bin/false", "AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
        if let data = try? await runTool(URL(filePath: path), ["usage", "--json"], environment: environment, background: true, timeout: 30),
           let report = QuotaAPI.parse(.antigravity, data) {
            account.apply(report, at: now)
            backoffs[id] = nil
        } else {
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: nil)
            account.state = .failed(locKey("agy returned no quota"))
        }
    }

    private func windsurf(at now: Date) {
        let path = "~/Library/Application Support/Windsurf/User/globalStorage/state.vscdb"
        guard let text = sqliteRows(expand(path), "select value from ItemTable where key = 'windsurf.settings.cachedPlanInfo'").first?.first,
              let report = QuotaAPI.parse(.windsurf, Data(text.utf8)) else { return }
        var account = Account(id: "windsurf", provider: .windsurf, origins: ["Windsurf"], state: .ready)
        account.apply(report, at: modified(URL(filePath: expand(path))))
        account.source = .snapshot("Windsurf")
        last["windsurf"] = account
    }

    private func visible(at now: Date) -> [Account] { Self.visible(Array(last.values), at: now) }

    static func visible(_ accounts: [Account], at now: Date) -> [Account] {
        accounts.map { account in
            var account = account
            // 重置時間已過的數字不再成立。
            let live = account.meters.filter { $0.isValid(at: now) }
            if live.count < account.meters.count {
                account.meters = live
                if live.isEmpty, account.state == .ready { account.state = .outdated }
            }
            return account
        }
        .sorted { (order($0.provider), $0.isPrimary ? 0 : 1, $0.id) < (order($1.provider), $1.isPrimary ? 0 : 1, $1.id) }
        .deduplicated()
    }
    private static func order(_ provider: Provider) -> Int { Provider.allCases.firstIndex(of: provider)! }
}

extension URLSessionConfiguration {
    static var `private`: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }
}

/// 不跟隨任何重新導向，憑證不會被帶到別的網域。
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
