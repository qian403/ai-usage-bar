import CryptoKit
import Foundation
import Security

/// 本機的一筆登入。一律唯讀：不刷新、不寫回，過期就請擁有者回原工具登入。
struct Login: Sendable {
    var provider: Provider
    var token: Secret
    var accountID: String?
    var userID: String?
    var identity: String?
    var organization: String?
    var organizationID: String?
    var plan: String?
    var expires: Date?
    var origin: String

    var accountKey: String { Account.key(provider, identity: identity, organizationID: organizationID, fallback: origin) }
    func isExpired(at now: Date) -> Bool { expires.map { $0 <= now } ?? false }
}

enum LoginFiles {
    static func all() -> [Login] {
        func json(_ path: String) -> [String: Any] {
            (try? Data(contentsOf: URL(filePath: expand(path)))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let codex = CodexHome.all().compactMap { CodexHome.login($0.path, origin: $0.origin) }
        let shared = [("OpenCode", "~/.local/share/opencode/auth.json"), ("Kilo", "~/.local/share/kilo/auth.json"), ("pi", "~/.pi/agent/auth.json")]
            .flatMap { openCode(json($1), origin: $0) }
        return codex + shared + [cursor()].compactMap(\.self)
    }

    static func codex(_ json: [String: Any], origin: String) -> Login? {
        guard let tokens = json["tokens"] as? [String: Any], let raw = tokens["access_token"] as? String, let token = Secret(raw) else { return nil }
        let claims = jwtClaims(raw), auth = claims["https://api.openai.com/auth"] as? [String: Any], id = tokens["account_id"] as? String
        return Login(provider: .codex, token: token, accountID: id, userID: auth?["chatgpt_user_id"] as? String,
                     identity: (claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String
                         ?? jwtClaims(tokens["id_token"] as? String ?? "")["email"] as? String, organizationID: id,
                     plan: (auth?["chatgpt_plan_type"] as? String)?.capitalized, expires: jwtExpiry(claims), origin: origin)
    }

    /// OpenCode、Kilo、pi 共用的格式：供應商名稱對應一組憑證。
    static func openCode(_ json: [String: Any], origin: String) -> [Login] {
        json.sorted { $0.key < $1.key }.compactMap { name, value in
            guard let entry = value as? [String: Any] else { return nil }
            let access = entry["access"] as? String
            let expires = (entry["expires"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            func login(_ provider: Provider, _ token: String?, id: String? = nil, identity: String? = nil, expires: Date? = nil) -> Login? {
                Secret(token).map { Login(provider: provider, token: $0, accountID: id, identity: identity, organizationID: id, expires: expires, origin: origin) }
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
        return cursor(rows.reduce(into: [:]) { $0[$1[0]] = $1[1] }, origin: "Cursor")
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

/// Claude Code 設定資料夾裡的帳號資料。這是一般設定檔，不含憑證。
struct ClaudeProfile: Equatable, Sendable {
    var origin: String
    var email: String?
    var organization: String?
    var organizationID: String?
    var plan: String?
    var seat: String?
    var accountID: String?
    /// 組織名稱原文，用來和其他工具的紀錄對應。
    var fullOrganization: String?
    /// 這個資料夾登入過的所有帳號。
    var knownAccountIDs: [String] = []
    var key: String { Account.key(.claude, identity: email, organizationID: organizationID, fallback: origin) }

    init(origin: String, config: Data? = nil) {
        self.origin = origin
        guard let config, let json = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              let account = json["oauthAccount"] as? [String: Any] else { return }
        accountID = account["accountUuid"] as? String
        seat = account["seatTier"] as? String
        fullOrganization = account["organizationName"] as? String
        knownAccountIDs = (json["knownAccounts"] as? [String: Any]).map { Array($0.keys) } ?? []
        email = account["emailAddress"] as? String
        organizationID = account["organizationUuid"] as? String
        // 個人帳號的組織名稱是自動產生的「<email>'s Organization」，沒有資訊量。
        organization = (account["organizationName"] as? String).flatMap { name in name.contains(email ?? "\u{0}") ? nil : name }
        plan = (account["organizationType"] as? String).map { $0.replacing(/^claude_/, with: "").capitalized }
    }

    /// Keychain 項目的後綴是設定資料夾路徑 SHA-256 的前 8 碼；預設項目沒有後綴。
    static func suffix(_ folder: String) -> String {
        SHA256.hash(data: Data(folder.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 沒有指定資料夾就是預設登入，它的設定檔在 `~/.claude.json`，和指定 `~/.claude` 不同。
    static func load(folder: String?, origin: String, home: String = NSHomeDirectory()) -> ClaudeProfile {
        let paths = folder.map { ["\($0)/.config.json", "\($0)/.claude.json"] } ?? [home + "/.claude.json"]
        return ClaudeProfile(origin: origin, config: paths.lazy.compactMap { try? Data(contentsOf: URL(filePath: $0)) }.first)
    }

    /// 用 `CLAUDE_CONFIG_DIR` 分開登入多個帳號時，慣例是放在 `~/.claude-work` 這類資料夾。
    static func customFolders(home: String = NSHomeDirectory()) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".claude") && $0 != ".claude" }.sorted().map { "\(home)/\($0)" }
            .filter { folder in [".config.json", ".claude.json"].contains { FileManager.default.fileExists(atPath: "\(folder)/\($0)") } }
    }

    static func all(home: String = NSHomeDirectory()) -> [String: ClaudeProfile] {
        func expand(_ path: String) -> String { path.replacing(/^~/, with: home) }
        func children(_ parent: String, _ suffix: String = "") -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: expand(parent))) ?? []).map { "\(expand(parent))/\($0)\(suffix)" }
        }
        var result = ["": load(folder: nil, origin: "Claude Code", home: home)]
        let folders = ["~/.claude", "~/.config/claude"].map { (expand($0), "Claude Code (\($0))") }
            + customFolders(home: home).map { ($0, "Claude Code (~\($0.dropFirst(home.count)))") }
            + children("~/Library/Application Support/orca/claude-profiles", "/home").map { ($0, "Orca") }
            + children("~/.config/magpie/claude-accounts").map { ($0, "magpie") }
        for (folder, origin) in folders where FileManager.default.fileExists(atPath: folder) { result[suffix(folder)] = load(folder: folder, origin: origin) }
        return result
    }
}

/// Keychain 裡的登入。列出項目只讀屬性，不會跳視窗；讀內容走系統 API，由 macOS 詢問擁有者。
struct KeychainLogin: Sendable, Hashable {
    var provider: Provider
    var service: String
    var account: String
    var origin: String
    var identity: String?
    var organization: String?
    var organizationID: String?
    var plan: String?
    var seat: String?
    var modified: Date?
    /// 對不到任何現存的設定資料夾。
    var isOrphan = false
    var id: String { "keychain|\(service)|\(account)" }

    struct Item { var service: String; var account = ""; var modified: Date? }

    static func list() -> [KeychainLogin] {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[CFString: Any]] else { return [] }
        return pick(items.compactMap { item in
            (item[kSecAttrService] as? String).map {
                Item(service: $0, account: item[kSecAttrAccount] as? String ?? "", modified: item[kSecAttrModificationDate] as? Date)
            }
        }, profiles: ClaudeProfile.all())
    }

    static func pick(_ items: [Item], profiles: [String: ClaudeProfile]) -> [KeychainLogin] {
        let prefix = "Claude Code-credentials"
        return items.compactMap { item in
            if item.service == prefix || item.service.hasPrefix(prefix + "-") {
                let suffix = String(item.service.dropFirst(prefix.count + 1)), profile = profiles[suffix]
                return KeychainLogin(provider: .claude, service: item.service, account: item.account,
                                     origin: profile?.origin ?? "Claude Code (\(suffix))", identity: profile?.email,
                                     organization: profile?.organization, organizationID: profile?.organizationID, plan: profile?.plan, seat: profile?.seat,
                                     modified: item.modified, isOrphan: profile == nil)
            }
            // gh 會存兩份相同的，一份沒有帳號名稱。
            if item.service == "gh:github.com", !item.account.isEmpty {
                return KeychainLogin(provider: .copilot, service: item.service, account: item.account, origin: "GitHub CLI",
                                     identity: item.account, modified: item.modified)
            }
            return nil
        }.sorted { ($0.service, $0.account) < ($1.service, $1.account) }
    }

    var isPrimary: Bool { service == "Claude Code-credentials" }

    /// 逐一讀取，因為「可否跳視窗」是整個程式共用的設定。
    private static let queue = DispatchQueue(label: "keychain", qos: .userInitiated)

    enum Outcome: Sendable { case login(Login), denied(OSStatus), unusable }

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
                    return continuation.resume(returning: status == errSecItemNotFound ? .unusable : .denied(status))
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
            return Secret(text).map { Login(provider: .copilot, token: $0, identity: identity, origin: origin) }
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any], let token = Secret(oauth["accessToken"] as? String) else { return nil }
        return Login(provider: .claude, token: token, identity: identity, organization: organization, organizationID: organizationID,
                     plan: (oauth["subscriptionType"] as? String)?.capitalized ?? plan,
                     expires: (oauth["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }, origin: origin)
    }
}
