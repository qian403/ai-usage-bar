import Foundation
import Testing
@testable import UsageCore

/// 直接讀原始碼與翻譯檔，缺翻譯就擋下來。
@Suite struct LocalizationTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable { var localizations: [String: Localization] }
        struct Localization: Decodable { var stringUnit: Unit }
        struct Unit: Decodable { var state: String; var value: String }
        var sourceLanguage: String
        var strings: [String: Entry]
    }
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let catalog: Catalog
    private let sources: [(name: String, text: String)]

    init() throws {
        catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: Self.root.appending(path: "Resources/Localizable.xcstrings")))
        sources = try files(in: Self.root.appending(path: "Sources").path, extension: "swift").map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    private func placeholders(_ text: String) -> [String] {
        var next = 0
        return text.matches(of: /%(?:(\d+)\$)?@/).map { match in next += 1; return match.1.map(String.init) ?? "\(next)" }.sorted()
    }

    @Test func everyStringIsTranslatedIntoEveryLanguage() {
        let languages = Set(catalog.strings.values.flatMap(\.localizations.keys))
        #expect(catalog.sourceLanguage == "en" && languages.isSuperset(of: ["en", "zh-Hant", "zh-Hans", "ja", "ko"]))
        for (key, entry) in catalog.strings {
            for language in languages {
                guard let unit = entry.localizations[language]?.stringUnit, unit.state == "translated", !unit.value.isEmpty else {
                    Issue.record("「\(key)」缺少 \(language) 的翻譯")
                    continue
                }
                #expect(placeholders(unit.value) == placeholders(key), "「\(key)」的 \(language) 參數不一致")
            }
            #expect(entry.localizations["en"]?.stringUnit.value == key)
        }
    }
    @Test func catalogMatchesTheSourceCode() {
        let used = Set(sources.flatMap { $0.text.matches(of: /\bloc(?:Key)?\("((?:[^"\\]|\\.)*)"/).map { String($0.1) } })
        #expect(used.subtracting(catalog.strings.keys).sorted() == [], "程式裡有、翻譯檔沒有")
        #expect(Set(catalog.strings.keys).subtracting(used).sorted() == [], "翻譯檔有、程式沒用到")
    }
    /// 直接寫在程式裡的中文不會被翻譯。存在紀錄裡的代號例外。
    @Test func noUntranslatedText() {
        let codes = ["每日", "每週", "每月", "額外用量", "隨用隨付", "未標示"]
        for (name, text) in sources {
            for line in text.split(separator: "\n") where !line.contains("legacyTitles = [") {
                var code = line.replacing(/(^|\s)\/\/.*/, with: "")
                for known in codes { code.replace(known + "\"", with: "\"") }
                #expect(!code.contains(/[\u{4E00}-\u{9FFF}\u{FF00}-\u{FF5E}、。・]/), "\(name)：\(line)")
            }
        }
    }
    @Test func localeFollowsTheLanguage() {
        let taiwan = Locale(identifier: "zh_TW"), britain = Locale(identifier: "en_GB")
        #expect(Localization.locale(for: "en", current: britain).region == "GB" && Localization.locale(for: "en", current: taiwan).language.languageCode == "en")
        #expect(Localization.locale(for: "zh-Hans", current: taiwan).language.script == "Hans")
        #expect(Localization.locale(for: "zh-Hant", current: taiwan).hourCycle == .zeroToTwentyThree)
        #expect(Localization.name(of: "ja") == "日本語")
    }
    /// 系統設成 12 小時制時，下午的時間也不能寫成上午。
    @Test(arguments: ["en", "zh-Hant", "zh-Hans", "ja", "ko"]) func timesUse24Hours(code: String) {
        for system in ["en_US", "zh_TW", "ko_KR", "ja_JP"] {
            let locale = Localization.locale(for: code, current: twelveHour(system)), day = Day.date("2026-06-15")
            for (hour, text) in [(0.0, "00:05"), (9, "09:05"), (12, "12:05"), (13, "13:05"), (23, "23:05")] {
                let date = day + hour * 3600 + 300
                #expect(date.text(.clock, locale: locale) == text && date.text(.stamp, locale: locale).hasSuffix(text), "\(system) \(text)")
            }
        }
    }
    private func twelveHour(_ system: String) -> Locale {
        var parts = Locale.Components(identifier: system)
        parts.hourCycle = .oneToTwelve
        return Locale(components: parts)
    }
    /// 系統是另一種語言時，日期仍照 app 選的語言寫。
    @Test(arguments: [
        ("zh_TW", "en", ["06/05, 13:05", "13:05", "6/5", "06/05", "06/05/2026", "06/2026", "Jun"]),
        ("en_US", "zh-Hant", ["06/05 13:05", "13:05", "6/5", "06/05", "2026/06/05", "2026/06", "6月"]),
        ("ko_KR", "ja", ["06/05 13:05", "13:05", "6/5", "06/05", "2026/06/05", "2026/06", "6月"]),
        ("zh_TW", "ko", ["06. 05. 13:05", "13:05", "6. 5.", "06. 05.", "2026. 06. 05.", "2026. 6.", "6월"]),
        ("en_GB", "zh-Hans", ["06/05 13:05", "13:05", "6/5", "06/05", "2026/06/05", "2026年6月", "6月"]),
        // 語言和系統相同時，沿用系統地區的寫法。
        ("en_GB", "en", ["05/06, 13:05", "13:05", "05/06", "05/06", "05/06/2026", "06/2026", "Jun"]),
    ]) func datesFollowTheAppLanguage(system: String, code: String, expected: [String]) {
        let date = Day.date("2026-06-05") + 13 * 3600 + 300, locale = Localization.locale(for: code, current: twelveHour(system))
        // 有些語言在日期和時間之間用窄空格。
        #expect(DateText.allCases.map { date.text($0, locale: locale).replacing(/\s/, with: " ") } == expected)
    }
    /// 日期與時間都要經過 `Date.text`，否則會變成系統的寫法。
    @Test func datesUseTheSharedText() {
        for (name, text) in sources where !["Localization.swift", "Diagnostics.swift"].contains(name) {
            for line in text.split(separator: "\n") {
                for banned in [".dateTime", "FormatStyle.date", "Date.FormatStyle(", "DateFormatter", "AxisValueLabel(format:", "style: .date", "style: .time", "style: .relative", "style: .timer", "formatted(date:"] {
                    #expect(!line.contains(banned), "\(name)：\(line)")
                }
            }
        }
    }
    @Test func metersKeepTheirCodeAndShowALabel() {
        #expect(["5h", "Fable 每週", "每月", "額外用量", "API"].map(Meter.label) == ["5h", "Fable Weekly", "Monthly", "Extra usage", "API"])
    }
    @Test func savedSectionTitlesFromBeforeAreRecognized() throws {
        let section = try JSONDecoder().decode(OverviewSection.self, from: Data(#"{"title":"用量","cards":[]}"#.utf8))
        #expect(section.title == "Usage" && OverviewSection("我的").name == "我的")
    }
}
