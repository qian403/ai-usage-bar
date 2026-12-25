import Foundation
import SQLite3
import Testing
@testable import UsageCore

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!)
}
private func row(_ day: String, _ tool: String = "claude", _ session: String = "s", model: String = "m",
                 tokens: Int = 10, cost: Double? = 1, project: String? = nil) -> UsageRow {
    UsageRow(day: day, tool: tool, session: session, model: model, project: project, tokens: Tokens(input: tokens), cost: cost)
}

@Suite struct Decoding {
    @Test func sessionTotalsArePreserved() throws {
        let rows = try CCUsage.decodeSessions(fixture("session.json"), day: "2026-01-02")
        let claude = rows.filter { $0.tool == "claude" }
        #expect(claude.total().tokens == Tokens(input: 10, output: 20, cacheWrite: 30, cacheRead: 40))
        #expect(claude.first { $0.model == "model-new" }?.cost == nil)
        #expect(claude.total().hasUnpriced && claude.total().cost == 1.5)
        #expect(claude[0].lastActivity != nil)
    }
    @Test func reasoningTokensCountAsOutput() throws {
        let rows = try CCUsage.decodeSessions(fixture("session.json"), day: "2026-01-02").filter { $0.tool == "opencode" }
        #expect(rows.total().tokens == Tokens(input: 5, output: 12))
    }
    @Test func usageWithoutModelIsKept() throws {
        let rows = try CCUsage.decodeSessions(fixture("session.json"), day: "2026-01-02").filter { $0.tool == "omp" }
        #expect(rows.total().total == 10)
        #expect(abs(rows.total().cost - 0.3) < 1e-9)
        #expect(rows.contains { $0.model == "未標示" && $0.tokens.input == 7 })
    }
    @Test func blocks() throws {
        let blocks = try CCUsage.decodeBlocks(fixture("blocks.json"))
        #expect(blocks.map(\.id) == ["a", "b"])
        let now = parseISO("2026-01-02T12:30:00Z")!
        #expect(blocks[1].isCurrent(at: now) && !blocks[0].isCurrent(at: now))
        #expect(blocks[1].elapsedFraction(at: now) == 0.5)
        #expect(blocks[1].projection?.totalCost == 10)
        #expect(!blocks[1].isCurrent(at: parseISO("2026-01-02T15:00:00Z")!))
    }
    @Test func codexLimitsUseLatestSnapshot() throws {
        let limits = try #require(CodexLimits.parse(fixture("codex.jsonl")))
        #expect(limits.map(\.windowMinutes) == [300, 10080])
        #expect(limits.map(\.usedPercent) == [12.5, 40])
    }
    @Test func vsCodeOperationLog() throws {
        let rows = VSCodeChat.parse(try fixture("vscode.jsonl"), session: "s", project: "/p")
        #expect(rows.count == 1)
        #expect(rows.first?.tokens == Tokens(input: 300, output: 30))
        #expect(rows.first?.model == "host/Free X/model-a")
        #expect(rows.first?.cost == nil)
    }
    @Test func vsCodeSnapshotFile() {
        let json = #"{"requests":[{"timestamp":1767326400000,"modelId":"m","result":{"usage":{"promptTokens":7,"completionTokens":1}}}]}"#
        #expect(VSCodeChat.parse(Data(json.utf8), session: "s", project: nil).first?.tokens.total == 8)
        let pretty = "{\n\"requests\":[{\"timestamp\":1767326400000,\n\"result\":{\"usage\":{\"promptTokens\":7,\"completionTokens\":1}}}]\n}"
        #expect(VSCodeChat.parse(Data(pretty.utf8), session: "s", project: nil).first?.tokens.total == 8)
    }
}

@Suite struct Aggregation {
    @Test func periods() {
        #expect(Period.week.start(of: "2026-01-04") == "2025-12-29") // 週日屬於前一個週一
        #expect(Period.week.start(of: "2026-01-05") == "2026-01-05")
        #expect(Period.month.start(of: "2026-01-31") == "2026-01-01")
        #expect(Day.range(from: "2026-02-27", through: "2026-03-01") == ["2026-02-27", "2026-02-28", "2026-03-01"])
    }
    @Test func groupingAndFiltering() {
        let rows = [row("2026-01-01", project: "/a"), row("2026-01-02", "codex", "x", model: "host/m", project: "/b"),
                    row("2026-02-01", "omp", "y", model: "[omp] host/m", cost: nil)]
        #expect(rows.by(.month).map(\.total) == [10, 20])
        #expect(rows.by(.month).map(\.label) == ["2026-02", "2026-01"])
        #expect(rows.byModel().map(\.id) == ["m"])
        #expect(rows.byProject().map(\.label).contains("Unknown"))
        #expect(rows.bySession().count == 3)
        #expect(rows.filtered(tool: "codex", from: "2026-01-01", through: "2026-01-31").count == 1)
        #expect(rows.filtered(tool: nil, from: "2026-01-02", through: "2026-01-31").count == 1)
    }
}

@Suite struct Caching {
    @Test func mergeKeepsPrunedHistoryButTrustsRecentDays() {
        let day = "2026-01-01"
        var snapshot = Snapshot()
        let later = Day.date("2026-02-01"), sameWeek = Day.date("2026-01-03")
        snapshot.merge(day: day, [row(day, tokens: 10), row(day, "codex", tokens: 5)], now: later)
        snapshot.merge(day: day, [row(day, tokens: 30)], now: later)
        #expect(snapshot.rows.total().total == 35)
        snapshot.merge(day: day, [row(day, tokens: 1)], now: later)
        #expect(snapshot.rows.total().total == 35)
        snapshot.merge(day: day, [row(day, tokens: 1)], now: sameWeek)
        #expect(snapshot.rows.total().total == 6)
    }
    @Test func onlyLatestReadBlockStaysActive() throws {
        var snapshot = Snapshot()
        let blocks = try CCUsage.decodeBlocks(fixture("blocks.json"))
        snapshot.merge(blocks: blocks, since: nil)
        snapshot.merge(blocks: [], since: blocks[1].startTime + 1)
        #expect(snapshot.blocks.count == 2)
        #expect(snapshot.currentBlock(at: parseISO("2026-01-02T12:00:00Z")!, account: nil) == nil)
    }
    @Test func pricingOverridesMatchExactNameOnly() {
        let table: [String: Any] = ["model-new": ["input_cost_per_token": 1e-6, "cache_read_input_token_cost": 1e-7, "mode": "chat"],
                                    "image-only": ["mode": "image"]]
        let found = Pricing.overrides(for: ["[omp] host/model-new", "image-only", "model"], table: table)
        #expect(found == ["model-new": ["inputCostPerToken": 1e-6, "cacheReadInputTokenCost": 1e-7]])
    }
    @Test func watcherIgnoresItsOwnSideEffects() {
        #expect(!Watcher.isRelevant("/x/opencode.db-shm"))
        #expect(Watcher.isRelevant("/x/opencode.db-wal"))
        #expect(!Watcher.isRelevant("/Code/User/workspaceStorage/a/state.json"))
        #expect(Watcher.isRelevant("/Code/User/workspaceStorage/a/chatSessions/b.jsonl"))
    }
}

@Suite struct Databases {
    @Test func readsIdleWALDatabaseWithoutSideFiles() throws {
        let path = NSTemporaryDirectory() + "aiusagebar \(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        sqlite3_exec(db, "pragma journal_mode=wal; create table t(a, b); insert into t values('x', null);", nil, nil, nil)
        sqlite3_close(db)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        #expect(sqliteRows(path, "select a, b from t") == [["x", ""]])
        #expect(!FileManager.default.fileExists(atPath: path + "-shm"))
    }
}

@Suite struct Archive {
    private func line(_ id: String, content: String = "祕密", request: String? = nil) -> String {
        let request = request.map { "\"requestId\":\"\($0)\"," } ?? ""
        return "{\"type\":\"assistant\",\(request)\"sessionId\":\"s\",\"cwd\":\"/p\",\"timestamp\":\"2026-01-02T00:00:00Z\",\"message\":{\"id\":\"\(id)\",\"model\":\"m\",\"content\":[{\"text\":\"\(content)\"}],\"usage\":{\"input_tokens\":1}}}\n"
    }

    @Test func keepsUsageOnlyAndUnifiesRequestID() throws {
        var owner: String?
        let slim = ClaudeArchive.slim(Data((line("a", request: "r") + line("a") + "{\"type\":\"user\",\"message\":{\"content\":\"\\\"usage\\\"\"}}\n").utf8), owner: &owner)
        let text = String(decoding: slim, as: UTF8.self), lines = text.split(separator: "\n")
        #expect(lines.count == 2 && lines[0] == lines[1])
        #expect(!text.contains("祕密") && text.contains("\"requestId\":\"a\""))
    }

    @Test func appendsIncrementallyAndSurvivesDeletion() throws {
        let base = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appending(path: "src/-p"), file = source.appending(path: "s.jsonl")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let archive = ClaudeArchive(sources: ["/不存在", base.appending(path: "src").path], directory: base)
        func ids() throws -> Int {
            try String(contentsOf: archive.projects.appending(path: "-p/s.jsonl"), encoding: .utf8).split(separator: "\n").count
        }
        let half = String(line("b").prefix(40))
        try (line("a") + half).write(to: file, atomically: true, encoding: .utf8) // 最後一行還沒寫完
        try archive.update()
        #expect(try ids() == 1)
        try (line("a") + line("b")).write(to: file, atomically: true, encoding: .utf8)
        try archive.update()
        try archive.update()
        #expect(try ids() == 2)
        try FileManager.default.removeItem(at: file)
        try archive.update()
        #expect(try ids() == 2)
        #expect(ClaudeCode.projects(for: ["s"], in: archive.projects.path) == ["s": "/p"])
    }
}

@Suite struct Formatting {
    @Test func englishUnits() {
        #expect([0, 950, 1_230, 45_600_000, 12_345_678_901].map(\.compact) == ["0", "950", "1.23K", "45.6M", "12.3B"])
        #expect([0, 780, 7_980, 270_000].map(shortDuration) == ["0m", "13m", "2h 13m", "3d 3h"])
    }
}

@Suite struct Quotas {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func parse(_ series: String, version: Int = 1) -> [ToolQuota] {
        OrcaQuota.parse(Data("{\"version\":\(version),\"series\":{\(series)}}".utf8), now: now)
    }
    private func line(_ key: String, _ minutes: Int, _ point: String) -> String {
        "\"local|\(key)\":{\"windowMinutes\":\(minutes),\"points\":[[1,99,2],\(point)]}"
    }

    @Test func usesLastPointAndNewestReadPerTool() throws {
        let quotas = parse([line("claude|default|session", 300, "[999000,12,1010000]"),
                            line("claude|default|weekly", 10080, "[900000,54,1200000]"),
                            line("copilot|default|Chat", 43200, "[999000,1,1200000]")].joined(separator: ","))
        #expect(quotas.map(\.tool) == ["claude"])
        #expect(quotas[0].source == .cache("Orca") && quotas[0].windows.map(\.name) == ["5h", "每週"] && quotas[0].windows.map(\.usedPercent) == [12, 54])
        #expect(quotas[0].updatedAt == Date(timeIntervalSince1970: 999_000))
        #expect(quotas.claudeFiveHour(at: now) == 12)
    }
    @Test func hidesExpiredWindowsAndMarksOldReadings() {
        let quotas = parse([line("claude|default|session", 300, "[980000,80,995000]"),
                            line("claude|default|weekly", 10080, "[900000,54,1200000]")].joined(separator: ","))
        #expect(quotas.current(at: now)[0].windows.map(\.name) == ["每週"])
        #expect(quotas.claudeFiveHour(at: now) == nil)
        #expect(!quotas[0].isStale(at: now) && quotas[0].isStale(at: now + 86_400))
        #expect(quotas.current(at: now + 300_000).isEmpty)
    }
    @Test(arguments: ["[999000,101,1010000]", "[999000,-1,1010000]", "[999000,\"12\",1010000]", "[999000,12,null]", "[999000,12]",
                      "{\"t\":1}", "[999000,12,9000000]", "[2000000,12,2010000]", "[999000,12,998000]"])
    func rejectsUnexpectedValues(point: String) {
        #expect(parse(line("claude|default|session", 300, point)).isEmpty)
    }
    @Test func rejectsUnknownFormats() {
        let good = line("claude|default|session", 300, "[999000,12,1010000]")
        #expect(!parse(good).isEmpty)
        #expect(parse(good, version: 2).isEmpty)
        #expect(parse(line("claude|default|session", 60, "[999000,12,1010000]")).isEmpty)
        #expect(OrcaQuota.parse(Data("{".utf8), now: now).isEmpty && OrcaQuota.parse(Data(), now: now).isEmpty)
        #expect(OrcaQuota.parse(Data(#"{"version":1,"series":[]}"#.utf8), now: now).isEmpty)
    }
    private func quota(_ source: QuotaSource, _ used: Double, age: TimeInterval, tool: String = "claude", resets: TimeInterval = 9000) -> ToolQuota {
        ToolQuota(tool: tool, source: source, updatedAt: now - age, windows: [Meter("5h", used: used, resetsAt: now + resets)!])
    }
    @Test func layersFallBackInOrder() {
        let live = quota(.live, 1, age: 60), own = quota(.snapshot("Claude Code"), 2, age: 7200), other = quota(.cache("Orca"), 3, age: 10)
        func pick(_ list: ToolQuota...) -> Double? { ToolQuota.resolve(list, at: now).first?.windows[0].usedPercent }
        #expect(pick(live, own, other) == 1)
        #expect(pick(own, other) == 2) // 工具自己的快照優先於其他 app 的快取
        #expect(pick(quota(.live, 1, age: 7200), own, other) == 2) // 即時查詢失敗太久
        #expect(pick(quota(.snapshot("Claude Code"), 2, age: 90_000), other) == 3)
        #expect(pick(quota(.snapshot("Claude Code"), 2, age: 100, resets: -1), other) == 3)
        #expect(pick(quota(.snapshot("Claude Code"), 2, age: 200_000), quota(.cache("Orca"), 3, age: 300_000)) == 2)
        #expect(pick() == nil)
    }
    @Test func claudeCodeOwnSnapshot() throws {
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1000000000,"utilization":{"five_hour":{"utilization":7,"resets_at":"2026-01-02T00:00:00.123456+00:00"},"seven_day":{"utilization":null},"limits":[{"kind":"weekly_scoped","percent":45,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}]}}}"#
        let quota = try #require(ClaudeSnapshot.parse(Data(json.utf8)))
        #expect(quota.updatedAt == now && quota.windows.map(\.name) == ["5h", "Fable 每週"] && quota.windows[0].resetsAt != nil)
        #expect(ClaudeSnapshot.parse(Data("{}".utf8)) == nil)
    }
}

@Suite struct Accounts {
    /// 假的 JWT，沒有簽章。
    private func jwt(_ claims: String) -> String {
        "e30." + Data(claims.utf8).base64EncodedString().replacing("=", with: "").replacing("+", with: "-").replacing("/", with: "_") + ".x"
    }
    private func object(_ text: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
    private func names(_ report: Report?) -> [String] { report?.meters.map { "\($0.name)=\(Int($0.usedPercent))" } ?? [] }

    @Test func secretsNeverPrint() throws {
        let login = Login(provider: .codex, token: try #require(Secret("fake-token-value")), origin: "x")
        var dumped = ""
        dump(login, to: &dumped)
        for text in ["\(login)", String(reflecting: login), dumped, "\(login.token)"] { #expect(!text.contains("fake-token")) }
        #expect(Secret("") == nil && Secret(nil) == nil)
    }
    @Test func tokensOnlyGoToTheirIssuer() throws {
        let hosts: [Provider: String] = [.claude: "api.anthropic.com", .codex: "chatgpt.com", .copilot: "api.github.com", .cursor: "cursor.com",
                                         .ollama: "ollama.com", .opencodeGo: "opencode.ai", .kilo: "app.kilo.ai"]
        for provider in Provider.allCases {
            let request = QuotaAPI.request(Login(provider: provider, token: try #require(Secret("t")), accountID: "u", origin: ""))
            #expect(request?.url?.host() == hosts[provider])
            #expect(request.map { $0.httpMethod == "GET" && $0.url?.scheme == "https" && !$0.url!.absoluteString.contains("Bearer") } ?? true)
        }
    }
    private func codexFile(email: String?, id: String, exp: Int, idTokenEmail: String? = nil) -> [String: Any] {
        let profile = email.map { ",\"https://api.openai.com/profile\":{\"email\":\"\($0)\"}" } ?? ""
        let idToken = idTokenEmail.map { ",\"id_token\":\"\(jwt("{\"email\":\"\($0)\"}"))\"" } ?? ""
        return object("{\"tokens\":{\"access_token\":\"\(jwt("{\"exp\":\(exp)\(profile)}"))\"\(idToken),\"account_id\":\"\(id)\"}}")
    }
    @Test func codexEmail() {
        let direct = LoginFiles.codex(codexFile(email: "a@example.com", id: "A", exp: 900), origin: "f")
        #expect(direct?.identity == "a@example.com" && direct?.expires == Date(timeIntervalSince1970: 900) && direct?.organizationID == "A")
        #expect(LoginFiles.codex(codexFile(email: nil, id: "A", exp: 900, idTokenEmail: "b@example.com"), origin: "f")?.identity == "b@example.com")
        #expect(LoginFiles.codex(codexFile(email: nil, id: "A", exp: 900), origin: "f")?.identity == nil)
        #expect(LoginFiles.codex([:], origin: "") == nil)
    }

    private func profile(_ origin: String, email: String, org: String, name: String = "Acme", type: String = "claude_team") -> ClaudeProfile {
        ClaudeProfile(origin: origin, config: Data("""
        {"oauthAccount":{"emailAddress":"\(email)","organizationUuid":"\(org)","organizationName":"\(name)","organizationType":"\(type)"}}
        """.utf8))
    }
    @Test func claudeProfileFields() {
        let team = profile("x", email: "a@example.com", org: "o1")
        #expect(team.email == "a@example.com" && team.organization == "Acme" && team.organizationID == "o1" && team.plan == "Team")
        // 自動產生的個人組織名稱不顯示
        #expect(profile("x", email: "a@example.com", org: "o1", name: "a@example.com's Organization", type: "claude_pro").organization == nil)
        for text in ["{}", "", #"{"oauthAccount":{}}"#, #"{"oauthAccount":null}"#] {
            #expect(ClaudeProfile(origin: "x", config: Data(text.utf8)) == ClaudeProfile(origin: "x"))
        }
        #expect(ClaudeProfile.suffix("/Users/example/.claude").count == 8)
    }
    private let day: TimeInterval = 86_400
    private func groups(_ profiles: [String: ClaudeProfile], items: [(String, TimeInterval)], files: [Login] = []) -> [Account] {
        let now = Date(timeIntervalSince1970: 100 * day), prefix = "Claude Code-credentials"
        let list = KeychainLogin.pick(items.map { .init(service: $0.0.isEmpty ? prefix : prefix + "-" + $0.0, account: "me", modified: now - $0.1) }, profiles: profiles)
        return AccountStore.groups(files: files, items: list, now: now).map(\.account)
    }
    @Test func sameEmailAndOrganizationIsOneAccount() {
        let accounts = groups(["": profile("Claude Code", email: "a@example.com", org: "o1"), "aaaaaaaa": profile("Orca", email: "b@example.com", org: "o2"),
                               "bbbbbbbb": profile("magpie", email: "B@example.com", org: "o2")], items: [("", 0), ("aaaaaaaa", 40 * day), ("bbbbbbbb", 0)])
        #expect(accounts.map(\.identity) == ["a@example.com", "b@example.com"])
        #expect(accounts[1].origins == ["Orca", "magpie"] && accounts[0].isPrimary && !accounts[1].isPrimary)
        #expect(accounts.title(of: accounts[0]) == "a@example.com" && accounts[0].plan == "Team")
    }
    @Test func sameEmailInTwoOrganizationsStaysApart() {
        let accounts = groups(["": profile("Claude Code", email: "a@example.com", org: "team"),
                               "aaaaaaaa": profile("Orca", email: "a@example.com", org: "own", name: "a@example.com's Organization")],
                              items: [("", 0), ("aaaaaaaa", 0)])
        #expect(accounts.map { accounts.title(of: $0) } == ["a@example.com · Acme", "a@example.com · Personal"])
    }
    @Test func onlyOldOrphansAreUnused() {
        let known = profile("Claude Code", email: "a@example.com", org: "o")
        let accounts = groups(["": known], items: [("", 90 * day), ("dddddddd", 90 * day), ("eeeeeeee", day)])
        #expect(accounts.map(\.isUnused) == [false, true, false])
        #expect(accounts[1].identity == nil && accounts.title(of: accounts[1]) == "Claude" && accounts[1].origins == ["Claude Code (dddddddd)"])
    }
    @Test func codexLoginsMergeAcrossTools() {
        let files = [("A", 100), ("A", 900), ("B", 50)].enumerated().compactMap { index, file in
            LoginFiles.codex(codexFile(email: "a@example.com", id: file.0, exp: file.1), origin: "f\(index)")
        }
        let merged = AccountStore.groups(files: files, items: [], now: .now)
        #expect(merged.map(\.files.count) == [2, 1] && merged[0].account.origins == ["f0", "f1"])
    }
    @Test func desktopReadingOnlyFitsItsOrganization() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func parse(_ time: Double, version: Int = 2) -> [ToolQuota] {
            ClaudeDesktopQuota.parse(Data(#"{"version":\#(version),"samples":[{"t":1,"org":"o2","u":{"fh":9,"sd":9}},{"t":\#(time * 1000),"org":"o2","u":{"fh":3,"sd":28}}]}"#.utf8))
        }
        let fresh = parse(999_000).current(at: now)
        #expect(fresh.first?.windows.map(\.usedPercent) == [3, 28])
        #expect(parse(970_000).current(at: now).first?.windows.map(\.name) == ["每週"]) // 5h 讀數已超過一個區間
        #expect(parse(999_000, version: 3).isEmpty)
        #expect(ToolQuota.resolve(fresh, at: now).isEmpty) // 不能當成預設帳號的額度
        let accounts = [Account(id: "1", provider: .claude, organizationID: "o1", origins: [], state: .needsLogin, isPrimary: true),
                        Account(id: "2", provider: .claude, organizationID: "o2", origins: [], state: .needsLogin)].filling(from: fresh)
        #expect(accounts[0].meters.isEmpty && accounts[1].source == .cache("Claude Desktop"))
    }
    @Test func sharedAuthFileIgnoresUnknownGateways() {
        let logins = LoginFiles.openCode(object(#"{"my-gateway":{"type":"api","key":"k"},"ollama-cloud":{"key":"k"},"github-copilot":{"access":"","refresh":"r","expires":0},"kilo":{"access":"a","expires":5000}}"#), origin: "")
        #expect(logins.map(\.provider) == [.copilot, .kilo, .ollama])
        #expect(logins[0].expires == nil && logins[1].expires == Date(timeIntervalSince1970: 5))
    }
    @Test func keychainItems() throws {
        let items = KeychainLogin.pick([.init(service: "Claude Code-credentials", account: "me"), .init(service: "gh:github.com"),
                                        .init(service: "gh:github.com", account: "octo"), .init(service: "Other")],
                                       profiles: ["": profile("Claude Code", email: "a@example.com", org: "o")])
        #expect(items.map(\.origin) == ["Claude Code", "GitHub CLI"] && items.map(\.isPrimary) == [true, false])
        let login = items[0].parse(Data(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":2000,"subscriptionType":"max"}}"#.utf8))
        #expect(login?.plan == "Max" && login?.expires == Date(timeIntervalSince1970: 2) && login?.identity == "a@example.com")
        #expect(items[0].parse(Data(#"{"claudeAiOauth":{"accessToken":"t"}}"#.utf8))?.plan == "Team") // 退回設定檔的方案
        #expect(items[0].parse(Data(#"{"mcpOAuth":{}}"#.utf8)) == nil)
        #expect(items[1].identity == "octo" && items[1].parse(Data("go-keyring-base64:dA==".utf8))?.token.reveal() == "t")
    }
    @Test func providerResponses() {
        func parse(_ provider: Provider, _ json: String) -> Report? { QuotaAPI.parse(provider, Data(json.utf8)) }
        let codex = parse(.codex, #"{"email":"a@example.com","plan_type":"plus","rate_limit":{"primary_window":{"used_percent":3,"limit_window_seconds":18000,"reset_at":100},"secondary_window":{"used_percent":14,"limit_window_seconds":604800,"reset_at":200}},"credits":{"has_credits":true,"balance":"5"}}"#)
        #expect(names(codex) == ["5h=3", "每週=14"] && codex?.plan == "Plus" && codex?.credits == "5")
        let copilot = parse(.copilot, #"{"login":"octo","access_type_sku":"free_limited_copilot","quota_reset_date":"2027-01-01","quota_snapshots":{"chat":{"percent_remaining":75.0,"has_quota":true},"completions":{"percent_remaining":0,"unlimited":true},"premium_interactions":{"percent_remaining":0,"has_quota":false}}}"#)
        #expect(names(copilot) == ["Chat=25"] && copilot?.plan == "Free" && copilot?.meters[0].resetsAt == parseISO("2027-01-01T00:00:00Z"))
        #expect(names(parse(.cursor, #"{"membershipType":"pro","billingCycleEnd":"2027-01-01T00:00:00.000Z","individualUsage":{"plan":{"used":500,"limit":2000},"onDemand":{"enabled":false}}}"#)) == ["每月=25"])
        let ollama = parse(.ollama, #"{"included":{"balance_usd":75,"allowance_usd":100,"period":{"until":"2027-01-01T00:00:00Z"}},"purchased":{"balance_usd":2.5}}"#)
        #expect(names(ollama) == ["每月=25"] && ollama?.credits == "$2.50")
        #expect(names(parse(.ollama, #"{"included":{"session":{"remaining_percent":75},"weekly":{"remaining_percent":40}}}"#)) == ["Session=25", "每週=60"])
        #expect(parse(.ollama, #"{"included":{"balance_usd":0,"allowance_usd":0}}"#)?.meters.isEmpty == true)
        #expect(names(parse(.opencodeGo, #"{"usage":{"rolling":{"usagePercent":10},"weekly":{"usagePercent":20}}}"#)) == ["5h=10", "每週=20"])
        #expect(parse(.kilo, #"[{"result":{"data":{"json":{"totalBalance_mUsd":1500000}}}},{"result":{"data":{"json":{"subscription":null}}}}]"#)?.credits == "$1.50")
        #expect(names(parse(.antigravity, #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.75},{"window":"5h","remaining_fraction":1}]}]}}}"#)) == ["Claude/GPT 每週=25", "Claude/GPT 5h=0"])
        #expect(names(parse(.windsurf, #"{"planName":"Free","endTimestamp":5000,"usage":{"messages":100,"usedMessages":10,"flowActions":0,"usedFlowActions":0}}"#)) == ["Messages=10"])
        for provider in Provider.allCases { #expect(parse(provider, "{}") == nil && parse(provider, "<html>") == nil && parse(provider, "[]") == nil) }
    }
    @Test func backoffGrowsAndHonoursRetryAfter() {
        let now = Date(timeIntervalSince1970: 0)
        var backoff = Backoff()
        let waits = (0..<6).map { _ in backoff.fail(at: now, retryAfter: nil); return backoff.until.timeIntervalSince1970 }
        #expect(waits == [300, 600, 1200, 2400, 3600, 3600])
        backoff.fail(at: now, retryAfter: 7200)
        #expect(backoff.until.timeIntervalSince1970 == 7200)
    }
    @Test func duplicatesAndExpiredMeters() {
        let now = Date(timeIntervalSince1970: 1000)
        let ready = Account(id: "1", provider: .copilot, identity: "Octo", meters: [Meter("Chat", used: 1, resetsAt: now - 1)!], origins: ["b"], state: .ready)
        let locked = Account(id: "2", provider: .copilot, identity: "octo", origins: ["a"], state: .needsAuthorization)
        let merged = AccountStore.visible([locked, ready], at: now - 10)
        #expect(merged.map(\.id) == ["1"] && Set(merged[0].origins) == ["a", "b"])
        #expect(AccountStore.visible([ready], at: now)[0].state == .outdated)
        var claude = Account(id: "3", provider: .claude, origins: ["c"], state: .needsAuthorization, isPrimary: true)
        let backup = ToolQuota(tool: "claude", source: .snapshot("Claude Code"), updatedAt: now, windows: [Meter("5h", used: 9, resetsAt: nil)!])
        #expect([claude].filling(from: [backup])[0].source == .snapshot("Claude Code") && [claude].liveQuotas.isEmpty)
        claude.isPrimary = false
        #expect([claude].filling(from: [backup])[0].meters.isEmpty)
    }
    @Test func claudeDesktopSessions() {
        let line = #"{"type":"assistant","_audit_timestamp":"2026-01-02T00:00:00Z","message":{"id":"m","model":"x","usage":{"input_tokens":1,"output_tokens":OUT,"cache_read_input_tokens":3}}}"#
        let rows = ClaudeDesktop.parse(Data((line.replacing("OUT", with: "1") + "\n" + line.replacing("OUT", with: "5") + "\n{}\n").utf8), session: "s")
        #expect(rows.count == 1 && rows[0].tokens == Tokens(input: 1, output: 5, cacheRead: 3) && rows[0].cost == nil)
    }
}

@Suite struct ClaudeAccounts {
    private func profile(_ origin: String, _ email: String, org: String, name: String, uuid: String, known: [String] = []) -> ClaudeProfile {
        let known = known.map { "\"\($0)\":{}" }.joined(separator: ",")
        return ClaudeProfile(origin: origin, config: Data("""
        {"oauthAccount":{"emailAddress":"\(email)","organizationUuid":"\(org)","organizationName":"\(name)","accountUuid":"\(uuid)"},"knownAccounts":{\(known)}}
        """.utf8))
    }
    private let a = "00000000-0000-0000-0000-00000000000a", b = "00000000-0000-0000-0000-00000000000b"
    private var work: ClaudeProfile { profile("Claude Code", "a@example.com", org: "o1", name: "Acme", uuid: a) }
    private var home: ClaudeProfile { profile("Orca", "b@example.com", org: "o2", name: "b@example.com's Organization", uuid: b) }

    @Test func evidenceOrder() {
        let attribution = ClaudeAttribution(profiles: [work, home], routed: ["m1": "b@example.com", "m2": "", "m3": "A@example.com · acme", "m4": "c@example.com"])
        #expect(attribution.owner(id: "m1", recorded: a) == .account(home.key)) // 閘道紀錄優先於登入的帳號
        #expect(attribution.owner(id: "m2", recorded: a) == .other)
        #expect(attribution.owner(id: "m3", recorded: nil) == .account(work.key))
        #expect(attribution.owner(id: "m4", recorded: nil) == .account("claude|c@example.com|"))
        #expect(attribution.owner(id: "x", recorded: b) == .account(home.key))
        #expect(attribution.owner(id: "x", recorded: ClaudeAttribution.gateway) == .unknown)
        #expect(attribution.owner(id: "x", recorded: "00000000-0000-0000-0000-0000000000ff") == .unknown)
        #expect(attribution.owner(id: "x", recorded: nil) == .unknown) // 有兩個帳號就不猜
    }
    @Test func onlyAccountEverUsedIsSafeToAssume() {
        #expect(ClaudeAttribution(profiles: [work]).owner(id: "x", recorded: nil) == .account(work.key))
        #expect(ClaudeAttribution(profiles: [work]).owner(id: "x", recorded: ClaudeAttribution.gateway) == .unknown)
        let switched = profile("Claude Code", "a@example.com", org: "o1", name: "Acme", uuid: a, known: [a, b])
        #expect(ClaudeAttribution(profiles: [switched]).owner(id: "x", recorded: nil) == .unknown)
        #expect(ClaudeAttribution(profiles: []).owner(id: "x", recorded: nil) == .unknown)
    }
    @Test func sameEmailTwoOrganizationsNeedsTheName() {
        let own = profile("Orca", "a@example.com", org: "o9", name: "Home", uuid: a)
        let attribution = ClaudeAttribution(profiles: [work, own], routed: ["m1": "a@example.com · Home", "m2": "a@example.com"])
        #expect(attribution.owner(id: "m1", recorded: nil) == .account(own.key))
        #expect(attribution.owner(id: "m2", recorded: nil) == .account("claude|a@example.com|")) // 分不出哪個組織，不併進任何一個
    }
    @Test func sameUserTwoOrganizations() {
        let own = profile("Orca", "a@example.com", org: "o9", name: "Home", uuid: a)
        let attribution = ClaudeAttribution(profiles: [work, own])
        #expect(attribution.owner(id: "x", recorded: a + "/o9") == .account(own.key) && attribution.owner(id: "x", recorded: a + "/o1") == .account(work.key))
        #expect(attribution.owner(id: "x", recorded: a) == .unknown && attribution.owner(id: "x", recorded: a + "/o5") == .unknown)
    }
    /// 紀錄的寫法取自 Claude Code 2.1.358 經過本機閘道的實際輸出。
    @Test func otherGatewayKeepsTheLogin() {
        func route(_ provider: String, _ credential: String) -> String { "{\"type\":\"api-request-route\",\"provider\":\"\(provider)\",\"credential\":\"\(credential)\"}\n" }
        func owners(_ text: String) -> [String?] {
            var owner: String?
            return ClaudeArchive.slim(Data(text.utf8), owner: &owner).split(separator: UInt8(ascii: "\n")).map { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["account"] as? String }
        }
        let owner = "{\"type\":\"session-owner\",\"accountUuid\":\"\(a)\",\"organizationUuid\":\"o1\"}\n"
        #expect(owners(owner + route("customEndpoint", "login") + reply("m1", "01:00") + route("customEndpoint", "token") + reply("m2", "02:00")
                       + route("customEndpoint", "login") + reply("m3", "03:00") + owner + reply("m4", "04:00")) == [a + "/o1", "gateway", nil, a + "/o1"])
    }
    /// 沒有 magpie 時，兩個帳號各用自己的設定資料夾；第三個資料夾的 projects 連到第一個。
    @Test func separateFoldersWithoutGateway() async throws {
        let base = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString), manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        for (folder, text) in [("one", login(a) + reply("m1", "01:00")), ("two", login(b) + reply("m2", "02:00") + reply("m3", "03:00"))] {
            let file = base.appending(path: "\(folder)/projects/-p/s.jsonl") // 刻意同名，進度不能互相覆蓋
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try manager.createDirectory(at: base.appending(path: "three"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: base.appending(path: "three/projects"), withDestinationURL: base.appending(path: "one/projects"))
        let archive = ClaudeArchive(sources: [base.appending(path: "one/projects").path], extra: ["two/projects", "three/projects"].map { base.appending(path: $0).path }, directory: base)
        #expect(archive.sources.count == 2)
        try archive.update()
        try archive.update()
        var log = RouteLog(directory: base, source: base.appending(path: "no-magpie").path)
        let routed = try await log.update()
        let parts = try ClaudeSplit(directory: base.appending(path: "split"), since: nil).updated(from: archive.projects, attribution: ClaudeAttribution(profiles: [work, home], routed: routed))
        let lines = try parts.reduce(into: [:]) { $0[$1.account ?? "?"] = try String(contentsOf: $1.root.appending(path: "projects/-p/s.jsonl"), encoding: .utf8).split(separator: "\n").count }
        #expect(routed.isEmpty && lines == [work.key: 1, home.key: 2])
    }
    @Test func gatewayLog() {
        let log = """
        {"agent":"claude","provider":"claude","providerAccount":"a@example.com · Acme","response_id":"m1"}
        {"agent":"claude","provider":"other","response_id":"m2"}
        {"agent":"omp","provider":"claude","providerAccount":"a@example.com","response_id":"m3"}
        {"agent":"claude","provider":"claude","response_id":"m4"}
        壞掉的一行
        """
        #expect(ClaudeAttribution.parseRoutes(Data(log.utf8)) == ["m1": "a@example.com · Acme", "m2": ""])
    }

    private func reply(_ id: String, _ time: String) -> String {
        "{\"type\":\"assistant\",\"sessionId\":\"s\",\"timestamp\":\"2026-01-02T\(time):00Z\",\"message\":{\"id\":\"\(id)\",\"model\":\"m\",\"usage\":{\"input_tokens\":1}}}\n"
    }
    private func login(_ uuid: String) -> String { "{\"type\":\"session-owner\",\"accountUuid\":\"\(uuid)\"}\n" }

    /// 兩個資料夾連到同一處，同一個 session 中途換帳號，再加上一段經過閘道的請求。
    @Test func sharedFolderWithAccountSwitch() async throws {
        let base = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString), manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        let file = base.appending(path: "one/projects/-p/s.jsonl")
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: base.appending(path: "two"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: base.appending(path: "two/projects"), withDestinationURL: base.appending(path: "one/projects"))
        let archive = ClaudeArchive(sources: [base.appending(path: "one/projects").path], directory: base)
        let first = login(a) + reply("m1", "01:00") + login(b) + reply("m2", "02:00")
        try first.write(to: file, atomically: true, encoding: .utf8)
        try archive.update()
        // 帳號狀態要能跨次讀取接續
        try (first + reply("m3", "03:00") + login("ANTHROPIC_AUTH_TOKEN") + reply("m4", "04:00") + reply("m5", "05:00")).write(to: file, atomically: true, encoding: .utf8)
        try archive.update()

        func split() throws -> [String: Int] {
            let attribution = ClaudeAttribution(profiles: [work, home], routed: ["m4": "a@example.com · Acme"])
            return try ClaudeSplit(directory: base.appending(path: "split"), since: nil).updated(from: archive.projects, attribution: attribution).reduce(into: [:]) {
                $0[$1.account ?? "?"] = try String(contentsOf: $1.root.appending(path: "projects/-p/s.jsonl"), encoding: .utf8).split(separator: "\n").count
            }
        }
        #expect(try split() == [work.key: 2, home.key: 2, "?": 1])
        #expect(try split() == [work.key: 2, home.key: 2, "?": 1]) // 重跑不會累加
    }
    @Test func blocksAndActiveAccount() throws {
        var blocks = try CCUsage.decodeBlocks(fixture("blocks.json"))
        blocks[1].account = "x"
        var other = blocks[1]
        (other.account, other.id, other.costUSD) = ("y", "y|b", 9)
        var snapshot = Snapshot()
        snapshot.merge(blocks: blocks + [other], since: nil)
        let now = parseISO("2026-01-02T12:00:00Z")!
        #expect(snapshot.currentBlock(at: now, account: "x")?.costUSD == 4 && snapshot.currentBlock(at: now, account: "y")?.costUSD == 9)
        #expect(snapshot.currentBlock(at: now, account: nil) == nil)
        snapshot.merge(blocks: [other], since: other.startTime) // 重新歸屬後，舊的那筆要消失
        #expect(snapshot.blocks.map(\.account) == [nil, "y"])
        snapshot.claudeActivity = ["x": now, "y": now + 60]
        #expect(snapshot.activeClaudeAccount == "y")
    }
}

@Suite struct Features {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func account(_ used: Double, reset: TimeInterval? = 3600, age: TimeInterval = 0, name: String = "5h") -> Account {
        Account(id: "1", provider: .claude, identity: "a@example.com", meters: [Meter(name, used: used, resetsAt: reset.map { now + $0 })!],
                origins: [], updatedAt: now - age, state: .ready)
    }
    @Test func alertsOncePerLevelAndOnReset() {
        var alerts = QuotaAlerts()
        func kinds(_ account: Account, at time: Date? = nil) -> [QuotaAlerts.Kind] { alerts.check([account], at: time ?? now).map(\.kind) }
        #expect(kinds(account(50)) == [])
        #expect(kinds(account(81)) == [.reached(80)])
        #expect(kinds(account(85)) == [])
        #expect(kinds(account(96)) == [.reached(95)])
        #expect(kinds(account(99)) == [])
        var fresh = account(2, reset: 20_000)
        fresh.updatedAt = now + 3700
        #expect(kinds(fresh, at: now + 3700) == [.reset])
        #expect(kinds(fresh, at: now + 3700) == [])
    }
    @Test func alertsJumpStraightToTheHighestAndIgnoreOldReadings() throws {
        var alerts = QuotaAlerts()
        #expect(alerts.check([account(97, age: 7200)], at: now).isEmpty)
        #expect(alerts.check([account(97)], at: now).map(\.kind) == [.reached(95)])
        var restored = try JSONDecoder().decode(QuotaAlerts.self, from: JSONEncoder().encode(alerts))
        #expect(restored.check([account(98)], at: now).isEmpty) // 重開 app 不重複提醒
    }
    @Test func forecasts() {
        func forecast(_ used: Double, _ reset: TimeInterval?, _ name: String = "5h") -> Forecast? { Forecast(Meter(name, used: used, resetsAt: reset.map { now + $0 })!, at: now) }
        #expect(forecast(20, 9000)?.projectedPercent == 40 && forecast(20, 9000)?.runsOutAt == nil)
        #expect(forecast(80, 9000)?.runsOutAt == now + 2250)
        #expect(forecast(10, 17_900) == nil && forecast(0, 9000) == nil && forecast(10, nil) == nil && forecast(10, 9000, "Chat") == nil)
        #expect(forecast(50, 302_400, "Fable 每週")?.projectedPercent == 100)
    }
    @Test func namesAndPrivacy() {
        let one = account(1)
        var two = account(1)
        (two.id, two.identity) = ("2", "b@example.com")
        let list = [one, two]
        #expect(list.title(of: two, names: ["2": "工作"]) == "工作" && list.title(of: two, names: ["2": ""]) == "b@example.com")
        #expect(list.map { list.title(of: $0, isPrivate: true) } == ["Claude 1", "Claude 2"] && [one].title(of: one, isPrivate: true) == "Claude")
        #expect(list.title(of: two, names: ["2": "工作"], isPrivate: true) == "工作")
    }
}

extension ClaudeSplit {
    func updated(from projects: URL, attribution: ClaudeAttribution) throws -> [Part] {
        var copy = self
        return try copy.update(from: projects, attribution: attribution)
    }
}
