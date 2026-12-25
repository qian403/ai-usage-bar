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
        #expect(CCUsage.disabling(["codex"])["CLAUDE_CONFIG_DIR"] == "/var/empty")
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

    @Test func newCommitChangesTheStamps() throws {
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: UUID().uuidString), log = root.appending(path: ".git/worktrees/w/logs/HEAD")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: log)
        let before = CommitLedger.stamps(root.path)
        #expect(CommitLedger.stamps(root.path) == before)
        try FileManager.default.setAttributes([.modificationDate: Date() + 10], ofItemAtPath: log.path)
        #expect(CommitLedger.stamps(root.path) != before)
    }
}
