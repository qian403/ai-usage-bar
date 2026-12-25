import Foundation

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
    private var backoffs: [String: Backoff] = [:]
    private var last: [String: Account] = [:]
    private var attemptedAt: [String: Date] = [:]
    private let session = URLSession(configuration: .private, delegate: NoRedirects(), delegateQueue: nil)

    public init() {}

    /// 背景只查選單列用到、而且便宜的兩家；打開面板多查 Antigravity；打開分頁查全部。
    public enum Scope: Sendable {
        case background, panel, all
        func includes(_ provider: Provider) -> Bool {
            switch self {
            case .background: [.claude, .codex].contains(provider)
            case .panel: [.claude, .codex, .antigravity].contains(provider)
            case .all: true
            }
        }
    }

    /// 同一帳號自動更新至少隔 10 分鐘，手動至少隔 1 分鐘。
    public func refresh(_ scope: Scope, manual: Bool = false) async -> [Account] {
        let now = Date(), interval: TimeInterval = manual ? 60 : 590
        func isDue(_ id: String) -> Bool {
            guard now.timeIntervalSince(attemptedAt[id] ?? .distantPast) > interval else { return false }
            attemptedAt[id] = now
            return true
        }
        var known: Set = ["antigravity", "windsurf"], pending: [(String, Login)] = []
        for login in LoginFiles.all() where scope.includes(login.provider) {
            let id = "\(login.provider.rawValue)|\(login.origin)"
            known.insert(id)
            if isDue(id) { pending.append((id, login)) }
        }
        for item in KeychainLogin.list() where scope.includes(item.provider) {
            known.insert(item.id)
            guard isDue(item.id) else { continue }
            if keychain[item.id]?.isExpired(at: now) ?? true { await load(item, interactive: false) }
            if let login = keychain[item.id] { pending.append((item.id, login)) }
        }
        let runAgy = scope.includes(.antigravity) && isDue("antigravity")
        await withTaskGroup(of: Void.self) { group in
            for (id, login) in pending { group.addTask { await self.fetch(id, login) } }
            if runAgy { group.addTask { await self.antigravity() } }
        }
        if scope.includes(.windsurf) { windsurf(at: now) }
        last = last.filter { known.contains($0.key) || !scope.includes($0.value.provider) }
        return visible(at: Date())
    }

    /// 擁有者按下授權。macOS 會自己跳視窗詢問。
    public func authorize(_ id: String) async -> [Account] {
        if let item = KeychainLogin.list().first(where: { $0.id == id }) {
            await load(item, interactive: true)
            if let login = keychain[id] {
                backoffs[id] = nil
                await fetch(id, login)
            }
        }
        return visible(at: Date())
    }

    private func placeholder(_ item: KeychainLogin) -> Account {
        Account(id: item.id, provider: item.provider, identity: item.provider == .copilot ? item.account : nil, origin: item.origin, state: .needsAuthorization, isPrimary: item.isPrimary)
    }

    private func load(_ item: KeychainLogin, interactive: Bool) async {
        keychain[item.id] = nil
        switch await item.read(interactive: interactive) {
        case .login(let login): keychain[item.id] = login
        case .denied:
            // 先前查到的數字留著，畫面會依時間標成舊資料或換下一層來源。
            if last[item.id] == nil { last[item.id] = placeholder(item) }
            last[item.id]?.state = .needsAuthorization
        case .unusable:
            last[item.id] = placeholder(item)
            last[item.id]?.state = .needsLogin
        }
    }

    private func fetch(_ id: String, _ login: Login) async {
        let now = Date()
        var account = last[id] ?? Account(id: id, provider: login.provider, origin: login.origin, state: .ready)
        account.origin = login.origin
        account.isPrimary = account.isPrimary || id == "codex|~/.codex/auth.json" || id.hasPrefix("keychain|Claude Code-credentials|")
        account.identity = account.identity ?? login.identity
        account.plan = account.plan ?? login.plan
        defer { last[id] = account }
        guard !login.isExpired(at: now) else { account.state = .needsLogin; account.meters = []; return }
        guard backoffs[id, default: Backoff()].until <= now, let request = QuotaAPI.request(login) else { return }
        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if status == 200, let report = QuotaAPI.parse(login.provider, data) {
                account.apply(report, at: now)
                backoffs[id] = nil
                return
            }
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
            switch status {
            case 401, 403: account.state = .needsLogin; account.meters = []; keychain[id] = nil
            case 429: account.state = .failed("暫時限流")
            case 200: account.state = .failed("回應格式已變更")
            default: account.state = .failed("HTTP \(status)")
            }
        } catch {
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: nil)
            account.state = .failed("無法連線")
        }
    }

    /// Google 條款限制第三方直接使用 Antigravity 的憑證，所以請官方 CLI 回報，app 不接觸憑證。
    private func antigravity() async {
        let id = "antigravity", now = Date()
        let paths = ["~/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"].map(expand)
        guard let path = paths.first(where: FileManager.default.isExecutableFile), backoffs[id, default: Backoff()].until <= now else { return }
        var account = last[id] ?? Account(id: id, provider: .antigravity, origin: "agy usage", state: .ready, isPrimary: true)
        defer { last[id] = account }
        // PATH 不含 /usr/bin，沒登入時它也無法叫出瀏覽器。
        let environment = ["HOME": NSHomeDirectory(), "PATH": "/var/empty", "BROWSER": "/usr/bin/false", "AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
        if let data = try? await runTool(URL(filePath: path), ["usage", "--json"], environment: environment, background: true, timeout: 30),
           let report = QuotaAPI.parse(.antigravity, data) {
            account.apply(report, at: now)
            backoffs[id] = nil
        } else {
            backoffs[id, default: Backoff()].fail(at: now, retryAfter: nil)
            account.state = .failed("agy 沒有回報額度")
        }
    }

    private func windsurf(at now: Date) {
        let path = "~/Library/Application Support/Windsurf/User/globalStorage/state.vscdb"
        guard let text = sqliteRows(expand(path), "select value from ItemTable where key = 'windsurf.settings.cachedPlanInfo'").first?.first,
              let report = QuotaAPI.parse(.windsurf, Data(text.utf8)) else { return }
        var account = Account(id: "windsurf", provider: .windsurf, origin: path, state: .ready)
        account.apply(report, at: modified(URL(filePath: expand(path))))
        account.source = .snapshot("Windsurf")
        last["windsurf"] = account
    }

    private func visible(at now: Date) -> [Account] { Self.visible(Array(last.values), at: now) }

    static func visible(_ accounts: [Account], at now: Date) -> [Account] {
        accounts.map { account in
            var account = account
            // 重置時間已過的數字不再成立。
            let live = account.meters.filter { $0.resetsAt.map { $0 > now } ?? true }
            if live.count < account.meters.count {
                account.meters = live
                if live.isEmpty, account.state == .ready { account.state = .outdated }
            }
            return account
        }
        .sorted { (order($0.provider), $0.origin) < (order($1.provider), $1.origin) }
        .deduplicated()
    }
    private static func order(_ provider: Provider) -> Int { Provider.allCases.firstIndex(of: provider)! }
}

private extension URLSessionConfiguration {
    static var `private`: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }
}

/// 不跟隨任何重新導向，憑證不會被帶到別的網域。
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
