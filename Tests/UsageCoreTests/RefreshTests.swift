import Foundation
import Testing
@testable import UsageCore

/// 用假的家目錄和真正的 ccusage 跑整個更新流程。每個測試在自己的行程裡，家目錄才能各自換掉。
@Suite("更新用量", .enabled(if: FakeHome.hasEngine, "先執行 scripts/ccusage.sh")) struct RefreshTests {
    /// 建立時有些日子沒用 Claude，也有些日子只用某一個工具。
    @Test func buildsFromScratch() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome()
            try home.addHistory()
            let built = try await home.store().refresh()
            #expect(home.totals(built) == FakeHome.history)
            // 只有 Claude 以外的工具時也要能建完。
            let other = try FakeHome()
            try other.codex("c1", at: other.noon(3), tokens: 1200)
            #expect(other.totals(try await other.store().refresh()) == ["3 codex": 1200])
            let nothing = try FakeHome()
            #expect(try await nothing.store().refresh().rows.isEmpty)
        }
    }

    /// 只重讀有變動的那個工具，其他工具的數字不變。
    @Test func readsOneChangedTool() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome()
            try home.addHistory()
            let store = home.store()
            _ = try await store.refresh()
            var expected = FakeHome.history

            try home.codex("c9", at: Date(), tokens: 700)
            expected["0 codex", default: 0] += 700
            #expect(home.totals(try await store.refresh(tools: ["codex"])) == expected)

            try home.openCode("m9", at: Date(), tokens: 33)
            expected["0 opencode", default: 0] += 33
            #expect(home.totals(try await store.refresh(tools: ["opencode"])) == expected)

            try home.pi("p9", in: ".pi", at: Date(), tokens: 44)
            expected["0 pi", default: 0] += 44
            #expect(home.totals(try await store.refresh(tools: ["pi"])) == expected)

            try home.pi("o9", in: ".omp", at: Date(), tokens: 55)
            expected["0 omp", default: 0] += 55
            #expect(home.totals(try await store.refresh(tools: ["omp"])) == expected)

            try home.claude("r9", at: Date(), tokens: 66)
            expected["0 claude", default: 0] += 66
            #expect(home.totals(try await store.refresh(tools: ["claude"])) == expected)

            // 沒有資料的工具也不能讓更新失敗。
            for tool in adapters.map(\.id) { #expect(home.totals(try await store.refresh(tools: [tool])) == expected, "\(tool)") }
        }
    }

    @Test func rereadsEverything() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome()
            try home.addHistory()
            let store = home.store()
            _ = try await store.refresh()
            #expect(home.totals(try await store.refresh(full: true)) == FakeHome.history)

            // 快取是在別的時區建立的，要整份重算。
            let file = home.data.appending(path: "usage.json")
            var saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            saved.timeZone = "Pacific/Kiritimati"
            saved.rows = saved.rows.map { var row = $0; row.day = Day.key(home.noon(20)); return row }
            try JSONEncoder().encode(saved).write(to: file)
            let moved = home.store()
            #expect(await moved.load().timeZone == "Pacific/Kiritimati")
            let new = try await moved.refresh()
            #expect(home.totals(new) == FakeHome.history && new.timeZone == TimeZone.current.identifier)
        }
    }

    /// 紀錄檔有變動但沒有新的用量時，不跑 ccusage，內容也視為相同。
    @Test func skipsChangesWithoutUsage() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome()
            try home.addHistory()
            let store = home.store()
            _ = try await store.refresh()
            let first = try await store.refresh(tools: ["claude"])
            _ = home.takeRuns()
            try home.claudeMessage("r1")
            let same = try await store.refresh(tools: ["claude"])
            #expect(home.takeRuns().isEmpty && same.hasSameUsage(as: first))

            try home.claude("r9", at: Date(), tokens: 66)
            let new = try await store.refresh(tools: ["claude"])
            #expect(home.takeRuns().count == 2) // 今天的用量，和 5 小時區間
            #expect(home.totals(new)["0 claude"] == 216 && !new.hasSameUsage(as: first))
            // 讀取失敗的那次不算讀過。
            try home.claude("r10", at: Date(), tokens: 10)
            try home.fail(on: Day.key(Date()))
            await #expect(throws: ToolFailure.self) { try await store.refresh(tools: ["claude"]) }
            try home.fail(on: nil)
            #expect(home.totals(try await store.refresh(tools: ["claude"]))["0 claude"] == 226)
        }
    }

    /// 更新時只讀最近的紀錄，區間要和讀完全部歷史時相同，包括好幾天都沒有空檔的情況。
    /// 每 2 小時用一次時，區間每 6 小時重新起算，所以三種起點至少有兩種會因為截斷而錯開。
    @Test(arguments: [(289, 2), (291, 2), (293, 2), (289, 9)]) func blocksMatchAFullRead(first: Int, step: Int) async {
        await #expect(processExitsWith: .success) { [first, step] in
            let home = try FakeHome(), hour = 3600.0, now = Date()
            for ago in stride(from: first, through: 1, by: -step) { try home.claude("b\(ago)", at: now - Double(ago) * hour, tokens: 100 + ago) }
            _ = try await home.store().refresh()
            try home.claude("last", at: now, tokens: 7)
            let updated = home.store()
            _ = await updated.load()
            _ = try await updated.refresh()
            let after = try await updated.refresh(tools: ["claude"])
            let whole = try await home.store(in: "whole").refresh()
            func key(_ blocks: [Block]) -> [String] { blocks.map { "\($0.startTime.timeIntervalSince1970) \($0.endTime) \($0.totalTokens) \($0.costUSD)" }.sorted() }
            #expect(key(after.blocks) == key(whole.blocks) && whole.blocks.count > 20)
        }
    }

    /// 熱力圖接著上次的往下補，結果和從頭讀相同。
    @Test func hoursContinueWhereTheyStopped() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome(), now = Date(), hour = 3600.0
            func sorted(_ buckets: [HourBucket]) -> [HourBucket] { buckets.sorted { ($0.hour, $0.tool, $0.tokens) < ($1.hour, $1.tool, $1.tokens) } }
            func fresh(_ name: String) async throws -> [HourBucket] {
                let store = home.store(in: name)
                _ = try await store.refresh()
                return sorted(try await store.hours())
            }
            for ago in [70, 30, 8, 6] { try home.codex("c\(ago)", at: now - Double(ago) * hour, tokens: 100 + ago) }
            try home.claude("r6", at: now - 6 * hour, tokens: 60)
            let store = home.store()
            _ = try await store.refresh()
            #expect(sorted(try await store.hours()) == (try await fresh("a")))
            // 當作 5 小時前存的。
            try home.setHours(through: Int(now.timeIntervalSince1970 / hour) - 5)

            try home.codex("c3", at: now - 3 * hour, tokens: 30)
            try home.pi("p1", in: ".pi", at: now - hour, tokens: 40)
            try home.claude("r1", at: now - hour, tokens: 50)
            _ = try await store.refresh()
            _ = home.takeRuns()
            let added = sorted(try await store.hours())
            let runs = home.takeRuns().count
            #expect(runs <= 9, "\(runs)")
            #expect(added == (try await fresh("b")))
            #expect(added.reduce(0) { $0 + $1.tokens } == 170 + 130 + 108 + 106 + 60 + 30 + 40 + 50)

            // 沒有變動時只確認一次總量。
            _ = home.takeRuns()
            #expect(sorted(try await store.hours()) == added && home.takeRuns().count == 1)

            // 晚到的舊紀錄落在沿用的部分，要整段重讀才會對。
            try home.codex("late", at: now - 12 * hour, tokens: 900)
            _ = try await store.refresh()
            #expect(sorted(try await store.hours()) == (try await fresh("c")))
        }
    }

    /// 「今日」從 0:00 起，「24 小時」跨過午夜；兩者共用算好的小時，紀錄沒變就不跑 ccusage。
    @Test func rollingHoursReuseWhatIsRead() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome(), now = Date(), midnight = Calendar.current.startOfDay(for: now)
            for (index, ago) in [30.0, 23.5, 15, 9, 4, 0].enumerated() {
                try home.claude("c\(index)", at: now - ago * 3600, tokens: 1 << (index + 4))
                try home.codex("x\(index)", at: now - ago * 3600, tokens: 1 << (index + 12))
            }
            func tokens(since start: Date) -> Int {
                [30.0, 23.5, 15, 9, 4, 0].enumerated().filter { now - $1 * 3600 >= start }.reduce(0) { $0 + 1 << ($1.offset + 4) + 1 << ($1.offset + 12) }
            }
            func total(_ slots: [HourSlot]) -> Int { slots.flatMap(\.rows).total().total }
            let store = home.store(), today = HourWindow.day(Day.key(now))
            _ = try await store.refresh()
            let day = try await store.hours(of: today, at: now)
            #expect(total(day) == tokens(since: midnight) && day.first?.start == midnight)
            _ = home.takeRuns()
            let rolling = try await store.hours(of: .last24Hours, at: now)
            #expect(total(rolling) == tokens(since: now - 24 * 3600) && rolling.count == 25)
            #expect(rolling.flatMap(\.rows).allSatisfy { $0.project == "/p" && !$0.session.isEmpty })
            let settled = day.filter { $0.end <= now - 7200 }.count, first = home.takeRuns().count
            #expect(first <= 26 - settled, "\(first)")

            // 沒有新的用量：再看一次、過了整點，都不跑。
            #expect(try await store.hours(of: .last24Hours, at: now) == rolling)
            let later = try await store.hours(of: .last24Hours, at: now + 3600)
            let idle = home.takeRuns()
            #expect(later == Array(rolling.dropFirst()))
            #expect(idle.isEmpty, "\(idle)")

            // 有新的用量：只重讀最近的小時。
            try home.claude("new", at: now, tokens: 7)
            _ = try await store.refresh(tools: ["claude"])
            _ = home.takeRuns()
            #expect(total(try await store.hours(of: .last24Hours, at: now)) == total(rolling) + 7)
            let more = home.takeRuns().count
            #expect(more <= 3, "\(more)")
            #expect(total(try await store.hours(of: today, at: now)) == total(day) + 7)
            #expect(home.takeRuns().count <= 3)
        }
    }

    /// 更新之前就先打開畫面時，還沒收進副本的 Claude 用量不能被當成沒有。
    @Test func hoursReadBeforeAnUpdateAreNotKept() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome(), now = Date()
            try home.claude("a", at: now - 20 * 3600, tokens: 10)
            _ = try await home.store().refresh()
            try home.claude("b", at: now - 5 * 3600, tokens: 20)
            let store = home.store()
            _ = await store.load()
            #expect(try await store.hours(of: .last24Hours, at: now).flatMap(\.rows).total().total == 10)
            _ = try await store.refresh()
            #expect(try await store.hours(of: .last24Hours, at: now).flatMap(\.rows).total().total == 30)
        }
    }

    /// 有一天一直讀不到時，重試只補還沒讀到的，不會每次都整個重來。
    @Test func retriesOnlyWhatIsMissing() async {
        await #expect(processExitsWith: .success) {
            let home = try FakeHome()
            try home.addHistory()
            for day in 10..<30 { try home.codex("d\(day)", at: home.noon(day), tokens: 100) }
            let store = home.store(), broken = Day.key(home.noon(4))
            try home.fail(on: broken)
            await #expect(throws: ToolFailure.self) { try await store.refresh() }
            for _ in 0..<12 { _ = try? await store.refresh() }
            _ = home.takeRuns()
            await #expect(throws: ToolFailure.self) { try await store.refresh() }
            let runs = home.takeRuns()
            #expect(runs.count <= 4, "\(runs)")
            #expect(runs.filter { $0.contains(broken) }.count == 1)

            try home.fail(on: nil)
            let expected = FakeHome.history.merging((10..<30).map { ("\($0) codex", 100) }) { $1 }
            #expect(home.totals(try await store.refresh()) == expected)
        }
    }
}

struct FakeHome {
    static let engine = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../.build/ccusage-\(UsageStore.engineVersion)/package/bin/ccusage").standardizedFileURL
    static var hasEngine: Bool { FileManager.default.isExecutableFile(atPath: engine.path) }
    /// `addHistory` 的結果，鍵是「幾天前 工具」。
    static let history = ["0 claude": 150, "2 omp": 21, "2 pi": 20, "3 codex": 1200, "4 opencode": 15, "5 claude": 300, "5 codex": 500]

    let root: URL
    var data: URL { root.appending(path: "data") }
    private var binary: URL { root.appending(path: "ccusage") }
    private var log: URL { root.appending(path: "runs") }
    private var broken: URL { root.appending(path: "broken") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "aiusage-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 行程結束時清掉。
        Self.roots.append(root)
        if Self.roots.count == 1 { atexit { for root in FakeHome.roots { try? FileManager.default.removeItem(at: root) } } }
        setenv("CFFIXED_USER_HOME", root.path, 1)
        try #require(NSHomeDirectory() == root.path && expand("~/x") == root.path + "/x")
        // 記下每次執行，並能讓某一天失敗。
        try """
        #!/bin/sh
        echo "$*" >> '\(log.path)'
        if [ -f '\(broken.path)' ]; then case "$*" in *"--since $(cat '\(broken.path)')"*) echo broken >&2; exit 1;; esac; fi
        exec '\(Self.engine.path)' "$@"
        """.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }
    nonisolated(unsafe) private static var roots: [URL] = []

    func store(in folder: String = "data") -> UsageStore { UsageStore(binary: binary, directory: root.appending(path: folder)) }
    /// 把存下的每小時用量改成較早以前讀的。
    func setHours(through hour: Int) throws {
        let file = data.appending(path: "hours.json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        saved["through"] = hour
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
    }
    func fail(on day: String?) throws {
        if let day { try day.write(to: broken, atomically: true, encoding: .utf8) } else { try FileManager.default.removeItem(at: broken) }
    }
    func takeRuns() -> [String] {
        defer { try? FileManager.default.removeItem(at: log) }
        return ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func noon(_ daysAgo: Int) -> Date { Calendar.current.date(byAdding: .hour, value: 12, to: Calendar.current.date(byAdding: .day, value: -daysAgo, to: Calendar.current.startOfDay(for: Date()))!)! }
    func totals(_ snapshot: Snapshot) -> [String: Int] {
        let today = Calendar.current.startOfDay(for: Date())
        return snapshot.rows.reduce(into: [:]) { $0["\(Calendar.current.dateComponents([.day], from: Day.date($1.day), to: today).day!) \($1.tool)", default: 0] += $1.tokens.total }
    }

    func addHistory() throws {
        try claude("r1", at: Date(), tokens: 150)
        try pi("p1", in: ".pi", at: noon(2), tokens: 20)
        try pi("o1", in: ".omp", at: noon(2), tokens: 21)
        try codex("c1", at: noon(3), tokens: 1200)
        try openCode("m1", at: noon(4), tokens: 15)
        try claude("r2", at: noon(5), tokens: 300)
        try codex("c2", at: noon(5), tokens: 500)
    }

    private func write(_ lines: [String], to path: String) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
    func claude(_ id: String, at time: Date, tokens: Int) throws {
        try write([#"{"type":"assistant","timestamp":"\#(time.ISO8601Format())","sessionId":"\#(id)","cwd":"/p","message":{"id":"\#(id)","model":"claude-sonnet-4-5","role":"assistant","usage":{"input_tokens":\#(tokens - 1),"output_tokens":1}}}"#],
                  to: ".claude/projects/-p/\(id).jsonl")
    }
    /// 使用者的訊息，沒有用量。接在既有的檔案後面。
    func claudeMessage(_ id: String) throws {
        let handle = try FileHandle(forWritingTo: root.appending(path: ".claude/projects/-p/\(id).jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"user","timestamp":"\#(Date().ISO8601Format())","sessionId":"\#(id)","message":{"role":"user","content":"x"}}"#.utf8 + [10]))
        try handle.close()
    }
    func codex(_ id: String, at time: Date, tokens: Int) throws {
        let stamp = time.ISO8601Format(), usage = #"{"input_tokens":\#(tokens - 1),"cached_input_tokens":0,"output_tokens":1,"reasoning_output_tokens":0,"total_tokens":\#(tokens)}"#
        let name = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)",
                                            timeZone: .current, calendar: Calendar(identifier: .gregorian)).format(time)
        try write([#"{"timestamp":"\#(stamp)","type":"session_meta","payload":{"id":"\#(id)","cwd":"/p","model_provider":"openai"}}"#,
                   #"{"timestamp":"\#(stamp)","type":"turn_context","payload":{"model":"gpt-5"}}"#,
                   #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":\#(usage),"total_token_usage":\#(usage)}}}"#],
                  to: ".codex/sessions/rollout-\(name)-\(id).jsonl")
    }
    /// pi 與 oh-my-pi 的格式相同。
    func pi(_ id: String, in folder: String, at time: Date, tokens: Int) throws {
        let stamp = time.ISO8601Format()
        try write([#"{"type":"session","id":"\#(id)","timestamp":"\#(stamp)","cwd":"/p"}"#,
                   #"{"type":"message","id":"a\#(id)","timestamp":"\#(stamp)","message":{"role":"assistant","model":"claude-sonnet-4-5","provider":"anthropic","usage":{"input":\#(tokens - 1),"output":1,"cacheRead":0,"cacheWrite":0,"totalTokens":\#(tokens)}}}"#],
                  to: "\(folder)/agent/sessions/-p/x_\(id).jsonl")
    }
    func openCode(_ id: String, at time: Date, tokens: Int) throws {
        let folder = root.appending(path: ".local/share/opencode"), stamp = Int(time.timeIntervalSince1970 * 1000)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process()
        (process.executableURL, process.arguments) = (URL(filePath: "/usr/bin/sqlite3"), [folder.appending(path: "opencode.db").path, """
        create table if not exists session(id text primary key, directory text, parent_id text, title text, time_created integer, time_updated integer);
        create table if not exists message(id text primary key, session_id text, time_created integer, time_updated integer, data text);
        insert into session values('s\(id)','/p',null,'t',\(stamp),\(stamp));
        insert into message values('\(id)','s\(id)',\(stamp),\(stamp),'{"role":"assistant","modelID":"claude-sonnet-4-5","providerID":"anthropic","time":{"created":\(stamp),"completed":\(stamp)},"tokens":{"input":\(tokens - 1),"output":1,"reasoning":0,"cache":{"read":0,"write":0}},"cost":0}');
        """])
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
}
