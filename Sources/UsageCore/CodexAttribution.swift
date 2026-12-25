import Foundation

/// Codex 的資料夾：預設的 `~/.codex`、用 `CODEX_HOME` 分開登入的 `~/.codex-*`，以及有安裝時 Orca 管理的。
enum CodexHome {
    static func all(home: String = NSHomeDirectory()) -> [(path: String, origin: String)] {
        let manager = FileManager.default, orca = home + "/Library/Application Support/orca"
        func names(_ folder: String) -> [String] { ((try? manager.contentsOfDirectory(atPath: folder)) ?? []).sorted() }
        let custom = names(home).filter { $0.hasPrefix(".codex-") }.map { ("\(home)/\($0)", "Codex (~/\($0))") }
        let managed = ["\(orca)/codex-runtime-home/home"] + names(orca + "/codex-accounts").map { "\(orca)/codex-accounts/\($0)/home" }
        return ([(home + "/.codex", "Codex")] + custom + managed.map { ($0, "Orca") }).filter { path, _ in
            ["auth.json", "sessions"].contains { manager.fileExists(atPath: "\(path)/\($0)") }
        }
    }
    static func login(_ path: String, origin: String) -> Login? {
        (try? Data(contentsOf: URL(filePath: path + "/auth.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { LoginFiles.codex($0, origin: origin) }
    }
}

/// 判斷每個 Codex 工作階段用的是哪個帳號。
///
/// 不能用資料夾判斷：Orca 會把各帳號的紀錄都複製到 `~/.codex`，同一資料夾也可能換過帳號。依序看：
/// 1. 經過自訂供應商（閘道）的，Codex 不知道實際帳號，無法歸屬。
/// 2. Codex 建立工作階段時寫下的帳號與使用者 ID（2026 年 9 月以後才有）。
/// 3. 這台 Mac 只出現過一個帳號。
/// 都沒有就是無法歸屬，不猜。
struct CodexAttribution {
    struct Thread: Equatable { var provider: String?; var accountID: String?; var userID: String? }

    var logins: [Login]
    /// 以紀錄檔的檔名為鍵。
    var threads: [String: Thread]

    /// `nil` 是無法歸屬。
    func account(_ thread: Thread?) -> String? {
        guard let thread, ["openai", nil].contains(thread.provider) else { return nil }
        if let id = thread.accountID { return key(id, user: thread.userID) }
        let known = Set(logins.compactMap(\.accountID) + threads.values.compactMap(\.accountID))
        return known.count == 1 ? key(known.first!, user: nil) : nil
    }

    /// 同一個工作區的成員帳號 ID 相同，要靠使用者 ID 分辨。
    private func key(_ id: String, user: String?) -> String? {
        let matches = logins.filter { $0.accountID == id && $0.identity != nil }
        let exact = matches.filter { user != nil && $0.userID == user }
        let keys = Set((exact.isEmpty ? matches.filter { user == nil || $0.userID == nil } : exact).map(\.accountKey))
        // 已經登出的帳號沒有 email，用帳號 ID 代表。
        return keys.count > 1 ? nil : keys.first ?? Account.key(.codex, identity: nil, organizationID: id, fallback: "")
    }

    static func threads(in home: String, where condition: String = "1") -> [String: Thread] {
        let database = home + "/state_5.sqlite"
        var rows = sqliteRows(database, "select rollout_path, model_provider, creator_account_id, creator_user_id from threads where \(condition)")
        // 舊版 Codex 還沒有帳號欄位。
        if rows.isEmpty { rows = sqliteRows(database, "select rollout_path, model_provider, null, null from threads where \(condition)") }
        return rows.reduce(into: [:]) { result, row in
            let values = row.map { $0.isEmpty ? nil : $0 }
            result[Codex.stem(row[0])] = Thread(provider: values[1], accountID: values[2], userID: values[3])
        }
    }

    /// 紀錄檔的第一行也有同樣的欄位，資料庫沒收錄時用它。壓縮過的讀不到。
    static func header(_ file: URL) -> Thread? {
        guard file.pathExtension == "jsonl", let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let line = try? handle.read(upToCount: 1 << 20)?.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["type"] as? String == "session_meta",
              let meta = json["payload"] as? [String: Any] else { return nil }
        return Thread(provider: meta["model_provider"] as? String, accountID: meta["creator_account_id"] as? String, userID: meta["creator_user_id"] as? String)
    }

    /// 所有資料夾的紀錄檔。同一個工作階段可能有好幾份，取最新的。
    static func files(home: String = NSHomeDirectory()) -> [String: URL] {
        var result: [String: (url: URL, date: Date)] = [:]
        for (path, _) in CodexHome.all(home: home) {
            for url in ["sessions", "archived_sessions"].flatMap({ folder in ["jsonl", "zst"].flatMap { UsageCore.files(in: "\(path)/\(folder)", extension: $0) } }) {
                let stem = Codex.stem(url.path), date = modified(url)
                if date > result[stem]?.date ?? .distantPast { result[stem] = (url, date) }
            }
        }
        return result.mapValues(\.url)
    }

    static func load(files: [String: URL], home: String = NSHomeDirectory()) -> CodexAttribution {
        var headers: [URL: Thread] = [:]
        return load(files: files, home: home, headers: &headers)
    }
    /// `headers` 是讀過的第一行。檔案只會往後加，第一行不會變，所以不必重讀。
    static func load(files: [String: URL], home: String = NSHomeDirectory(), headers: inout [URL: Thread]) -> CodexAttribution {
        let homes = CodexHome.all(home: home)
        var threads = homes.reduce(into: [String: Thread]()) { $0.merge(Self.threads(in: $1.path)) { $0.accountID == nil ? $1 : $0 } }
        for (stem, url) in files where threads[stem]?.accountID == nil {
            if headers[url] == nil { headers[url] = header(url) }
            threads[stem] = headers[url] ?? threads[stem]
        }
        return CodexAttribution(logins: homes.compactMap { CodexHome.login($0.path, origin: $0.origin) }, threads: threads)
    }
}

/// 一個 Codex 帳號每小時的用量，鍵是自 1970 年起算的第幾個小時。
struct CodexHours: Equatable, Sendable {
    var tokens: [Int: Int] = [:], costs: [Int: Double] = [:]
    init(tokens: [Int: Int] = [:], costs: [Int: Double] = [:]) { (self.tokens, self.costs) = (tokens, costs) }

    /// `since[h]` 是第 h 個小時以後的全部用量，相鄰的相減就是那個小時的。
    init(since totals: [Int: (tokens: Int, cost: Double)]) {
        for (hour, total) in totals {
            let later = totals[hour + 1], count = total.tokens - (later?.tokens ?? 0)
            if count > 0 { (tokens[hour], costs[hour]) = (count, max(0, total.cost - (later?.cost ?? 0))) }
        }
    }
    /// `hour` 以後換成新讀到的。
    func replacing(from hour: Int, with new: CodexHours) -> CodexHours {
        CodexHours(tokens: tokens.filter { $0.key < hour }.merging(new.tokens) { $1 }, costs: costs.filter { $0.key < hour }.merging(new.costs) { $1 })
    }
}

/// 把紀錄依帳號分到各自的資料夾（只放連結），讓 ccusage 分別計算。
enum CodexSplit {
    struct Part: Hashable { var account: String?; var files: [URL]; var lastActivity: Date }

    static func parts(_ files: [String: URL], since: Date?, attribution: CodexAttribution) -> [Part] {
        let recent = files.filter { since == nil || modified($0.value) >= since! }
        return Dictionary(grouping: recent) { attribution.account(attribution.threads[$0.key]) }.map { account, files in
            Part(account: account, files: files.map(\.value).sorted { $0.path < $1.path }, lastActivity: files.map { modified($0.value) }.max()!)
        }
    }

    /// 和上次比，從哪個時間以後的用量可能變了。沒變是 `.distantFuture`，要全部重算是 `.distantPast`。
    /// 紀錄只會往後加，所以每個檔案上次修改以前的內容不變；新檔案從它開始的時間算起。
    static func changed(from old: [String: Date], to new: [String: Date], since: Date?) -> Date {
        // 還在期限內卻不見了，代表改歸別的帳號或被刪掉。
        if old.contains(where: { new[$0.key] == nil && $0.value >= since ?? .distantPast }) { return .distantPast }
        return new.map { stem, date in old[stem].map { $0 == date ? .distantFuture : min($0, date) } ?? started(stem) }.min() ?? .distantFuture
    }
    /// 檔名開頭的當地時間，例如「rollout-2026-12-26T03-45-06-…」。
    static func started(_ stem: String) -> Date {
        guard let match = stem.firstMatch(of: /^rollout-(\d{4}-\d\d-\d\d)T(\d\d)-(\d\d)-\d\d-/), let hour = Double(match.2), let minute = Double(match.3) else { return .distantPast }
        return Day.date(String(match.1)) + hour * 3600 + minute * 60
    }

    static func link(_ part: Part, to root: URL) throws {
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for file in part.files { try FileManager.default.createSymbolicLink(at: sessions.appending(path: file.lastPathComponent), withDestinationURL: file) }
    }

    /// ccusage 沒有 Codex 的區間報表，所以照它對 Claude 的規則從每小時用量組出來：
    /// 從第一次使用的整點起算 5 小時，之後的下一次使用開始新的區間。
    static func blocks(tokens: [Int: Int], costs: [Int: Double], account: String?, at now: Date) -> [Block] {
        var blocks: [Block] = []
        for (hour, count) in tokens.sorted(by: { $0.key < $1.key }) {
            let start = Date(timeIntervalSince1970: Double(hour) * 3600)
            if blocks.last.map({ $0.endTime <= start }) ?? true {
                blocks.append(Block(id: "codex|\(account ?? "")|\(hour)", startTime: start, endTime: start + 18_000, isActive: start + 18_000 > now,
                                    isGap: false, costUSD: 0, totalTokens: 0, account: account, tool: "codex"))
            }
            blocks[blocks.count - 1].totalTokens += count
            blocks[blocks.count - 1].costUSD += costs[hour] ?? 0
        }
        return blocks
    }
}

/// 呼叫 `aiusage` 的 Codex 工作階段用的是哪個帳號。
enum CurrentCodex {
    /// 不是在 Codex 裡執行時回傳 nil。Codex 執行指令時會設定 `CODEX_THREAD_ID`；
    /// `CODEX_HOME` 可能是整個終端機共用的設定，不能當作證據。在 Codex 裡再開的 Claude Code 會繼承它，所以有 Claude 的變數就以 Claude 為準。
    static func owner(environment: [String: String], home: String = NSHomeDirectory()) -> ClaudeAttribution.Owner? {
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        guard let id = value("CODEX_THREAD_ID"), value("CLAUDECODE") == nil, value("CLAUDE_CODE_SESSION_ID") == nil else { return nil }
        let folder = value("CODEX_HOME") ?? home + "/.codex"
        let current = CodexHome.login(folder, origin: "")
        let logins = [current].compactMap(\.self) + CodexHome.all(home: home).compactMap { CodexHome.login($0.path, origin: $0.origin) }
        let isSafe = id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        if isSafe, let thread = CodexAttribution.threads(in: folder, where: "id = '\(id)'").values.first {
            guard ["openai", nil].contains(thread.provider) else { return .other }
            if thread.accountID != nil, let key = CodexAttribution(logins: logins, threads: [:]).account(thread) { return .account(key) }
        }
        return current.map { .account($0.accountKey) } ?? .other
    }
}
