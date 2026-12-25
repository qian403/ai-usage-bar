import CoreGraphics
import Foundation

/// 總覽頁的卡片種類。新增一種卡片：在這裡加一個 case，再到 `OverviewCardView` 接上畫面。
public enum CardKind: String, Codable, CaseIterable, Sendable {
    case lifetime, usage, trend, dailyHeatmap, hourHeatmap, quota, quotaPace, worth
    case tools, models, projects, sessions, cacheRate, commitCost, weeklyDigest, serviceStatus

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
        case .lifetime, .quotaPace, .worth, .weeklyDigest, .serviceStatus: []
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

    /// 顯示用的名稱。預設的名稱跟著語言走，自己取的照原樣。
    public var name: String {
        get { loc(title) }
        // 欄位沒改過也可能寫回來，這時不能把譯文存成名稱。
        set { if newValue != name { title = newValue } }
    }
    /// 有多語言之前，預設名稱存的是中文。
    private static let legacyTitles = ["用量": "Usage", "活動": "Activity", "額度": "Quota", "分析": "Analysis", "新區塊": "New section"]

    public init(_ title: String, _ cards: [OverviewCard] = []) { (self.title, self.cards) = (Self.legacyTitles[title] ?? title, cards) }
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
            OverviewSection(locKey("Usage"), [.init(.lifetime, .wide), .init(.usage, span: .today), .init(.usage, span: .thisWeek), .init(.usage, span: .thisMonth), .init(.weeklyDigest)]),
            OverviewSection(locKey("Activity"), [.init(.dailyHeatmap, .large), .init(.hourHeatmap, .large, span: .d90)]),
            OverviewSection(locKey("Quota"), [.init(.quota, .wide), .init(.worth)]),
            OverviewSection(locKey("Analysis"), [.init(.trend, .large), .init(.tools), .init(.models), .init(.projects), .init(.commitCost), .init(.cacheRate), .init(.sessions)]),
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

    public func position(of card: UUID) -> (section: Int, card: Int)? {
        for (s, section) in sections.enumerated() { if let c = section.cards.firstIndex(where: { $0.id == card }) { return (s, c) } }
        return nil
    }
    /// 放到區塊的第幾個位置，索引以卡片先拿出來之後為準。
    public mutating func move(card: UUID, to slot: BoardSlot) {
        guard let from = position(of: card), sections.indices.contains(slot.section) else { return }
        let moved = sections[from.section].cards.remove(at: from.card)
        sections[slot.section].cards.insert(moved, at: min(slot.index, sections[slot.section].cards.count))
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

/// 卡片在哪個區塊的第幾個位置。
public struct BoardSlot: Hashable, Sendable {
    public var section, index: Int
    public init(section: Int, index: Int) { (self.section, self.index) = (section, index) }
}

/// 整個總覽頁由上到下的內容。全部放在同一個版面裡，卡片換區塊時仍是同一個畫面，不會重新載入。
public enum BoardItem: Hashable, Sendable {
    case header(UUID), card(UUID, CardSize), add(UUID), footer
}

public extension OverviewLayout {
    func items(isEditing: Bool) -> [BoardItem] {
        sections.flatMap { section -> [BoardItem] in
            let cards = isEditing || !section.isCollapsed ? section.cards.map { BoardItem.card($0.id, $0.size) } : []
            return [.header(section.id)] + cards + (isEditing ? [.add(section.id)] : [])
        } + (isEditing ? [.footer] : [])
    }

    /// 拖曳中的卡片該排在哪裡：逐一試算每個位置，選排好之後離卡片中心最近的。
    /// 結果只看卡片拖到哪，和目前的順序幾乎無關，所以大小不同的卡片換位時不會來回跳。
    func slot(for card: UUID, at center: CGPoint, width: Double, height: (BoardItem) -> Double) -> BoardSlot? {
        guard let from = position(of: card) else { return nil }
        let current = BoardSlot(section: from.section, index: from.card)
        func distance(_ slot: BoardSlot) -> Double {
            var layout = self
            layout.move(card: card, to: slot)
            let items = layout.items(isEditing: true)
            let frames = Board.frames(items, width: width) { index, _ in height(items[index]) }
            guard let index = items.firstIndex(where: { if case .card(card, _) = $0 { true } else { false } }) else { return .infinity }
            return hypot(frames[index].midX - center.x, frames[index].midY - center.y)
        }
        let slots = sections.enumerated().flatMap { number, section in
            (0...section.cards.count - (number == from.section ? 1 : 0)).map { BoardSlot(section: number, index: $0) }
        }
        guard let best = slots.map({ (slot: $0, distance: distance($0)) }).min(by: { $0.distance < $1.distance }) else { return nil }
        // 差不多近就不動，免得手抖時在分界上切換。
        return best.distance < distance(current) - 8 ? best.slot : current
    }
}

public enum Board {
    public static func frames(_ items: [BoardItem], width: Double, height: (Int, Double) -> Double) -> [CGRect] {
        var frames: [CGRect] = [], y = 0.0, index = 0
        while index < items.count {
            var sizes: [CardSize] = []
            grid: for item in items[index...] {
                switch item {
                case .card(_, let size): sizes.append(size)
                case .add: sizes.append(.small)
                case .header, .footer: break grid
                }
            }
            if sizes.isEmpty {
                if index > 0 { y += 24 }
                frames.append(CGRect(x: 0, y: y, width: width, height: height(index, width)))
                index += 1
            } else {
                let start = index
                if start > 0 { y += 10 }
                frames += CardGrid.frames(sizes, width: width) { height(start + $0, $1) }.map { $0.offsetBy(dx: 0, dy: y) }
                index += sizes.count
            }
            y = Double(frames.map(\.maxY).max() ?? 0)
        }
        return frames
    }
}
