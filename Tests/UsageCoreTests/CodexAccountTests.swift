import Foundation
import SQLite3
import Testing
@testable import UsageCore

/// 假的家目錄：`~/.codex` 登入 plus，Orca 登入 prolite，沒有真的憑證。
@Suite final class CodexAccounts {
    private let home = NSTemporaryDirectory() + UUID().uuidString
    private let orca = "/Library/Application Support/orca/codex-runtime-home/home"
    init() throws {
        try login("/.codex", "plus@example.com", account: "A", user: "u1")
        try login(orca, "lite@example.com", account: "B", user: "u2")
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }

    private func write(_ path: String, _ text: String) throws {
        let file = URL(filePath: home + path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    private func login(_ folder: String, _ email: String, account: String, user: String) throws {
        let claims = #"{"https://api.openai.com/profile":{"email":"\#(email)"},"https://api.openai.com/auth":{"chatgpt_user_id":"\#(user)"}}"#
        try write(folder + "/auth.json", #"{"tokens":{"access_token":"x.\#(Data(claims.utf8).base64EncodedString()).x","account_id":"\#(account)"}}"#)
    }
    private func session(_ folder: String, _ name: String, provider: String = "openai", account: String? = nil) throws {
        let creator = account.map { #","creator_account_id":"\#($0)""# } ?? ""
        try write("\(folder)/sessions/2026/\(name).jsonl", #"{"type":"session_meta","payload":{"model_provider":"\#(provider)"\#(creator)}}"# + "\n")
    }
    private func database(_ folder: String, _ rows: String) {
        var db: OpaquePointer?
        sqlite3_open(home + folder + "/state_5.sqlite", &db)
        sqlite3_exec(db, "create table threads(id text, rollout_path text, model_provider text, creator_account_id text, creator_user_id text); insert into threads values \(rows)", nil, nil, nil)
        sqlite3_close(db)
    }
    private func owners() -> [String: String?] {
        let files = CodexAttribution.files(home: home), attribution = CodexAttribution.load(files: files, home: home)
        return files.keys.reduce(into: [:]) { $0[$1] = .some(attribution.account(attribution.threads[$1])) }
    }

    @Test func sessionsGoToTheAccountThatCreatedThem() throws {
        try session("/.codex", "a", account: "A")
        try session("/.codex", "b", account: "B") // Orca 複製過來的
        try session(orca, "b", account: "B")
        try session("/.codex", "old")
        try session("/.codex", "gateway", provider: "custom", account: "A")
        try session("/.codex", "gone", account: "C")
        #expect(owners() == ["a": "codex|plus@example.com|A", "b": "codex|lite@example.com|B", "old": nil, "gateway": nil, "gone": "codex|C"])
    }
    @Test func aSingleAccountOwnsRecordsWithoutOne() throws {
        try FileManager.default.removeItem(atPath: home + "/Library")
        try session("/.codex", "old")
        try session("/.codex", "gateway", provider: "custom")
        #expect(owners() == ["old": "codex|plus@example.com|A", "gateway": nil])
    }
    @Test func membersOfOneWorkspaceAreToldApartByUser() throws {
        try login("/.codex-work", "other@example.com", account: "A", user: "u3")
        let logins = CodexAttribution.load(files: [:], home: home)
        #expect(logins.account(.init(provider: "openai", accountID: "A", userID: "u3")) == "codex|other@example.com|A")
        #expect(logins.account(.init(provider: "openai", accountID: "A", userID: nil)) == nil)
    }
    @Test func currentSession() {
        database("/.codex", "('t1','/x/t1.jsonl','openai','B','u2'),('t2','/x/t2.jsonl','custom',null,null),('t3','/x/t3.jsonl','openai',null,null)")
        func owner(_ environment: [String: String]) -> ClaudeAttribution.Owner? { CurrentCodex.owner(environment: environment, home: home) }
        #expect(owner([:]) == nil && owner(["CODEX_HOME": home + "/.codex"]) == nil)
        #expect(owner(["CODEX_THREAD_ID": "t1", "CLAUDECODE": "1"]) == nil)
        #expect(owner(["CODEX_THREAD_ID": "t1"]) == .account("codex|lite@example.com|B"))
        #expect(owner(["CODEX_THREAD_ID": "t2"]) == .other)
        #expect(owner(["CODEX_THREAD_ID": "t3"]) == .account("codex|plus@example.com|A"))
        #expect(owner(["CODEX_THREAD_ID": "new", "CODEX_HOME": home + orca]) == .account("codex|lite@example.com|B"))
        #expect(owner(["CODEX_THREAD_ID": "new", "CODEX_HOME": home + "/none"]) == .other)
    }
    @Test func blocksFollowTheSameRuleAsClaude() {
        let now = Date(timeIntervalSince1970: 112 * 3600)
        let blocks = CodexSplit.blocks(tokens: [100: 5, 104: 6, 105: 7, 111: 8], costs: [100: 1, 104: 2, 111: 0.5], account: "x", at: now)
        #expect(blocks.map(\.totalTokens) == [11, 7, 8] && blocks.map(\.costUSD) == [3, 0, 0.5] && blocks.map(\.isActive) == [false, false, true])
        var snapshot = Snapshot()
        snapshot.merge(blocks: CodexSplit.blocks(tokens: [111: 8], costs: [:], account: nil, at: now), since: nil)
        #expect(snapshot.currentBlock(at: now, account: nil) == nil) // 無法歸屬的 Codex 不會被當成 Claude 的
    }
    @Test func snapshotsStayWithTheirAccount() {
        let limits = [nil, "B"].map { RateLimit(windowMinutes: 10080, usedPercent: $0 == nil ? 1 : 2, resetsAt: .distantFuture, observedAt: .now, organizationID: $0) }
        #expect(Set(CodexLimits.quotas(limits).map { "\($0.organizationID ?? "")\($0.windows[0].usedPercent)" }) == ["1.0", "B2.0"])
    }
}
