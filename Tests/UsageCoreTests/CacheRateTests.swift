import Foundation
import Testing
@testable import UsageCore

@Suite struct CacheHits {
    private func row(_ tool: String, _ project: String?, _ tokens: Tokens) -> UsageRow {
        UsageRow(day: "2026-06-10", tool: tool, session: "s", model: "m", project: project, tokens: tokens, cost: nil)
    }
    @Test func shareOfAllInput() {
        #expect([row("claude", nil, Tokens(input: 10, output: 999, cacheWrite: 10, cacheRead: 60))].total().cacheRate == 0.75)
        #expect([row("claude", nil, Tokens(output: 5))].total().cacheRate == nil)
    }
    @Test func byToolAndProject() {
        let rates = CacheRates(rows: [
            row("claude", "/app", Tokens(input: 10, cacheRead: 90)), row("codex", "/app/web", Tokens(input: 100)),
            row("codex", "/other", Tokens(input: 25, cacheRead: 75)), row("vscode", "/chat", Tokens(input: 10_000)), row("codex", "/empty", Tokens(output: 3)),
        ], roots: ["/app": "/app", "/app/web": "/app"])
        #expect(rates.tools.map(\.id) == ["codex", "claude"] && rates.tools.map(\.cacheRate) == [0.375, 0.9])
        #expect(rates.projects.map(\.id) == ["/app", "/other"] && rates.projects.map(\.cacheRate) == [0.45, 0.75])
        #expect(rates.overall.cacheRate == 0.55)
    }
}
