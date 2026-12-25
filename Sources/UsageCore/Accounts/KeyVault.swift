import Foundation
import Security

/// 存起來的 key，連同它可以送往的主機。設定檔被改掉主機時，key 不會跟著送過去。
struct StoredKey: Sendable {
    let secret: Secret
    let origin: String

    init(_ secret: Secret, for origin: Origin) { (self.secret, self.origin) = (secret, origin.text) }

    /// 只給寫入 Keychain 用。
    fileprivate var data: Data? { try? JSONEncoder().encode(["key": secret.reveal(), "origin": origin]) }
    fileprivate init?(_ data: Data) {
        guard let item = try? JSONDecoder().decode([String: String].self, from: data), let secret = Secret(item["key"]), let origin = item["origin"] else { return nil }
        (self.secret, self.origin) = (secret, origin)
    }
}

/// 自訂服務商的 key 存放處。測試用記憶體版代替。
protocol KeyVault: Sendable {
    func read(_ id: UUID, interactive: Bool) async -> KeyReading
    /// 回傳 `errSecSuccess` 或錯誤代碼。
    func write(_ key: StoredKey, for id: UUID) async -> OSStatus
    func delete(_ id: UUID) async -> OSStatus
}
enum KeyReading: Sendable { case key(StoredKey), missing, denied(OSStatus) }

/// 本 app 自己的 Keychain 項目。查詢一定同時指定 service 與代號，不會碰到其他工具的。
struct KeychainVault: KeyVault {
    var service = "tw.chien.ai-usage-bar.custom-provider"

    private func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString]
    }
    /// 和其他登入共用佇列，因為「可否跳視窗」是整個程式共用的設定。
    private func run<T: Sendable>(interactive: Bool, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            KeychainLogin.queue.async {
                SecKeychainSetUserInteractionAllowed(interactive)
                defer { SecKeychainSetUserInteractionAllowed(false) }
                continuation.resume(returning: work())
            }
        }
    }

    func read(_ id: UUID, interactive: Bool) async -> KeyReading {
        await run(interactive: interactive) {
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query(id).merging([kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true]) { $1 } as CFDictionary, &result)
            if status == errSecItemNotFound { return .missing }
            guard status == errSecSuccess else { return .denied(status) }
            return (result as? Data).flatMap(StoredKey.init).map(KeyReading.key) ?? .missing
        }
    }
    func write(_ key: StoredKey, for id: UUID) async -> OSStatus {
        await run(interactive: true) {
            guard let data = key.data else { return errSecParam }
            let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData: data] as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(query(id).merging([kSecValueData: data, kSecAttrLabel: "AI Usage Bar"]) { $1 } as CFDictionary, nil)
        }
    }
    func delete(_ id: UUID) async -> OSStatus {
        await run(interactive: true) {
            let status = SecItemDelete(query(id) as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
    }
}
