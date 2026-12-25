import Foundation
import Network
import Security
import Synchronization
import Testing
@testable import UsageCore

/// 全部用假的 key 與自己編的回應，不連外部主機，也不碰真的 Keychain。
@Suite("自訂服務商") struct CustomProviderTests {
    private static let fakeKey = "fake-key-for-tests"
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func json(_ text: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(text.utf8)) }
    private func provider(_ url: String = "https://api.example.com/v1", _ format: CustomProvider.Format? = .deepSeek) -> CustomProvider {
        var new = CustomProvider()
        (new.name, new.baseURL, new.format) = ("測試站", url, format)
        return new
    }

    private final class MemoryVault: KeyVault {
        let keys = Mutex<[UUID: StoredKey]>([:])
        let status = Mutex(errSecSuccess)
        func read(_ id: UUID, interactive: Bool) async -> KeyReading {
            let status = status.withLock { $0 }
            guard status == errSecSuccess else { return .denied(status) }
            return keys.withLock { $0[id] }.map(KeyReading.key) ?? .missing
        }
        func write(_ key: StoredKey, for id: UUID) async -> OSStatus {
            let status = status.withLock { $0 }
            if status == errSecSuccess { keys.withLock { $0[id] = key } }
            return status
        }
        func delete(_ id: UUID) async -> OSStatus {
            let status = status.withLock { $0 }
            if status == errSecSuccess { keys.withLock { $0[id] = nil } }
            return status
        }
    }
    /// 依路徑回應，並記下送出的請求。沒列出的路徑回 404。
    private final class Server: Sendable {
        let requests = Mutex<[URLRequest]>([])
        let answers: Mutex<[String: (Int, String)]>
        init(_ answers: [String: (Int, String)]) { self.answers = Mutex(answers) }
        var api: BalanceAPI {
            BalanceAPI { request in
                self.requests.withLock { $0.append(request) }
                let (status, text) = self.answers.withLock { $0[request.url!.path()] } ?? (404, "")
                return .init(data: Data(text.utf8), status: status)
            }
        }
        var paths: [String] { requests.withLock { $0.map { $0.url!.path() } } }
    }
    private let deepSeekJSON = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"12.50"}]}"#

    // MARK: 解析

    @Test func openRouter() throws {
        #expect(BalanceAPI.openRouterCredits(try json(#"{"data":{"total_credits":40,"total_usage":15.5}}"#)) == [Balance(remaining: 24.5, used: 15.5, total: 40, currency: "USD")!])
        // 上限每週重置時，累計用量不能直接當成已用。
        #expect(BalanceAPI.openRouterKey(try json(#"{"data":{"usage":900,"limit":20,"limit_remaining":5}}"#)) == [Balance(remaining: 5, used: 15, total: 20, currency: "USD", isKeyLimit: true)!])
        #expect(BalanceAPI.openRouterKey(try json(#"{"data":{"usage":9,"limit":null,"limit_remaining":null}}"#)) == [Balance(used: 9, currency: "USD", isKeyLimit: true)!])
        #expect(BalanceAPI.openRouterCredits(try json(#"{"data":{}}"#)) == nil)
    }
    @Test func openRouterFallsBackToTheKeyLimit() async throws {
        let server = Server(["/api/v1/credits": (403, "{}"), "/api/v1/key": (200, #"{"data":{"usage":1,"limit":3,"limit_remaining":2}}"#)])
        let item = provider("https://openrouter.ai/api/v1", .openRouter)
        #expect(try await server.api.balances(of: item, key: key(for: item)).first?.isKeyLimit == true)
        #expect(server.paths == ["/api/v1/credits", "/api/v1/key"])
    }
    @Test func deepSeek() throws {
        let two = #"{"balance_infos":[{"currency":"CNY","total_balance":"12.50"},{"currency":"USD","total_balance":"0.00"}]}"#
        #expect(BalanceAPI.deepSeek(try json(two)) == [Balance(remaining: 12.5, currency: "CNY")!, Balance(remaining: 0, currency: "USD")!])
        #expect(BalanceAPI.deepSeek(try json("{}")) == nil)
    }
    @Test func moonshotCurrencyFollowsTheHost() throws {
        let body = try json(#"{"code":0,"data":{"available_balance":-3.25,"voucher_balance":0,"cash_balance":-3.25}}"#)
        #expect(BalanceAPI.moonshot(body, host: "api.moonshot.ai") == [Balance(remaining: -3.25, currency: "USD")!])
        #expect(BalanceAPI.moonshot(body, host: "api.moonshot.cn") == [Balance(remaining: -3.25, currency: "CNY")!])
        #expect(BalanceAPI.moonshot(body, host: "proxy.example.com") == [Balance(remaining: -3.25)!])
    }
    @Test func siliconFlow() throws {
        #expect(BalanceAPI.siliconFlow(try json(#"{"code":20000,"data":{"balance":"1.00","chargeBalance":"6.00","totalBalance":"7.00"}}"#)) == [Balance(remaining: 7)!])
    }
    @Test func relay() throws {
        let subscription = try json(#"{"hard_limit_usd":50}"#), usage = try json(#"{"total_usage":1250}"#)
        func currency(_ status: String) throws -> String? { BalanceAPI.relay(subscription, usage: usage, status: try json(status))?.first?.currency }
        #expect(BalanceAPI.relay(subscription, usage: usage, status: nil) == [Balance(remaining: 37.5, used: 12.5, total: 50)!])
        #expect(try currency(#"{"data":{"display_in_currency":true}}"#) == "USD")
        #expect(try currency(#"{"data":{"display_in_currency":false}}"#) == "tokens")
        #expect(try currency(#"{"data":{"display_in_currency":true,"quota_display_type":"CNY"}}"#) == "CNY")
        // 沒有上限的 key 回報一億，那不是餘額。
        #expect(BalanceAPI.relay(try json(#"{"hard_limit_usd":100000000}"#), usage: usage, status: nil) == [Balance(used: 12.5)!])
    }
    @Test func relayAccount() throws {
        let body = try json(#"{"success":true,"data":{"quota":1500000,"used_quota":500000}}"#)
        #expect(BalanceAPI.relayAccount(body, status: try json(#"{"data":{"quota_per_unit":500000}}"#)) == [Balance(remaining: 3, used: 1, total: 4, currency: "USD")!])
        #expect(BalanceAPI.relayAccount(body, status: nil)?.first?.remaining == 1_500_000)
    }
    @Test func relayAccountSendsTheUserIDButNoKeyToThePublicEndpoint() async throws {
        let server = Server(["/api/user/self": (200, #"{"success":true,"data":{"quota":1}}"#), "/api/status": (200, "{}")])
        var item = provider("https://relay.example.com/v1/", .relayAccount)
        item.userID = "42"
        _ = try await server.api.balances(of: item, key: key(for: item))
        let sent = server.requests.withLock { $0 }
        #expect(sent[0].value(forHTTPHeaderField: "New-Api-User") == "42" && sent[0].value(forHTTPHeaderField: "Authorization") != nil)
        #expect(sent[1].url?.path() == "/api/status" && sent[1].value(forHTTPHeaderField: "Authorization") == nil)

        server.answers.withLock { $0["/api/user/self"] = (200, #"{"success":false,"message":"no"}"#) }
        #expect(await failure { _ = try await server.api.balances(of: item, key: key(for: item)) } == .rejectedKey)
    }
    @Test func customFields() throws {
        var item = provider("https://api.example.com", .custom)
        (item.balanceField, item.totalField, item.currencyField) = ("wallets.1.left", "wallets.1.all", "wallets.1.unit")
        let body = try json(#"{"wallets":[{},{"left":"30","all":100,"unit":"eur"}]}"#)
        #expect(BalanceAPI.custom(body, item) == [Balance(remaining: 30, used: 70, total: 100, currency: "EUR")!])
        for wrong in ["wallets.9.left", "wallets.left", "nope", ""] {
            item.balanceField = wrong
            #expect(BalanceAPI.custom(body, item) == nil)
        }
        for text in [#"{"a":true}"#, #"{"a":"nan"}"#, #"{"a":"x"}"#] { #expect(BalanceAPI.number("a", in: try json(text)) == nil) }
        #expect(BalanceAPI.unit("這是一段很長的訊息") == nil && BalanceAPI.unit(Self.fakeKey) == nil && BalanceAPI.unit("¥") == "¥")
    }

    // MARK: 網址

    @Test func requiresHTTPS() {
        for good in ["https://a.example.com", "https://a.example.com:8443/v1", "http://localhost:3000/v1", "http://127.0.0.1:3000", "http://[::1]:3000"] {
            #expect(provider(good).isComplete, "\(good)")
        }
        for bad in ["http://a.example.com", "http://localhost.example.com", "http://127.0.0.1.example.com", "ftp://a.example.com", "file:///etc", "https://", "",
                    "https://user:pass@a.example.com", "http://localhost@a.example.com", "https://a.example.com/v1?key=1", "https://a.example.com/#x"] {
            #expect(!provider(bad).isComplete, "\(bad)")
        }
        #expect(provider(" a.example.com/v1 ").normalized().baseURL == "https://a.example.com/v1")
    }
    @Test func endpointsStayOnTheHost() {
        let item = provider("https://api.example.com/v1")
        #expect(item.endpoint("/x?y=1")?.absoluteString == "https://api.example.com:443/x?y=1")
        for bad in ["x", "", "//evil.example.net/x", "@evil.example.net/x", ".evil.example.net", "/\\evil.example.net", "https://evil.example.net/x"] {
            #expect(item.endpoint(bad) == nil, "\(bad)")
        }
    }
    @Test(arguments: [("https://openrouter.ai/api/v1", CustomProvider.Format.openRouter, "/api/v1/credits"), ("https://openrouter.ai", .openRouter, "/api/v1/credits"),
                      ("https://api.deepseek.com", .deepSeek, "/user/balance"), ("https://api.deepseek.com/v1/", .deepSeek, "/user/balance"),
                      ("https://api.moonshot.cn/v1", .moonshot, "/v1/users/me/balance"), ("https://api.siliconflow.cn/v1/chat/completions", .siliconFlow, "/v1/user/info"),
                      ("https://a.example.com/sub/v1", .relay, "/sub/v1/dashboard/billing/subscription")])
    func buildsTheEndpointFromAnyBaseURL(url: String, format: CustomProvider.Format, path: String) async throws {
        let server = Server([:]), item = provider(url, format)
        _ = try? await server.api.balances(of: item, key: key(for: item))
        #expect(server.paths.first == path)
    }
    @Test func keyIsNeverSentToAnotherHost() throws {
        let key = try key(for: provider("https://api.example.com"))
        #expect(BalanceAPI.request(URL(string: "https://api.example.com/x")!, key: key)?.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.fakeKey)
        for other in ["https://evil.example.net/x", "https://api.example.com:8443/x", "http://api.example.com/x", "http://localhost/x"] {
            #expect(BalanceAPI.request(URL(string: other)!, key: key) == nil, "\(other)")
        }
    }

    // MARK: 偵測

    @Test func detectsTheFormat() async throws {
        let known = Server(["/user/balance": (200, deepSeekJSON)]), direct = provider("https://api.deepseek.com", nil)
        #expect(try await known.api.detect(direct, key: key(for: direct)).format == .deepSeek)
        #expect(known.paths == ["/user/balance"])
        // 有些站對不認得的路徑回網頁。
        let page = (200, "<html></html>")
        let unknown = Server(["/v1/dashboard/billing/subscription": page, "/api/v1/credits": page, "/user/balance": (200, deepSeekJSON)]), item = provider(format: nil)
        #expect(try await unknown.api.detect(item, key: key(for: item)).format == .deepSeek)
        #expect(await failure { _ = try await Server([:]).api.detect(item, key: key(for: item)) } == .unrecognized)
        #expect(CustomProvider.known("notdeepseek.com") == nil)
    }
    private func provider(format: CustomProvider.Format?) -> CustomProvider { provider("https://api.example.com/v1", format) }

    // MARK: 轉址

    /// 真的開兩個本機伺服器，確認第二個完全沒有收到連線。
    @Test func redirectsAreNotFollowed() async throws {
        let target = try LocalServer(response: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
        let targetPort = try await target.start()
        for status in ["302 Found", "307 Temporary Redirect"] {
            let first = try LocalServer(response: "HTTP/1.1 \(status)\r\nLocation: http://localhost:\(targetPort)/user/balance\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            let item = provider("http://127.0.0.1:\(try await first.start())", .deepSeek)
            #expect(await failure { _ = try await BalanceAPI().balances(of: item, key: key(for: item)) } == .redirected)
            #expect(first.count == 1)
        }
        #expect(target.count == 0)
    }

    // MARK: 儲存

    @Test func savesReadsAndDeletesTheKey() async throws {
        let vault = MemoryVault(), server = Server(["/user/balance": (200, deepSeekJSON)]), store = BalanceStore(vault: vault, api: server.api), item = provider()
        #expect(await store.save(item, key: "") == .missingKey)
        #expect(await store.save(item, key: Self.fakeKey) == nil)
        #expect(await store.refresh([item], at: now)[item.id]?.balances == [Balance(remaining: 12.5, currency: "CNY")!])
        // 不改 key 也能再存一次。
        #expect(await store.save(item, key: "") == nil)
        #expect(await store.delete(item.id) == nil)
        #expect(vault.keys.withLock { $0.isEmpty })
        #expect(await store.refresh([item], at: now)[item.id]?.failure == .missingKey)
    }
    @Test func changingTheHostNeedsANewKey() async throws {
        let server = Server(["/user/balance": (200, deepSeekJSON)]), store = BalanceStore(vault: MemoryVault(), api: server.api)
        var item = provider()
        #expect(await store.save(item, key: Self.fakeKey) == nil)
        item.baseURL = "https://evil.example.net"
        #expect(await store.refresh([item], at: now)[item.id]?.failure == .missingKey)
        #expect(await store.save(item, key: "") == .missingKey)
        guard case .failure(.missingKey) = await store.test(item, key: "") else { Issue.record("不該送出"); return }
        #expect(server.paths.isEmpty)
    }
    @Test func keychainFailuresAreReported() async {
        let vault = MemoryVault(), store = BalanceStore(vault: vault, api: Server([:]).api), item = provider()
        vault.status.withLock { $0 = errSecAuthFailed }
        #expect(await store.save(item, key: Self.fakeKey) == .keychain(-25293))
        #expect(await store.delete(item.id) == .keychain(-25293))
        #expect(await store.refresh([item], at: now)[item.id]?.failure == .needsAuthorization)
    }
    @Test func refreshesAtTheSamePaceAsOtherAccounts() async {
        let server = Server(["/user/balance": (200, deepSeekJSON)]), store = BalanceStore(vault: MemoryVault(), api: server.api), item = provider()
        _ = await store.save(item, key: Self.fakeKey)
        for (offset, manual, count) in [(0.0, false, 1), (300, false, 1), (300, true, 2), (330, true, 2), (900, false, 3)] {
            _ = await store.refresh([item], manual: manual, at: now + offset)
            #expect(server.paths.count == count, "\(offset)")
        }
        // 失敗後退避，但保留先前的數字。
        server.answers.withLock { $0["/user/balance"] = (500, "") }
        let failed = await store.refresh([item], at: now + 2000)[item.id]
        #expect(failed?.failure == .http(500) && failed?.balances.count == 1 && failed?.updatedAt == now + 900)
        _ = await store.refresh([item], manual: true, at: now + 2100)
        #expect(server.paths.count == 4)
    }

    // MARK: 遮蔽

    @Test func keyIsNotWrittenToSettingsOrText() async throws {
        let defaults = try #require(UserDefaults(suiteName: "CustomProviderTests")), item = provider("https://secret-host.example.com/v1")
        defer { defaults.removePersistentDomain(forName: "CustomProviderTests") }
        #expect(await BalanceStore(vault: MemoryVault(), api: Server([:]).api).save(item, key: Self.fakeKey) == nil)
        [item].save(to: defaults)
        #expect([CustomProvider](from: defaults) == [item])
        #expect(!"\(defaults.dictionaryRepresentation())".contains(Self.fakeKey))
        #expect(!String(decoding: try JSONEncoder().encode([item]), as: UTF8.self).contains(Self.fakeKey))
        let stored = try key(for: item)
        #expect(!"\(stored)\(String(reflecting: stored))".contains(Self.fakeKey))

        var misplaced = item
        misplaced.path = "/balance?key=" + Self.fakeKey
        #expect(misplaced.contains(key: Self.fakeKey) && !item.contains(key: Self.fakeKey) && !item.contains(key: ""))
    }
    @Test func failuresCarryNoServerText() async throws {
        let echo = #"{"error":{"message":"bad key fake-key-for-tests at https://secret-host.example.com"}}"#, item = provider()
        for status in [200, 401, 429, 500] {
            let reason = await failure { _ = try await Server(["/user/balance": (status, echo)]).api.balances(of: item, key: key(for: item)) }
            let text = (reason?.message ?? "") + (reason?.code ?? "")
            #expect(!text.isEmpty && !text.contains("fake") && !text.contains("example"))
        }
        let offline = BalanceAPI { _ in throw URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://secret-host.example.com"]) }
        #expect(await failure { _ = try await offline.balances(of: item, key: key(for: item)) } == .offline)
    }
    @Test func diagnosticsHideTheProvider() {
        var report = Diagnostics(), reading = BalanceReading()
        reading.failure = .rejectedKey
        var item = provider("https://secret-host.example.com/v1", .relay)
        item.name = "MyRelay"
        report.customProviders = [(item, reading)]
        report.errors = [.init(date: now, source: "custom provider", message: "MyRelay secret-host.example.com failed")]
        let text = report.text(at: now, installed: [])
        #expect(text.contains("- #1 relay: failed (rejectedKey), updated never"))
        #expect(!text.contains("MyRelay") && !text.contains("secret-host"))
    }

    private func key(for provider: CustomProvider) throws -> StoredKey { StoredKey(try #require(Secret(Self.fakeKey)), for: try #require(provider.origin)) }
    private func failure(_ work: () async throws -> Void) async -> BalanceFailure? {
        do { try await work(); return nil } catch { return (error as? BalanceAPI.Failed)?.reason }
    }
}

/// 收到連線就回固定內容，只聽本機。
private final class LocalServer: Sendable {
    private let listener: NWListener
    private let connections = Mutex(0)
    var count: Int { connections.withLock { $0 } }

    init(response: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [connections = Ref(self)] connection in
            connections.value?.connections.withLock { $0 += 1 }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
    deinit { listener.cancel() }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            let isDone = Mutex(false)
            listener.stateUpdateHandler = { [listener] state in
                let result: Result<UInt16, any Error>
                switch state {
                case .ready: result = .success(listener.port!.rawValue)
                case .failed(let error): result = .failure(error)
                default: return
                }
                if isDone.withLock({ done in defer { done = true }; return !done }) { continuation.resume(with: result) }
            }
            listener.start(queue: .global())
        }
    }
    private final class Ref: @unchecked Sendable {
        weak var value: LocalServer?
        init(_ value: LocalServer) { self.value = value }
    }
}
