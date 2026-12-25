import Foundation
import Testing
@testable import UsageCore

@Suite struct PageTests {
    @Test func settingsSitsApartFromTheStatistics() {
        #expect(!Page.statistics.contains(.settings))
        #expect(Page.statistics + [.settings] == Page.allCases)
    }
    @Test func openingGoesToTheRequestedPage() {
        for current in Page.allCases {
            #expect(Page.opening(.settings, from: current) == .settings)
            #expect(Page.opening(.accounts, from: current) == .accounts)
        }
    }
    @Test func openingTheStatisticsKeepsThePageButLeavesSettings() {
        for current in Page.statistics { #expect(Page.opening(nil, from: current) == current) }
        #expect(Page.opening(nil, from: .settings) == .overview)
    }
    @Test func settingsHasNoUsageControls() {
        #expect(!Page.settings.isFilterable && !Page.settings.isRescannable)
        #expect(Page.allCases.filter { !$0.isFilterable } == [.overview, .accounts, .sources, .settings])
        #expect(Page.allCases.filter { !$0.isRescannable } == [.accounts, .settings])
    }
    /// 設定只在統計視窗裡，不能再有獨立的設定視窗。
    @Test func thereIsNoSettingsWindow() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for url in files(in: root.appending(path: "Sources/AIUsageBar").path, extension: "swift") {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains(/\bSettings\s*\{|\bSettingsLink\b|\bopenSettings\b/), "\(url.lastPathComponent)")
        }
    }
}
