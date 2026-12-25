import AppKit
import SwiftUI
import UsageCore

extension Calendar {
    static var mondayFirst: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }
}
extension View {
    /// 套用語言。換語言時整個重建，所有文字才會一起更新。
    func localized(_ language: String?) -> some View { environment(\.locale, Localization.locale).id(language) }
}
extension Int {
    /// 1,234
    var grouped: String { formatted(.number.locale(Localization.locale)) }
}
extension Calendar {
    /// 從週一開始的星期名稱。
    func weekdays(_ symbols: KeyPath<Calendar, [String]>) -> [String] {
        var calendar = self
        calendar.locale = Localization.locale
        let names = calendar[keyPath: symbols]
        return Array(names[1...] + names[..<1])
    }
}

extension Double {
    var money: String {
        formatted(.currency(code: "USD").presentation(.narrow).precision(.fractionLength(self >= 1000 ? 0 : 2)).locale(Localization.locale))
    }
    /// 座標軸刻度：整數不帶小數。
    var axisMoney: String { self == rounded() ? formatted(.currency(code: "USD").presentation(.narrow).precision(.fractionLength(0)).locale(Localization.locale)) : money }
}
extension Summary {
    /// 路徑的尾端才辨識得出專案，模型名稱則是頭尾都重要。
    var truncation: Text.TruncationMode { label.contains("/") ? .head : .middle }
    /// 「+」表示另有模型沒有公開價格。
    var costText: String { hasPriced ? cost.money + (hasUnpriced && cost > 0 ? "+" : "") : "—" }
}
extension Date {
    var countdown: String { shortDuration(timeIntervalSinceNow) }
}
extension FormatStyle where Self == Date.FormatStyle {
    /// 12/25 06:21
    static var stamp: Date.FormatStyle { .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits) }
}

/// 固定順序的分類色，淺色與深色各選一階。顏色跟著工具走，不隨排名改變。
enum Palette {
    static let slots: [Color] = [
        (0x257DE0, 0x338CED), (0xF47230, 0xE76624), (0x00B894, 0x00A888), (0xF2A600, 0xD28E05),
        (0xEE7FAC, 0xE24D8B), (0x008A17, 0x0AAC23), (0x6A4CE2, 0x9887EF), (0xEC4647, 0xEB6263),
    ].map(dynamic)
    /// 同一家的帳號，第一個沿用 Claude 的橘色。
    static let accounts = [slots[1], slots[0], slots[2], slots[6], slots[3]]
    static let toolOrder = ["codex", "claude", "opencode", "omp", "kilo", "antigravity", "vscode", "pi"]

    static func tool(_ id: String) -> Color { toolOrder.firstIndex(of: id).map { slots[$0] } ?? .gray }

    private static func dynamic(_ pair: (Int, Int)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? pair.1 : pair.0
            return NSColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }
}

enum TokenKind: String, CaseIterable, Identifiable {
    case cacheRead = "Cache read", cacheWrite = "Cache write", input = "Input", output = "Output"
    var id: String { rawValue }
    var color: Color { Palette.slots[Self.allCases.firstIndex(of: self)!] }
    func value(_ t: Tokens) -> Int {
        switch self { case .input: t.input; case .output: t.output; case .cacheWrite: t.cacheWrite; case .cacheRead: t.cacheRead }
    }
}
