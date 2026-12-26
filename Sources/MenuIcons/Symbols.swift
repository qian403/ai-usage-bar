import AppKit

public enum Symbols {
    public static func isValid(_ name: String) -> Bool { NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil }

    public struct Entry: Sendable {
        public let name: String
        let text: String
        init(_ name: String, keywords: [String] = []) { (self.name, text) = (name, ([name] + keywords).joined(separator: " ").lowercased()) }
    }

    /// 系統沒有公開的清單，所以讀系統自己的資料檔；讀不到時只能輸入完整名稱。
    public static func all() -> [Entry] {
        let folder = URL(filePath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources")
        func read<T: Decodable>(_ file: String, _: T.Type) -> T? {
            (try? Data(contentsOf: folder.appending(path: file))).flatMap { try? PropertyListDecoder().decode(T.self, from: $0) }
        }
        let keywords = read("symbol_search.plist", [String: [String]].self) ?? [:]
        return (read("symbol_order.plist", [String].self) ?? []).filter { !$0.contains(scripts) }.map { Entry($0, keywords: keywords[$0] ?? []) }
    }
    /// 同一個符號的其他文字版本，系統會自己挑。
    private nonisolated(unsafe) static let scripts = /\.(ar|bn|el|gu|he|hi|ja|kn|km|ko|ml|mni|mr|my|or|pa|ru|sat|si|ta|te|th|zh|rtl)$/

    /// 每個字都要出現在名稱或關鍵字裡。輸入的剛好是有效名稱時排第一。
    public static func search(_ query: String, in entries: [Entry]) -> [String] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace), exact = words.joined(separator: ".")
        guard !words.isEmpty else { return entries.map(\.name) }
        let found = entries.filter { entry in words.allSatisfy { entry.text.contains($0) } }.map(\.name)
        return isValid(exact) ? [exact] + found.filter { $0 != exact } : found
    }
}
