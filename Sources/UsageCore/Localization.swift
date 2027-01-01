import Foundation
import Synchronization

/// 介面文字。原文是英文，翻譯在 `Resources/Localizable.xcstrings`，`scripts/build.sh` 會編進 app。
/// 不用系統的查表，是因為切換語言要立刻生效，而且小工具和 `aiusage` 也要跟著 app 的設定。
public enum Localization {
    private struct State { var code = "en"; var strings: Bundle?; var locale = Locale(identifier: "en") }
    private static let state = Mutex(State())

    /// app 與小工具用自己的資源；`aiusage` 在 `Contents/Helpers`，用 app 的。
    private static let resources: Bundle? = {
        let helper = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources")
        return [Bundle.main, helper.flatMap { Bundle(url: $0) }].compactMap(\.self).first { $0.path(forResource: "en", ofType: "lproj") != nil }
    }()

    /// 有翻譯的語言，由 app 裡的資源決定。
    public static let codes = (resources?.localizations ?? []).filter { $0 != "Base" }.sorted()
    /// 語言自己的名稱，例如「日本語」。
    public static func name(of code: String) -> String { Locale(identifier: code).localizedString(forIdentifier: code) ?? code }

    public static var locale: Locale { state.withLock { $0.locale } }

    /// `nil` 是跟隨系統。
    public static func use(_ choice: String?) {
        let code = choice.flatMap { codes.contains($0) ? $0 : nil } ?? Bundle.preferredLocalizations(from: codes, forPreferences: Locale.preferredLanguages).first ?? "en"
        let strings = resources?.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
        state.withLock { $0 = State(code: code, strings: strings, locale: locale(for: code, current: .current)) }
    }

    /// 語言和系統相同時沿用系統的地區設定。時間一律 24 小時制，表格欄位才放得下。
    static func locale(for code: String, current: Locale) -> Locale {
        let wanted = Locale.Language(identifier: code)
        let isSame = current.language.languageCode == wanted.languageCode && current.language.script == wanted.script
        var parts = Locale.Components(locale: isSame ? current : Locale(identifier: code == "zh-Hant" ? "zh_Hant_TW" : code))
        parts.hourCycle = .zeroToTwentyThree
        return Locale(components: parts)
    }

    fileprivate static func text(_ key: String) -> String {
        state.withLock { $0.strings }?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}

/// 畫面上所有日期與時間的寫法。
public enum DateText: CaseIterable {
    /// 12/25 06:21
    case stamp
    /// 06:21
    case clock
    /// 12/5
    case day
    /// 12/05，用在要對齊的欄位。
    case paddedDay
    /// 2026/12/25
    case date
    /// 2026/12
    case yearMonth
    /// 12月
    case month
}
public extension Date {
    /// 跟著 app 選的語言，不跟系統。直接產生文字，因為圖表的座標軸不理會畫面的 locale，用 `format:` 會變成系統的寫法。
    func text(_ style: DateText, locale: Locale = Localization.locale, timeZone: TimeZone = .current) -> String {
        let base = Date.FormatStyle(locale: locale, calendar: Day.calendar(timeZone), timeZone: timeZone)
        let format = switch style {
        case .stamp: base.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        case .clock: base.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        case .day: base.month(.defaultDigits).day()
        case .paddedDay: base.month(.twoDigits).day(.twoDigits)
        case .date: base.year().month(.twoDigits).day(.twoDigits)
        case .yearMonth: base.year().month(.twoDigits)
        case .month: base.month(.abbreviated)
        }
        // 中文的日期和時間之間是窄空格，「12/31 15:00」看起來會像連在一起。
        return formatted(format).replacing(/[\u{2009}\u{202F}]/, with: " ")
    }
}

/// 翻譯一段文字，參數依序填入 `%@`（或 `%1$@`、`%2$@`）。`key` 要直接寫字串，測試才找得到。
public func loc(_ key: String, _ arguments: String...) -> String {
    let text = Localization.text(key)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments)
}
/// 先記下來、顯示時才用 `loc` 翻譯的文字，讓測試知道它需要翻譯。
public func locKey(_ key: String) -> String { key }

public extension Meter {
    /// 顯示用的名稱。`name` 是存在紀錄裡的代號，不能改。
    var label: String { Self.label(name) }
    static func label(_ name: String) -> String {
        for (suffix, text) in [("每日", loc("Daily")), ("每週", loc("Weekly")), ("每月", loc("Monthly"))] where name.hasSuffix(suffix) {
            return name.dropLast(suffix.count) + text
        }
        return switch name { case "額外用量": loc("Extra usage"); case "隨用隨付": loc("Pay as you go"); default: name }
    }
}
