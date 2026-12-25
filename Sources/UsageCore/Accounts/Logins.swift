import CryptoKit
import Foundation
import Security

/// 本機的一筆登入。一律唯讀：不刷新、不寫回，過期就請擁有者回原工具登入。
struct Login: Sendable {
    var provider: Provider
    var token: Secret
    var accountID: String?
    var identity: String?
    var plan: String?
    var expires: Date?
    var origin: String

    func isExpired(at now: Date) -> Bool { expires.map { $0 <= now } ?? false }
}

enum LoginFiles {
    static func all() -> [Login] {
        func json(_ path: String) -> [String: Any] {
            (try? Data(contentsOf: URL(filePath: expand(path)))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let codex = ["~/.codex/auth.json", "~/.codex-oauth/auth.json",
                     "~/Library/Application Support/orca/codex-runtime-home/home/auth.json"].compactMap { Self.codex(json($0), origin: $0) }
        let shared = ["~/.local/share/opencode/auth.json", "~/.local/share/kilo/auth.json", "~/.pi/agent/auth.json"]
            .flatMap { openCode(json($0), origin: $0) }
        return newestPerAccount(codex + shared) + [cursor()].compactMap(\.self)
    }

    /// 同一個 ChatGPT 帳號常登入在多個工具，只用到期日最晚的那份。
    static func newestPerAccount(_ logins: [Login]) -> [Login] {
        var result: [Login] = []
        for login in logins {
            if let id = login.accountID, let index = result.firstIndex(where: { $0.provider == login.provider && $0.accountID == id }) {
                if login.expires ?? .distantPast > result[index].expires ?? .distantPast { result[index] = login }
            } else { result.append(login) }
        }
        return result
    }

    static func codex(_ json: [String: Any], origin: String) -> Login? {
        guard let tokens = json["tokens"] as? [String: Any], let raw = tokens["access_token"] as? String, let token = Secret(raw) else { return nil }
        let claims = jwtClaims(raw), auth = claims["https://api.openai.com/auth"] as? [String: Any]
        return Login(provider: .codex, token: token, accountID: tokens["account_id"] as? String,
                     identity: (claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String,
                     plan: (auth?["chatgpt_plan_type"] as? String)?.capitalized, expires: jwtExpiry(claims), origin: origin)
    }

    /// OpenCode、Kilo、pi 共用的格式：供應商名稱對應一組憑證。
    static func openCode(_ json: [String: Any], origin: String) -> [Login] {
        json.sorted { $0.key < $1.key }.compactMap { name, value in
            guard let entry = value as? [String: Any] else { return nil }
            let access = entry["access"] as? String
            let expires = (entry["expires"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            func login(_ provider: Provider, _ token: String?, id: String? = nil, identity: String? = nil, expires: Date? = nil) -> Login? {
                Secret(token).map { Login(provider: provider, token: $0, accountID: id, identity: identity, expires: expires, origin: origin) }
            }
            switch name {
            case "openai", "openai-codex":
                let email = (jwtClaims(access ?? "")["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String
                return login(.codex, access, id: entry["accountId"] as? String, identity: email, expires: expires)
            case "kilo": return login(.kilo, access, expires: expires)
            // refresh 欄位存的是 GitHub 核發的長效 token，access 是另外換來的 Copilot token。
            case "github-copilot": return login(.copilot, entry["refresh"] as? String)
            case "ollama-cloud": return login(.ollama, entry["key"] as? String)
            case "opencode-go": return login(.opencodeGo, entry["key"] as? String)
            default: return nil // 其他自訂閘道沒有已知的額度端點，不碰。
            }
        }
    }

    private static func cursor() -> Login? {
        let path = "~/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
        let rows = sqliteRows(expand(path), "select key, value from ItemTable where key in ('cursorAuth/accessToken','cursorAuth/cachedEmail','cursorAuth/stripeMembershipType')")
        return cursor(rows.reduce(into: [:]) { $0[$1[0]] = $1[1] }, origin: path)
    }
    static func cursor(_ values: [String: String], origin: String) -> Login? {
        // 新版 Cursor 會加密 token，那種不解，視為沒有登入資料。
        guard let raw = values["cursorAuth/accessToken"], raw.hasPrefix("eyJ"), let token = Secret(raw) else { return nil }
        let claims = jwtClaims(raw)
        return Login(provider: .cursor, token: token, accountID: (claims["sub"] as? String)?.split(separator: "|").last.map(String.init),
                     identity: values["cursorAuth/cachedEmail"], plan: values["cursorAuth/stripeMembershipType"]?.capitalized,
                     expires: jwtExpiry(claims), origin: origin)
    }

    static func jwtClaims(_ token: String) -> [String: Any] {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return [:] }
        var text = String(parts[1]).replacing("-", with: "+").replacing("_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    private static func jwtExpiry(_ claims: [String: Any]) -> Date? { (claims["exp"] as? Double).map { Date(timeIntervalSince1970: $0) } }
}

/// Keychain 裡的登入。列出項目只讀屬性，不會跳視窗；讀內容走系統 API，由 macOS 詢問擁有者。
struct KeychainLogin: Sendable, Hashable {
    var provider: Provider
    var service: String
    var account: String
    var origin: String
    var id: String { "keychain|\(service)|\(account)" }

    static func list() -> [KeychainLogin] {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[CFString: Any]] else { return [] }
        return pick(items.compactMap { item in
            (item[kSecAttrService] as? String).map { ($0, item[kSecAttrAccount] as? String ?? "") }
        }, profiles: claudeProfiles())
    }

    static func pick(_ items: [(service: String, account: String)], profiles: [String: String]) -> [KeychainLogin] {
        let prefix = "Claude Code-credentials"
        return items.compactMap { service, account in
            if service == prefix { return KeychainLogin(provider: .claude, service: service, account: account, origin: "Claude Code") }
            if service.hasPrefix(prefix + "-") {
                let hash = String(service.dropFirst(prefix.count + 1))
                return KeychainLogin(provider: .claude, service: service, account: account, origin: profiles[hash] ?? "Claude Code（\(hash)）")
            }
            // gh 會存兩份相同的，一份沒有帳號名稱。
            if service == "gh:github.com", !account.isEmpty { return KeychainLogin(provider: .copilot, service: service, account: account, origin: "GitHub CLI") }
            return nil
        }.sorted { ($0.service, $0.account) < ($1.service, $1.account) }
    }

    /// Claude Code 用設定目錄路徑的 SHA-256 前 8 碼區分項目。
    private static func claudeProfiles() -> [String: String] {
        let profiles = expand("~/Library/Application Support/orca/claude-profiles")
        let orca = ((try? FileManager.default.contentsOfDirectory(atPath: profiles)) ?? []).map { ("\(profiles)/\($0)/home", "Claude Code（Orca \($0.prefix(4))）") }
        return ([(expand("~/.claude"), "Claude Code（~/.claude）")] + orca).reduce(into: [:]) {
            $0[SHA256.hash(data: Data($1.0.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()] = $1.1
        }
    }

    var isPrimary: Bool { service == "Claude Code-credentials" }

    /// 逐一讀取，因為「可否跳視窗」是整個程式共用的設定。
    private static let queue = DispatchQueue(label: "keychain", qos: .userInitiated)

    enum Outcome: Sendable { case login(Login), denied, unusable }

    /// `interactive` 只在擁有者按下授權時為 true，這時 macOS 會跳視窗詢問；
    /// 其餘時候禁止互動，沒被永遠允許的項目會直接失敗，不會打擾人。
    func read(interactive: Bool) async -> Outcome {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                SecKeychainSetUserInteractionAllowed(interactive)
                defer { SecKeychainSetUserInteractionAllowed(false) }
                let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                              kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true]
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                guard status == errSecSuccess, let data = result as? Data else {
                    return continuation.resume(returning: status == errSecItemNotFound ? .unusable : .denied)
                }
                continuation.resume(returning: parse(data).map(Outcome.login) ?? .unusable)
            }
        }
    }

    func parse(_ data: Data) -> Login? {
        if provider == .copilot {
            var text = String(decoding: data, as: UTF8.self)
            let marker = "go-keyring-base64:"
            if text.hasPrefix(marker) { text = Data(base64Encoded: String(text.dropFirst(marker.count))).map { String(decoding: $0, as: UTF8.self) } ?? "" }
            return Secret(text).map { Login(provider: .copilot, token: $0, identity: account, origin: origin) }
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any], let token = Secret(oauth["accessToken"] as? String) else { return nil }
        return Login(provider: .claude, token: token, plan: (oauth["subscriptionType"] as? String)?.capitalized,
                     expires: (oauth["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }, origin: origin)
    }
}
