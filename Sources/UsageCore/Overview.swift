import CoreGraphics
import Foundation

/// 總覽頁的卡片種類。新增一種卡片：在這裡加一個 case，再到 `OverviewCardView` 接上畫面。
public enum CardKind: String, Codable, CaseIterable, Sendable {
    case lifetime, usage, trend, dailyHeatmap, hourHeatmap, quota, quotaPace, worth
    case tools, models, projects, sessions, cacheRate, commitCost, weeklyDigest

    public enum Option: Sendable { case span, tool, account, metric }
    /// 這種卡片可以調整什麼。
    public var options: Set<Option> {
        switch self {
        case .usage, .models, .projects, .sessions, .cacheRate, .commitCost: [.span, .tool]
        case .tools: [.span]
        case .trend: [.span, .tool, .metric]
        case .dailyHeatmap: [.tool, .account, .metric]
        case .hourHeatmap: [.span, .tool, .account]
        case .quota: [.account]
        case .lifetime, .quotaPace, .worth, .weeklyDigest: []
        }
    }
    /// 圖表太窄就看不清楚，所以不給最小的尺寸。
    public var sizes: [CardSize] {
        switch self { case .trend, .dailyHeatmap, .hourHeatmap, .quotaPace: [.wide, .large]; default: CardSize.allCases }
    }
}

/// 小是一欄，寬是兩欄，大是整列。
public enum CardSize: String, Codable, CaseIterable, Sendable { case small, wide, large }

public enum Metric: String, Codable, CaseIterable, Sendable { case cost, tokens }

public struct OverviewCard: Codable, Hashable, Identifiable, Sendable {
    /// `account` 的特殊值：跟著正在使用的帳號走。
    public static let activeAccount = "active"

    public var id = UUID()
    public var kind: CardKind
    public var size: CardSize
    public var span: DateSpan
    public var tool: String?
    public var account: String?
    public var metric: Metric

    public init(_ kind: CardKind, _ size: CardSize? = nil, span: DateSpan = .d30, metric: Metric = .cost) {
        (self.kind, self.size, self.span, self.metric) = (kind, size ?? kind.sizes[0], span, metric)
    }
    /// 種類不認得就失敗，由外層略過；其他欄位缺少或不認得時用預設值。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(CardKind.self, forKey: .kind))
        id = (try? c.decode(UUID.self, forKey: .id)) ?? id
        if let saved = try? c.decode(CardSize.self, forKey: .size), kind.sizes.contains(saved) { size = saved }
        span = (try? c.decode(DateSpan.self, forKey: .span)) ?? span
        tool = try? c.decode(String.self, forKey: .tool)
        account = try? c.decode(String.self, forKey: .account)
        metric = (try? c.decode(Metric.self, forKey: .metric)) ?? metric
    }
}

public struct OverviewSection: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    public var isCollapsed = false
    public var cards: [OverviewCard]

    public init(_ title: String, _ cards: [OverviewCard] = []) { (self.title, self.cards) = (title, cards) }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init((try? c.decode(String.self, forKey: .title)) ?? "", try c.decode([Lossy<OverviewCard>].self, forKey: .cards).compactMap(\.value))
        id = (try? c.decode(UUID.self, forKey: .id)) ?? id
        isCollapsed = (try? c.decode(Bool.self, forKey: .isCollapsed)) ?? false
    }
}

/// 解不開的元素變成 nil，不讓整份版面失效。
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: any Decoder) { value = try? T(from: decoder) }
}

public struct OverviewLayout: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public var version = currentVersion
    public var sections: [OverviewSection]

    public init(_ sections: [OverviewSection]) { self.sections = sections }
    public init(from decoder: any Decoder) throws {
        // 以後改格式時，依 version 在這裡轉換。
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode([Lossy<OverviewSection>].self, forKey: .sections).compactMap(\.value))
    }

    public static var standard: OverviewLayout {
        OverviewLayout([
            OverviewSection("用量", [.init(.lifetime, .wide), .init(.usage, span: .today), .init(.usage, span: .thisWeek), .init(.usage, span: .thisMonth), .init(.weeklyDigest)]),
            OverviewSection("活動", [.init(.dailyHeatmap, .large), .init(.hourHeatmap, .large, span: .d90)]),
            OverviewSection("額度", [.init(.quota, .wide), .init(.worth)]),
            OverviewSection("分析", [.init(.trend, .large), .init(.tools), .init(.models), .init(.projects), .init(.commitCost), .init(.cacheRate), .init(.sessions)]),
        ])
    }

    // MARK: 存取

    private static let key = "overview"
    /// 沒有存過或整份解不開時用預設版面。
    public static func load(from defaults: UserDefaults) -> OverviewLayout {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(OverviewLayout.self, from: $0) } ?? .standard
    }
    public func save(to defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    public static func reset(in defaults: UserDefaults) { defaults.removeObject(forKey: key) }

    // MARK: 編輯

    private func position(of card: UUID) -> (section: Int, card: Int)? {
        for (s, section) in sections.enumerated() { if let c = section.cards.firstIndex(where: { $0.id == card }) { return (s, c) } }
        return nil
    }
    /// 放到另一張卡片的位置：往後拖就排在它後面，往前拖就排在它前面。
    public mutating func move(card: UUID, onto target: UUID) {
        guard card != target, let from = position(of: card), let to = position(of: target) else { return }
        // 同一區塊往後拖時，先移除會讓目標往前一格，所以原本的索引正好是它的後面。
        let moved = sections[from.section].cards.remove(at: from.card)
        sections[to.section].cards.insert(moved, at: to.card)
    }
    /// 放到區塊的最後。
    public mutating func move(card: UUID, toEndOf section: UUID) {
        guard let from = position(of: card), let to = sections.firstIndex(where: { $0.id == section }) else { return }
        sections[to].cards.append(sections[from.section].cards.remove(at: from.card))
    }
    /// 在同一區塊內往前或往後一格。
    public mutating func move(card: UUID, by offset: Int) {
        guard let at = position(of: card), sections[at.section].cards.indices.contains(at.card + offset) else { return }
        sections[at.section].cards.swapAt(at.card, at.card + offset)
    }
    public mutating func remove(card: UUID) {
        if let at = position(of: card) { sections[at.section].cards.remove(at: at.card) }
    }
    public mutating func moveSection(_ id: UUID, by offset: Int) {
        guard let from = sections.firstIndex(where: { $0.id == id }), sections.indices.contains(from + offset) else { return }
        sections.swapAt(from, from + offset)
    }
}

/// 卡片的排列：由左到右，放不下就換列。同一列等高，換列時剩下的空間由該列平分，所以不留洞。
public enum CardGrid {
    public static let spacing = 12.0, minimumColumn = 230.0

    public static func columns(for width: Double) -> Int { min(4, max(1, Int((width + spacing) / (minimumColumn + spacing)))) }

    /// `height` 是第幾張卡片在某個寬度下需要的高度。
    public static func frames(_ sizes: [CardSize], width: Double, height: (Int, Double) -> Double) -> [CGRect] {
        let columns = columns(for: width), unit = (width - spacing * Double(columns - 1)) / Double(columns)
        func span(_ size: CardSize) -> Int { switch size { case .small: 1; case .wide: min(2, columns); case .large: columns } }
        var rows: [[Int]] = [], used = columns
        for index in sizes.indices {
            let need = span(sizes[index])
            if used + need > columns { rows.append([]); used = 0 }
            rows[rows.count - 1].append(index)
            used += need
        }
        var frames: [CGRect] = [], y = 0.0
        for (number, row) in rows.enumerated() {
            let free = columns - row.reduce(0) { $0 + span(sizes[$1]) }
            let extra = number < rows.count - 1 ? Double(free) * (unit + spacing) / Double(row.count) : 0
            var x = 0.0, line: [CGRect] = []
            for index in row {
                let count = Double(span(sizes[index])), w = unit * count + spacing * (count - 1) + extra
                line.append(CGRect(x: x, y: y, width: w, height: height(index, w)))
                x += w + spacing
            }
            let tallest = line.map(\.height).max() ?? 0
            frames += line.map { CGRect(x: $0.minX, y: y, width: $0.width, height: tallest) }
            y += tallest + spacing
        }
        return frames
    }
}
