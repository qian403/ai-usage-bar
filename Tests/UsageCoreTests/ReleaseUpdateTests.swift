import Foundation
import Testing
@testable import UsageCore

@Suite struct ReleaseUpdateTests {
    private func update(_ version: String = "1.9.0", tag: String = "v1.9.0", status: Int = 200) throws -> ReleaseUpdate {
        try #require(ReleaseUpdate(info: ["CFBundleShortVersionString": version]) { _ in (Data(#"{"tag_name":"\#(tag)"}"#.utf8), status) })
    }

    @Test(arguments: [("v1.9.0", nil), ("v1.8.9", nil), ("v1.10.0", "1.10.0"), ("v1.9.1", "1.9.1"), ("v2.0.0", "2.0.0")] as [(String, String?)])
    func noticesNewerVersionsOnly(tag: String, expected: String?) async throws {
        #expect(try await update(tag: tag).newerVersion() == expected)
    }
    @Test(arguments: ["1.10.0", "v2", "v2.0.0-beta", "v99999999999999999999.0.0", ""]) func rejectsOtherTags(tag: String) async throws {
        await #expect(throws: (any Error).self) { try await update(tag: tag).newerVersion() }
    }
    @Test(arguments: [403, 404, 301]) func failedRequestsAreErrors(status: Int) async throws {
        await #expect(throws: (any Error).self) { try await update(tag: "v2.0.0", status: status).newerVersion() }
    }
    /// 只送一般的 GET，不帶憑證，也不透露目前的版本。
    @Test func sendsNothingPersonal() async throws {
        let update = try #require(ReleaseUpdate(info: ["CFBundleShortVersionString": "1.9.0"]) { request in
            #expect(request.url == URL(string: "https://api.github.com/repos/qian403/ai-usage-bar/releases/latest"))
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.allHTTPHeaderFields == ["Accept": "application/json", "User-Agent": "AIUsageBar"])
            return (Data(#"{"tag_name":"v1.9.0"}"#.utf8), 200)
        })
        #expect(try await update.newerVersion() == nil)
    }
    @Test func onlyReleaseBuildsCheck() {
        #expect(ReleaseUpdate(info: ["CFBundleShortVersionString": "1.0.0"]) != nil)
        #expect(ReleaseUpdate(info: ["CFBundleShortVersionString": "1.0"]) == nil && ReleaseUpdate(info: [:]) == nil)
        #expect(ReleaseUpdate(info: ["CFBundleShortVersionString": "1.0.0", "SourceFolder": "/x"]) == nil)
    }
}
