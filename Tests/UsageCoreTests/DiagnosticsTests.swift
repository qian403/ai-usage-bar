import Foundation
import Testing
@testable import UsageCore

@Suite struct DiagnosticsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static func account(_ provider: Provider, _ identity: String, _ organization: String, _ state: Account.State) -> Account {
        var account = Account(id: "\(provider.rawValue)|\(identity)|org-id-123", provider: provider, identity: identity, organization: organization, organizationID: "org-id-123",
                              origins: ["Claude Code (~/.claude-secretfolder)"], state: state)
        account.source = .snapshot("~/.claude-secretfolder")
        account.updatedAt = now
        return account
    }
    private static func report(errors: [String]) -> String {
        var report = Diagnostics()
        (report.version, report.commit, report.system, report.language, report.updatedAt) = ("1.0", "abcdef1234567890", "27.3", "zh-Hant", now)
        report.accounts = [account(.claude, "alice@example.com", "Acme Rockets", .ready), account(.codex, "bob.lin@example.org", "Globex", .failed("HTTP 403")),
                           account(.copilot, "octo-alice", "", .needsAuthorization)]
        report.rows = [UsageRow(day: "2026-12-20", tool: "claude", session: "0b5d-session", model: "m", project: "/Users/alice/Work/moonshot", tokens: Tokens(input: 1), cost: 1, lastActivity: now)]
        report.privateNames = ["公司帳號"]
        report.services = [.claude, .github]
        report.events = [ServiceEvent(service: .claude, level: .degraded, title: "Elevated errors")]
        report.settings = [("hide personal info", true)]
        var log = ErrorLog()
        for message in errors { log.add(message, from: "usage", at: now) }
        report.errors = log.entries
        return report.text(at: now, installed: ["claude", "grok"])
    }

    @Test func containsWhatIsNeeded() {
        let text = Self.report(errors: ["HTTP 500 from server"])
        for part in ["AI Usage Bar 1.0 (abcdef1)", "macOS 27.3", "- claude: detected, last usage 2027-01-15T08:00:00Z", "- grok: detected, no usage", "- kilo: not detected",
                     "- #1 claude: ready, snapshot, 0 meters", "- #2 codex: failed (HTTP 403)", "- #3 copilot: needs access", "- claude: degraded", "- github: no known incident",
                     "- hide personal info: on", "usage: HTTP 500 from server"] { #expect(text.contains(part), "\(part)\n\(text)") }
    }

    @Test func servicesFollowTheSettings() {
        func text(_ change: (inout ServiceSettings) -> Void) -> String {
            var report = Diagnostics()
            report.services = [.claude, .github]
            change(&report.serviceSettings)
            return report.text(at: Self.now, installed: [])
        }
        let some = text { $0[.github] = false; $0[.windsurf] = true }
        #expect(some.contains("Services\n- claude: no known incident\n- github: not monitored\n- windsurf: no known incident\n\n"), "\(some)")
        let off = text { $0.isOn = false }
        #expect(off.contains("Services\n- monitoring off\n\n"), "\(off)")
    }

    @Test(arguments: [
        ("login alice@example.com expired", "alice"), ("no access for bob.lin", "bob.lin"), ("org Acme Rockets is disabled", "Rockets"), ("帳號 公司帳號 失敗", "公司"),
        ("can't open /Users/alice/Other Project/secret plan.md", "Other"), ("can't open /Users/alice/Other Project/secret plan.md", "plan"), ("no such file: ~/Clients/zeta/a.json", "zeta"),
        ("no such file: \(NSHomeDirectory())/Clients/zeta", NSUserName()), ("open /Volumes/Clients/zeta/a.json: denied", "zeta"), ("project moonshot has no data", "moonshot"),
        ("fatal: unable to access 'https://github.com/alice-co/hidden-repo.git/': 403", "hidden-repo"), ("https://user:pa55@host.example/x", "pa55"), ("clone git@github.com:alice-co/hidden-repo.git failed", "hidden-repo"),
        ("remote alice-co/hidden-repo not found", "hidden-repo"), ("Authorization: Bearer abc123", "abc123"), ("token=abc123", "abc123"), ("password: hunter2", "hunter2"), (#"api_key=abc123"#, "abc123"), ("Cookie: a=b; id=zz9", "zz9"),
        ("bad key sk-ant-oat01-ZyXwVu_1234567890-xyz", "ZyXwVu"), ("got eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc", "eyJ"), ("ghp_0123456789abcdefghijABCDEFGHIJ", "ghp_"),
        (#"Unexpected token in JSON: "please fix my login page""#, "login page"), ("parse error near `rm -rf build`", "rm"), ("parse failed\nuser: please write a poem", "poem"),
        ("session 0b5d-session is broken", "0b5d"),
    ]) func hidesPersonalInfo(message: String, secret: String) {
        let text = Self.report(errors: [message])
        #expect(!text.localizedCaseInsensitiveContains(secret), "\(text)")
    }
    /// 固定欄位也不能帶出帳號、組織、資料夾或工作階段。
    @Test func structuredPartsHoldNoNames() {
        let text = Self.report(errors: [])
        for secret in ["alice", "bob", "example", "Acme", "Globex", "octo", "org-id", "secretfolder", "moonshot", "/Users", "0b5d", "公司", "1234567890"] {
            #expect(!text.localizedCaseInsensitiveContains(secret), "\(secret)\n\(text)")
        }
    }
    @Test func keepsUsefulErrors() {
        let redactor = Redactor(names: [])
        for message in ["HTTP 503", "Rate limited", "Couldn’t connect", "token expired", "The source folder has uncommitted changes"] { #expect(redactor.clean(message) == message) }
        #expect(redactor.clean("fatal: unable to access 'https://github.com/a/b.git/': Could not resolve host: github.com") == "fatal: unable to access 'https://github.com/…': Could not resolve host: github.com")
    }
    @Test func errorLogKeepsTheLatest() {
        var log = ErrorLog()
        for index in 0..<30 { log.add("e\(index)", from: "usage", at: Self.now + Double(index)) }
        log.add("e29", from: "usage", at: Self.now + 99)
        #expect(log.entries.count == 20 && log.entries.last?.date == Self.now + 99 && log.entries.first?.message == "e10")
    }
}
