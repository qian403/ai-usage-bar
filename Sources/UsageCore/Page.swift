/// 統計視窗的頁面。
public enum Page: String, CaseIterable, Identifiable, Sendable {
    case overview, usage, heatmap, models, projects, efficiency, sessions, blocks, accounts, sources, settings

    /// 側欄上方的頁面；設定另外放在最底部。
    public static let statistics = allCases.filter { $0 != .settings }

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .overview: loc("Overview"); case .usage: loc("Usage"); case .heatmap: loc("Heatmap"); case .models: loc("Models"); case .projects: loc("Projects")
        case .efficiency: loc("Efficiency"); case .sessions: loc("Sessions"); case .blocks: loc("5h windows"); case .accounts: loc("Account quotas"); case .sources: loc("Data sources")
        case .settings: loc("Settings")
        }
    }
    public var icon: String {
        switch self {
        case .overview: "square.grid.2x2"; case .usage: "chart.bar"; case .heatmap: "square.grid.4x3.fill"; case .models: "cpu"; case .projects: "folder"; case .efficiency: "speedometer"
        case .sessions: "bubble.left.and.bubble.right"; case .blocks: "clock"; case .accounts: "person.crop.circle"; case .sources: "externaldrive"; case .settings: "gearshape"
        }
    }

    /// 工具與日期範圍的篩選對這一頁有沒有作用。
    public var isFilterable: Bool { ![.overview, .accounts, .sources, .settings].contains(self) }
    /// 能不能選「24 小時」。其他頁的資料以日期為單位，選了就改看今日。
    public var hasLast24Hours: Bool { [.usage, .models, .projects, .sessions].contains(self) }
    /// 重新掃描對這一頁有沒有作用。帳號額度頁有自己的重新整理。
    public var isRescannable: Bool { ![.accounts, .settings].contains(self) }

    /// 打開視窗時要顯示的頁面。沒有指定就留在原本那頁，但打開統計不會停在設定。
    public static func opening(_ requested: Page?, from current: Page) -> Page {
        requested ?? (current == .settings ? .overview : current)
    }
}
