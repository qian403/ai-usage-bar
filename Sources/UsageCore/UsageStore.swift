import Foundation

public struct Snapshot: Codable, Equatable, Sendable {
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
    /// Codex 工作階段屬於哪個 ChatGPT 帳號，來自 Codex 自己的紀錄。
    var codexOwners: [String: String]? = [:]
    /// 區間已依帳號分開；舊快取沒有這個值，要整份重算。
    var blocksPerAccount: Bool?
    /// 已含 Codex 的區間；舊快取沒有。
    var hasCodexBlocks: Bool?

    /// 除了讀取進度以外都相同，畫面就不必重算，也不必重新存檔。
    public func hasSameUsage(as other: Snapshot) -> Bool {
        var other = other
        other.recordsRead = recordsRead
        return self == other
    }

    /// 正在使用的帳號：最近一次回應用的那個。
    public var activeClaudeAccount: String? { claudeActivity?.max { $0.value < $1.value }?.key }
    public func currentBlock(at now: Date, account: String?) -> Block? { blocks.last { $0.account == account && $0.isCurrent(at: now) && (account != nil || $0.tool == nil) } }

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
    /// 每個 Codex 帳號上次算出的每小時用量，與當時各紀錄檔的修改時間。
    private var codex: [String?: (files: [String: Date], hours: CodexHours)] = [:]
    private var headers: [URL: CodexAttribution.Thread] = [:]
    private var split: ClaudeSplit?
    private var claudeToday: ClaudeToday
    /// 今天的用量已經算到 `claudeToday` 的哪一版。
    private var claudeRead: Int?
    /// 上次在價格表找過哪些沒有價格的模型。
    private var priceCheck: (models: Set<String>, at: Date)?
    /// 上次存檔的內容。
    private var saved: Snapshot?
    /// 每個 Claude 帳號上次算出的區間。
    private var claude: [String?: (revision: Int, blocks: [Block])] = [:]
    private var snapshot = Snapshot()
    /// 從頭建立到一半失敗時，已經讀好的日子。重試時接著讀，不必整個重來。
    private var rebuilt: Set<String> = []
    /// 上次算好的每小時用量，以及當時那幾天的紀錄。
    private var lastSlots: (window: HourWindow, rows: Set<UsageRow>, slots: [HourSlot])?
    /// 最近一天裡不會再變的小時，依開始時間找。不含自行解析的工具。
    private var settled: [Date: HourSlot] = [:]
    /// 昨天與今天的 Claude 紀錄，看「24 小時」時才建立。
    private var claudeRecent: ClaudeToday
    /// 上次更新的時間。在那之後的 Claude 紀錄可能還沒收進副本。
    private var refreshedAt = Date.distantPast
    private var cacheURL: URL { directory.appending(path: "usage.json") }

    public init(binary: URL, directory: URL) {
        self.directory = directory
        pricing = Pricing(directory: directory)
        archive = ClaudeArchive(directory: directory)
        routes = RouteLog(directory: directory)
        claudeToday = ClaudeToday(directory: directory)
        claudeRecent = ClaudeToday(directory: directory, name: "claude-recent")
        engine = CCUsage(binary: binary, config: pricing.configURL, claudeRoot: archive.root)
    }

    public func load() -> Snapshot {
        if let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
           saved.schema == snapshot.schema { (snapshot, self.saved) = (saved, saved) }
        return snapshot
    }

    /// `tools` 是紀錄有變動的工具，其他的沿用上次讀到的；nil 是全部重讀。
    public func refresh(full: Bool = false, tools: Set<String>? = nil, progress: @Sendable (Double, Snapshot) -> Void = { _, _ in }) async throws -> Snapshot {
        try pricing.writeConfig(pricing.savedOverrides())
        let startedAt = Date()
        if tools?.contains("claude") ?? true { try archive.update() }
        refreshedAt = startedAt
        if snapshot.timeZone != TimeZone.current.identifier { (snapshot, rebuilt) = (Snapshot(), []) }
        if full { rebuilt = [] }
        let today = Day.key(Date())
        let rebuild = full || snapshot.lastDay == nil || snapshot.engine != Self.engineVersion
        if rebuild {
            // 先讀今天和目前區間，其餘由新到舊分批，畫面不必等全部讀完。
            try await read([today], background: false)
            try await readBlocks(all: false)
            snapshot.timeZone = TimeZone.current.identifier
            progress(0, snapshot)
            let activity = try await engine.activity()
            var days = activity.keys.filter { !rebuilt.contains($0) }.sorted(by: >)
            // 最近一週先出來，之後每批多一點。
            while !days.isEmpty {
                let batch = Array(days.prefix(days.count == activity.count ? 7 : 16))
                try await read(batch, only: activity, background: false)
                days.removeFirst(batch.count)
                progress(1 - Double(days.count) / Double(activity.count), snapshot)
            }
        } else if snapshot.lastDay == today, let tools {
            // 紀錄檔有變動不代表有新的用量，例如只多了使用者的訊息。
            if tools.contains("claude") { try claudeToday.update(from: archive.projects, day: today) }
            let revision = claudeToday.revision, isUnchanged = claudeRead == revision
            if let readable = CCUsage.readable(isUnchanged ? tools.subtracting(["claude"]) : tools) {
                try await read([today], only: [today: readable], claudeRoot: claudeToday.root, background: true)
            }
            if tools.contains("claude") { claudeRead = revision }
        } else {
            try await read(Day.range(from: snapshot.lastDay!, through: today), background: true)
        }

        let unpriced = snapshot.rows.filter { $0.cost == nil && !["vscode", "claude-app"].contains($0.tool) }
        let models = Set(unpriced.map(\.model))
        // 價格表有好幾 MB，同樣的模型一小時內查過就不再查。
        let isChecked = !rebuild && priceCheck.map { $0.models == models && Date().timeIntervalSince($0.at) < 3600 } ?? false
        let priced = isChecked ? [] : await pricing.update(missing: models)
        priceCheck = isChecked ? priceCheck : (models, Date())
        if !priced.isEmpty {
            (claude, codex, lastSlots, settled) = ([:], [:], nil, [:])
            try await read(Set(unpriced.filter { priced.contains(Pricing.bareName($0.model)) }.map(\.day)).sorted(), background: true)
        }

        // 必須在定價之後讀，區間費用才會用到同一份價格。
        try await readBlocks(all: rebuild || !priced.isEmpty || snapshot.blocksPerAccount != true || snapshot.hasCodexBlocks != true, tools: tools)
        readRecords(all: rebuild, tools: rebuild ? nil : tools)
        if rebuild || tools?.contains("codex") ?? true {
            snapshot.codexLimits = CodexLimits.latest(.load(files: [:], headers: &headers))
            snapshot.codexOwners = sqliteRows(expand("~/.codex/state_5.sqlite"), "select rollout_path, creator_account_id from threads where creator_account_id is not null")
                .reduce(into: [:]) { $0[Codex.stem($1[0])] = $1[1] }
        }
        (snapshot.engine, snapshot.timeZone, snapshot.lastDay) = (Self.engineVersion, TimeZone.current.identifier, today)
        if saved.map(snapshot.hasSameUsage) != true {
            try JSONEncoder().encode(snapshot).write(to: cacheURL, options: .atomic)
            saved = snapshot
        }
        rebuilt = []
        return snapshot
    }

    /// `only` 是每一天要讀哪些工具，沒列出的日子全部讀。有一天失敗時，其他已經讀完的仍會留下。
    /// `claudeRoot` 是只含這幾天的 Claude 紀錄，省得讀完全部。
    private func read(_ days: [String], only: [String: Set<String>] = [:], claudeRoot: URL? = nil, background: Bool) async throws {
        let engine = engine
        var results: [(String, [UsageRow])] = [], failure: (any Error)?
        await withThrowingTaskGroup(of: (String, [UsageRow]).self) { group in
            var pending = days.makeIterator()
            func next() { if let day = pending.next() { group.addTask { (day, try await engine.rows(day: day, only: only[day], claudeRoot: claudeRoot, background: background)) } } }
            for _ in 0..<4 { next() }
            while let result = await group.nextResult() {
                switch result {
                case .success(let rows): results.append(rows); if failure == nil { next() }
                case .failure(let error): failure = failure ?? error
                }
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
        // 今天還會再增加，不算讀完。
        let today = Day.key(Date())
        rebuilt.formUnion(results.map(\.0).filter { $0 < today })
        if let failure { throw failure }
    }

    private func readBlocks(all: Bool, tools: Set<String>? = nil) async throws {
        // 多讀幾天再只取最近兩天，區間的起點才不會因為前文被截掉而改變。
        let now = Date(), day: TimeInterval = 86_400, since = all ? nil : Calendar.current.startOfDay(for: now) - 8 * day
        if all || split == nil || tools?.contains("claude") ?? true, try await !readClaudeBlocks(since: since, settledBy: now - 2 * day) {
            // 連續用了好幾天都沒有空檔，區間的起點要看更早的紀錄。
            split = ClaudeSplit(directory: directory.appending(path: "claude-accounts"), since: since)
            claude = [:]
            _ = try await readClaudeBlocks(since: since, settledBy: nil)
        }
        if all || codex.isEmpty || tools?.contains("codex") ?? true { try await readCodexHours(since: since) }
        let blocks = claude.values.flatMap(\.blocks).filter { !$0.isGap }.map { var block = $0; block.isActive = block.isActive && block.endTime > now; return block }
            + codex.flatMap { CodexSplit.blocks(tokens: $0.value.hours.tokens, costs: $0.value.hours.costs, account: $0.key, at: now) }
        snapshot.merge(blocks: blocks, since: all ? nil : now - 2 * day)
        if all { (snapshot.blocksPerAccount, snapshot.hasCodexBlocks) = (true, true) }
    }

    /// 只讀 `since` 以後的紀錄。結果可能因為缺少前文而不同時回傳 false。
    private func readClaudeBlocks(since: Date?, settledBy date: Date?) async throws -> Bool {
        let attribution = try await attribution()
        // 中途失敗就整個重來，不沿用寫到一半的檔案。每天也重來一次，超過期限的才會清掉。
        var split = split.flatMap { $0.since == since && since != nil ? $0 : nil } ?? {
            claude = [:]
            return ClaudeSplit(directory: directory.appending(path: "claude-accounts"), since: since, isTrimmed: since != nil)
        }()
        self.split = nil
        let parts = try split.update(from: archive.projects, attribution: attribution)
        claude = claude.filter { item in parts.contains { $0.account == item.key } }
        for part in parts where claude[part.account]?.revision != part.revision { claude[part.account] = (part.revision, try await engine.blocks(part)) }
        self.split = split
        if let since, let date, split.isTrimmed, !claude.values.allSatisfy({ ClaudeSplit.isSettled($0.blocks, since: since, by: date) }) { return false }
        for part in parts { if let account = part.account { snapshot.claudeActivity = (snapshot.claudeActivity ?? [:]).merging([account: part.lastActivity]) { max($0, $1) } } }
        return true
    }

    private func readCodexHours(since: Date?) async throws {
        let files = CodexAttribution.files()
        let parts = CodexSplit.parts(files, since: since, attribution: .load(files: files, headers: &headers)), root = directory.appending(path: "codex-accounts")
        try? FileManager.default.removeItem(at: root)
        codex = codex.filter { item in parts.contains { $0.account == item.key } }
        let now = Int(Date().timeIntervalSince1970 / 3600)
        for (index, part) in parts.enumerated() {
            let dates = Dictionary(uniqueKeysWithValues: part.files.map { (Codex.stem($0.path), modified($0)) }), old = codex[part.account]
            // 多留一小時，寫入比回應晚的才不會漏。
            let changed = old.map { CodexSplit.changed(from: $0.files, to: dates, since: since) } ?? .distantPast, first = Int((max(changed, .init(timeIntervalSince1970: 0)).timeIntervalSince1970 / 3600)) - 1
            if changed == .distantFuture { continue }
            let folder = root.appending(path: "\(index)")
            try CodexSplit.link(part, to: folder)
            let hours = if let old, now - first < 8 { old.hours.replacing(from: first, with: try await engine.codexHours(root: folder, from: first, through: now)) }
                else { try await engine.codexHours(root: folder, through: now) }
            codex[part.account] = (dates, hours)
        }
    }

    private func attribution() async throws -> ClaudeAttribution {
        var log = routes
        let routed = try await log.update()
        routes = log
        // 順序固定，才看得出帳號有沒有變。
        return ClaudeAttribution(profiles: ClaudeProfile.all().sorted { $0.key < $1.key }.map(\.value), routed: routed)
    }

    // MARK: 時段

    private struct Hours: Codable { var through: Int; var buckets: [HourBucket] }

    /// 每小時的用量是不是已經讀過全部歷史。
    public var hasHours: Bool { FileManager.default.fileExists(atPath: directory.appending(path: "hours.json").path) }

    /// 上次存下的每小時用量，不更新。
    public func savedHours() -> [HourBucket] { readHours()?.buckets ?? [] }
    private func readHours() -> Hours? {
        (try? Data(contentsOf: directory.appending(path: "hours.json"))).flatMap { try? JSONDecoder().decode(Hours.self, from: $0) }
    }

    /// 只補上次之後的小時。對不起來或隔太久時回傳 nil，由呼叫端重讀最近一天。
    private func extend(_ saved: Hours, from start: Int, through now: Int) async throws -> [HourBucket]? {
        let old = saved.buckets.filter { $0.hour >= start && !["claude", "opencode"].contains($0.tool) }, engine = engine
        var total = try await engine.totals(since: start)
        // 沒有新的用量，跑一次就知道。
        if let same = HourMath.extend(old, from: now + 1, since: [:], total: total) { return same }
        // 上次讀的那個小時還沒過完，再往前多留一小時給寫入比回應晚的。
        let first = max(start, saved.through - 1)
        guard now - first < HourMath.offsets.count - 2 else { return nil }
        let since = try await withThrowingTaskGroup(of: (Int, [String: Int]).self) { group in
            var pending = (first...max(first, now)).makeIterator()
            func next() { if let hour = pending.next() { group.addTask { (hour, try await engine.totals(since: hour)) } } }
            for _ in 0..<4 { next() }
            var result: [Int: [String: Int]] = [:]
            while let (hour, tools) = try await group.next() { result[hour] = tools; next() }
            return result
        }
        if let new = HourMath.extend(old, from: first, since: since, total: total) { return new }
        // 可能只是讀的途中又有新的紀錄，總量再讀一次。
        total = try await engine.totals(since: start)
        return HourMath.extend(old, from: first, since: since, total: total)
    }

    /// 每小時的用量。第一次讀全部歷史，之後只補上次以後的。
    public func hours(partial: @Sendable ([HourBucket]) -> Void = { _ in }) async throws -> [HourBucket] {
        let file = directory.appending(path: "hours.json"), now = Int(Date().timeIntervalSince1970 / 3600)
        let saved = readHours()
        if let saved { partial(saved.buckets) }
        // 多往前讀一天，結果才不受各時區起點不同的影響。
        let start = saved.map { $0.through - 24 } ?? 0
        let since = saved == nil ? nil : Day.key(Date(timeIntervalSince1970: Double(start - 48) * 3600), TimeZone(identifier: "UTC")!)
        let engine = engine
        var fresh: [HourBucket]
        if let saved, let extended = try await extend(saved, from: start, through: now) { fresh = extended } else {
            var totals: [String: [Int: Int]] = [:]
            try await withThrowingTaskGroup(of: [(tool: String, hour: Int, tokens: Int)].self) { group in
                var pending = HourMath.offsets.makeIterator()
                func next() { if let offset = pending.next() { group.addTask { try await engine.dayTotals(offset: offset, since: since) } } }
                for _ in 0..<4 { next() }
                while let rows = try await group.next() {
                    for row in rows { totals[row.tool, default: [:]][row.hour] = row.tokens }
                    next()
                }
            }
            fresh = totals.flatMap { tool, starting in
                HourMath.hourly(starting, through: now).map { HourBucket(hour: $0.key, tool: tool, tokens: $0.value) }
            }
        }
        fresh += ClaudeSplit.hours(from: archive.projects, since: start, attribution: try await attribution())
        let kept = (saved?.buckets ?? []).filter { $0.hour < start }
        // OpenCode 第一次要讀好幾 GB，先把其他工具的給畫面。
        partial(kept + fresh.filter { $0.hour >= start })
        // 資料庫裡 fork 出來的工作階段含有複製的歷史，所以按當天的實際總量縮放。
        let byDay = Dictionary(snapshot.rows.filter { $0.tool == "opencode" }.map { ($0.day, $0.tokens.total) }) { $0 + $1 }
        for (day, hours) in Dictionary(grouping: OpenCode.hourly(since: start), by: { Day.key(Date(timeIntervalSince1970: Double($0.key) * 3600)) }) {
            let raw = hours.reduce(0) { $0 + $1.value }
            guard let total = byDay[day], raw > 0 else { continue }
            fresh += hours.map { HourBucket(hour: $0.key, tool: "opencode", tokens: Int(Double($0.value) * Double(total) / Double(raw))) }
        }
        let buckets = kept + fresh.filter { $0.hour >= start }
        try JSONEncoder().encode(Hours(through: now, buckets: buckets)).write(to: file, options: .atomic)
        return buckets
    }

    /// 一段時間裡每小時的用量，含費用與 token 種類。紀錄沒變就沿用上次的結果，不跑 ccusage。
    public func hours(of window: HourWindow, at now: Date = Date()) async throws -> [HourSlot] {
        let boundaries = window.boundaries(at: now), start = boundaries[0].date, today = Day.key(now), engine = engine
        let isRolling = window == .last24Hours, isLive = isRolling || window == .day(today), first = Day.key(start)
        let rows = Set(snapshot.rows.filter { $0.day >= first && $0.day <= (isRolling ? today : first) })
        guard !rows.isEmpty else { return [] }
        if let lastSlots, lastSlots.window == window, lastSlots.rows.filter({ $0.day >= first }) == rows { return lastSlots.slots.filter { $0.start >= start } }
        var claudeRoot: URL?
        if isRolling {
            // 從昨天 0 點留起，同一天裡視窗往後移也不必重來。
            try claudeRecent.update(from: archive.projects, day: today, since: Day.key(Day.date(today) - 43_200))
            claudeRoot = claudeRecent.root
        } else if isLive {
            try claudeToday.update(from: archive.projects, day: today)
            claudeRoot = claudeToday.root
        }
        // 過去的小時不會再變。「今日」和「24 小時」共用，換著看不必重讀。
        let kept = isLive ? settled : [:], readAt = min(now, refreshedAt)
        var since: [Int: [UsageRow]] = [:]
        try await withThrowingTaskGroup(of: (Int, [UsageRow]).self) { group in
            var pending = HourSlot.unread(boundaries, kept: kept, at: now).makeIterator()
            func next() { if let index = pending.next() { group.addTask { [claudeRoot] in (index, try await engine.rows(since: boundaries[index], claudeRoot: claudeRoot)) } } }
            for _ in 0..<4 { next() }
            while let (index, rows) = try await group.next() {
                try Task.checkCancellation()
                since[index] = rows
                next()
            }
        }
        var slots = HourSlot.slots(boundaries, since: since, kept: kept)
        if isLive {
            // 多留一小時，寫入比回應晚的才不會漏。
            settled = settled.merging(slots.map { ($0.start, $0) }) { $1 }.filter { $0.value.end <= readAt - 3600 && $0.key >= now - 26 * 3600 }
        }
        // 自行解析的工具有每則回應的時間，直接分到各小時。
        let records = adapters.flatMap { adapter in
            adapter.records(modifiedSince: start) { time in slots.firstIndex { $0.start <= time && time < $0.end }.map(String.init) ?? "" }
        }
        for var row in records {
            guard let index = Int(row.day) else { continue }
            row.day = Day.key(slots[index].start)
            slots[index].rows.append(row)
        }
        let projects = Dictionary(rows.map { ($0.tool + $0.session, $0.project) }) { $0 ?? $1 }
        for index in slots.indices {
            for row in slots[index].rows.indices where slots[index].rows[row].project == nil {
                slots[index].rows[row].project = projects[slots[index].rows[row].tool + slots[index].rows[row].session] ?? nil
            }
        }
        lastSlots = (window, rows, slots)
        return slots
    }

    // MARK: 異常消耗

    /// 這個小時消耗異常的工作階段。第一次要建立基準，約需十幾秒。
    public func spikes() async throws -> [Spike] {
        let file = directory.appending(path: "spike-baseline.json"), now = Int(Date().timeIntervalSince1970 / 3600)
        var baseline = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SpikeBaseline.self, from: $0) } ?? SpikeBaseline()
        let first = max(baseline.through ?? 0, now - SpikeBaseline.days * 24)
        let engine = engine
        var costs: [Int: [CCUsage.SessionKey: Double]] = [:]
        try await withThrowingTaskGroup(of: (Int, [CCUsage.SessionKey: Double]).self) { group in
            var pending = (first...now).makeIterator()
            func next() { if let hour = pending.next() { group.addTask { (hour, try await engine.sessionCosts(since: hour)) } } }
            for _ in 0..<4 { next() }
            while let (hour, sessions) = try await group.next() { costs[hour] = sessions; next() }
        }
        if first < now {
            for hour in first..<now {
                for (key, total) in costs[hour] ?? [:] {
                    let cost = total - (costs[hour + 1]?[key] ?? 0)
                    if cost > 0.005 { baseline.samples.append(.init(hour: hour, tool: key.tool, cost: cost)) }
                }
            }
            baseline.through = now
            baseline.prune(before: now - SpikeBaseline.days * 24)
            try JSONEncoder().encode(baseline).write(to: file, options: .atomic)
        }
        return (costs[now] ?? [:]).compactMap { key, cost in
            guard let limit = baseline.limit(for: key.tool), cost > limit.threshold else { return nil }
            return Spike(tool: key.tool, session: key.session, project: snapshot.rows.first { $0.tool == key.tool && $0.session == key.session }?.project,
                         cost: cost, typical: limit.typical)
        }
    }

    private func readRecords(all: Bool, tools: Set<String>?) {
        for adapter in adapters where tools?.contains(adapter.id) ?? true {
            let start = Date()
            let rows = adapter.records(modifiedSince: all ? .distantPast : snapshot.recordsRead?[adapter.id] ?? .distantPast) { Day.key($0) }
            let sessions = Set(rows.map(\.session))
            snapshot.rows.removeAll { $0.tool == adapter.id && sessions.contains($0.session) }
            snapshot.rows += rows
            snapshot.recordsRead = (snapshot.recordsRead ?? [:]).merging([adapter.id: start]) { $1 }
        }
    }
}
