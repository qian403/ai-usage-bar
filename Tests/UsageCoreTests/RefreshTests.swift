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

    func store() -> UsageStore { UsageStore(binary: binary, directory: data) }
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
