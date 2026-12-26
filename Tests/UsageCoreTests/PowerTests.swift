import Foundation
import Testing
@testable import UsageCore

@Suite("排程") struct CadenceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func cadence(_ change: (inout Cadence) -> Void = { _ in }) -> Cadence { var value = Cadence(); change(&value); return value }

    @Test func readsLessWhenNobodyIsLooking() {
        #expect(cadence { $0.isVisible = true }.scanInterval == 60)
        #expect(cadence().scanInterval == 900)
        #expect(cadence { $0.isOnBattery = true }.scanInterval == 1800)
        #expect(cadence { ($0.isOnBattery, $0.isLowPower) = (true, true) }.scanInterval == 3600)
        // 選單列的費用就是從紀錄算的，不能放太久。
        #expect(cadence { $0.showsCost = true }.scanInterval == 300)
        #expect(cadence { ($0.isVisible, $0.isOnBattery) = (true, true) }.scanInterval == 60)
    }
    @Test func pausesWhenAway() {
        let away = cadence { $0.isAway = true }
        #expect(away.scanInterval == nil && away.pollInterval == nil)
        var progress = Cadence.Progress()
        (progress.needsScan, progress.resets) = (true, [start])
        #expect(away.next(progress) == nil)
        // 開了通知就繼續查額度，但不讀紀錄。
        let notifying = cadence { ($0.isAway, $0.isNotifying) = (true, true) }
        #expect(notifying.scanInterval == nil && notifying.pollInterval == 900)
        #expect(cadence { ($0.isAway, $0.isWatchingSpikes) = (true, true) }.scanInterval == 900)
        #expect(cadence { ($0.isAway, $0.isNotifying, $0.isLowPower) = (true, true, true) }.pollInterval == 1800)
    }
    @Test func nothingToReadMeansNoScan() {
        var progress = Cadence.Progress()
        progress.polledAt = start
        #expect(cadence().next(progress) == start + 300)
        #expect(!cadence().isScanDue(progress, at: start + 100_000))
        progress.needsScan = true
        #expect(cadence().next(progress) == .distantPast + 900 && cadence().isScanDue(progress, at: start))
    }
    /// 看得到時也一樣：每分鐘醒來只查額度，沒有變動就不讀紀錄。
    @Test func visibleWindowReadsOnlyAfterAChange() {
        var progress = Cadence.Progress()
        (progress.polledAt, progress.scannedAt) = (start, start)
        let visible = cadence { $0.isVisible = true }
        #expect(!visible.isScanDue(progress, at: start + 100_000))
        progress.needsScan = true
        #expect(!visible.isScanDue(progress, at: start + 59) && visible.isScanDue(progress, at: start + 60))
    }
    @Test func openingReadsPendingChangesImmediately() {
        var progress = Cadence.Progress()
        (progress.polledAt, progress.scannedAt, progress.needsScan) = (start, start, true)
        #expect(!cadence().isScanDue(progress, at: start + 120))
        #expect(cadence { $0.isVisible = true }.isScanDue(progress, at: start + 120))
    }
    @Test func nearbyWorkSharesOneWakeup() {
        var progress = Cadence.Progress()
        (progress.polledAt, progress.scannedAt, progress.needsScan) = (start + 600, start + 30, true)
        let hidden = cadence()
        #expect(hidden.next(progress) == start + 900)
        #expect(hidden.isPollDue(progress, at: start + 900) && hidden.isScanDue(progress, at: start + 900))
        // 看得到時不提前，免得比每分鐘一次還頻繁。
        #expect(!cadence { $0.isVisible = true }.isScanDue(progress, at: start + 80))
    }
    @Test func wakesWhenAQuotaResets() {
        var progress = Cadence.Progress()
        (progress.polledAt, progress.resets) = (start, [start - 10, start + 45, start + 5000])
        #expect(cadence().next(progress) == start + 45)
        #expect(cadence().isPollDue(progress, at: start + 45))
        // 查過以後，已經過去的重置時間不會讓它一直醒來。
        progress.polledAt = start + 45
        #expect(cadence().next(progress) == start + 345)
    }
}

@Suite("只重讀有變動的") struct ChangeTests {
    @Test func hoursExtendFromTheLastRead() {
        func bucket(_ hour: Int, _ tool: String, _ tokens: Int) -> HourBucket { HourBucket(hour: hour, tool: tool, tokens: tokens) }
        func sorted(_ buckets: [HourBucket]?) -> [HourBucket]? { buckets?.sorted { ($0.hour, $0.tool) < ($1.hour, $1.tool) } }
        let old = [bucket(1, "codex", 10), bucket(4, "codex", 5), bucket(4, "pi", 1)]
        // 第 4 個小時上次還沒過完，重讀後變多；第 5 個小時是新的。
        let since = [4: ["codex": 30, "pi": 1, "omp": 3], 5: ["codex": 20, "omp": 3], 6: ["codex": 20]]
        #expect(sorted(HourMath.extend(old, from: 4, since: since, total: ["codex": 40, "pi": 1, "omp": 3]))
            == [bucket(1, "codex", 10), bucket(4, "codex", 10), bucket(4, "pi", 1), bucket(5, "omp", 3), bucket(6, "codex", 20)])
        // 總量相同代表都沒變。
        #expect(HourMath.extend(old, from: 9, since: [:], total: ["codex": 15, "pi": 1]) == old)
        // 沿用的那段多了紀錄，或整個工具不見了。
        #expect(HourMath.extend(old, from: 4, since: [4: ["codex": 5, "pi": 1]], total: ["codex": 16, "pi": 1]) == nil)
        #expect(HourMath.extend(old, from: 9, since: [:], total: ["codex": 15]) == nil)
        #expect(HourMath.extend([], from: 9, since: [:], total: [:]) == [])
    }

    @Test func changedPathsNameTheirTools() {
        let roots = [("/h/.claude/projects", "claude"), ("/h/.codex/sessions", "codex"), ("/h/.local/share/kilo", "kilo")].map { (path: $0.0, tool: $0.1) }
        #expect(Watcher.tools(["/h/.claude/projects/-p/a.jsonl"], in: roots) == ["claude"])
        #expect(Watcher.tools(["/h/.codex/sessions", "/h/.local/share/kilo/kilo.db-wal"], in: roots) == ["codex", "kilo"])
        #expect(Watcher.tools(["/h/.claude/projects-old/a.jsonl"], in: roots).count == 3) // 對不到就全部重讀
        #expect(Watcher.tools(["/"], in: roots).count == 3)
        #expect(Watcher.tools([], in: roots).isEmpty)
    }
    @Test func ccusageReadsOnlyWhatItSupports() {
        #expect(CCUsage.readable(["vscode", "claude-app"]) == nil)
        #expect(CCUsage.readable(["vscode", "claude"]) == ["claude"])
        #expect(CCUsage.readable(["omp"]) == ["omp", "pi"])
    }

    @Test func codexRereadsFromTheFirstChange() {
        let old = Date(timeIntervalSince1970: 1_800_000_000), files = ["a": old, "b": old + 100]
        #expect(CodexSplit.changed(from: files, to: files, since: old) == .distantFuture)
        #expect(CodexSplit.changed(from: files, to: ["a": old, "b": old + 900], since: old) == old + 100)
        // 新的檔案從檔名的時間算起；看不出時間就全部重算。
        let new = "rollout-2026-12-26T03-45-06-x"
        #expect(CodexSplit.changed(from: files, to: files.merging([new: old + 900]) { $1 }, since: old) == Day.date("2026-12-26") + 3 * 3600 + 45 * 60)
        #expect(CodexSplit.changed(from: files, to: files.merging(["c": old + 900]) { $1 }, since: old) == .distantPast)
        // 過期的檔案不見了沒關係；還在期限內的不見了，代表改歸別的帳號。
        #expect(CodexSplit.changed(from: files, to: ["b": old + 100], since: old + 50) == .distantFuture)
        #expect(CodexSplit.changed(from: files, to: ["a": old], since: old + 50) == .distantPast)
    }
    @Test func codexHoursFromRunningTotals() {
        let tail = CodexHours(since: [10: (tokens: 90, cost: 9), 11: (tokens: 40, cost: 4), 12: (tokens: 40, cost: 4)])
        #expect(tail == CodexHours(tokens: [10: 50, 12: 40], costs: [10: 5, 12: 4]))
        let old = CodexHours(tokens: [9: 7, 10: 30], costs: [9: 1, 10: 3])
        #expect(old.replacing(from: 10, with: tail) == CodexHours(tokens: [9: 7, 10: 50, 12: 40], costs: [9: 1, 10: 5, 12: 4]))
    }

    private func profile(_ email: String, _ id: String) -> ClaudeProfile {
        var profile = ClaudeProfile(origin: email)
        (profile.email, profile.accountID) = (email, id)
        return profile
    }
    /// 接著讀和整份重讀的結果要一樣，包括閘道紀錄晚到、帳號因此改變的情況。
    @Test func claudeSplitContinuesWhereItStopped() throws {
        let base = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString), manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        let file = base.appending(path: "projects/-p/s.jsonl"), work = profile("a@example.com", "A"), home = profile("b@example.com", "B")
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func line(_ id: String, _ hour: Int) -> String { "{\"timestamp\":\"2026-01-02T0\(hour):00:00Z\",\"account\":\"A\",\"message\":{\"id\":\"\(id)\"}}\n" }
        func contents(_ parts: [ClaudeSplit.Part]) throws -> [String: String] {
            try parts.reduce(into: [:]) { $0[$1.account ?? "?"] = try String(contentsOf: $1.root.appending(path: "projects/-p/s.jsonl"), encoding: .utf8) }
        }
        var split = ClaudeSplit(directory: base.appending(path: "split"), since: nil), text = line("m1", 1) + line("m2", 2)
        try text.write(to: file, atomically: true, encoding: .utf8)
        var attribution = ClaudeAttribution(profiles: [work, home])
        let first = try split.update(from: base.appending(path: "projects"), attribution: attribution)
        #expect(try contents(first) == [work.key: text])

        let same = try split.update(from: base.appending(path: "projects"), attribution: attribution)
        #expect(same.map(\.revision) == first.map(\.revision)) // 沒變就不必重算區間

        text += line("m3", 3)
        try text.write(to: file, atomically: true, encoding: .utf8)
        let added = try split.update(from: base.appending(path: "projects"), attribution: attribution)
        #expect(try contents(added) == [work.key: text] && added[0].revision != first[0].revision)

        attribution.routed = ["m3": "b@example.com"]
        let moved = try split.update(from: base.appending(path: "projects"), attribution: attribution)
        #expect(try contents(moved) == [work.key: line("m1", 1) + line("m2", 2), home.key: line("m3", 3)])
        #expect(moved.first { $0.account == work.key }?.lastActivity == parseISO("2026-01-02T02:00:00Z"))
        #expect(moved.first { $0.account == work.key }?.revision != added[0].revision)
    }

    @Test func readsTheGitIdentityOnce() {
        #expect(GitLog.identity("user.name Old\nuser.email a@example.com\nuser.name New Name") == ["user.name": "New Name", "user.email": "a@example.com"])
        #expect(GitLog.identity("").isEmpty)
    }

    @Test func skipsOldLinesWithoutParsing() {
        let cutoff = parseISO("2026-12-26T10:00:00.500Z")!
        let old = [#"{"message":{"id":"a \"timestamp\":\"2027"},"timestamp":"2026-12-26T09:59:59.999Z","type":"assistant"}"#,
                   #"{"timestamp":"2026-12-26T10:00:00.400Z"}"#, #"{"timestamp":"2026-12-26T17:59:00+08:00"}"#]
        let new = [#"{"timestamp":"2026-12-26T10:00:00.500Z","type":"assistant"}"#, #"{"timestamp":"2026-12-26T18:01:00+08:00"}"#,
                   #"{"timestamp":"2026-12-27T00:00:00Z","padding":"\#(String(repeating: "x", count: 400))"}"#, #"{"other":1}"#, #"{"timestamp":"?"}"#]
        let text = Data(("skipped\n" + zip(old + ["", ""], new).map { $0 + "\n" + $1 }.joined(separator: "\n")).utf8)
        // 切片的起點不是 0，也要對。
        let slice = text[text.index(text.startIndex, offsetBy: 8)...]
        #expect(ClaudeArchive.lines(in: slice, since: cutoff).map { String(decoding: $0, as: UTF8.self) } == new)
        #expect(ClaudeArchive.lines(in: slice, since: .distantPast).count == old.count + new.count)
        #expect(ClaudeArchive.lines(in: Data(), since: cutoff).isEmpty)
    }

    /// 截掉前文後，只有中間出現過空檔，之後的區間才可以採用。
    @Test func trimmedBlocksNeedAGap() {
        let since = Date(timeIntervalSince1970: 1_800_000_000), hour = 3600.0
        func block(_ start: Double, _ end: Double, isGap: Bool = false) -> Block {
            Block(id: "\(start)", startTime: since + start * hour, endTime: since + end * hour, isActive: false, isGap: isGap, costUSD: 1, totalTokens: 1)
        }
        let by = since + 100 * hour
        #expect(ClaudeSplit.isSettled([], since: since, by: by))
        #expect(ClaudeSplit.isSettled([block(5, 10)], since: since, by: by))
        #expect(!ClaudeSplit.isSettled([block(1, 6), block(6, 11)], since: since, by: by))
        #expect(ClaudeSplit.isSettled([block(1, 6), block(8, 20, isGap: true), block(20, 25)], since: since, by: by))
        #expect(!ClaudeSplit.isSettled([block(1, 6), block(90, 101, isGap: true)], since: since, by: by))
    }

    @Test func newCommitChangesTheStamps() throws {
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString), git = root.appending(path: ".git"), nested = git.appending(path: "refs/heads/feature")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: git.appending(path: path), options: .atomic) }
        try write("refs/heads/feature/a", "1")
        try write("FETCH_HEAD", "1")
        let before = CommitLedger.stamps(root.path)
        #expect(CommitLedger.stamps(root.path) == before)
        // 只有 fetch、沒有新的 commit 時不必重讀。
        try write("FETCH_HEAD", "2")
        #expect(CommitLedger.stamps(root.path) == before)
        // 有斜線的分支名稱在更深的資料夾。
        try write("refs/heads/feature/a", "2")
        let committed = CommitLedger.stamps(root.path)
        #expect(committed != before)
        try write("packed-refs", "1")
        #expect(CommitLedger.stamps(root.path) != committed)
    }
}
