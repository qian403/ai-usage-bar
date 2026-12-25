import Foundation

/// 呼叫 `aiusage` 的 Claude Code 工作階段用的是哪個帳號。
/// 狀態列指令會繼承工作階段的環境變數；stdin 的 JSON 沒有帳號欄位，所以不讀。
enum CurrentClaude {
    static func owner(environment: [String: String], home: String = NSHomeDirectory()) -> ClaudeAttribution.Owner {
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        // 經過閘道時，帳號由閘道決定，和設定資料夾登入的帳號無關。
        if let base = value("ANTHROPIC_BASE_URL"), URL(string: base)?.host() != "api.anthropic.com" {
            guard let session = value("CLAUDE_CODE_SESSION_ID"),
                  let data = try? Data(contentsOf: URL(filePath: home + "/.config/magpie/affinity.json")),
                  let who = route(data, session: session) else { return .unknown }
            guard who.hasPrefix("claude@") else { return .notClaude }
            return ClaudeAttribution(profiles: Array(ClaudeProfile.all(home: home).values)).owner(route: String(who.dropFirst("claude@".count)))
        }
        let profile = ClaudeProfile.load(folder: value("CLAUDE_CONFIG_DIR"), origin: "", home: home)
        return profile.email == nil ? .unknown : .account(profile.key)
    }

    /// magpie 記錄每個「模型|工作階段」最近由誰處理，例如「claude@email · 組織名稱」。換過模型時取最近的一筆。
    static func route(_ data: Data, session: String) -> String? {
        let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return entries.filter { $0.key.hasSuffix("|" + session) }.compactMap { $0.value as? [String: Any] }
            .max { ($0["at"] as? String ?? "") < ($1["at"] as? String ?? "") }?["who"] as? String
    }
}
