import Foundation
import Testing
@testable import UsageCore

/// 用暫存資料夾裡的 origin 與兩個 checkout，不連網。
private final class Lab {
    let home = NSTemporaryDirectory() + UUID().uuidString
    var app: String { home + "/app" }
    init() async throws {
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try await git(".", "init", "--quiet", "--bare", "-b", "main", "origin.git")
        try await git(".", "clone", "--quiet", "origin.git", "other")
        try await push("one")
        try await git(".", "clone", "--quiet", "origin.git", "app")
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }
    @discardableResult func git(_ folder: String, _ arguments: String...) async throws -> String {
        let identity = ["-c", "user.name=t", "-c", "user.email=t@example.com"]
        let data = try await runTool(try #require(GitLog.binary), ["-C", home + "/" + folder] + identity + arguments, environment: ["HOME": home, "PATH": "/usr/bin:/bin"], background: false)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: ((home + "/" + path) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: home + "/" + path, atomically: true, encoding: .utf8)
    }
    /// 從另一個 checkout 推一個新 commit 到 origin。
    func push(_ text: String, script: String = "exit 0") async throws {
        try write("other/file", text)
        try write("other/scripts/install.sh", script)
        try await commit("other")
        try await git("other", "push", "--quiet", "origin", "HEAD:main")
    }
    func commit(_ folder: String) async throws {
        try await git(folder, "add", "-A")
        try await git(folder, "commit", "--quiet", "-m", "x")
    }
    func update() async throws -> SourceUpdate {
        SourceUpdate(folder: app, commit: try await git("app", "rev-parse", "HEAD"), home: home, log: URL(filePath: home + "/update.log"))
    }
}

@Suite struct SourceUpdateTests {
    @Test func noticesNewCommitsOnly() async throws {
        let lab = try await Lab(), update = try await lab.update()
        #expect(try await update.isAvailable() == false)
        try await lab.push("two")
        #expect(try await update.isAvailable())
        // 只 fetch，不動工作目錄。
        #expect(try String(contentsOfFile: lab.app + "/file", encoding: .utf8) == "one")
        // 從還沒推的 commit 建置的 app 比較新。
        try await update.pull()
        try lab.write("app/file", "three")
        try await lab.commit("app")
        #expect(try await lab.update().isAvailable() == false)
    }
    @Test func leavesTheFolderAloneUnlessItIsCleanMain() async throws {
        let lab = try await Lab(), update = try await lab.update()
        try await lab.push("two")
        try lab.write("app/new", "draft")
        await #expect(throws: UpdateProblem.uncommittedChanges) { try await update.pull() }
        try await lab.commit("app")
        await #expect(throws: UpdateProblem.unpushedCommits) { try await update.pull() }
        try await lab.git("app", "switch", "--quiet", "-c", "work")
        await #expect(throws: UpdateProblem.notOnMain) { try await update.pull() }
        #expect(try String(contentsOfFile: lab.app + "/file", encoding: .utf8) == "one")
        await #expect(throws: UpdateProblem.noFolder) { try await SourceUpdate(folder: lab.home + "/none", commit: "", home: lab.home, log: update.log).pull() }
    }
    @Test func pullsAndRunsTheInstaller() async throws {
        let lab = try await Lab(), update = try await lab.update()
        try await lab.push("two", script: "cat file > ../ran; echo '/Applications/X.app'")
        try await lab.git("other", "tag", "v1.2.3")
        try await lab.git("other", "push", "--quiet", "origin", "v1.2.3")
        try await update.install { _ in }
        #expect(try String(contentsOfFile: lab.home + "/ran", encoding: .utf8) == "two")
        #expect(try await lab.git("app", "describe", "--tags") == "v1.2.3")
        #expect(update.unfinished() == nil && update.unfinished() == nil)
    }
    @Test func reportsWhyTheInstallerFailed() async throws {
        let lab = try await Lab(), update = try await lab.update()
        try await lab.push("two", script: "echo '[3/9] Compiling'; echo '/x/A.swift:1:2: error: no such thing'; echo 'error: fatalError'; exit 1")
        await #expect(throws: UpdateProblem.failed("/x/A.swift:1:2: error: no such thing")) { try await update.install { _ in } }
        #expect(!FileManager.default.fileExists(atPath: update.log.path))
        try "building\nerror: swap failed\n".write(to: update.log, atomically: true, encoding: .utf8)
        #expect(update.unfinished() == "error: swap failed")
    }
    @Test func offlineIsAnError() async throws {
        let lab = try await Lab(), update = try await lab.update()
        try FileManager.default.removeItem(atPath: lab.home + "/origin.git")
        await #expect(throws: UpdateProblem.self) { try await update.isAvailable() }
    }
    @Test func readsProgressAndSource() {
        #expect(SourceUpdate.progress("[1/80] a\n[40/80] b") == 0.5 && SourceUpdate.progress("x") == nil)
        #expect(SourceUpdate(info: [:], log: URL(filePath: "/tmp/x")) == nil)
    }
}
