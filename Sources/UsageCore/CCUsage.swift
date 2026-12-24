import Foundation

/// 內附的 ccusage 原生執行檔。一律離線執行並關閉遙測，因此它不會連網。
struct CCUsage: Sendable {
    let binary: URL
    let config: URL
    let claudeRoot: URL

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { "ccusage：\(message)" }
    }

    func run(_ arguments: [String], background: Bool = true) async throws -> Data {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments + ["--json", "--offline", "--timezone", TimeZone.current.identifier,
                                         "--config", config.path]
        // 不繼承 shell 變數，從終端機或 Finder 啟動的結果才會一致。
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LOG_LEVEL": "0",
                               "CLAUDE_CONFIG_DIR": claudeRoot.path,
                               "DO_NOT_TRACK": "1", "CCUSAGE_TELEMETRY_DISABLED": "1"]
        process.qualityOfService = background ? .utility : .userInitiated
        // LOG_LEVEL=0 時 stderr 只有一行錯誤，不會塞滿 pipe。
        let errors = Pipe()
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        // waitUntilExit 在 GCD 執行緒上並行使用會漏掉結束通知而卡死。
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                exited.wait()
                if process.terminationStatus == 0 { continuation.resume(returning: data) }
                else {
                    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(throwing: Failure(message: message.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
    }

    func days() async throws -> [String] {
        try Self.decodeDays(await run(["daily"], background: false))
    }
    func rows(day: String, background: Bool) async throws -> [UsageRow] {
        try Self.decodeSessions(await run(["session", "--since", day, "--until", day], background: background), day: day)
    }
    func blocks(recent: Bool) async throws -> [Block] {
        try Self.decodeBlocks(await run(["blocks"] + (recent ? ["--recent"] : [])))
    }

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
