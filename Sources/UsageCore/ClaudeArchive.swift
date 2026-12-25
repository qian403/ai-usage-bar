import Foundation

/// Claude Code 紀錄的精簡副本：只留用量欄位，不含任何對話內容。ccusage 讀這份而不是原檔，因為：
/// 1. 同一則回應會被寫進多個 session 檔，其中一份常缺 `requestId`，ccusage 便會重複計算。
///    這裡一律用 message id 當 `requestId`，讓它能跨 session 去重。
/// 2. Claude Code 與其他工具會刪除舊的或暫存的 session，副本能保留已發生的用量。
/// 每個檔案只讀上次之後新增的部分。
struct ClaudeArchive {
    let sources: [URL]
    let root: URL
    var projects: URL { root.appending(path: "projects") }
    private var stateURL: URL { root.appending(path: "offsets.json") }
    private var ownersURL: URL { root.appending(path: "owners.json") }

    init(sources: [String] = ["~/.claude/projects", "~/.config/claude/projects"], directory: URL) {
        self.sources = sources.map { URL(filePath: expand($0)) }
        root = directory.appending(path: "claude")
    }

    func update() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: projects, withIntermediateDirectories: true)
        var offsets = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: stateURL))) ?? [:]
        var owners = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: ownersURL))) ?? [:]
        let before = offsets, ownersBefore = owners
        for source in sources {
            guard let paths = manager.enumerator(atPath: source.path) else { continue }
            for case let relative as String in paths where relative.hasSuffix(".jsonl") {
                let file = source.appending(path: relative)
                let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                // 檔案變小代表被改寫；重讀整份附加上去，重複的由 ccusage 去重。
                let read = offsets[relative] ?? 0, start = read > size ? 0 : read
                guard size > start, let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(start))
                guard let data = try handle.readToEnd(), let end = data.lastIndex(of: UInt8(ascii: "\n")) else { continue }
                let slim = Self.slim(data[...end], owner: &owners[relative])
                if !slim.isEmpty { try append(slim, to: projects.appending(path: relative)) }
                offsets[relative] = start + data.distance(from: data.startIndex, to: end) + 1
            }
        }
        if owners != ownersBefore { try JSONEncoder().encode(owners).write(to: ownersURL, options: .atomic) }
        if offsets != before { try JSONEncoder().encode(offsets).write(to: stateURL, options: .atomic) }
    }

    private func append(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let handle = try? FileHandle(forWritingTo: url) else { return try data.write(to: url) }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// `owner` 是目前這段紀錄的帳號 UUID，跨次讀取要接續。它寫在回應之前的 `session-owner` 裡。
    static func slim(_ data: Data, owner: inout String?) -> Data {
        let marker = Data(#""usage""#.utf8), ownerMarker = Data(#""session-owner""#.utf8), routeMarker = Data(#""api-request-route""#.utf8)
        var output = Data()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if line.count < 1000, line.range(of: ownerMarker) != nil || line.range(of: routeMarker) != nil,
               let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                switch entry["type"] as? String {
                // 用環境變數指定 token 時，這裡記的是變數名稱而不是 UUID。
                case "session-owner": owner = (entry["accountUuid"] as? String).map { UUID(uuidString: $0) == nil ? ClaudeAttribution.gateway : $0 }
                case "api-request-route" where entry["provider"] as? String == "customEndpoint": owner = ClaudeAttribution.gateway
                case "api-request-route" where entry["provider"] as? String == "anthropic" && owner == ClaudeAttribution.gateway: owner = nil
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
