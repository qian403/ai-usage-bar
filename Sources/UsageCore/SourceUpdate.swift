import Foundation

public enum UpdateProblem: LocalizedError, Equatable {
    case noFolder, notOnMain, uncommittedChanges, unpushedCommits
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noFolder: loc("The source folder can’t be read")
        case .notOnMain: loc("The source folder isn’t on the main branch")
        case .uncommittedChanges: loc("The source folder has uncommitted changes")
        case .unpushedCommits: loc("The source folder has commits that aren’t on GitHub")
        case .failed(let reason): reason
        }
    }
}

/// 從 build 這個 app 的 checkout 更新。連線只有 `git fetch`，用擁有者平常的 git 登入。
public struct SourceUpdate: Sendable {
    /// checkout 的位置與這個 app 的 commit，`scripts/build.sh` 寫在 Info.plist。
    let folder: String
    let commit: String
    let home: String
    /// 建置與安裝的輸出。app 會在途中被換掉，所以寫到檔案，不能用 pipe。
    let log: URL

    /// 發布版沒有 checkout，回傳 nil。
    public init?(info: [String: Any], log: URL) {
        guard let folder = info["SourceFolder"] as? String, let commit = info["SourceCommit"] as? String else { return nil }
        self.init(folder: folder, commit: commit, home: NSHomeDirectory(), log: log)
    }
    init(folder: String, commit: String, home: String, log: URL) { (self.folder, self.commit, self.home, self.log) = (folder, commit, home, log) }

    // MARK: 檢查

    /// GitHub 的 main 是不是比這個 app 新。不動工作目錄。
    public func isAvailable() async throws -> Bool {
        try await git("fetch", "--quiet", "origin", "main")
        // 從還沒推上去的 commit 建置的 app 不算舊。
        guard try await git("rev-parse", "origin/main") != commit else { return false }
        return await isAncestor(commit, of: "origin/main")
    }

    /// 只有乾淨、在 main、而且能直接快轉的 checkout 才動。
    func pull() async throws {
        guard try await git("rev-parse", "--abbrev-ref", "HEAD") == "main" else { throw UpdateProblem.notOnMain }
        guard try await git("status", "--porcelain").isEmpty else { throw UpdateProblem.uncommittedChanges }
        try await git("fetch", "--quiet", "origin", "main")
        guard await isAncestor("HEAD", of: "origin/main") else { throw UpdateProblem.unpushedCommits }
        try await git("merge", "--quiet", "--ff-only", "origin/main")
        // 只抓 main 不會帶到 tag，而 build.sh 靠 tag 決定版本號。抓不到只影響顯示，不擋更新。
        _ = try? await git("fetch", "--quiet", "--tags", "origin")
    }

    private func isAncestor(_ old: String, of new: String) async -> Bool {
        (try? await git("merge-base", "--is-ancestor", old, new)) != nil
    }

    @discardableResult private func git(_ arguments: String...) async throws -> String {
        guard let binary = GitLog.binary, FileManager.default.fileExists(atPath: folder + "/.git") else { throw UpdateProblem.noFolder }
        // 沒有登入時直接失敗，不要等人在看不到的終端機輸入密碼。
        let environment = environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]) { $1 }
        do {
            let data = try await runTool(binary, ["-C", folder] + arguments, environment: environment, background: true, timeout: 60)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { throw UpdateProblem.failed(Self.reason(error.localizedDescription) ?? loc("git didn’t respond")) }
    }

    private var environment: [String: String] {
        ["HOME": home, "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
    }

    // MARK: 更新

    /// 拉新版並執行 `scripts/install.sh`。成功的話這個 app 會在途中結束，由新版接手，所以正常不會返回。
    public func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await pull()
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log), process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [folder + "/scripts/install.sh"]
        process.currentDirectoryURL = URL(filePath: folder)
        process.environment = environment
        (process.standardOutput, process.standardError, process.standardInput) = (output, output, FileHandle.nullDevice)
        process.qualityOfService = .userInitiated
        try process.run()
        while process.isRunning {
            try? await Task.sleep(for: .seconds(1))
            if let value = Self.progress(text) { progress(value) }
        }
        guard process.terminationStatus != 0 else { return }
        defer { try? FileManager.default.removeItem(at: log) }
        throw UpdateProblem.failed(Self.reason(text) ?? loc("Build failed"))
    }

    private var text: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// 換檔途中失敗時 app 已經重開，由重開的 app 補上原因。安裝成功的紀錄最後一行是 app 的位置。
    public func unfinished() -> String? {
        guard FileManager.default.fileExists(atPath: log.path) else { return nil }
        defer { try? FileManager.default.removeItem(at: log) }
        let last = text.split(separator: "\n").last ?? ""
        return last.hasSuffix(".app") ? nil : Self.reason(text) ?? loc("Build failed")
    }

    /// SwiftPM 會印出「[12/80]」。
    static func progress(_ text: String) -> Double? {
        guard let step = text.matches(of: /\[(\d+)\/(\d+)\]/).last, let done = Double(step.1), let all = Double(step.2), all > 0 else { return nil }
        return min(1, done / all)
    }
    /// 給人看的一行：第一個寫著錯誤的，沒有就用最後一行。
    static func reason(_ text: String) -> String? {
        let lines = text.replacing(/\u{1B}\[[0-9;]*m/, with: "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (lines.first { $0.contains(/^(fatal|error):|: error:/) } ?? lines.last).map { String($0.prefix(300)) }
    }
}
