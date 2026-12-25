import Foundation
import Testing
@testable import UsageCore

private let now = parseISO("2026-06-15T12:30:00Z")!
private func account(_ id: String = "claude|a@example.com|o1", _ provider: Provider = .claude, plan: String? = nil, seat: String? = nil, organizationID: String? = nil,
                     _ meters: [(String, Double, TimeInterval?)] = [], age: TimeInterval = 0, primary: Bool = false) -> Account {
    Account(id: id, provider: provider, identity: "a@example.com", organizationID: organizationID, plan: plan, seat: seat,
            meters: meters.map { item in Meter(item.0, used: item.1, resetsAt: item.2.map { now + $0 })! }, origins: [], updatedAt: now - age, state: .ready, isPrimary: primary)
}
private func block(_ account: String?, _ start: String, cost: Double) -> Block {
    let start = parseISO(start)!
    return Block(id: "\(account ?? "")|\(start)", startTime: start, endTime: start + 18_000, isActive: false, isGap: false, costUSD: cost, totalTokens: 1, account: account)
}

@Suite struct Subscriptions {
    @Test func publicPrices() {
        #expect(PlanPrice.monthly(account(plan: "Pro")) == 20 && PlanPrice.monthly(account(plan: "Max")) == 100)
        #expect(PlanPrice.monthly(account(plan: "Team", seat: "team_tier_1")) == 125 && PlanPrice.monthly(account(plan: "Team", seat: "team_standard")) == 25)
        #expect(PlanPrice.monthly(account(plan: "Team")) == nil) // 不知道席位等級就不帶價格
        #expect(PlanPrice.monthly(account("c", .codex, plan: "Plus")) == 20 && PlanPrice.monthly(account("c", .codex, plan: "Pro")) == nil)
        #expect(PlanPrice.monthly(account("g", .copilot, plan: "Free")) == nil && PlanPrice.monthly(account()) == nil)
    }
    @Test func worth() {
        #expect(Worth(cost: 1250, fee: 125, dayOfMonth: 15)?.multiple == 10)
        #expect(Worth(cost: 1, fee: 20, dayOfMonth: 15)?.isIdle == true && Worth(cost: 1, fee: 20, dayOfMonth: 3)?.isIdle == false)
        #expect(Worth(cost: 5, fee: 20, dayOfMonth: 15)?.isIdle == false)
        #expect(Worth(cost: 5, fee: 0, dayOfMonth: 15)?.multiple == nil && Worth(cost: 5, fee: nil, dayOfMonth: 15)?.isIdle == false)
        #expect(Worth(cost: nil, fee: 20, dayOfMonth: 15) == nil && Worth(cost: 0, fee: nil, dayOfMonth: 15) == nil)
    }
    @Test func monthCostFollowsTheAccount() {
        var snapshot = Snapshot()
        let mine = account()
        #expect(snapshot.monthCost(of: mine, at: now) == nil) // 還沒依帳號分開
        snapshot.blocksPerAccount = true
        snapshot.blocks = [block(mine.id, "2026-06-02T10:00:00Z", cost: 3), block(mine.id, "2026-05-02T10:00:00Z", cost: 50), block("other", "2026-06-02T10:00:00Z", cost: 7), block(nil, "2026-06-02T10:00:00Z", cost: 9)]
        #expect(snapshot.monthCost(of: mine, at: now) == 3)
        func row(_ session: String, _ model: String, _ day: String = "2026-06-03") -> UsageRow { UsageRow(day: day, tool: "codex", session: session, model: model, tokens: Tokens(input: 1), cost: 2) }
        snapshot.codexOwners = ["rollout-1": "A", "rollout-2": "B"]
        snapshot.rows = [row("2026/06/03/rollout-1", "gpt"), row("2026/06/03/rollout-1", "gateway/model"), row("2026/06/03/rollout-2", "gpt"), row("2026/06/03/rollout-3", "gpt"), row("2026/05/03/rollout-1", "gpt", "2026-05-03")]
        #expect(snapshot.monthCost(of: account("c", .codex, organizationID: "A"), at: now) == 2)
        #expect(snapshot.monthCost(of: account("g", .copilot), at: now) == nil)
    }
}

@Suite struct Pace {
    @Test func evenPace() {
        let half = Meter("每週", used: 70, resetsAt: now + 302_400)!
        #expect(half.elapsedFraction(at: now) == 0.5)
        #expect(Forecast(half, at: now)?.runsOutAt == now + 302_400 * 30 / 70)
        #expect(Meter("每週", used: 70, resetsAt: nil)!.elapsedFraction(at: now) == nil && Meter("Chat", used: 1, resetsAt: now + 5)!.elapsedFraction(at: now) == nil)
        #expect(Meter("Fable 每週", used: 1, resetsAt: now + 604_800)!.elapsedFraction(at: now) == 0)
    }
}

@Suite struct Alternatives {
    private let current = account("1", .claude, [("5h", 85, 3600), ("每週", 40, 90_000)])
    @Test func picksTheRoomiestOfTheSameProvider() {
        let list = [current, account("2", .claude, [("5h", 10, 3600), ("每週", 28, 90_000)]), account("3", .claude, [("5h", 0, 3600), ("每週", 80, 90_000)]), account("4", .codex, [("每週", 1, 90_000)])]
        let best = list.alternative(to: current, at: now)
        #expect(best?.account.id == "2" && best?.remaining == 72)
    }
    @Test func staysQuietWhenUnneededOrUnknown() {
        let calm = account("1", .claude, [("5h", 50, 3600)])
        #expect([calm, account("2", .claude, [("5h", 1, 3600)])].alternative(to: calm, at: now) == nil)
        #expect([current, account("2", .claude, [("5h", 80, 3600)])].alternative(to: current, at: now) == nil) // 沒有比較好
        #expect([current, account("2", .claude, [("5h", 1, 3600)], age: 80_000)].alternative(to: current, at: now) == nil) // 讀數太舊
        #expect([current, account("2")].alternative(to: current, at: now) == nil)
    }
    @Test func weeklyLimitCounts() {
        let tight = account("1", .claude, [("5h", 5, 3600), ("每週", 93, 90_000)])
        #expect([tight, account("2", .claude, [("每週", 20, 90_000)])].alternative(to: tight, at: now)?.remaining == 80)
    }
}

@Suite struct History {
    private func temporary() -> URL { URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString + "/history.jsonl") }
    private func reading(_ used: Double, at time: TimeInterval, reset: TimeInterval? = 500_000) -> [Account] {
        var item = account("claude|a@example.com|o1", .claude, [("每週", used, reset)])
        item.updatedAt = now + time
        return [item]
    }
    @Test func recordsOnlyChangesAndReloads() {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var history = QuotaHistory(file: file, now: now)
        let results = [reading(10, at: 0), reading(10, at: 60), reading(10.2, at: 120), reading(12, at: 180),
                       reading(50, at: 100), // 比上一筆舊的讀數不記
                       reading(12, at: 240, reset: 900_000)].map { history.record($0) }
        #expect(results == [true, false, false, true, false, true])
        var reloaded = QuotaHistory(file: file, now: now)
        #expect(reloaded.entries == history.entries && reloaded.entries.count == 3)
        let repeated = reloaded.record(reading(12, at: 300, reset: 900_000))
        #expect(!repeated)
        #expect(QuotaHistory(file: file, now: now + 181 * 86_400).entries.isEmpty && QuotaHistory(file: file, now: now).entries.isEmpty)
    }
    @Test func rollingResetOfAnIdleWindowIsNotAChange() {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var history = QuotaHistory(file: file, now: now)
        let results = [reading(0, at: 0, reset: 18_000), reading(0, at: 7200, reset: 25_200)].map { history.record($0) }
        #expect(results == [true, false])
    }
    @Test func curveNeedsEnoughData() {
        let file = temporary()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var history = QuotaHistory(file: file, now: now)
        for step in 0..<7 { history.record(reading(Double(step * 5), at: Double(step) * 20_000)) }
        let id = account().id
        #expect(history.curve(account: id, meter: "每週", since: now - 1) == nil)
        history.record(reading(50, at: 150_000))
        #expect(history.curve(account: id, meter: "每週", since: now - 1)?.count == 8 && history.curve(account: "x", meter: "每週", since: now - 1) == nil)
        var quick = QuotaHistory(file: temporary(), now: now)
        for step in 0..<9 { quick.record(reading(Double(step * 5), at: Double(step) * 600)) }
        #expect(quick.curve(account: id, meter: "每週", since: now - 1) == nil) // 還不到一天
    }
}

@Suite struct StatusLine {
    private func status(_ age: TimeInterval = 60, title: String = "someone@example.com", block: Block? = nil, meters: [(String, Double, TimeInterval?)] = [("5h", 42.4, 3600), ("每週", 51, 90_000), ("Fable 每週", 9, 90_000)]) -> Status {
        Status(accounts: [account("1", .claude, meters, age: age), account("2", .codex, [("每週", 14, 90_000)])], titles: ["1": title, "2": "工作"], active: "1", block: block)
    }
    @Test func line() {
        #expect(status().line(at: now) == "someone@ 5h 42% · wk 51%")
        #expect(status().line(all: true, at: now) == "someone@ 5h 42% · wk 51% | 工作 wk 14%")
        #expect(status(7200).line(at: now) == "someone@ 5h 42% · wk 51% (2h 0m ago)")
        #expect(status().line(at: now + 7200) == "someone@ wk 51% (2h 1m ago)") // 5h 已重置
        #expect(status(90_000).line(at: now) == "")
        #expect(status(title: "Claude 1").line(at: now) == "Claude 1 5h 42% · wk 51%")
    }
    @Test func fallsBackToTheLocalEstimate() {
        let current = block("1", "2026-06-15T11:00:00Z", cost: 3.456)
        #expect(status(block: current, meters: []).line(at: now) == "someone@ 5h $3.46")
        #expect(status(block: current, meters: []).line(at: now + 86_400) == "")
    }
    @Test func fileHasNoIdentityWhenPrivate() throws {
        let file = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString + "/status.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let list = [account("claude|a@example.com|o1", .claude, [("5h", 1, 3600)])]
        try Status(accounts: list, titles: [list[0].id: list.title(of: list[0], isPrivate: true)], active: list[0].id, block: nil).write(to: file)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("example.com"))
        #expect(Status.read(from: file)?.accounts.first?.name == "Claude" && Status.read(from: file.appending(path: "x")) == nil)
    }
}

/// 假的家目錄：預設登入 a@o1、`~/.claude` 是 b@o2、Orca 是 a@o3（同 email 不同組織）。
@Suite final class OtherAccounts {
    private let home = NSTemporaryDirectory() + UUID().uuidString
    private let orca = "/Library/Application Support/orca/claude-profiles/x/home"
    init() throws {
        try write("/.claude.json", config("a@example.com", "o1", "One"))
        try write("/.claude/.claude.json", config("b@example.com", "o2", "Two"))
        try write(orca + "/.claude.json", config("a@example.com", "o3", "Three"))
        try write("/empty/.claude.json", "{}")
        try write("/new/.claude.json", config("new@example.com", "o9", "Nine"))
        try write("/.config/magpie/affinity.json", """
        {"claude/m1|s1":{"who":"claude@a@example.com · one","at":"2026-06-15T10:00:00+08:00"},
         "claude/m2|s1":{"who":"claude@a@example.com · three","at":"2026-06-15T11:00:00+08:00"},
         "codex/m|s2":{"who":"codex@c@example.com","at":"2026-06-15T11:00:00+08:00"}}
        """)
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }

    private func config(_ email: String, _ org: String, _ name: String) -> String {
        #"{"oauthAccount":{"emailAddress":"\#(email)","organizationUuid":"\#(org)","organizationName":"\#(name)"}}"#
    }
    private func write(_ path: String, _ text: String) throws {
        let file = URL(filePath: home + path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    /// app 認定正在使用的是 B，和多數測試裡工作階段的帳號不同。
    private func others(_ environment: [String: String], only: Set<String> = ["A1", "B", "A3", "Codex"]) -> String {
        let all = [("A1", "claude|a@example.com|o1", Provider.claude), ("B", "claude|b@example.com|o2", .claude),
                   ("A3", "claude|a@example.com|o3", .claude), ("Codex", "codex|c@example.com|o4", .codex)].filter { only.contains($0.0) }
        let status = Status(accounts: all.map { account($0.1, $0.2, [("5h", 10, 3600)]) }, titles: Dictionary(uniqueKeysWithValues: all.map { ($0.1, $0.0) }),
                            active: "claude|b@example.com|o2", block: nil)
        return status.line(excluding: CurrentClaude.owner(environment: environment, home: home), at: now)
            .replacingOccurrences(of: " 5h 10%", with: "")
    }

    @Test func defaultLogin() {
        #expect(others([:]) == "B | A3 | Codex" && others(["CLAUDE_CONFIG_DIR": ""]) == "B | A3 | Codex")
        #expect(others(["ANTHROPIC_BASE_URL": "https://api.anthropic.com"]) == "B | A3 | Codex")
    }
    @Test func configFolder() {
        #expect(others(["CLAUDE_CONFIG_DIR": home + "/.claude"]) == "A1 | A3 | Codex")
        #expect(others(["CLAUDE_CONFIG_DIR": home + orca]) == "A1 | B | Codex")
    }
    @Test func unknownFallsBackToTheActiveAccount() {
        #expect(others(["CLAUDE_CONFIG_DIR": home + "/missing"]) == "A1 | A3 | Codex")
        #expect(others(["CLAUDE_CONFIG_DIR": home + "/empty"]) == "A1 | A3 | Codex")
        // 知道是誰，只是 app 沒有列出它：其餘的都是其他帳號。
        #expect(others(["CLAUDE_CONFIG_DIR": home + "/new"]) == "A1 | B | A3 | Codex")
    }
    @Test func onlyOneAccount() {
        #expect(others([:], only: ["A1"]) == "" && others([:], only: ["A1", "Codex"]) == "Codex")
    }
    @Test func gatewayDecidesTheAccount() {
        func gateway(_ session: String?) -> String {
            others(["ANTHROPIC_BASE_URL": "http://127.0.0.1:3425", "CLAUDE_CONFIG_DIR": home + "/.claude"].merging(session.map { ["CLAUDE_CODE_SESSION_ID": $0] } ?? [:]) { $1 })
        }
        #expect(gateway("s1") == "A1 | B | Codex") // 取最近的一筆，不看設定資料夾
        #expect(gateway("s2") == "A1 | B | A3 | Codex")
    }
    /// 沒有 magpie、它沒有這個工作階段的紀錄，或是別的閘道：照常看設定資料夾，不能直接退回 app 認定的 B。
    @Test func gatewayWithoutRecordUsesTheConfigFolder() throws {
        func gateway(_ folder: String?, session: String? = "s1") -> String {
            var environment = ["ANTHROPIC_BASE_URL": "https://gateway.example.com"]
            environment["CLAUDE_CONFIG_DIR"] = folder.map { home + $0 }
            environment["CLAUDE_CODE_SESSION_ID"] = session
            return others(environment)
        }
        #expect(gateway(orca, session: "s3") == "A1 | B | Codex" && gateway(orca, session: nil) == "A1 | B | Codex")
        try write("/.config/magpie/affinity.json", "壞掉")
        #expect(gateway(nil) == "B | A3 | Codex")
        try FileManager.default.removeItem(atPath: home + "/.config")
        #expect(gateway(nil) == "B | A3 | Codex" && gateway(orca) == "A1 | B | Codex" && gateway("/empty") == "A1 | A3 | Codex")
    }
    @Test func customFolders() throws {
        try write("/.claude-work/.claude.json", config("w@example.com", "o5", "Work"))
        try write("/.claude-tool/settings.json", "{}")
        #expect(ClaudeProfile.customFolders(home: home) == [home + "/.claude-work"])
        try FileManager.default.removeItem(atPath: home + "/Library")
        try FileManager.default.removeItem(atPath: home + "/.config")
        let profiles = ClaudeProfile.all(home: home)
        #expect(Set(profiles.values.map(\.origin)) == ["Claude Code", "Claude Code (~/.claude)", "Claude Code (~/.claude-work)"])
        #expect(profiles[ClaudeProfile.suffix(home + "/.claude-work")]?.key == "claude|w@example.com|o5")
        #expect(others(["CLAUDE_CONFIG_DIR": home + "/.claude-work"]) == "A1 | B | A3 | Codex")
    }
}

@Suite struct HourOfDay {
    @Test func everyHourIsSomeMidnight() {
        for hour in 490_000..<490_048 {
            let (zone, day) = HourMath.midnight(at: hour)
            let start = Day.date(day, TimeZone(identifier: zone)!)
            #expect(Int(start.timeIntervalSince1970 / 3600) == hour)
        }
        #expect(HourMath.zone(8) == "Etc/GMT-8" && HourMath.zone(-3) == "Etc/GMT+3" && Set(HourMath.offsets.map { ($0 + 24) % 24 }).count == 24)
        #expect(HourMath.hour(day: "2026-06-15", offset: 8) == Int(parseISO("2026-06-14T16:00:00Z")!.timeIntervalSince1970 / 3600))
    }
    @Test func hourlyFromOverlappingDays() {
        let real = [100: 5, 101: 7, 130: 11, 150: 2]
        var starting: [Int: Int] = [:]
        for hour in 70...150 { let sum = real.filter { $0.key >= hour && $0.key < hour + 24 }.values.reduce(0, +); if sum > 0 { starting[hour] = sum } }
        #expect(HourMath.hourly(starting, through: 150) == real)
        #expect(HourMath.hourly([Int: Int](), through: 150).isEmpty)
    }
    @Test func heatmap() {
        let taipei = TimeZone(identifier: "Asia/Taipei")!
        // UTC 週日 20:00 是臺北週一 04:00
        let hour = Int(parseISO("2026-06-14T20:00:00Z")!.timeIntervalSince1970 / 3600)
        let buckets = [HourBucket(hour: hour, tool: "claude", account: "a", tokens: 3), HourBucket(hour: hour + 168, tool: "claude", account: "b", tokens: 4), HourBucket(hour: hour + 1, tool: "codex", tokens: 9)]
        func grid(_ tool: String? = nil, _ account: String? = nil, through: String = "9999") -> [[Int]] { buckets.heatmap(tool: tool, account: account, from: "0000", through: through, timeZone: taipei) }
        #expect(grid()[0][4] == 7 && grid()[0][5] == 9 && grid().joined().reduce(0, +) == 16)
        #expect(grid("claude", "a")[0][4] == 3 && grid("codex").joined().reduce(0, +) == 9 && grid(through: "2026-06-15")[0][4] == 3)
    }
}

@Suite struct Spikes {
    private func baseline(_ costs: [Double], tool: String = "claude") -> SpikeBaseline {
        var baseline = SpikeBaseline()
        baseline.samples = costs.enumerated().map { .init(hour: $0.offset, tool: tool, cost: $0.element) }
        return baseline
    }
    @Test func thresholdIsTwiceTheNinetyFifthPercentile() {
        let limit = baseline((1...100).map(Double.init)).limit(for: "claude")
        #expect(limit?.threshold == 192 && limit?.typical == 51)
        #expect(baseline(Array(repeating: 0.01, count: 60)).limit(for: "claude")?.threshold == 1) // 小額不值得提醒
        #expect(baseline(Array(repeating: 1, count: 49)).limit(for: "claude") == nil && baseline(Array(repeating: 1, count: 60)).limit(for: "omp") == nil)
    }
    @Test func pruning() {
        var data = baseline(Array(repeating: 1, count: 10))
        data.prune(before: 4)
        #expect(data.samples.count == 6)
    }
}

@Suite("OpenCode 資料庫") struct OpenCodeTests {
    /// 有些日子只留在舊表，兩邊都有的日子不能重複算。
    @Test func readsBothTables() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).db").path
        defer { try? FileManager.default.removeItem(atPath: file) }
        let start = 495_000, ms = { (hour: Int) in hour * 3_600_000 + 5 }
        let sql = """
        create table session_message(type text, time_created int, data text); create table message(time_created int, data text);
        insert into session_message values('assistant',\(ms(start)),'{"tokens":{"input":10,"cache":{"read":5}}}'),('user',\(ms(start)),'{}');
        insert into message values(\(ms(start)),'{"role":"assistant","tokens":{"input":15}}'),(\(ms(start + 72)),'{"role":"assistant","tokens":{"output":7}}');
        """
        let process = Process()
        (process.executableURL, process.arguments) = (URL(filePath: "/usr/bin/sqlite3"), [file, sql])
        try process.run(); process.waitUntilExit()
        #expect(OpenCode.hourly(since: 0, in: file) == [start: 15, start + 72: 7])
        #expect(OpenCode.days(in: file).count == 2)
        #expect(OpenCode.hourly(since: start + 1, in: file) == [start + 72: 7])
    }
}

@Suite("略過沒用到的工具") struct DisablingTests {
    @Test func usesEnvironmentNames() {
        #expect(CCUsage.disabling(nil).isEmpty)
        #expect(CCUsage.disabling(CCUsage.allButOpenCode) == ["OPENCODE_DATA_DIR": "/var/empty"])
        #expect(CCUsage.disabling(["codex", "claude"])["CODEX_HOME"] == nil)
    }
}
