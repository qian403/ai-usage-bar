import Foundation

// MARK: 選單列的圖示

public struct MenuIcon: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case symbol
        /// 自己匯入的圖片。
        case image
        /// 最緊的額度畫成圓環。
        case quota
    }
    public static let standardSymbol = "gauge.with.dots.needle.50percent"
    public static let symbols = [standardSymbol, "chart.bar.fill", "chart.pie.fill", "chart.line.uptrend.xyaxis", "hourglass", "bolt.fill",
                                 "sparkles", "brain", "terminal", "cpu", "circle.hexagongrid.fill"]

    public var isShown = true
    public var kind = Kind.symbol
    public var symbol = standardSymbol
    /// 匯入的圖片只取形狀，顏色跟著選單列。
    public var isTemplate = true
    public init() {}
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isShown = (try? c.decode(Bool.self, forKey: .isShown)) ?? true
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .symbol
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? Self.standardSymbol
        isTemplate = (try? c.decode(Bool.self, forKey: .isTemplate)) ?? true
    }

    private static let key = "menuIcon"
    public static func load(from defaults: UserDefaults) -> MenuIcon { defaults.decoded(key) ?? MenuIcon() }
    public func save(to defaults: UserDefaults) { defaults.encode(self, Self.key) }

    /// 沒有文字時一定有圖示，否則選單列上什麼都沒有，也點不到。
    public func isShown(besides title: String) -> Bool { isShown || title.isEmpty }
    public func isShown(besides text: MenuText) -> Bool { isShown || !text.hasContent }
    /// 圓環要用到、但背景平常不查的供應商。
    public func extraProviders(besides text: MenuText) -> Set<Provider> {
        kind == .quota && isShown(besides: text) ? MenuText.beyondBackground(Provider.allCases) : []
    }
}

// MARK: 選單列圖示旁的文字

/// 選單列文字裡的一項。
public struct MenuItem: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 正在使用的 Claude 帳號的 5h 額度，查不到時改為費用。
        case current
        case cost, tokens, tightest
        /// `account` 的 `meter`。
        case quota
    }
    public var kind: Kind
    /// `Account.id`，或 `OverviewCard.activeAccount`。
    public var account: String?
    /// `Meter.name`。
    public var meter: String?
    public var id: String { [kind.rawValue, account ?? "", meter ?? ""].joined(separator: "\n") }

    public init(_ kind: Kind) { self.kind = kind }
    public static func quota(_ account: String, _ meter: String) -> MenuItem {
        var item = MenuItem(.quota)
        (item.account, item.meter) = (account, meter)
        return item
    }
    var isComplete: Bool { kind != .quota || account != nil && meter != nil }
}

/// 選單列文字的一段。連續幾段屬於同一個對象時，名稱只寫一次。
public struct MenuPart: Hashable, Sendable {
    public var name: String?
    public var value: String
    public init(_ value: String, name: String? = nil) { (self.value, self.name) = (value, name) }
    public init(_ meter: Meter, name: String? = nil) {
        self.init("\(Self.label(meter.name)) \(Int(meter.usedPercent.rounded()))%", name: name)
    }
    /// 有這個帳號，但目前沒有讀數。
    public init(missing meter: String, name: String?) { self.init(Self.label(meter) + " —", name: name) }
    private static func label(_ meter: String) -> String { meter == "每週" ? loc("wk") : Meter.label(meter) }
}

public struct MenuText: Codable, Hashable, Sendable {
    /// 關掉就只有圖示。
    public var isShown = true
    public var items = [MenuItem(.current)]
    public init() {}
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isShown = (try? c.decode(Bool.self, forKey: .isShown)) ?? true
        var seen: Set<String> = []
        items = try c.decode([Lossy<MenuItem>].self, forKey: .items).compactMap(\.value).filter { $0.isComplete && seen.insert($0.id).inserted }
    }

    private static let key = "menuText"
    public static func load(from defaults: UserDefaults) -> MenuText { defaults.decoded(key) ?? MenuText() }
    public func save(to defaults: UserDefaults) { defaults.encode(self, Self.key) }

    public var hasContent: Bool { isShown && !items.isEmpty }

    /// 顯示的數字是從本機紀錄算的，看不到畫面時也要讀得勤一點。
    public func readsUsage(hasCurrentQuota: Bool) -> Bool {
        isShown && items.contains { [.cost, .tokens].contains($0.kind) || $0.kind == .current && !hasCurrentQuota }
    }
    /// 背景平常不查、但這裡有顯示的供應商。
    public var extraProviders: Set<Provider> {
        guard isShown else { return [] }
        return Self.beyondBackground(items.reduce(into: Set<Provider>()) { found, item in
            if item.kind == .tightest { found.formUnion(Provider.allCases) }
            if item.kind == .quota, let provider = item.account?.split(separator: "|").first.flatMap({ Provider(rawValue: String($0)) }) { found.insert(provider) }
        })
    }
    static func beyondBackground(_ providers: some Sequence<Provider>) -> Set<Provider> { Set(providers.filter { !AccountStore.Scope.background.includes($0) }) }

    /// `part` 只會問到有顯示的項目，沒有資料時回傳 nil。
    public func text(limit: Int = 44, part: (MenuItem) -> MenuPart?) -> String {
        isShown ? Self.join(items.compactMap(part), limit: limit) : ""
    }

    /// 放不下時從後面整項拿掉，不把數字切一半。
    static func join(_ parts: [MenuPart], limit: Int) -> String {
        var text = ""
        for (index, part) in parts.enumerated() {
            let isSame = index > 0 && parts[index - 1].name == part.name && part.name != nil
            let next = text + (index == 0 ? "" : isSame ? " " : " · ") + (isSame ? "" : part.name.map { shorten($0) + " " } ?? "") + part.value
            let room = limit - (index < parts.count - 1 ? 2 : 0)
            if index > 0, width(next) > room { return text + " …" }
            text = next
        }
        return text
    }
    /// 名稱的頭尾都留著，相近的名稱才分得出來。
    static func shorten(_ name: String, to limit: Int = 14) -> String {
        guard width(name) > limit else { return name }
        var head = name[...], tail = name[...]
        while width(head) > (limit - 1) * 3 / 5 { head.removeLast() }
        while width(tail) > limit - 1 - width(head) { tail.removeFirst() }
        return head.trimmingCharacters(in: .whitespaces) + "…" + tail.trimmingCharacters(in: .whitespaces)
    }
    /// 中日韓文字佔兩格。
    static func width(_ text: some StringProtocol) -> Int { text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x1100 && !(0x2000...0x2E7F).contains($1.value) ? 2 : 1) } }
}

public extension [Account] {
    /// 用得最多的一項額度。沒有週期的不算，超過一天的舊讀數也不算。
    func tightest(at now: Date) -> (account: Account, meter: Meter)? {
        filter { !$0.isUnused && $0.isFresh(at: now) }
            .flatMap { account in account.meters.filter { $0.length != nil && $0.isValid(at: now) }.map { (account: account, meter: $0) } }
            .reduce(nil) { best, next in best.map { $0.meter.usedPercent >= next.meter.usedPercent } ?? false ? best : next }
    }
    /// 選單列用的短名稱，以 `Account.id` 為鍵。同一家只有一個帳號時就用供應商的名稱。
    func menuNames(custom: [String: String] = [:], isPrivate: Bool = false) -> [String: String] {
        func short(_ provider: Provider) -> String { provider == .codex ? "Codex" : provider.name }
        let names = map { account -> String in
            if let name = custom[account.id], !name.isEmpty { return name }
            if count(where: { $0.provider == account.provider && !$0.isUnused }) == 1, !account.isUnused { return short(account.provider) }
            let title = title(of: account, isPrivate: isPrivate)
            // 同一個 email 有好幾個組織時，標題是「email · 組織」，組織才分得出來。
            if let organization = title.split(separator: " · ").dropFirst().last { return String(organization) }
            return Status.short(title).replacing(account.provider.name, with: short(account.provider))
        }
        // 不同家可能是同一個 email。
        return Dictionary(zip(self, names).map { account, name in
            (account.id, names.count { $0 == name } > 1 ? "\(short(account.provider)) \(name)" : name)
        }) { $1 }
    }
}
public extension Account {
    func isFresh(at now: Date) -> Bool { updatedAt.map { now.timeIntervalSince($0) <= 86_400 } ?? false }
    /// 還成立的讀數。
    func reading(_ meter: String, at now: Date) -> Meter? { isFresh(at: now) ? meters.first { $0.name == meter && $0.isValid(at: now) } : nil }
}

// MARK: 點開後的面板

public struct PanelItem: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case active, quotas, usage, services, update, logins
        public var hasDetail: Bool { ![.update, .logins].contains(self) }
    }
    public var kind: Kind
    public var isShown = true
    public var isDetailed: Bool
    public var id: Kind { kind }

    /// 服務狀態平常只在有事件時出現。
    public init(_ kind: Kind) { (self.kind, isDetailed) = (kind, kind.hasDetail && kind != .services) }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Kind.self, forKey: .kind))
        isShown = (try? c.decode(Bool.self, forKey: .isShown)) ?? true
        if kind.hasDetail { isDetailed = (try? c.decode(Bool.self, forKey: .isDetailed)) ?? isDetailed }
    }
    /// 只有一行的提示，相鄰的排在一起。
    public var isNotice: Bool { [.update, .logins].contains(kind) || kind == .services && !isDetailed }
}

public struct PanelLayout: Codable, Hashable, Sendable {
    public var items = PanelItem.Kind.allCases.map(PanelItem.init)
    public init() {}
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var seen: Set<PanelItem.Kind> = []
        items = try c.decode([Lossy<PanelItem>].self, forKey: .items).compactMap(\.value).filter { seen.insert($0.kind).inserted }
        // 之後新增的區塊接在預設順序的前一個後面。
        for (index, kind) in PanelItem.Kind.allCases.enumerated() where !seen.contains(kind) {
            let previous = index == 0 ? nil : items.firstIndex { $0.kind == PanelItem.Kind.allCases[index - 1] }
            items.insert(PanelItem(kind), at: previous.map { $0 + 1 } ?? 0)
        }
    }

    private static let key = "panelLayout"
    public static func load(from defaults: UserDefaults) -> PanelLayout { defaults.decoded(key) ?? PanelLayout() }
    public func save(to defaults: UserDefaults) { defaults.encode(self, Self.key) }

    public func isShown(_ kind: PanelItem.Kind) -> Bool { items.contains { $0.kind == kind && $0.isShown } }

    /// 由上到下要畫的區塊，組與組之間有分隔線。隱藏的區塊不會問有沒有內容。
    public func groups(hasContent: (PanelItem) -> Bool) -> [[PanelItem]] {
        items.filter { $0.isShown && hasContent($0) }.reduce(into: []) { groups, item in
            if item.isNotice, groups.last?.last?.isNotice == true { groups[groups.count - 1].append(item) } else { groups.append([item]) }
        }
    }
}

private extension UserDefaults {
    /// 沒有存過或解不開時是 nil。
    func decoded<T: Decodable>(_ key: String) -> T? { data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    func encode(_ value: some Encodable, _ key: String) { set(try? JSONEncoder().encode(value), forKey: key) }
}
