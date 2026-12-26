import Foundation

/// 每個工具一個 adapter。token 由 `UsageStore` 透過 ccusage 或 `records` 取得，
/// adapter 負責說明資料在哪、session 屬於哪個專案、沒有 token 時還能確定什麼。
public protocol ToolAdapter: Sendable {
    var id: String { get }
    var name: String { get }
    /// 存在任何一個就視為有安裝。
    var homes: [String] { get }
    /// 有變動就重新讀取的位置。
    var watched: [String] { get }
    func projects(for sessions: Set<String>) -> [String: String]
    /// ccusage 不支援的工具自行解析。
    func records(modifiedSince: Date, key: (Date) -> String) -> [UsageRow]
    func inventory() -> String?
}

public extension ToolAdapter {
    var watched: [String] { [] }
    func projects(for sessions: Set<String>) -> [String: String] { [:] }
    func records(modifiedSince: Date, key: (Date) -> String) -> [UsageRow] { [] }
    func inventory() -> String? { nil }
    var isInstalled: Bool { homes.contains { FileManager.default.fileExists(atPath: expand($0)) } }
}

func expand(_ path: String) -> String { path.hasPrefix("~") ? NSHomeDirectory() + path.dropFirst() : path }

func files(in root: String, extension ext: String) -> [URL] {
    guard let items = FileManager.default.enumerator(at: URL(filePath: expand(root)),
                                                     includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
    return items.compactMap { $0 as? URL }.filter { $0.pathExtension == ext }
}
func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
}

public let adapters: [any ToolAdapter] = [
    ClaudeCode(), Codex(), OpenCode(), PiFamily.omp, Kilo(), Antigravity(), VSCodeChat(), PiFamily.pi,
    Simple(id: "gemini", name: "Gemini CLI", homes: ["~/.gemini/tmp"], watched: ["~/.gemini/tmp"]),
    Simple(id: "copilot", name: "GitHub Copilot CLI", homes: ["~/.copilot"], watched: ["~/.copilot/session-state"]),
    Simple(id: "grok", name: "Grok", homes: ["~/.grok"], watched: ["~/.grok/sessions"]),
    Simple(id: "zcode", name: "ZCode", homes: ["~/.zcode", "~/Library/Application Support/ai.z.zcode"], watched: ["~/.zcode"]),
    Counted(id: "cursor", name: "Cursor", homes: ["~/.cursor"],
            database: "~/Library/Application Support/Cursor/User/globalStorage/state.vscdb",
            sql: "select count(*) from cursorDiskKV where key like 'composerData:%'"),
    Counted(id: "ollama", name: "Ollama", homes: ["~/.ollama"],
            database: "~/Library/Application Support/Ollama/db.sqlite", sql: "select count(*) from chats"),
    Windsurf(),
    Simple(id: "continue", name: "Continue", homes: ["~/.continue"]),
    ClaudeDesktop(),
    Simple(id: "chatgpt", name: "ChatGPT", homes: ["/Applications/ChatGPT.app"]),
]

public func toolName(_ id: String) -> String { adapters.first { $0.id == id }.map { loc($0.name) } ?? id.capitalized }

struct Simple: ToolAdapter {
    let id, name: String
    let homes: [String]
    var watched: [String] = []
}

struct Counted: ToolAdapter {
    let id, name: String
    let homes: [String]
    let database, sql: String
    func inventory() -> String? { sqliteRows(expand(database), sql).first?.first.map { loc("%@ conversations", $0) } }
}

struct Windsurf: ToolAdapter {
    let id = "windsurf", name = "Windsurf", homes = ["~/.codeium/windsurf"]
    func inventory() -> String? { loc("%@ conversations", "\(files(in: "~/.codeium/windsurf/cascade", extension: "pb").count)") }
}

struct ClaudeCode: ToolAdapter {
    let id = "claude", name = "Claude Code", homes = ["~/.claude/projects", "~/.config/claude/projects"] + ClaudeProfile.customFolders().map { $0 + "/projects" }
    var watched: [String] { homes + ["~/.config/magpie/usage.jsonl"] }
    static func projects(for sessions: Set<String>, in root: String) -> [String: String] {
        let manager = FileManager.default
        var result: [String: String] = [:]
        for folder in (try? manager.contentsOfDirectory(atPath: root)) ?? [] {
            for file in (try? manager.contentsOfDirectory(atPath: "\(root)/\(folder)")) ?? [] where file.hasSuffix(".jsonl") {
                let session = String(file.dropLast(6))
                if sessions.contains(session) { result[session] = firstCWD(URL(filePath: "\(root)/\(folder)/\(file)")) }
            }
        }
        return result
    }
}

/// Claude 桌面版的本機工作階段紀錄（`audit.jsonl`）。一般聊天的用量只在伺服器上。
struct ClaudeDesktop: ToolAdapter {
    let id = "claude-app", name = locKey("Claude Desktop"), homes = ["/Applications/Claude.app"]
    let watched = ["~/Library/Application Support/Claude/local-agent-mode-sessions",
                   "~/Library/Application Support/Claude-3p/local-agent-mode-sessions"]
    func records(modifiedSince: Date, key: (Date) -> String) -> [UsageRow] {
        watched.flatMap { files(in: $0, extension: "jsonl") }
            .filter { $0.lastPathComponent == "audit.jsonl" && modified($0) > modifiedSince }
            .flatMap { url in (try? Data(contentsOf: url)).map { Self.parse($0, session: url.deletingLastPathComponent().lastPathComponent, key: key) } ?? [] }
    }

    static func parse(_ data: Data, session: String, key: (Date) -> String = { Day.key($0) }) -> [UsageRow] {
        // 同一則回應會寫好幾行，只算最後一行。
        var responses: [String: (Date, String, Tokens)] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["type"] as? String == "assistant",
                  let message = json["message"] as? [String: Any], let id = message["id"] as? String, let usage = message["usage"] as? [String: Any],
                  let time = ((json["timestamp"] ?? json["_audit_timestamp"]) as? String).flatMap(parseISO) else { continue }
            func count(_ key: String) -> Int { usage[key] as? Int ?? 0 }
            responses[id] = (time, message["model"] as? String ?? "未標示",
                             Tokens(input: count("input_tokens"), output: count("output_tokens"),
                                    cacheWrite: count("cache_creation_input_tokens"), cacheRead: count("cache_read_input_tokens")))
        }
        var rows: [String: UsageRow] = [:]
        for (time, model, tokens) in responses.values {
            let day = key(time)
            var row = rows["\(day)|\(model)"] ?? UsageRow(day: day, tool: "claude-app", session: session, model: model, tokens: Tokens(), cost: nil)
            row.tokens = row.tokens + tokens
            row.lastActivity = max(row.lastActivity ?? time, time)
            rows["\(day)|\(model)"] = row
        }
        return Array(rows.values)
    }
}

/// 只讀檔案開頭，找第一個 `cwd` 欄位。
func firstCWD(_ url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 1 << 20) else { return nil }
    for line in data.split(separator: UInt8(ascii: "\n")).prefix(200) {
        if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
           let cwd = (json["cwd"] ?? (json["payload"] as? [String: Any])?["cwd"]) as? String { return cwd }
    }
    return nil
}

struct Codex: ToolAdapter {
    let id = "codex", name = "Codex", homes = ["~/.codex"], watched = ["~/.codex/sessions", "~/.codex/archived_sessions"]
    func projects(for sessions: Set<String>) -> [String: String] {
        var byFile: [String: String] = [:]
        for row in sqliteRows(expand("~/.codex/state_5.sqlite"), "select rollout_path, cwd from threads") {
            byFile[Self.stem(row[0])] = row[1]
        }
        return sessions.reduce(into: [:]) { out, session in
            out[session] = byFile[Self.stem(session)]
                ?? firstCWD(URL(filePath: expand("~/.codex/sessions/\(session).jsonl")))
        }
    }
    static func stem(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return [".jsonl", ".jsonl.zst"].first(where: name.hasSuffix).map { String(name.dropLast($0.count)) } ?? name
    }
}

extension OpenCode {
    static let database = expand("~/.local/share/opencode/opencode.db")
    /// 新表在前。升級時舊紀錄不一定全部搬過去，所以兩個表都要看。
    private static let tables = [(name: "session_message", replies: "type in ('assistant','compaction')"), (name: "message", replies: "json_extract(data,'$.role')='assistant'")]

    private static func day(_ hour: Int) -> String { Day.key(Date(timeIntervalSince1970: Double(hour) * 3600)) }
    /// 有訊息的小時，只用得到索引，很快。
    private static func activeHours(_ table: String, since hour: Int, in path: String) -> [Int] {
        sqliteRows(path, "select distinct time_created/3600000 from \(table) where time_created >= \(hour * 3_600_000)").compactMap { Int($0[0]) }
    }
    static func days(in path: String = database) -> Set<String> {
        Set(tables.flatMap { activeHours($0.name, since: 0, in: path) }.map(day))
    }
    /// 每小時的 token 數，直接問資料庫。舊表只補新表沒有的日子。
    static func hourly(since hour: Int, in path: String = database) -> [Int: Int] {
        let sum = ["input", "output", "reasoning", "cache.read", "cache.write"].map { "coalesce(json_extract(data,'$.tokens.\($0)'),0)" }.joined(separator: "+")
        var result: [Int: Int] = [:]
        for table in tables {
            let covered = Set(result.keys.map(day)), missing = activeHours(table.name, since: hour, in: path).filter { !covered.contains(day($0)) }
            guard let first = missing.min(), let last = missing.max() else { continue }
            for row in sqliteRows(path, "select time_created/3600000, sum(\(sum)) from \(table.name) where time_created >= \(first * 3_600_000) and time_created < \((last + 1) * 3_600_000) and \(table.replies) group by 1") {
                if let hour = Int(row[0]), let tokens = Int(row[1]), tokens > 0, !covered.contains(day(hour)) { result[hour] = tokens }
            }
        }
        return result
    }
}

struct OpenCode: ToolAdapter {
    let id = "opencode", name = "OpenCode", homes = ["~/.local/share/opencode"], watched = ["~/.local/share/opencode"]
    func projects(for sessions: Set<String>) -> [String: String] {
        directories(Self.database, "session").merging(directories(Self.database, "session_v2")) { $1 }
    }
}
struct Kilo: ToolAdapter {
    let id = "kilo", name = "Kilo", homes = ["~/.local/share/kilo"], watched = ["~/.local/share/kilo"]
    func projects(for sessions: Set<String>) -> [String: String] {
        directories(expand("~/.local/share/kilo/kilo.db"), "session")
    }
}
private func directories(_ database: String, _ table: String) -> [String: String] {
    sqliteRows(database, "select id, directory from \(table)").reduce(into: [:]) { $0[$1[0]] = $1[1] }
}

/// pi 與 oh-my-pi 使用同一種紀錄格式。
struct PiFamily: ToolAdapter {
    let id, name, root: String
    var homes: [String] { [root] }
    var watched: [String] { [root] }
    static let pi = PiFamily(id: "pi", name: "pi", root: "~/.pi/agent/sessions")
    static let omp = PiFamily(id: "omp", name: "oh-my-pi", root: "~/.omp/agent/sessions")
    func projects(for sessions: Set<String>) -> [String: String] {
        files(in: root, extension: "jsonl").reduce(into: [:]) { out, url in
            let stem = url.deletingPathExtension().lastPathComponent
            let session = stem.split(separator: "_").last.map(String.init) ?? stem
            if sessions.contains(session) { out[session] = firstCWD(url) }
        }
    }
}

struct Antigravity: ToolAdapter {
    let id = "antigravity", name = "Antigravity", homes = ["~/.gemini/antigravity", "~/.gemini/antigravity-cli"]
    let watched = ["~/.gemini/antigravity/conversations", "~/.gemini/antigravity-cli/conversations",
                   "~/.gemini/antigravity-ide/conversations"]
    func projects(for sessions: Set<String>) -> [String: String] {
        ["antigravity", "antigravity-cli", "antigravity-ide"].reduce(into: [:]) { out, folder in
            for row in sqliteRows(expand("~/.gemini/\(folder)/conversation_summaries.db"),
                                  "select conversation_id, workspace_uris from conversation_summaries") {
                if let uris = try? JSONDecoder().decode([String].self, from: Data(row[1].utf8)),
                   let path = uris.first.flatMap(URL.init(string:))?.path(percentEncoded: false) { out[row[0]] = path }
            }
        }
    }
}

/// VS Code 內的聊天（Copilot Chat 與其他模型供應商）。紀錄裡只有 prompt 與 output，沒有快取與費用。
struct VSCodeChat: ToolAdapter {
    let id = "vscode", name = "VS Code Chat"
    let homes = ["~/Library/Application Support/Code/User"]
    let watched = ["~/Library/Application Support/Code/User/workspaceStorage",
                   "~/Library/Application Support/Code/User/globalStorage/emptyWindowChatSessions"]

    func records(modifiedSince: Date, key: (Date) -> String) -> [UsageRow] {
        let manager = FileManager.default, storage = expand(watched[0])
        var folders = [(expand(watched[1]), String?.none)]
        for workspace in (try? manager.contentsOfDirectory(atPath: storage)) ?? [] {
            let base = "\(storage)/\(workspace)"
            guard manager.fileExists(atPath: "\(base)/chatSessions") else { continue }
            let info = (try? Data(contentsOf: URL(filePath: "\(base)/workspace.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let uri = (info?["folder"] ?? info?["workspace"]) as? String
            folders.append(("\(base)/chatSessions", uri.flatMap(URL.init(string:))?.path(percentEncoded: false)))
        }
        return folders.flatMap { folder, project in
            ((try? manager.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { modified($0) > modifiedSince }
                .flatMap { url in
                    (try? Data(contentsOf: url)).map {
                        Self.parse($0, session: url.deletingPathExtension().lastPathComponent, project: project, key: key)
                    } ?? []
                }
        }
    }

    /// 只保留算用量需要的欄位，大型對話才不會重播得很慢。
    private struct Request {
        var time: Double?, model: String?, input: Int?, output: Int?
        init(_ json: Any?) {
            let json = json as? [String: Any]
            time = json?["timestamp"] as? Double
            model = json?["modelId"] as? String
            setResult(json?["result"])
        }
        mutating func setResult(_ json: Any?) {
            let result = json as? [String: Any]
            let usage = result?["usage"] as? [String: Any], metadata = result?["metadata"] as? [String: Any]
            input = (usage?["promptTokens"] ?? metadata?["promptTokens"]) as? Int
            output = (usage?["completionTokens"] ?? metadata?["outputTokens"]) as? Int
        }
    }

    /// `.json` 是完整快照；`.jsonl` 是操作紀錄：0 初始值、1 設定、2 附加。
    static func parse(_ data: Data, session: String, project: String?, key: (Date) -> String = { Day.key($0) }) -> [UsageRow] {
        func list(_ json: Any?) -> [Request] { (json as? [Any] ?? []).map(Request.init) }
        var requests: [Request] = []
        if let whole = try? JSONSerialization.jsonObject(with: data) as? [String: Any], whole["kind"] == nil {
            requests = list(whole["requests"])
        } else {
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let kind = entry["kind"] as? Int else { continue }
                let path = entry["k"] as? [Any] ?? [], value = entry["v"]
                if kind == 0 { requests = list((value as? [String: Any])?["requests"]); continue }
                guard path.first as? String == "requests" else { continue }
                if path.count == 1 {
                    if kind == 1 { requests = [] }
                    if let keep = entry["i"] as? Int, keep < requests.count { requests.removeSubrange(max(0, keep)...) }
                    requests += list(value)
                } else if kind == 1, let index = path[1] as? Int, requests.indices.contains(index) {
                    switch path.count > 2 ? path[2] as? String : nil {
                    case nil: requests[index] = Request(value)
                    case "result" where path.count == 3: requests[index].setResult(value)
                    case "modelId": requests[index].model = value as? String
                    case "timestamp": requests[index].time = value as? Double
                    default: break
                    }
                }
            }
        }
        var rows: [String: UsageRow] = [:]
        for request in requests {
            guard let time = request.time, let input = request.input, let output = request.output else { continue }
            let date = Date(timeIntervalSince1970: time / 1000), day = key(date)
            let raw = request.model ?? "未標示"
            let model = raw.removingPercentEncoding ?? raw
            let id = "\(day)|\(model)"
            var row = rows[id] ?? UsageRow(day: day, tool: "vscode", session: session, model: model, project: project,
                                            tokens: Tokens(), cost: nil)
            row.tokens = row.tokens + Tokens(input: input, output: output)
            row.lastActivity = max(row.lastActivity ?? date, date)
            rows[id] = row
        }
        return Array(rows.values)
    }
}
