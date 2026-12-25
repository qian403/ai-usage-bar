import Foundation

/// 小工具顯示 `status.json` 的規則。小工具在沙盒裡，只讀這個檔案。
public extension Status {
    /// 沙盒裡的「應用程式支援」會指到容器，所以從使用者資料庫取得真正的家目錄。
    static var fileOutsideSandbox: URL? {
        getpwuid(getuid()).map { URL(filePath: String(cString: $0.pointee.pw_dir)).appending(path: "Library/Application Support/AIUsageBar/status.json") }
    }

    /// 有 5h 或每週額度的帳號，正在使用的排第一。
    var glance: [Item] {
        let shown = accounts.filter { $0.window("5h") != nil || $0.window("每週") != nil }
        return shown.filter(\.isActive) + shown.filter { !$0.isActive }
    }

    /// 畫面上會不會不一樣。還沒用過的區間，重置時間會一直往後移，不算改變。
    func looksSame(as other: Status?) -> Bool {
        func shown(_ status: Status) -> [Item] {
            status.glance.map { item in
                var item = item
                (item.updatedAt, item.blockCostUSD, item.blockEndsAt) = (nil, nil, nil)
                item.windows = item.windows.map { Window(name: $0.name, usedPercent: $0.usedPercent.rounded(), resetsAt: $0.usedPercent > 0 ? $0.resetsAt : nil) }
                return item
            }
        }
        return other.map { $0.language == language && shown($0) == shown(self) } ?? false
    }
}

public extension Status.Item {
    /// 「5h」或「每週」。沒有剛好同名的（例如 Antigravity 依模型分開），用其中用得最多的。
    func window(_ name: String) -> Status.Window? {
        windows.first { $0.name == name } ?? windows.filter { $0.name.hasSuffix(name) }.max { $0.usedPercent < $1.usedPercent }
    }
    /// 已過重置時間的讀數不再成立，不能顯示。
    func meter(_ name: String, at now: Date) -> Meter? {
        window(name).flatMap { Meter($0.name, used: $0.usedPercent, resetsAt: $0.resetsAt) }.flatMap { $0.isValid(at: now) ? $0 : nil }
    }
    /// 讀數超過一小時才有，和終端機狀態列相同。
    func age(at now: Date) -> TimeInterval? {
        updatedAt.map { now.timeIntervalSince($0) }.flatMap { $0 > 3600 ? $0 : nil }
    }
}
