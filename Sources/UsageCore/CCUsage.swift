import Foundation

/// 內附的 ccusage 原生執行檔。一律離線執行並關閉遙測，因此它不會連網。
struct CCUsage: Sendable {
    let binary: URL
    let config: URL
    let claudeRoot: URL

    func run(_ arguments: [String], background: Bool = true, claudeRoot: URL? = nil, zone: String? = nil, openCode: Bool = true) async throws -> Data {
        // LOG_LEVEL=0 時 stderr 只有一行錯誤，不會塞滿 pipe。
        try await runTool(binary, arguments + ["--json", "--offline", "--timezone", zone ?? TimeZone.current.identifier, "--config", config.path],
                          environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LOG_LEVEL": "0",
                                        "CLAUDE_CONFIG_DIR": (claudeRoot ?? self.claudeRoot).path,
                                        "DO_NOT_TRACK": "1", "CCUSAGE_TELEMETRY_DISABLED": "1"].merging(openCode ? [:] : ["OPENCODE_DATA_DIR": "/var/empty"]) { $1 },
                          background: background)
    }

    func days() async throws -> [String] {
        try Self.decodeDays(await run(["daily"], background: false))
    }
    func rows(day: String, background: Bool) async throws -> [UsageRow] {
        try Self.decodeSessions(await run(["session", "--since", day, "--until", day], background: background), day: day)
    }
    /// 每個帳號的紀錄各自計算。
    func blocks(_ part: ClaudeSplit.Part) async throws -> [Block] {
        try Self.decodeBlocks(await run(["blocks"], claudeRoot: part.root)).map {
            var block = $0
            block.account = part.account
            block.id = "\(part.account ?? "")|\($0.id)"
            return block
        }
    }

    /// 每個工具從各整點起算 24 小時的 token 數。OpenCode 的資料庫太大，另外處理。
    func dayTotals(offset: Int, since: String?) async throws -> [(tool: String, hour: Int, tokens: Int)] {
        struct Report: Decodable {
            struct Agent: Decodable { let agent: String; let totalTokens: Int }
            struct Row: Decodable { let period: String; let agents: [Agent] }
            let daily: [Row]
        }
        let data = try await run(["daily", "--by-agent"] + (since.map { ["--since", $0] } ?? []), zone: HourMath.zone(offset), openCode: false)
        return try JSONDecoder().decode(Report.self, from: data).daily.flatMap { row in
            row.agents.map { ($0.agent, HourMath.hour(day: row.period, offset: offset), $0.totalTokens) }
        }
    }
    /// 某個整點之後，每個工作階段的費用。
    func sessionCosts(since hour: Int) async throws -> [SessionKey: Double] {
        let (zone, day) = HourMath.midnight(at: hour)
        let rows = try Self.decodeSessions(await run(["session", "--since", day], zone: zone), day: day)
        return rows.reduce(into: [:]) { $0[SessionKey(tool: $1.tool, session: $1.session), default: 0] += $1.cost ?? 0 }
    }
    struct SessionKey: Hashable { var tool, session: String }

    // MARK: 解碼

    static func decodeDays(_ data: Data) throws -> [String] {
        struct Report: Decodable { struct Row: Decodable { let period: String }; let daily: [Row] }
        return try JSONDecoder().decode(Report.self, from: data).daily.map(\.period)
    }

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

    static func decodeBlocks(_ data: Data) throws -> [Block] {
        struct Report: Decodable { let blocks: [Block] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom {
            let container = try $0.singleValueContainer()
            guard let date = parseISO(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "日期格式")
            }
            return date
        }
        return try decoder.decode(Report.self, from: data).blocks.filter { !$0.isGap }
    }
}
