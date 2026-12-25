import Foundation

public struct Snapshot: Codable, Sendable {
    var schema = 2
    var engine = ""
    var timeZone = ""
    var lastDay: String?
    /// 自行解析的工具各自上次讀到哪裡。
    var recordsRead: [String: Date]? = [:]
    public internal(set) var rows: [UsageRow] = []
    public internal(set) var blocks: [Block] = []
    public internal(set) var codexLimits: [RateLimit] = []
    public init() {}

    /// 各 Claude 帳號最近一次回應的時間。
    public internal(set) var claudeActivity: [String: Date]? = [:]
    /// 區間已依帳號分開；舊快取沒有這個值，要整份重算。
    var blocksPerAccount: Bool?

    /// 正在使用的帳號：最近一次回應用的那個。
    public var activeClaudeAccount: String? { claudeActivity?.max { $0.value < $1.value }?.key }
    public func currentBlock(at now: Date, account: String?) -> Block? { blocks.last { $0.account == account && $0.isCurrent(at: now) } }

    /// 以「天＋工具」為單位取代。舊紀錄可能被工具清掉而變少，這時保留先前讀到的；
    /// 近 7 天一律採用新值，因為進行中的 session 重新去重後本來就可能變少。
    mutating func merge(day: String, _ incoming: [UsageRow], now: Date = Date()) {
        let isRecent = day >= Day.key(now.addingTimeInterval(-7 * 86_400))
        for (tool, new) in Dictionary(grouping: incoming, by: \.tool) {
            let old = rows.filter { $0.day == day && $0.tool == tool }
            guard isRecent || new.reduce(0, { $0 + $1.tokens.total }) >= old.reduce(0, { $0 + $1.tokens.total }) else { continue }
            rows.removeAll { $0.day == day && $0.tool == tool }
            rows += new
        }
    }
    /// `since` 之後的區間整批換掉，因為歸屬可能晚一點才確定；nil 表示全部重算。
    mutating func merge(blocks incoming: [Block], since: Date?) {
        let kept = since.map { since in blocks.filter { $0.startTime < since } } ?? []
        blocks = (kept.map { var block = $0; block.isActive = false; return block } + incoming.filter { $0.startTime >= since ?? .distantPast })
            .sorted { $0.startTime < $1.startTime }
    }
}

/// 讀取、快取與增量更新。過去的日子只讀一次，之後只重讀最近一次讀取以後的日子。
public actor UsageStore {
    public static let engineVersion = "20.1.4"
    private let directory: URL
    private let engine: CCUsage
    private let pricing: Pricing
    private let archive: ClaudeArchive
    private var routes: RouteLog
    private var snapshot = Snapshot()
    private var cacheURL: URL { directory.appending(path: "usage.json") }

    public init(binary: URL, directory: URL) {
        self.directory = directory
        pricing = Pricing(directory: directory)
        archive = ClaudeArchive(directory: directory)
        routes = RouteLog(directory: directory)
        engine = CCUsage(binary: binary, config: pricing.configURL, claudeRoot: archive.root)
    }

    public func load() -> Snapshot {
        if let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
           saved.schema == snapshot.schema { snapshot = saved }
        return snapshot
    }

    public func refresh(full: Bool = false, progress: @Sendable (Double, Snapshot) -> Void = { _, _ in }) async throws -> Snapshot {
        try pricing.writeConfig(pricing.savedOverrides())
        try archive.update()
        if snapshot.timeZone != TimeZone.current.identifier { snapshot = Snapshot() }
        let today = Day.key(Date())
        let rebuild = full || snapshot.lastDay == nil || snapshot.engine != Self.engineVersion
        if rebuild {
            // 先讀今天和目前區間，其餘由新到舊分批，畫面不必等全部讀完。
            try await read([today], background: false)
            try await readBlocks(all: false)
            snapshot.timeZone = TimeZone.current.identifier
            progress(0, snapshot)
            let days = try await engine.days().reversed()
            for start in stride(from: 0, to: days.count, by: 16) {
                try await read(Array(days.dropFirst(start).prefix(16)), background: false)
                progress(Double(min(start + 16, days.count)) / Double(days.count), snapshot)
            }
        } else {
            try await read(Day.range(from: snapshot.lastDay!, through: today), background: true)
        }

        let unpriced = snapshot.rows.filter { $0.cost == nil && !["vscode", "claude-app"].contains($0.tool) }
        let priced = await pricing.update(missing: Set(unpriced.map(\.model)))
        if !priced.isEmpty {
            try await read(Set(unpriced.filter { priced.contains(Pricing.bareName($0.model)) }.map(\.day)).sorted(), background: true)
        }

        // 必須在定價之後讀，區間費用才會用到同一份價格。
        try await readBlocks(all: rebuild || !priced.isEmpty || snapshot.blocksPerAccount != true)
        readRecords(all: rebuild)
        snapshot.codexLimits = CodexLimits.latest()
        (snapshot.engine, snapshot.timeZone, snapshot.lastDay) = (Self.engineVersion, TimeZone.current.identifier, today)
        try JSONEncoder().encode(snapshot).write(to: cacheURL, options: .atomic)
        return snapshot
    }

    private func read(_ days: [String], background: Bool) async throws {
        let engine = engine
        var results: [(String, [UsageRow])] = []
        try await withThrowingTaskGroup(of: (String, [UsageRow]).self) { group in
            var pending = days.makeIterator()
            func next() { if let day = pending.next() { group.addTask { (day, try await engine.rows(day: day, background: background)) } } }
            for _ in 0..<4 { next() }
            while let result = try await group.next() {
                results.append(result)
                next()
            }
        }
        var known: [String: String] = [:]
        for row in snapshot.rows { if let project = row.project { known[row.tool + row.session] = project } }
        let unknown = Dictionary(grouping: results.flatMap(\.1).filter { known[$0.tool + $0.session] == nil }, by: \.tool)
        for adapter in adapters {
            guard let rows = unknown[adapter.id] else { continue }
            for (session, project) in (adapter is ClaudeCode ? ClaudeCode.projects(for: Set(rows.map(\.session)), in: archive.projects.path)
                                       : adapter.projects(for: Set(rows.map(\.session)))) { known[adapter.id + session] = project }
        }
        for (day, rows) in results {
            snapshot.merge(day: day, rows.map { var row = $0; row.project = known[$0.tool + $0.session]; return row })
        }
    }

    private func readBlocks(all: Bool) async throws {
        // 多讀幾天再只取最近兩天，區間的起點才不會因為前文被截掉而改變。
        let now = Date(), day: TimeInterval = 86_400
        var log = routes
        let routed = try await log.update()
        routes = log
        let attribution = ClaudeAttribution(profiles: Array(ClaudeProfile.all().values), routed: routed)
        let parts = try ClaudeSplit.write(from: archive.projects, to: directory.appending(path: "claude-accounts"),
                                          since: all ? nil : now - 8 * day, attribution: attribution)
        var blocks: [Block] = []
        for part in parts { blocks += try await engine.blocks(part) }
        snapshot.merge(blocks: blocks, since: all ? nil : now - 2 * day)
        if all { snapshot.blocksPerAccount = true }
        for part in parts { if let account = part.account { snapshot.claudeActivity = (snapshot.claudeActivity ?? [:]).merging([account: part.lastActivity]) { max($0, $1) } } }
    }

    private func readRecords(all: Bool) {
        for adapter in adapters {
            let start = Date()
            let rows = adapter.records(modifiedSince: all ? .distantPast : snapshot.recordsRead?[adapter.id] ?? .distantPast)
            let sessions = Set(rows.map(\.session))
            snapshot.rows.removeAll { $0.tool == adapter.id && sessions.contains($0.session) }
            snapshot.rows += rows
            snapshot.recordsRead = (snapshot.recordsRead ?? [:]).merging([adapter.id: start]) { $1 }
        }
    }
}
