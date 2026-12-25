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
        #expect(rows.byProject().map(\.label).contains("未知"))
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
        snapshot.merge(blocks: blocks)
        snapshot.merge(blocks: [blocks[0]])
        #expect(snapshot.blocks.count == 2)
        #expect(snapshot.currentBlock(at: parseISO("2026-01-02T12:00:00Z")!) == nil)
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
        let slim = ClaudeArchive.slim(Data((line("a", request: "r") + line("a") + "{\"type\":\"user\",\"message\":{\"content\":\"\\\"usage\\\"\"}}\n").utf8))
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
        #expect(quotas[0].windows.map(\.name) == ["5h", "每週"] && quotas[0].windows.map(\.usedPercent) == [12, 54])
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
    @Test func newerCodexSourceWins() {
        let orca = parse(line("codex|default|weekly", 10080, "[999000,14,1200000]"))
        func own(_ read: Double) -> [RateLimit] {
            [RateLimit(windowMinutes: 10080, usedPercent: 1, resetsAt: Date(timeIntervalSince1970: 1_200_000), observedAt: Date(timeIntervalSince1970: read))]
        }
        #expect(orca.merging(codex: own(998_000)) == orca)
        #expect(orca.merging(codex: own(999_500))[0].windows[0].usedPercent == 1)
        #expect(orca.merging(codex: []) == orca)
    }
}
