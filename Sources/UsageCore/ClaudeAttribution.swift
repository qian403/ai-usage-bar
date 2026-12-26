import Foundation

/// 判斷每一則 Claude 回應用的是哪個帳號。
///
/// 不能用設定資料夾判斷：多個資料夾的 `projects` 可能連到同一處，同一資料夾也可能換過帳號，
/// 請求還可能經過本機閘道改用別的帳號。所以只看逐筆的證據，依序是：
/// 1. 閘道（magpie）的請求紀錄，回應 id 完全對應。沒有安裝就略過。
/// 2. Claude Code 寫在紀錄裡的 `session-owner` 帳號與組織 UUID。
/// 3. 這台 Mac 只登入過一個帳號，而且請求沒有用別的 token 經過閘道。
/// 都沒有就是無法歸屬，不猜。
struct ClaudeAttribution {
    enum Owner: Hashable {
        case account(String)
        case unknown
        /// 閘道把請求轉給了別家供應商，和這一家帳號的額度無關。
        case other
    }

    /// 精簡副本裡代表「經過閘道」的標記。
    static let gateway = "gateway"

    private(set) var profiles: [ClaudeProfile]
    /// 回應 id 對應閘道記錄的帳號；空字串表示不是 Claude。
    var routed: [String: String] = [:]

    init(profiles: [ClaudeProfile], routed: [String: String] = [:]) { (self.profiles, self.routed) = (profiles, routed) }

    func owner(id: String?, recorded: String?) -> Owner {
        if let id, let route = routed[id] { return route.isEmpty ? .other : owner(route: route) }
        guard recorded != Self.gateway else { return .unknown }
        if let recorded {
            // 同一個人在不同組織的帳號 UUID 相同，額度卻是分開的；舊紀錄沒有組織，分不出來就不猜。
            let parts = recorded.split(separator: "/").map(String.init)
            let keys = Set(profiles.filter { $0.accountID == parts[0] && (parts.count < 2 || $0.organizationID == parts[1]) }.map(\.key))
            return keys.count == 1 ? .account(keys.first!) : .unknown
        }
        let known = Set(profiles.flatMap { [$0.accountID].compactMap(\.self) + $0.knownAccountIDs })
        return known.count == 1 ? profiles.first { $0.accountID == known.first }.map { .account($0.key) } ?? .unknown : .unknown
    }

    func owner(route: String) -> Owner { .account(key(route: route)) }

    /// magpie 的寫法是「email」或「email · 組織名稱」。
    private func key(route: String) -> String {
        let parts = route.split(separator: " · ", maxSplits: 1).map(String.init), email = parts[0].lowercased()
        let matches = profiles.filter { $0.email?.lowercased() == email }
        let match = parts.count > 1 ? matches.first { $0.fullOrganization?.lowercased() == parts[1].lowercased() } : nil
        return (match ?? (Set(matches.map(\.key)).count == 1 ? matches.first : nil))?.key
            ?? Account.key(.claude, identity: email, organizationID: nil, fallback: "")
    }

    static func parseRoutes(_ data: Data) -> [String: String] {
        var routes: [String: String] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) { autoreleasepool {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["agent"] as? String == "claude",
                  let id = json["response_id"] as? String else { return }
            if json["provider"] as? String == "claude" {
                if let account = json["providerAccount"] as? String, !account.isEmpty { routes[id] = account }
            } else { routes[id] = "" }
        } }
        return routes
    }
}

/// 閘道紀錄會輪替並壓縮，所以把「回應 id 對應帳號」另外存下來，只讀新增的部分。
struct RouteLog {
    private struct State: Codable { var offset = 0; var archives: Set<String> = []; var routes: [String: String] = [:] }
    private let log: URL, archives: URL, file: URL
    private var state: State

    init(directory: URL, source: String = "~/.config/magpie") {
        log = URL(filePath: expand(source + "/usage.jsonl"))
        archives = URL(filePath: expand(source + "/usage-archive"))
        file = directory.appending(path: "claude-routes.json")
        state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: file))) ?? State()
    }

    mutating func update() async throws -> [String: String] {
        var changed = false
        for name in (try? FileManager.default.contentsOfDirectory(atPath: archives.path)) ?? [] where name.hasSuffix(".gz") && !state.archives.contains(name) {
            let data = try await runTool(URL(filePath: "/usr/bin/gunzip"), ["-c", archives.appending(path: name).path], environment: [:], background: true)
            state.routes.merge(ClaudeAttribution.parseRoutes(data)) { $1 }
            state.archives.insert(name)
            changed = true
        }
        if let handle = try? FileHandle(forReadingFrom: log) {
            defer { try? handle.close() }
            let size = Int((try? handle.seekToEnd()) ?? 0)
            if size < state.offset { state.offset = 0 }
            try handle.seek(toOffset: UInt64(state.offset))
            if size > state.offset, let data = try handle.readToEnd(), let end = data.lastIndex(of: UInt8(ascii: "\n")) {
                state.routes.merge(ClaudeAttribution.parseRoutes(data[...end])) { $1 }
                state.offset += data.distance(from: data.startIndex, to: end) + 1
                changed = true
            }
        }
        if changed { try JSONEncoder().encode(state).write(to: file, options: .atomic) }
        return state.routes
    }
}

/// 把精簡副本依帳號拆成各自的紀錄目錄，讓 ccusage 分別計算 5 小時區間。
struct ClaudeSplit {
    /// `revision` 在內容改變時加一。
    struct Part { var account: String?; var root: URL; var lastActivity: Date; var revision = 0 }

    /// 每個帳號每小時的 token 數。同一則回應可能寫在好幾處，只算最大的那次。
    static func hours(from projects: URL, since hour: Int, attribution: ClaudeAttribution) -> [HourBucket] {
        struct Key: Hashable { var hour: Int; var account: String? }
        var replies: [String: (Key, Int)] = [:]
        let start = Date(timeIntervalSince1970: Double(hour) * 3600)
        for case let relative as String in FileManager.default.enumerator(atPath: projects.path)?.allObjects ?? [] where relative.hasSuffix(".jsonl") {
            let source = projects.appending(path: relative)
            guard modified(source) >= start, let data = try? Data(contentsOf: source) else { continue }
            for line in ClaudeArchive.lines(in: data, since: start) { autoreleasepool {
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let message = json["message"] as? [String: Any],
                      let id = message["id"] as? String, let usage = message["usage"] as? [String: Any],
                      let time = (json["timestamp"] as? String).flatMap(parseISO) else { return }
                let at = Int(time.timeIntervalSince1970 / 3600)
                guard at >= hour else { return }
                let tokens = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
                if let old = replies[id], old.1 >= tokens { return }
                var account: String?
                if case .account(let key) = attribution.owner(id: id, recorded: json["account"] as? String) { account = key }
                replies[id] = (Key(hour: at, account: account), tokens)
            } }
        }
        return replies.values.reduce(into: [Key: Int]()) { $0[$1.0, default: 0] += $1.1 }
            .map { HourBucket(hour: $0.key.hour, tool: "claude", account: $0.key.account, tokens: $0.value) }
    }

    private struct File {
        var read = 0
        /// 各帳號在這個檔案裡最後一次回應的時間。
        var accounts: [String?: Date] = [:]
        /// 閘道還沒有紀錄的回應。紀錄可能晚一點才到，到時帳號會變。
        var unrouted: [String: (recorded: String?, owner: ClaudeAttribution.Owner)] = [:]
    }

    let directory: URL
    /// 在這之前就沒再更新的檔案不處理。
    let since: Date?
    /// 檔案裡早於 `since` 的部分也不要。
    let isTrimmed: Bool
    private var files: [String: File] = [:]
    private var folders: [String?: (index: Int, revision: Int)] = [:]
    private var profiles: [ClaudeProfile]?

    init(directory: URL, since: Date?, isTrimmed: Bool = false) { (self.directory, self.since, self.isTrimmed) = (directory, since, isTrimmed) }

    /// 前文被截掉時，`date` 以後的區間是否仍和有完整前文時相同。區間滿 5 小時或閒置 5 小時就會重新起算，
    /// 所以在 `date` 之前只要有過一次空檔，之後的起點就和前文無關。
    static func isSettled(_ blocks: [Block], since: Date, by date: Date) -> Bool {
        guard let first = blocks.first else { return true }
        return first.startTime >= since + 5 * 3600 || blocks.contains { $0.isGap && $0.endTime <= date }
    }

    /// 只處理上次之後新增的部分。
    mutating func update(from projects: URL, attribution: ClaudeAttribution) throws -> [Part] {
        let manager = FileManager.default
        if profiles != attribution.profiles {
            try? manager.removeItem(at: directory)
            (files, folders, profiles) = ([:], folders.mapValues { ($0.index, $0.revision + 1) }, attribution.profiles)
        }
        for case let relative as String in manager.enumerator(atPath: projects.path)?.allObjects ?? [] where relative.hasSuffix(".jsonl") {
            let source = projects.appending(path: relative), values = try source.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), size = values.fileSize ?? 0
            if let since, values.contentModificationDate ?? .distantPast < since { continue }
            var file = files[relative] ?? File()
            if size < file.read || file.unrouted.contains(where: { attribution.routed[$0.key] != nil && attribution.owner(id: $0.key, recorded: $0.value.recorded) != $0.value.owner }) {
                for account in file.accounts.keys {
                    try manager.removeItem(at: target(relative, account))
                    folders[account]!.revision += 1
                }
                file = File()
            }
            file.unrouted = file.unrouted.filter { attribution.routed[$0.key] == nil }
            if size > file.read { try read(source, relative, into: &file, attribution) }
            files[relative] = file
        }
        var latest: [String?: Date] = [:]
        for file in files.values { latest.merge(file.accounts) { max($0, $1) } }
        return latest.map { Part(account: $0.key, root: root($0.key), lastActivity: $0.value, revision: folders[$0.key]!.revision) }
    }

    private func root(_ account: String?) -> URL { directory.appending(path: "\(folders[account]!.index)") }
    private func target(_ relative: String, _ account: String?) -> URL { root(account).appending(path: "projects/\(relative)") }

    private mutating func read(_ source: URL, _ relative: String, into file: inout File, _ attribution: ClaudeAttribution) throws {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(file.read))
        guard let data = try handle.readToEnd(), let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
        file.read += data.distance(from: data.startIndex, to: end) + 1
        var outputs: [String?: Data] = [:]
        // 逐行釋放 JSON 暫存物件，否則整批處理時記憶體會一直累積。
        for line in ClaudeArchive.lines(in: data[...end], since: isTrimmed ? since ?? .distantPast : .distantPast) { autoreleasepool {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let time = (json["timestamp"] as? String).flatMap(parseISO) else { return }
            let id = (json["message"] as? [String: Any])?["id"] as? String, recorded = json["account"] as? String
            let owner = attribution.owner(id: id, recorded: recorded)
            if let id, attribution.routed[id] == nil { file.unrouted[id] = (recorded, owner) }
            let account: String?
            switch owner {
            case .account(let key): account = key
            case .unknown: account = nil
            case .other: return
            }
            outputs[account, default: Data()].append(contentsOf: line)
            outputs[account]!.append(UInt8(ascii: "\n"))
            file.accounts[account] = max(file.accounts[account] ?? .distantPast, time)
        } }
        for (account, output) in outputs {
            folders[account] = folders[account].map { ($0.index, $0.revision + 1) } ?? (folders.count, 0)
            let target = target(relative, account)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: target) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: output)
            } else { try output.write(to: target) }
        }
    }
}
