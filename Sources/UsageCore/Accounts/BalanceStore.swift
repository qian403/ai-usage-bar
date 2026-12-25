import Foundation
import Security

/// 一個服務商最近一次的結果。失敗時保留先前查到的數字。
public struct BalanceReading: Hashable, Sendable {
    public var balances: [Balance] = []
    public var updatedAt: Date?
    public var failure: BalanceFailure?
    public init() {}
}

/// 查自訂服務商的餘額，並保管 key。間隔與退避和其他帳號一樣。
public actor BalanceStore {
    private let vault: any KeyVault
    private let api: BalanceAPI
    private var readings: [UUID: BalanceReading] = [:]
    private var attemptedAt: [UUID: Date] = [:]
    private var backoffs: [UUID: Backoff] = [:]
    /// 每次編輯或刪除就加一，讓還在路上的舊結果作廢。
    private var versions: [UUID: Int] = [:]

    public init() { self.init(vault: KeychainVault(), api: BalanceAPI()) }
    init(vault: any KeyVault, api: BalanceAPI) { (self.vault, self.api) = (vault, api) }

    /// 自動更新至少隔 10 分鐘，手動至少隔 1 分鐘。
    public func refresh(_ providers: [CustomProvider], manual: Bool = false, at now: Date = .now) async -> [UUID: BalanceReading] {
        let due = providers.filter {
            now.timeIntervalSince(attemptedAt[$0.id] ?? .distantPast) > (manual ? 60 : 590) && backoffs[$0.id, default: Backoff()].until <= now
        }
        for provider in due { attemptedAt[provider.id] = now }
        await withTaskGroup(of: Void.self) { tasks in
            for provider in due { tasks.addTask { await self.update(provider, interactive: false, at: now) } }
        }
        return readings
    }

    /// 擁有者按下授權，macOS 會自己跳視窗詢問。
    public func authorize(_ provider: CustomProvider) async -> [UUID: BalanceReading] {
        await update(provider, interactive: true, at: .now)
        return readings
    }

    private func update(_ provider: CustomProvider, interactive: Bool, at now: Date) async {
        let id = provider.id, version = versions[id, default: 0]
        var result: Result<[Balance], BalanceAPI.Failed>
        do { result = .success(try await api.balances(of: provider, key: try await key(for: provider, interactive: interactive))) }
        catch { result = .failure(error as? BalanceAPI.Failed ?? .init(reason: .offline)) }
        guard version == versions[id, default: 0] else { return }
        var reading = readings[id] ?? BalanceReading()
        switch result {
        case .success(let balances):
            (reading.balances, reading.updatedAt, reading.failure) = (balances, now, nil)
            backoffs[id] = nil
        case .failure(let error):
            reading.failure = error.reason
            // 讀不到 key 就沒有連線，不必退避。
            if ![.missingKey, .needsAuthorization].contains(error.reason) { backoffs[id, default: Backoff()].fail(at: now, retryAfter: error.retryAfter) }
        }
        readings[id] = reading
    }

    /// key 屬於別的主機時當作沒有，要重新輸入。
    private func key(for provider: CustomProvider, interactive: Bool) async throws -> StoredKey {
        switch await vault.read(provider.id, interactive: interactive) {
        case .key(let key) where key.origin == provider.origin?.text: return key
        case .key, .missing: throw BalanceAPI.Failed(reason: .missingKey)
        case .denied: throw BalanceAPI.Failed(reason: .needsAuthorization)
        }
    }

    // MARK: 編輯

    /// 用還沒儲存的設定查一次。沒輸入 key 就用存著的那把。沒選格式時順便找出來。
    public func test(_ provider: CustomProvider, key text: String) async -> Result<(format: CustomProvider.Format, balances: [Balance]), BalanceFailure> {
        do {
            let key = if let secret = Secret(text), let origin = provider.origin { StoredKey(secret, for: origin) } else { try await key(for: provider, interactive: true) }
            guard let format = provider.format else { return .success(try await api.detect(provider, key: key)) }
            return .success((format, try await api.balances(of: provider, key: key)))
        } catch { return .failure((error as? BalanceAPI.Failed)?.reason ?? .offline) }
    }

    /// 存 key。沒輸入時檢查存著的還能不能用在這個主機。成功後舊的讀數作廢。
    public func save(_ provider: CustomProvider, key text: String) async -> BalanceFailure? {
        guard let origin = provider.origin else { return .missingKey }
        if let secret = Secret(text) {
            let status = await vault.write(StoredKey(secret, for: origin), for: provider.id)
            guard status == errSecSuccess else { return .keychain(Int(status)) }
        } else {
            do { _ = try await key(for: provider, interactive: true) } catch { return (error as? BalanceAPI.Failed)?.reason ?? .missingKey }
        }
        forget(provider.id)
        return nil
    }

    /// 刪掉 key。失敗時回傳原因，服務商要留著，才能再刪一次。
    public func delete(_ id: UUID) async -> BalanceFailure? {
        let status = await vault.delete(id)
        guard status == errSecSuccess else { return .keychain(Int(status)) }
        forget(id)
        return nil
    }

    private func forget(_ id: UUID) {
        versions[id, default: 0] += 1
        (readings[id], attemptedAt[id], backoffs[id]) = (nil, nil, nil)
    }
}
