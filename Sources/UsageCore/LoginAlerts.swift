import Foundation

public enum LoginIssue: String, Codable, CaseIterable, Sendable { case needsLogin, needsAuthorization }

public extension Account {
    /// 要擁有者自己處理才會恢復的登入問題。連不上或限流不算。
    var loginIssue: LoginIssue? {
        switch state {
        case _ where isUnused: nil
        case .needsLogin: .needsLogin
        case .needsAuthorization: .needsAuthorization
        case .ready, .outdated, .failed: nil
        }
    }
}

/// 登入通知的判斷。同一帳號的同一種問題只提醒一次，恢復後才重新計算。
public struct LoginAlerts: Codable, Equatable, Sendable {
    private struct Mark: Codable, Equatable { var issue: LoginIssue; var since: Date; var told: [LoginIssue] = [] }
    private var marks: [String: Mark] = [:]
    /// 工具換 token 的空檔也會短暫查不到，下一次查詢還是一樣才算數。
    static let settling: TimeInterval = 1800
    /// token 幾小時就到期，工具下次使用時會自己換新，所以閒置一天以上才提醒。
    static let idle: TimeInterval = 86_400

    public init() {}

    public mutating func check(_ accounts: [Account], at now: Date) -> [(account: Account, issue: LoginIssue)] {
        accounts.compactMap { account in
            guard let issue = account.loginIssue else {
                // 連不上時不知道登入好了沒，紀錄留著。
                if account.state == .ready || account.state == .outdated { marks[account.id] = nil }
                return nil
            }
            var mark = marks[account.id] ?? Mark(issue: issue, since: now)
            if mark.issue != issue { (mark.issue, mark.since) = (issue, now) }
            defer { marks[account.id] = mark }
            let isDue = if issue == .needsLogin, let expired = account.loginExpiredAt { now.timeIntervalSince(expired) >= Self.idle }
                else { now.timeIntervalSince(mark.since) >= Self.settling }
            guard isDue, !mark.told.contains(issue) else { return nil }
            mark.told.append(issue)
            return (account, issue)
        }
    }
}
