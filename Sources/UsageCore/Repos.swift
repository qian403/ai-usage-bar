import Foundation

/// 工作目錄屬於哪個 git repo。只看檔案系統，不執行 git。
public enum RepoLocator {
    /// 每個工作目錄對應的 repo 根目錄；對不到的不在結果裡。
    /// 子資料夾算上層的 repo，worktree 算它的主 repo。`home` 本身與它的上層不算，避免 dotfiles repo 吃掉所有專案。
    public static func roots(of projects: Set<String>, home: String = NSHomeDirectory()) -> [String: String] {
        let home = real(home) ?? home
        var result: [String: String] = [:]
        for project in projects where project.hasPrefix("/") { result[project] = root(of: project, home: home) }
        // worktree 刪掉後就沒有 git 資料可查，只能從工具固定的路徑規則取得 repo 名稱。名稱有兩個以上同名的 repo 就不猜。
        let byName = Dictionary(grouping: Set(result.values)) { ($0 as NSString).lastPathComponent }
        for project in projects where result[project] == nil {
            if let name = worktreeRepo(project), let found = byName[name], found.count == 1 { result[project] = found[0] }
        }
        return result
    }

    static func root(of path: String, home: String) -> String? {
        // 已刪除的資料夾從還在的上層找起。
        var folder = path
        while real(folder) == nil, folder != "/" { folder = (folder as NSString).deletingLastPathComponent }
        guard var folder = real(folder) else { return nil }
        while folder != "/", folder != home, !home.hasPrefix(folder + "/") {
            if let found = repository(at: folder) { return found }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `.git` 是資料夾就是主 repo；是檔案就是 worktree 或 submodule，worktree 的 git 資料夾裡有 `commondir` 指回主 repo。
    private static func repository(at folder: String) -> String? {
        let git = folder + "/.git"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: git, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return FileManager.default.fileExists(atPath: git + "/HEAD") ? folder : nil }
        guard let line = text(git), line.hasPrefix("gitdir: ") else { return nil }
        let target = absolute(String(line.dropFirst(8)), in: folder)
        guard let common = text(target + "/commondir") else { return FileManager.default.fileExists(atPath: target + "/HEAD") ? folder : nil }
        guard let main = real(absolute(common, in: target)) else { return nil }
        return (main as NSString).lastPathComponent == ".git" ? (main as NSString).deletingLastPathComponent : main
    }

    // 每次更新都要比對上百個路徑，只編譯一次。編譯後不會再變，可以跨執行緒使用。
    nonisolated(unsafe) private static let named = /\/(?:orca\/workspaces|\.cursor\/worktrees)\/([^\/]+)\/[^\/]+/
    nonisolated(unsafe) private static let numbered = /\/\.codex\/worktrees\/[^\/]+\/([^\/]+)/
    /// Orca、Cursor：`…/<repo>/<worktree>`；Codex：`~/.codex/worktrees/<id>/<repo>`。
    static func worktreeRepo(_ path: String) -> String? {
        if let match = path.firstMatch(of: named) { return String(match.1) }
        return path.firstMatch(of: numbered).map { String($0.1) }
    }

    private static func text(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func absolute(_ path: String, in folder: String) -> String { path.hasPrefix("/") ? path : folder + "/" + path }
    /// 解開符號連結；不存在就是 nil。
    private static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

public extension Sequence where Element == UsageRow {
    /// 同一個 repo 的子資料夾與 worktree 併成一個專案。
    func mergingRepos(_ roots: [String: String]) -> [UsageRow] {
        map { var row = $0; row.project = row.project.map { roots[$0] ?? $0 }; return row }
    }
}

/// 擁有者自己的一次 commit。
struct Commit: Hashable, Sendable {
    var time: Date
    var subject: String
}

/// 只讀 repo：`git log` 與使用者的 email 設定。
struct GitLog: Sendable {
    /// `/usr/bin/git` 在沒裝開發者工具的 Mac 上會跳出安裝視窗，所以直接找真正的執行檔。
    static let binary = ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        .first(where: FileManager.default.isExecutableFile).map { URL(filePath: $0) }

    /// nil 表示讀不到，例如沒有安裝 git 或沒有資料夾權限。
    static func commits(in root: String, since: Date) async -> [Commit]? {
        guard let settings = await run(root, ["config", "--get-regexp", "^user\\.(name|email)$"]), case let user = identity(settings), let name = user["user.name"], let email = user["user.email"] else { return nil }
        // 所有分支都算，worktree 上還沒合併的才不會漏掉；不含 stash 與其他工具的快照。
        guard let log = await run(root, ["log", "--branches", "--remotes", "--no-merges", "--since=\(since.formatted(.iso8601))", "--format=%at%x1f%ae%x1f%an%x1f%s"]) else { return nil }
        return parse(log, email: email, name: name)
    }

    /// 每行是「名稱 值」，同一個名稱以最後一行為準。
    static func identity(_ settings: String) -> [String: String] {
        settings.split(separator: "\n").reduce(into: [:]) { result, line in
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2 { result[parts[0].lowercased()] = String(parts[1]) }
        }
    }

    /// 只算擁有者的 commit。GitHub 網頁上的 commit 會用 noreply 信箱，名字和擁有者用過的相同才算。
    /// rebase 與 cherry-pick 會留下作者時間相同的複本，只算一次。
    static func parse(_ log: String, email: String, name: String) -> [Commit] {
        let entries = log.split(separator: "\n").map { $0.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init) }.filter { $0.count == 4 }
        func isOwn(_ entry: [String]) -> Bool { entry[1].lowercased() == email.lowercased() }
        let names = Set(entries.filter(isOwn).map { $0[2] } + [name])
        return Array(Set(entries.compactMap { entry in
            guard isOwn(entry) || entry[1].hasSuffix("@users.noreply.github.com") && names.contains(entry[2]), let time = Double(entry[0]) else { return nil }
            return Commit(time: Date(timeIntervalSince1970: time), subject: entry[3])
        }))
    }

    private static func run(_ root: String, _ arguments: [String]) async -> String? {
        guard let binary else { return nil }
        // repo 的設定檔可以指定要執行的程式，這裡用到的只有簽章驗證，把它關掉；也不讓 partial clone 連網補資料。
        let environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0"]
        let data = try? await runTool(binary, ["-C", root, "--no-pager", "-c", "log.showSignature=false"] + arguments, environment: environment, background: false, timeout: 60)
        return data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
    }
}

public struct RepoCost: Identifiable, Sendable {
    /// repo 根目錄。
    public var id: String
    public var name: String
    public var usage: Summary
    /// nil 表示讀不到 git 紀錄。
    public var commits: Int?
    public var average: Double? { commits.flatMap { $0 > 0 && usage.hasPriced ? usage.cost / Double($0) : nil } }
    // Table 排序用
    public var cost: Double { usage.cost }
    public var commitOrder: Int { commits ?? -1 }
    public var averageOrder: Double { average ?? -1 }
}

public struct CommitCosts: Sendable {
    public var repos: [RepoCost] = []
    /// 對不到 repo 的用量，不列入平均。
    public var unmatched = Summary(id: "", label: "")
    public var commits: Int { repos.reduce(0) { $0 + ($1.commits ?? 0) } }
    /// 讀得到 git 紀錄的 repo 合計；沒有 commit 的 repo 的費用也算在內。
    public var average: Double? {
        let known = repos.filter { $0.commits != nil }
        return commits > 0 ? known.reduce(0) { $0 + $1.cost } / Double(commits) : nil
    }
    public init() {}

    init(rows: [UsageRow], roots: [String: String], commits: [String: [Commit]], starts: [String: String], from: String, through: String) {
        var groups: [String: Summary] = [:]
        for row in rows {
            if let root = row.project.flatMap({ roots[$0] }) { groups[root, default: Summary(id: root, label: root)].add(row) } else { unmatched.add(row) }
        }
        let names = Dictionary(grouping: groups.keys) { ($0 as NSString).lastPathComponent }
        repos = groups.map { root, usage in
            let path = root as NSString, name = path.lastPathComponent
            // 開始用 AI 工具之前的 commit 不算，否則平均會偏低。
            let start = max(from, starts[root] ?? from)
            return RepoCost(id: root, name: names[name]!.count > 1 ? (path.deletingLastPathComponent as NSString).lastPathComponent + "/" + name : name, usage: usage,
                            commits: commits[root].map { $0.filter { let day = Day.key($0.time); return day >= start && day <= through }.count })
        }.sorted { ($0.cost, $0.usage.total, $1.id) > ($1.cost, $1.usage.total, $0.id) }
    }
}

/// 把用量和 git 紀錄對起來。repo 的分支與設定都沒變就不重跑 git，最多沿用一天。
public actor CommitLedger {
    public static let shared = CommitLedger()
    private var cache: [String: (readAt: Date, since: String, stamps: [String: Date], commits: [Commit]?)] = [:]
    public init() {}

    /// 分支指到別的 commit，或改了使用者設定時會變動的位置。git 換分支的內容時先寫暫存檔再改名，所以看資料夾的時間就夠了。
    /// 單純的 fetch 只動到 FETCH_HEAD，和用量無關，不算。
    static func stamps(_ root: String) -> [String: Date] {
        let git = root + "/.git"
        var stamps = [git + "/config", git + "/packed-refs", git + "/reftable", expand("~/.gitconfig"), expand("~/.config/git/config")].reduce(into: [:]) { $0[$1] = modified(URL(filePath: $1)) }
        var folders = ["heads", "remotes"].map { URL(filePath: "\(git)/refs/\($0)") }
        while let folder = folders.popLast() {
            stamps[folder.path] = modified(folder)
            folders += ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        }
        return stamps
    }

    /// `rows` 是篩選後的紀錄，`lifetime` 用來判斷每個 repo 從哪天開始有用量。
    public func costs(rows: [UsageRow], lifetime: [UsageRow], from: String, through: String) async -> CommitCosts {
        let roots = RepoLocator.roots(of: Set(lifetime.compactMap(\.project)))
        var starts: [String: String] = [:]
        for row in lifetime { if let root = row.project.flatMap({ roots[$0] }) { starts[root] = min(starts[root] ?? row.day, row.day) } }
        let needed = Set(rows.compactMap { $0.project.flatMap { roots[$0] } }), now = Date()
        let stamps = Dictionary(uniqueKeysWithValues: needed.map { ($0, Self.stamps($0)) })
        // submodule 與 bare repo 的 git 資料夾不在這個位置，看不出有沒有變，仍每小時重讀。
        let stale = needed.filter { root in cache[root].map { now.timeIntervalSince($0.readAt) > (FileManager.default.fileExists(atPath: root + "/.git/HEAD") ? 86_400 : 3600) || $0.since != starts[root]! || $0.stamps != stamps[root]! } ?? true }
            .map { (root: $0, since: starts[$0]!) }
        await withTaskGroup(of: (String, [Commit]?).self) { group in
            var pending = stale.makeIterator()
            func next() { if let item = pending.next() { group.addTask { (item.root, await GitLog.commits(in: item.root, since: Day.date(item.since))) } } }
            for _ in 0..<4 { next() }
            while let (root, commits) = await group.next() { cache[root] = (now, starts[root]!, stamps[root]!, commits); next() }
        }
        return CommitCosts(rows: rows, roots: roots, commits: cache.compactMapValues(\.commits), starts: starts, from: from, through: through)
    }
}
