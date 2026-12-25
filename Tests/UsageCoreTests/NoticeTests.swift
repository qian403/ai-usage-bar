import Foundation
import Testing
@testable import UsageCore

@Suite("登入提醒") struct LoginAlertTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func account(_ state: Account.State, id: String = "a", expired: Date? = nil, isUnused: Bool = false) -> Account {
        var account = Account(id: id, provider: .cursor, origins: [], state: state)
        (account.loginExpiredAt, account.isUnused) = (expired, isUnused)
        return account
    }

    @Test func onlyLoginProblemsCount() {
        #expect(account(.needsLogin).loginIssue == .needsLogin && account(.needsAuthorization).loginIssue == .needsAuthorization)
        for state in [Account.State.ready, .outdated, .failed("無法連線")] { #expect(account(state).loginIssue == nil) }
        #expect(account(.needsLogin, isUnused: true).loginIssue == nil)
    }
    @Test func tellsOnceAndResetsAfterRecovery() throws {
        var alerts = LoginAlerts()
        func told(_ state: Account.State, _ minutes: Double) -> Bool { !alerts.check([account(state)], at: now + minutes * 60).isEmpty }
        #expect(!told(.needsLogin, 0) && !told(.needsLogin, 29) && told(.needsLogin, 31) && !told(.needsLogin, 5000))
        // 重開 app 或暫時連不上，都不會重複。
        alerts = try JSONDecoder().decode(LoginAlerts.self, from: JSONEncoder().encode(alerts))
        #expect(!told(.failed("無法連線"), 5001) && !told(.needsLogin, 5100))
        #expect(!told(.ready, 5200) && !told(.needsLogin, 5300) && told(.needsLogin, 5331))
    }
    @Test func eachProblemIsToldSeparately() {
        var alerts = LoginAlerts()
        func told(_ state: Account.State, _ minutes: Double) -> [LoginIssue] { alerts.check([account(state)], at: now + minutes * 60).map(\.issue) }
        #expect(told(.needsAuthorization, 0) == [] && told(.needsAuthorization, 30) == [.needsAuthorization])
        #expect(told(.needsLogin, 40) == [] && told(.needsLogin, 70) == [.needsLogin])
        #expect(told(.needsAuthorization, 80) == [] && told(.needsAuthorization, 200) == [])
    }
    /// 閒置時 token 到期很平常，超過一天才提醒。
    @Test func idleTokensWaitADay() {
        var alerts = LoginAlerts()
        let accounts = [account(.needsLogin, id: "剛到期", expired: now - 3600), account(.needsLogin, id: "很久", expired: now - 100_000)]
        #expect(alerts.check(accounts, at: now).map(\.account.id) == ["很久"])
        #expect(alerts.check(accounts, at: now + 82_900).map(\.account.id) == ["剛到期"])
    }
}

@Suite("服務狀態") struct ServiceStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func page(_ components: [(String, String)], incidents: String = "[]") -> Data {
        let parts = components.map { #"{"name":"\#($0.0)","status":"\#($0.1)","group":false}"# }.joined(separator: ",")
        return Data(#"{"page":{"name":"x"},"status":{"indicator":"none"},"components":[\#(parts)],"incidents":\#(incidents)}"#.utf8)
    }
    private func event(_ service: Service, _ data: Data) -> ServiceEvent? {
        if case .event(let event) = ServiceStatusAPI.parse(service, data) { event } else { nil }
    }

    @Test func quietWhenNormalOrUnrelated() {
        #expect(ServiceStatusAPI.parse(.claude, page([("Claude Code", "operational")])) == .normal)
        #expect(ServiceStatusAPI.parse(.claude, page([("Claude Code", "operational"), ("Claude for Government", "major_outage")])) == .normal)
        let other = #"[{"name":"Fly","status":"investigating","impact":"major","components":[{"name":"Fly.io Machines API"}]}]"#
        #expect(ServiceStatusAPI.parse(.kilo, page([("Kilo AI Gateway", "operational"), ("Fly.io Machines API", "under_maintenance")], incidents: other)) == .normal)
        // OpenAI 的摘要沒有 incidents 欄位。
        #expect(ServiceStatusAPI.parse(.openAI, Data(#"{"components":[{"name":"CLI","status":"operational"}]}"#.utf8)) == .normal)
    }
    @Test func readsIncidents() {
        let open = #"[{"name":"舊的","status":"resolved","impact":"critical","components":[]},{"name":"Elevated errors","status":"identified","impact":"minor","components":[{"name":"Claude Code"}]}]"#
        #expect(event(.claude, page([("Claude Code", "partial_outage")], incidents: open)) == ServiceEvent(service: .claude, level: .degraded, title: "Elevated errors"))
        let critical = #"[{"name":"Down","status":"investigating","impact":"critical","components":[]}]"#
        #expect(event(.github, page([("Copilot", "operational")], incidents: critical))?.level == .outage)
    }
    @Test func namesAffectedParts() {
        let data = page([("Codex API", "major_outage"), ("CLI", "degraded_performance"), ("Login", "major_outage"), ("Login", "major_outage"), ("Ads API", "major_outage")])
        #expect(event(.openAI, data) == ServiceEvent(service: .openAI, level: .outage, title: "Codex API, Login"))
        #expect(event(.kilo, page([("Kilo AI Gateway", "under_maintenance")]))?.level == .maintenance)
    }
    /// 狀態頁把項目全部改名時，寧可多報也不要漏掉。
    @Test func fallsBackToWholePage() {
        #expect(event(.cursor, page([("新名稱", "partial_outage")]))?.title == "新名稱")
        #expect(ServiceStatusAPI.parse(.claude, Data("<html>".utf8)) == nil && ServiceStatusAPI.parse(.claude, Data("{}".utf8)) == nil)
    }
    @Test func readsOpenCode() {
        func data(_ go: String, _ free: String) -> Data {
            Data(#"{"status":"x","components":[{"service":"inference","status":"operational"},{"service":"go","status":"\#(go)"},{"service":"free","status":"\#(free)"}]}"#.utf8)
        }
        #expect(ServiceStatusAPI.parse(.openCode, data("operational", "outage")) == .normal)
        #expect(event(.openCode, data("outage", "operational")) == ServiceEvent(service: .openCode, level: .outage, title: "Go"))
    }
    @Test func onlyServicesInUse() {
        let recent = Day.key(now - 86_400), old = Day.key(now - 60 * 86_400)
        func row(_ tool: String, _ day: String) -> UsageRow { UsageRow(day: day, tool: tool, session: "s", model: "m", tokens: Tokens(input: 1), cost: nil) }
        let accounts = [Account(id: "1", provider: .cursor, origins: [], state: .needsLogin), Account(id: "2", provider: .copilot, origins: [], state: .ready)]
        #expect(Service.used(rows: [row("claude", recent), row("kilo", old)], accounts: accounts, at: now) == [.claude, .github])
        #expect(Service.used(rows: [], accounts: [], at: now).isEmpty)
    }
    @Test func requestsCarryNothingPersonal() {
        for service in Service.allCases {
            let request = ServiceStatusStore.request(service.endpoint)
            #expect(request.httpMethod == "GET" && request.httpBody == nil && request.url?.scheme == "https" && request.url?.query() == nil)
            #expect(Set(request.allHTTPHeaderFields!.keys) == ["Accept", "User-Agent"])
        }
        #expect(URLSessionConfiguration.private.httpCookieStorage == nil && URLSessionConfiguration.private.urlCredentialStorage == nil)
    }

    private actor Server {
        var count = 0, status = 200, body = Data()
        func set(_ status: Int, _ body: Data) { (self.status, self.body) = (status, body) }
        func answer() -> (Data, Int) { count += 1; return (body, status) }
    }
    @Test func pollsSlowlyAndBacksOff() async {
        let server = Server(), store = ServiceStatusStore { _ in await server.answer() }
        func refresh(_ minutes: Double) async -> Int { await store.refresh([.claude], at: now + minutes * 60).count }
        await server.set(200, page([("Claude Code", "major_outage")]))
        #expect(await refresh(0) == 1)
        #expect(await refresh(5) == 1)
        #expect(await server.count == 1)
        // 失敗時保留事件，間隔越拉越長；太久沒確認就收起來。
        await server.set(500, Data())
        for minutes in [10.0, 20, 30, 40, 50] { #expect(await refresh(minutes) == 1) }
        #expect(await server.count == 5)
        #expect(await refresh(61) == 0)
        await server.set(200, page([("Claude Code", "operational")]))
        #expect(await refresh(200) == 0)
        #expect(await store.refresh([], at: now + 90_000).isEmpty)
    }
    /// Cursor 與 Grok 在同一頁，只讀一次。
    @Test func sharesOnePage() async {
        let server = Server(), store = ServiceStatusStore { _ in await server.answer() }
        await server.set(200, page([("IDE", "major_outage"), ("Grok Build: Terminal UI", "operational")]))
        #expect(await store.refresh([.cursor, .grok], at: now).map(\.service) == [.cursor])
        #expect(await server.count == 1)
    }

    // MARK: 摘要

    /// 依網址回答；沒有列出的網址當作連線失敗。
    private actor Sites {
        var bodies: [URL: Data] = [:], count = 0
        func set(_ service: Service, _ body: Data?) { bodies[service.endpoint] = body }
        func answer(_ request: URLRequest) -> (Data, Int) { count += 1; return bodies[request.url!].map { ($0, 200) } ?? (Data(), 500) }
    }
    private var fine: Data { page([("新名稱", "operational")]) }

    @Test func summaryWhenEverythingIsNormal() async {
        let sites = Sites(), store = ServiceStatusStore { await sites.answer($0) }, services: Set<Service> = [.claude, .github, .kilo]
        #expect(await store.reports(of: services, at: now).map(\.state) == [.pending, .pending, .pending])
        for service in services { await sites.set(service, fine) }
        await store.refresh(services, at: now)
        let reports = await store.reports(of: services, at: now + 180), summary = ServiceSummary(reports)
        #expect(reports.map(\.service) == [.claude, .github, .kilo] && reports.allSatisfy { $0.state == .normal && $0.checkedAt == now })
        #expect((summary.normal, summary.affected, summary.failed, summary.pending) == (3, 0, 0, 0) && summary.checkedAt == now)
        // 看摘要不會連線。
        #expect(await sites.count == 3)
        // 睡眠之類太久沒讀的，不能繼續當成正常。
        #expect(await store.reports(of: services, at: now + 7200).allSatisfy { $0.state == .pending && $0.checkedAt == now })
    }
    @Test func failedServicesAreNotNormal() async {
        let sites = Sites(), store = ServiceStatusStore { await sites.answer($0) }, services: Set<Service> = [.claude, .github, .kilo]
        await sites.set(.claude, fine)
        await sites.set(.github, fine)
        await sites.set(.kilo, Data("<html>".utf8))
        await store.refresh(services, at: now)
        #expect(await store.reports(of: services, at: now).map(\.state) == [.normal, .normal, .failed])
        #expect(await store.reports(of: services, at: now).map(\.failure) == [nil, nil, "unrecognized format"])
        // 原本正常、後來讀不到的，保留上次成功的時間。
        await sites.set(.github, nil)
        await store.refresh(services, at: now + 600)
        let reports = await store.reports(of: services, at: now + 600), summary = ServiceSummary(reports)
        #expect(reports.map(\.state) == [.normal, .failed, .failed] && reports.map(\.checkedAt) == [now + 600, now, nil] && reports[1].failure == "HTTP 500")
        #expect((summary.normal, summary.failed) == (1, 2) && summary.checkedAt == now + 600)
        await sites.set(.github, fine)
        await store.refresh(services, at: now + 1200)
        #expect(await store.reports(of: [.github], at: now + 1200) == [ServiceReport(service: .github, state: .normal, checkedAt: now + 1200)])
    }
    @Test func keepsTheReasonWhenTheConnectionFails() async {
        let store = ServiceStatusStore { _ in throw URLError(.notConnectedToInternet) }
        await store.refresh([.claude], at: now)
        let report = await store.reports(of: [.claude], at: now)[0]
        #expect(report.state == .failed && report.failure == URLError(.notConnectedToInternet).localizedDescription)
    }
    @Test func summaryDuringAnIncident() async {
        let sites = Sites(), store = ServiceStatusStore { await sites.answer($0) }, services: Set<Service> = [.claude, .github]
        await sites.set(.claude, page([("Claude Code", "major_outage")]))
        await sites.set(.github, fine)
        await store.refresh(services, at: now)
        var reports = await store.reports(of: services, at: now)
        #expect(reports[0].event?.level == .outage && !reports[0].isFailing && reports[1].state == .normal)
        #expect((ServiceSummary(reports).affected, ServiceSummary(reports).normal) == (1, 1))
        // 事件期間讀不到：事件先留著並標明，過期後變成讀取失敗，不會變回正常。
        await sites.set(.claude, nil)
        await store.refresh(services, at: now + 600)
        reports = await store.reports(of: services, at: now + 600)
        #expect(reports[0].event != nil && reports[0].isFailing && reports[0].checkedAt == now && ServiceSummary(reports).checkedAt == now + 600)
        #expect(await store.reports(of: [.claude], at: now + 3700).map(\.state) == [.failed])
    }
    @Test func nothingIsReportedWhenOff() async {
        let sites = Sites(), store = ServiceStatusStore { await sites.answer($0) }
        var settings = ServiceSettings()
        settings.isOn = false
        let watched = settings.watched(used: Set(Service.allCases))
        await store.refresh(watched, at: now)
        let reports = await store.reports(of: watched, at: now)
        #expect(reports.isEmpty && ServiceSummary(reports) == ServiceSummary([]) && ServiceSummary(reports).checkedAt == nil)
        #expect(await sites.count == 0)
    }

    // MARK: 設定

    private actor Pages {
        var urls: [URL] = []
        let body: Data
        init(_ body: Data) { self.body = body }
        func answer(_ request: URLRequest) -> (Data, Int) { urls.append(request.url!); return (body, 200) }
    }
    /// 每個項目都故障，所以有讀到的服務一定有事件。
    private var everythingDown: Data { page([("新名稱", "major_outage")]) }

    @Test func nothingIsRequestedWhenOff() async {
        let pages = Pages(everythingDown), store = ServiceStatusStore { await pages.answer($0) }
        var settings = ServiceSettings()
        for service in Service.allCases { settings[service] = true }
        #expect(await !store.refresh(settings.watched(used: Set(Service.allCases)), at: now).isEmpty)
        let before = await pages.urls.count
        settings.isOn = false
        #expect(await store.refresh(settings.watched(used: Set(Service.allCases)), at: now + 700).isEmpty)
        #expect(await pages.urls.count == before)
    }
    @Test func uncheckedServicesAreNeitherRequestedNorShown() async {
        let pages = Pages(everythingDown), store = ServiceStatusStore { await pages.answer($0) }
        var settings = ServiceSettings()
        (settings[.claude], settings[.windsurf]) = (false, true)
        let watched = settings.watched(used: [.claude, .github])
        #expect(await store.refresh(watched, at: now).map(\.service) == [.github, .windsurf])
        #expect(await Set(pages.urls) == [Service.github.endpoint, Service.windsurf.endpoint])
    }
    /// 取消後再勾回來，或勾選同一頁的另一個服務，都馬上有結果而且不重複連線。
    @Test func checkingAgainShowsWhatIsKnown() async {
        let pages = Pages(everythingDown), store = ServiceStatusStore { await pages.answer($0) }
        #expect(await store.refresh([.cursor], at: now).map(\.service) == [.cursor])
        #expect(await store.refresh([], at: now + 60).isEmpty)
        #expect(await store.refresh([.cursor, .grok], at: now + 120).map(\.service) == [.cursor, .grok])
        #expect(await pages.urls.count == 1)
    }
    /// 只放在記憶體，測試才不會在偏好設定資料夾留下檔案。
    private final class MemoryDefaults: UserDefaults {
        private var values: [String: Any] = [:]
        override func object(forKey key: String) -> Any? { values[key] }
        override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
    }
    @Test func settingsDefaultToServicesInUseAndAreSaved() {
        let defaults = MemoryDefaults()
        var settings = ServiceSettings(from: defaults)
        #expect(settings == ServiceSettings() && settings.isOn)
        for used in [[], [.claude, .grok], Set(Service.allCases)] as [Set<Service>] { #expect(settings.watched(used: used) == used) }
        settings.isOn = false
        (settings[.claude], settings[.kilo]) = (false, true)
        settings.save(to: defaults)
        var saved = ServiceSettings(from: defaults)
        #expect(saved == settings && saved.watched(used: [.claude, .grok]).isEmpty)
        // 關閉再開啟，勾選的內容不變。
        saved.isOn = true
        #expect(saved.watched(used: [.claude, .grok]) == [.kilo, .grok])
    }
}
