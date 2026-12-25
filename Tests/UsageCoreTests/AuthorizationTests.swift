import Foundation
import Security
import Testing
@testable import UsageCore

@Suite("授權讀取") struct AuthorizationTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let old = KeychainLogin(provider: .claude, service: "old", account: "a", origin: "Orca", modified: Date(timeIntervalSince1970: 1))
    private let new = KeychainLogin(provider: .claude, service: "new", account: "a", origin: "magpie", modified: Date(timeIntervalSince1970: 2))

    private final class Asked: @unchecked Sendable { var services: [String] = [] }
    private func login(expiresIn seconds: TimeInterval) -> KeychainLogin.Outcome {
        .login(Login(provider: .claude, token: Secret("假的")!, expires: now + seconds, origin: "x"))
    }
    /// 回傳提示，以及依序問了哪些項目。`later` 是之後不跳視窗時讀到的結果。
    private func unlock(_ answers: [String: KeychainLogin.Outcome], later: KeychainLogin.Outcome? = nil) async -> (String?, [String]) {
        let asked = Asked()
        let store = AccountStore { item, interactive in
            if interactive { asked.services.append(item.service) }
            return interactive ? answers[item.service]! : later ?? answers[item.service]!
        }
        return (await store.unlock([old, new], at: now), asked.services)
    }

    @Test func asksNewestFirstAndStopsWhenUsable() async {
        #expect(await unlock(["new": login(expiresIn: 60), "old": login(expiresIn: 60)]) == (nil, ["new"]))
    }
    @Test func oneFailureDoesNotBlockTheOther() async {
        #expect(await unlock(["new": .denied(errSecAuthFailed), "old": login(expiresIn: 60)]) == (nil, ["new", "old"]))
        #expect(await unlock(["new": .unusable, "old": login(expiresIn: 60)]) == (nil, ["new", "old"]))
        #expect(await unlock(["new": login(expiresIn: -1), "old": login(expiresIn: 60)]) == (nil, ["new", "old"]))
    }
    @Test func reportsFailure() async {
        #expect(await unlock(["new": .denied(errSecAuthFailed), "old": .denied(errSecAuthFailed)]) == ("Access failed (-25293)", ["new", "old"]))
        // 按了拒絕就不再跳下一個視窗。
        #expect(await unlock(["new": .denied(errSecUserCanceled), "old": login(expiresIn: 60)]) == ("Canceled", ["new"]))
    }
    @Test func noticesTemporaryPermission() async {
        #expect(await unlock(["new": login(expiresIn: 60), "old": .unusable], later: .denied(errSecAuthFailed)) == ("Allowed only once", ["new"]))
    }
}
