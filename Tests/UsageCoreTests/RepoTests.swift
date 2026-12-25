import Foundation
import Testing
@testable import UsageCore

private func row(_ project: String?, _ cost: Double?, day: String = "2026-06-10", tool: String = "claude") -> UsageRow {
    UsageRow(day: day, tool: tool, session: "s", model: "m", project: project, tokens: Tokens(input: 1), cost: cost)
}

/// 每個測試用自己的暫存資料夾當家目錄。
private final class Sandbox {
    let home: String
    init() throws {
        let path = NSTemporaryDirectory() + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let resolved = realpath(path, nil)!
        home = String(cString: resolved)
        free(resolved)
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }
    func folder(_ path: String) throws { try FileManager.default.createDirectory(atPath: home + "/" + path, withIntermediateDirectories: true) }
    func file(_ path: String, _ text: String) throws {
        try folder((path as NSString).deletingLastPathComponent)
        try text.write(toFile: home + "/" + path, atomically: true, encoding: .utf8)
    }
    func repo(_ path: String) throws { try file(path + "/.git/HEAD", "ref: refs/heads/main\n") }
    @discardableResult
    func git(_ folder: String, _ arguments: String..., time: String = "2026-06-10T12:00:00Z") async throws -> String {
        let environment = ["HOME": home, "PATH": "/usr/bin:/bin", "GIT_AUTHOR_DATE": time, "GIT_COMMITTER_DATE": time]
        return String(decoding: try await runTool(try #require(GitLog.binary), ["-C", home + "/" + folder] + arguments, environment: environment, background: false), as: UTF8.self)
    }
}

@Suite struct Repos {
    @Test func subfoldersWorktreesAndLinksShareOneRepo() throws {
        let box = try Sandbox(), main = box.home + "/code/app"
        try box.repo("code/app")
        try box.folder("code/app/web/src")
        try box.file("code/app/.git/worktrees/oak/commondir", "../..\n")
        try box.file("orca/workspaces/app/oak/.git", "gitdir: \(main)/.git/worktrees/oak\n")
        try FileManager.default.createSymbolicLink(atPath: box.home + "/link", withDestinationPath: box.home + "/code")
        let paths = [main, main + "/web/src", main + "/deleted/folder", box.home + "/orca/workspaces/app/oak", box.home + "/link/app",
                     box.home + "/orca/workspaces/app/gone", box.home + "/.codex/worktrees/1a2b/app"]
        let roots = RepoLocator.roots(of: Set(paths), home: box.home)
        for path in paths { #expect(roots[path] == main, "\(path)") }
        #expect([row(paths[0], 1), row(paths[3], 2), row("/other", 3), row(nil, 4)].mergingRepos(roots).map(\.project) == [main, main, "/other", nil])
    }
    @Test func unrelatedFoldersStayUnmatched() throws {
        let box = try Sandbox()
        try box.repo("") // 家目錄本身是 dotfiles repo
        try box.repo("a/app"); try box.repo("b/app"); try box.folder("notes")
        let twins = [box.home + "/a/app", box.home + "/b/app"]
        let lost = [box.home, box.home + "/notes", box.home + "/orca/workspaces/app/gone", box.home + "/orca/workspaces/other/gone", box.home + "/deleted/app", "/nowhere/app", "relative"]
        #expect(Set(RepoLocator.roots(of: Set(twins + lost), home: box.home).keys) == Set(twins)) // 同名的 repo 有兩個就不猜
    }
    @Test func submoduleIsItsOwnRepo() throws {
        let box = try Sandbox()
        try box.repo("app")
        try box.file("app/.git/modules/lib/HEAD", "ref: refs/heads/main\n")
        try box.file("app/lib/.git", "gitdir: ../.git/modules/lib\n")
        #expect(RepoLocator.root(of: box.home + "/app/lib", home: box.home) == box.home + "/app/lib")
    }
    @Test func onlyTheOwnersCommitsOnce() {
        func line(_ time: Int, _ email: String, _ name: String, _ subject: String) -> String { [String(time), email, name, subject].joined(separator: "\u{1f}") }
        let log = [line(1, "Me@example.com", "Old Name", "a"), line(1, "me@example.com", "Old Name", "a"), line(2, "1+me@users.noreply.github.com", "Old Name", "b"),
                   line(3, "2+x@users.noreply.github.com", "Someone", "c"), line(4, "x@example.com", "Me", "d"), line(5, "me@example.com", "Me", ""), "broken"].joined(separator: "\n")
        #expect(Set(GitLog.parse(log, email: "me@example.com", name: "Me").map(\.time.timeIntervalSince1970)) == [1, 2, 5])
    }
    @Test func costs() {
        func commit(_ day: String) -> Commit { Commit(time: Day.date(day) + 3600, subject: day) }
        let roots = ["/a/app": "/a/app", "/a/app/web": "/a/app", "/b/app": "/b/app", "/c/quiet": "/c/quiet", "/d/locked": "/d/locked"]
        let rows = [row("/a/app", 6), row("/a/app/web", 4), row("/b/app", nil), row("/c/quiet", 2), row("/d/locked", 1), row("/x", 5), row(nil, 3)]
        let commits = ["/a/app": ["2026-05-31", "2026-06-02", "2026-06-05", "2026-06-20", "2026-07-01"].map(commit), "/b/app": [commit("2026-06-05")], "/c/quiet": []]
        let result = CommitCosts(rows: rows, roots: roots, commits: commits, starts: ["/a/app": "2026-06-03"], from: "2026-06-01", through: "2026-06-30")
        #expect(result.repos.map(\.name) == ["a/app", "quiet", "locked", "b/app"] && result.repos.map(\.commits) == [2, 0, nil, 1])
        #expect(result.repos.map(\.average) == [5, nil, nil, nil] && result.unmatched.cost == 8)
        #expect(result.commits == 3 && result.average == 4) // 讀不到紀錄的 repo 不列入
        #expect(CommitCosts().average == nil)
    }
    @Test func readsARealRepository() async throws {
        let box = try Sandbox()
        try await box.git("", "init", "-q", "-b", "main", "app")
        try await box.git("app", "config", "user.name", "Me")
        try await box.git("app", "config", "user.email", "me@example.com")
        #expect(await GitLog.commits(in: box.home + "/app", since: parseISO("2026-01-01T00:00:00Z")!) == []) // 還沒有 commit
        func commit(_ folder: String, _ subject: String, _ time: String, _ extra: String...) async throws {
            try box.file(folder + "/" + subject, time)
            try await box.git(folder, "add", "-A")
            let environment = ["HOME": box.home, "PATH": "/usr/bin:/bin", "GIT_AUTHOR_DATE": time, "GIT_COMMITTER_DATE": time]
            _ = try await runTool(try #require(GitLog.binary), ["-C", box.home + "/" + folder, "commit", "-qm", subject] + extra, environment: environment, background: false)
        }
        try await commit("app", "early", "2026-01-01T12:00:00Z")
        try await commit("app", "one", "2026-06-10T12:00:00Z")
        try await box.git("app", "worktree", "add", "-q", "-b", "side", box.home + "/orca/workspaces/app/oak")
        try await commit("orca/workspaces/app/oak", "two", "2026-06-11T12:00:00Z")
        try await commit("app", "theirs", "2026-06-11T13:00:00Z", "--author=Someone <x@example.com>")
        try await box.git("app", "cherry-pick", "side", time: "2026-06-12T12:00:00Z")
        try box.file("app/one", "changed")
        try await box.git("app", "stash")
        let since = parseISO("2026-06-01T00:00:00Z")!
        #expect(await Set(GitLog.commits(in: box.home + "/app", since: since)?.map(\.subject) ?? []) == ["one", "two"])
        #expect(await GitLog.commits(in: box.home + "/app", since: since)?.count == 2)
        #expect(await GitLog.commits(in: box.home + "/missing", since: since) == nil)
        #expect(RepoLocator.root(of: box.home + "/orca/workspaces/app/oak", home: box.home) == box.home + "/app")
    }
}
