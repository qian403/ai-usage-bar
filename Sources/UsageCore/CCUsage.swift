import Foundation

/// 內附的 ccusage 原生執行檔。一律離線執行並關閉遙測，因此它不會連網。
struct CCUsage: Sendable {
    let binary: URL
    let config: URL
    let claudeRoot: URL

    func run(_ arguments: [String], background: Bool = true, claudeRoot: URL? = nil, codexHome: URL? = nil, zone: String? = nil, only: Set<String>? = nil) async throws -> Data {
        var claude = claudeRoot ?? self.claudeRoot
        if let only, !only.contains("claude") {
            claude = noClaude
            try FileManager.default.createDirectory(at: claude.appending(path: "projects"), withIntermediateDirectories: true)
        }
        // LOG_LEVEL=0 時 stderr 只有一行錯誤，不會塞滿 pipe。
        return try await runTool(binary, arguments + ["--json", "--offline", "--timezone", zone ?? TimeZone.current.identifier, "--config", config.path],
                          environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LOG_LEVEL": "0",
                                        "CLAUDE_CONFIG_DIR": claude.path,
                                        "DO_NOT_TRACK": "1", "CCUSAGE_TELEMETRY_DISABLED": "1"].merging(Self.disabling(only)) { $1 }
                              .merging(codexHome.map { ["CODEX_HOME": $0.path] } ?? [:]) { $1 },
                          background: background)
    }

    /// 不必讀 Claude 時用的空資料夾。其他工具的位置不存在就當作沒有資料，只有 Claude 會報錯，裡面一定要有 `projects`。
    private var noClaude: URL { config.deletingLastPathComponent().appending(path: "claude-none") }

    /// 用環境變數指定資料位置的工具。把沒用到的指到空資料夾，ccusage 就不必讀它們。Claude 另外處理。
    private static let locations = ["codex": "CODEX_HOME", "opencode": "OPENCODE_DATA_DIR", "kilo": "KILO_DATA_DIR",
                                    "pi": "PI_AGENT_DIR", "antigravity": "ANTIGRAVITY_DATA_DIR"]
    static let allButOpenCode = Set(locations.keys).subtracting(["opencode"]).union(["claude"])
    /// 每小時用量裡由 ccusage 計算的工具；Claude 與 OpenCode 另外處理。
    private static let hourly = allButOpenCode.subtracting(["claude"])

    /// 有變動的工具裡，要請 ccusage 讀的；nil 表示都不必。oh-my-pi 和 pi 共用一個設定。
    static func readable(_ tools: Set<String>) -> Set<String>? {
        let found = tools.subtracting(["vscode", "claude-app"])
        return found.isEmpty ? nil : found.contains("omp") ? found.union(["pi"]) : found
    }

    static func disabling(_ only: Set<String>?) -> [String: String] {
        guard let only else { return [:] }
        return locations.filter { !only.contains($0.key) }.reduce(into: [:]) { $0[$1.value] = "/var/empty" }
    }

    /// 每一天有哪些工具用過。OpenCode 的資料庫很大，日期另外直接問它的索引。
    func activity() async throws -> [String: Set<String>] {
        struct Report: Decodable {
            struct Agent: Decodable { let agent: String }
            struct Row: Decodable { let period: String; let agents: [Agent] }
            let daily: [Row]
        }
        var days = try JSONDecoder().decode(Report.self, from: await run(["daily", "--by-agent"], background: false, only: Self.allButOpenCode))
            .daily.reduce(into: [String: Set<String>]()) { $0[$1.period] = Set($1.agents.map(\.agent)) }
        for day in OpenCode.days() { days[day, default: []].insert("opencode") }
        return days
    }
    func rows(day: String, only: Set<String>? = nil, claudeRoot: URL? = nil, background: Bool) async throws -> [UsageRow] {
        try Self.decodeSessions(await run(["session", "--since", day, "--until", day], background: background, claudeRoot: claudeRoot, only: only), day: day)
    }
    /// 每個帳號的紀錄各自計算，含沒有使用的空檔。
    func blocks(_ part: ClaudeSplit.Part) async throws -> [Block] {
        try Self.decodeBlocks(await run(["blocks"], claudeRoot: part.root), gaps: true).map {
            var block = $0
            block.account = part.account
            block.id = "\(part.account ?? "")|\($0.id)"
            return block
        }
    }

    private struct CodexReport: Decodable {
        struct Row: Decodable { let date: String; let totalTokens: Int; let costUSD: Double }
        let daily: [Row]
    }
    /// 一個 Codex 帳號每小時的用量，由各時區的日報換算。
    func codexHours(root: URL, through now: Int) async throws -> CodexHours {
        var tokens: [Int: Int] = [:], costs: [Int: Double] = [:]
        try await withThrowingTaskGroup(of: (Int, [CodexReport.Row]).self) { group in
            var pending = HourMath.offsets.makeIterator()
            func next() {
                guard let offset = pending.next() else { return }
                group.addTask { (offset, try JSONDecoder().decode(CodexReport.self, from: await run(["codex", "daily"], codexHome: root, zone: HourMath.zone(offset))).daily) }
            }
            for _ in 0..<4 { next() }
            while let (offset, rows) = try await group.next() {
                for row in rows {
                    let hour = HourMath.hour(day: row.date, offset: offset)
                    (tokens[hour], costs[hour]) = (row.totalTokens, row.costUSD)
                }
                next()
            }
        }
        return CodexHours(tokens: HourMath.hourly(tokens, through: now), costs: HourMath.hourly(costs, through: now))
    }
    /// 只重讀 `first` 以後的小時：每個整點起算的總量相減，一小時只要跑一次。
    func codexHours(root: URL, from first: Int, through now: Int) async throws -> CodexHours {
        let totals = try await withThrowingTaskGroup(of: (Int, Int, Double).self) { group in
            for hour in first...max(first, now) {
                let (zone, day) = HourMath.midnight(at: hour)
                group.addTask {
                    let rows = try JSONDecoder().decode(CodexReport.self, from: await run(["codex", "daily", "--since", day], codexHome: root, zone: zone)).daily
                    return (hour, rows.reduce(0) { $0 + $1.totalTokens }, rows.reduce(0) { $0 + $1.costUSD })
                }
            }
            return try await group.reduce(into: [Int: (tokens: Int, cost: Double)]()) { $0[$1.0] = ($1.1, $1.2) }
        }
        return CodexHours(since: totals)
    }

    private struct AgentReport: Decodable {
        struct Agent: Decodable { let agent: String; let totalTokens: Int }
        struct Row: Decodable { let period: String; let agents: [Agent] }
        let daily: [Row]
    }
    private func agents(since day: String?, zone: String) async throws -> [AgentReport.Row] {
        try JSONDecoder().decode(AgentReport.self, from: await run(["daily", "--by-agent"] + (day.map { ["--since", $0] } ?? []), zone: zone, only: Self.hourly)).daily
    }
    /// 每個工具從各整點起算 24 小時的 token 數。
    func dayTotals(offset: Int, since: String?) async throws -> [(tool: String, hour: Int, tokens: Int)] {
        try await agents(since: since, zone: HourMath.zone(offset)).flatMap { row in
            row.agents.map { ($0.agent, HourMath.hour(day: row.period, offset: offset), $0.totalTokens) }
        }
    }
    /// 每個工具從某個整點到現在的 token 數。
    func totals(since hour: Int) async throws -> [String: Int] {
        let (zone, day) = HourMath.midnight(at: hour)
        return try await agents(since: day, zone: zone).flatMap(\.agents).reduce(into: [:]) { if $1.totalTokens > 0 { $0[$1.agent, default: 0] += $1.totalTokens } }
    }
    /// 某個分界之後的全部用量。
    func rows(since boundary: HourSlot.Boundary, claudeRoot: URL? = nil) async throws -> [UsageRow] {
        try Self.decodeSessions(await run(["session", "--since", boundary.day], claudeRoot: claudeRoot, zone: boundary.zone), day: boundary.day)
    }
    /// 某個整點之後，每個工作階段的費用。
    func sessionCosts(since hour: Int) async throws -> [SessionKey: Double] {
        let (zone, day) = HourMath.midnight(at: hour)
        let rows = try Self.decodeSessions(await run(["session", "--since", day], zone: zone), day: day)
        return rows.reduce(into: [:]) { $0[SessionKey(tool: $1.tool, session: $1.session), default: 0] += $1.cost ?? 0 }
    }
    struct SessionKey: Hashable { var tool, session: String }

    // MARK: 解碼

    private struct SessionReport: Decodable {
        struct Metadata: Decodable { let lastActivity: String? }
        struct Model: Decodable {
            let modelName: String
            let inputTokens, outputTokens, cacheCreationTokens, cacheReadTokens: Int
            let cost: Double
            let missingPricing: Bool?
            var tokens: Tokens {
                Tokens(input: inputTokens, output: outputTokens, cacheWrite: cacheCreationTokens, cacheRead: cacheReadTokens)
            }
        }
        struct Session: Decodable {
            let agent, period: String
            let inputTokens, outputTokens, cacheCreationTokens, cacheReadTokens, totalTokens: Int
            let totalCost: Double
            let metadata: Metadata?
            let modelBreakdowns: [Model]
        }
        let session: [Session]
    }

    static func decodeSessions(_ data: Data, day: String) throws -> [UsageRow] {
        try JSONDecoder().decode(SessionReport.self, from: data).session.flatMap { s -> [UsageRow] in
            let last = s.metadata?.lastActivity.flatMap(parseISO)
            var rows = s.modelBreakdowns.map {
                UsageRow(day: day, tool: s.agent, session: s.period, model: $0.modelName, tokens: $0.tokens,
                         cost: $0.missingPricing == true ? nil : $0.cost, lastActivity: last)
            }
            // 有些紀錄沒有標示模型，只出現在 session 合計裡。
            let whole = Tokens(input: s.inputTokens, output: s.outputTokens,
                               cacheWrite: s.cacheCreationTokens, cacheRead: s.cacheReadTokens)
            let rest = whole - rows.reduce(Tokens()) { $0 + $1.tokens }
            if rest.total > 0 {
                let cost = s.totalCost - rows.reduce(0) { $0 + ($1.cost ?? 0) }
                rows.append(UsageRow(day: day, tool: s.agent, session: s.period, model: "未標示",
                                     tokens: rest, cost: max(0, cost), lastActivity: last))
            }
            // OpenCode 的推理 token 只算在 totalTokens，併入 output。
            let reasoning = s.totalTokens - whole.total
            if reasoning > 0, let i = rows.indices.max(by: { rows[$0].tokens.output < rows[$1].tokens.output }) {
                rows[i].tokens.output += reasoning
            }
            return rows
        }
    }

    static func decodeBlocks(_ data: Data, gaps: Bool = false) throws -> [Block] {
        struct Report: Decodable { let blocks: [Block] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom {
            let container = try $0.singleValueContainer()
            guard let date = parseISO(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "date format")
            }
            return date
        }
        return try decoder.decode(Report.self, from: data).blocks.filter { gaps || !$0.isGap }
    }
}
