import Foundation

/// Claude Code 紀錄的精簡副本：只留用量欄位，不含任何對話內容。ccusage 讀這份而不是原檔，因為：
/// 1. 同一則回應會被寫進多個 session 檔，其中一份常缺 `requestId`，ccusage 便會重複計算。
///    這裡一律用 message id 當 `requestId`，讓它能跨 session 去重。
/// 2. Claude Code 與其他工具會刪除舊的或暫存的 session，副本能保留已發生的用量。
/// 每個檔案只讀上次之後新增的部分。
struct ClaudeArchive {
    /// 要讀的 `projects` 資料夾，與記錄讀取進度時的前綴。
    let sources: [(folder: URL, prefix: String)]
    let root: URL
    var projects: URL { root.appending(path: "projects") }
    private var stateURL: URL { root.appending(path: "offsets.json") }
    private var ownersURL: URL { root.appending(path: "owners.json") }

    init(sources: [String] = ["~/.claude/projects", "~/.config/claude/projects"], extra: [String] = ClaudeProfile.customFolders().map { $0 + "/projects" }, directory: URL) {
        // 另外的資料夾常把 `projects` 連到同一處，只讀一次；各自獨立時進度分開記。
        var seen: Set<String> = []
        self.sources = (sources.map { (expand($0), "") } + extra.map { ($0, $0 + "/") }).compactMap { path, prefix in
            let folder = URL(filePath: path).resolvingSymlinksInPath()
            return seen.insert(folder.path).inserted ? (folder, prefix) : nil
        }
        root = directory.appending(path: "claude")
    }

    func update() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: projects, withIntermediateDirectories: true)
        var offsets = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: stateURL))) ?? [:]
        var owners = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: ownersURL))) ?? [:]
        let before = offsets, ownersBefore = owners
        for (source, prefix) in sources {
            guard let paths = manager.enumerator(atPath: source.path) else { continue }
            for case let relative as String in paths where relative.hasSuffix(".jsonl") {
                let file = source.appending(path: relative), key = prefix + relative
                let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                // 檔案變小代表被改寫；重讀整份附加上去，重複的由 ccusage 去重。
                let read = offsets[key] ?? 0, start = read > size ? 0 : read
                guard size > start, let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(start))
                guard let data = try handle.readToEnd(), let end = data.lastIndex(of: UInt8(ascii: "\n")) else { continue }
                let slim = Self.slim(data[...end], owner: &owners[key])
                if !slim.isEmpty { try Self.append(slim, to: projects.appending(path: relative)) }
                offsets[key] = start + data.distance(from: data.startIndex, to: end) + 1
            }
        }
        if owners != ownersBefore { try JSONEncoder().encode(owners).write(to: ownersURL, options: .atomic) }
        if offsets != before { try JSONEncoder().encode(offsets).write(to: stateURL, options: .atomic) }
    }

    static func append(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let handle = try? FileHandle(forWritingTo: url) else { return try data.write(to: url) }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// 精簡副本裡不早於 `date` 的行。只看時間欄位，不解 JSON；看不出時間的也留下。副本有上百 MB，所以直接在記憶體上找。
    static func lines(in data: Data, since date: Date) -> [Data] {
        let marker = Array(#""timestamp":""#.utf8), limit = Array(date.formatted(Date.ISO8601FormatStyle()).utf8.prefix(19))
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Data] in
            guard let base = bytes.baseAddress else { return [] }
            func isOld(_ line: UnsafeRawBufferPointer) -> Bool {
                // 欄位依名稱排序，時間在訊息之後，所以先找最後面。字串裡的引號會跳脫，不會誤認。
                let tail = UnsafeRawBufferPointer(rebasing: line.suffix(300))
                guard let found = memmem(tail.baseAddress!, tail.count, marker, marker.count) ?? memmem(line.baseAddress!, line.count, marker, marker.count) else { return false }
                let start = UnsafeRawPointer(found) + marker.count, rest = line.baseAddress! + line.count - start
                guard let quote = memchr(start, 0x22, rest) else { return false }
                let count = UnsafeRawPointer(quote) - start
                // 「2026-12-26T03:04:05.678Z」的寫法固定，前 19 個字就能比先後；其他寫法才解析。
                if count >= 20, start.load(fromByteOffset: count - 1, as: UInt8.self) == UInt8(ascii: "Z"), start.load(fromByteOffset: 10, as: UInt8.self) == UInt8(ascii: "T") {
                    let order = memcmp(start, limit, 19)
                    if order != 0 { return order < 0 }
                }
                return parseISO(String(decoding: UnsafeRawBufferPointer(start: start, count: count), as: UTF8.self)).map { $0 < date } ?? false
            }
            var result: [Data] = [], at = 0
            while at < bytes.count {
                let end = memchr(base + at, 0x0A, bytes.count - at).map { UnsafeRawPointer($0) - base } ?? bytes.count
                if end > at, !isOld(UnsafeRawBufferPointer(start: base + at, count: end - at)) { result.append(data[(data.startIndex + at)..<(data.startIndex + end)]) }
                at = end + 1
            }
            return result
        }
    }

    /// `owner` 是目前這段紀錄的「帳號 UUID」或「帳號 UUID/組織 UUID」，跨次讀取要接續。它寫在回應之前的 `session-owner` 裡。
    static func slim(_ data: Data, owner: inout String?) -> Data {
        let marker = Data(#""usage""#.utf8), ownerMarker = Data(#""session-owner""#.utf8), routeMarker = Data(#""api-request-route""#.utf8)
        var output = Data()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if line.count < 1000, line.range(of: ownerMarker) != nil || line.range(of: routeMarker) != nil,
               let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                switch entry["type"] as? String {
                // 用環境變數指定 token 時，這裡記的是變數名稱而不是 UUID。
                case "session-owner": 
                    owner = (entry["accountUuid"] as? String).map { id in
                        UUID(uuidString: id) == nil ? ClaudeAttribution.gateway : [id, entry["organizationUuid"] as? String].compactMap(\.self).joined(separator: "/")
                    }
                // 閘道可以沿用 Claude 的登入（credential 是 login），那就還是登入的帳號；用另外的 token 才無從得知。
                case "api-request-route" where entry["provider"] as? String == "anthropic" || entry["credential"] as? String == "login":
                    if owner == ClaudeAttribution.gateway { owner = nil }
                case "api-request-route" where entry["provider"] as? String == "customEndpoint": owner = ClaudeAttribution.gateway
                default: break
                }
            }
            guard line.range(of: marker) != nil, let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let message = entry["message"] as? [String: Any], message["usage"] is [String: Any] else { continue }
            var kept = entry.filter { ["type", "timestamp", "sessionId", "version", "cwd", "isSidechain", "costUSD",
                                       "isApiErrorMessage", "forkedFrom", "requestId"].contains($0.key) }
            kept["message"] = message.filter { ["id", "model", "usage", "role", "type"].contains($0.key) }
            if let id = message["id"] as? String { kept["requestId"] = id }
            if let owner { kept["account"] = owner }
            guard let json = try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys, .withoutEscapingSlashes]) else { continue }
            output += json + [UInt8(ascii: "\n")]
        }
        return output
    }
}

/// 只含今天（或最近兩天）的 Claude 紀錄。更新時多半只有今天會變，ccusage 就不必每次讀完全部歷史。
struct ClaudeToday {
    let root: URL
    /// 哪個時區的哪一天。空白代表要從頭來。
    private var day = ""
    /// 有新的紀錄就加一。沒有變就不必再請 ccusage 讀。
    private(set) var revision = 0
    private var read: [String: Int] = [:]
    private var projects: URL { root.appending(path: "projects") }

    init(directory: URL, name: String = "claude-today") { root = directory.appending(path: name) }

    /// 接著上次讀到的地方。換日或剛啟動時從頭來。`first` 是要留的第一天，沒有就只留今天。
    mutating func update(from source: URL, day today: String, since first: String? = nil) throws {
        let manager = FileManager.default, start = Day.date(first ?? today), key = today + TimeZone.current.identifier
        if day != key {
            (day, read, revision) = ("", [:], revision + 1)
            if manager.fileExists(atPath: root.path) { try manager.removeItem(at: root) }
            try manager.createDirectory(at: projects, withIntermediateDirectories: true)
        }
        // 中途失敗就整個重來，不沿用寫到一半的檔案。
        day = ""
        for case let relative as String in manager.enumerator(atPath: source.path)?.allObjects ?? [] where relative.hasSuffix(".jsonl") {
            let file = source.appending(path: relative), values = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), size = values.fileSize ?? 0, before = read[relative] ?? 0
            guard size > before, values.contentModificationDate ?? .distantPast >= start else { continue }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(before))
            guard let data = try handle.readToEnd(), let end = data.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            read[relative] = before + data.distance(from: data.startIndex, to: end) + 1
            let lines = ClaudeArchive.lines(in: data[...end], since: start)
            guard !lines.isEmpty else { continue }
            try ClaudeArchive.append(Data(lines.joined(separator: [UInt8(ascii: "\n")])) + [UInt8(ascii: "\n")], to: projects.appending(path: relative))
            revision += 1
        }
        day = key
    }
}
