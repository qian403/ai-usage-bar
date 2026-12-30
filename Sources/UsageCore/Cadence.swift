import Foundation

/// 什麼時候該讀本機紀錄、查網路。看得到畫面時求新，看不到時省電。
///
/// 只有一個計時器：`next` 是最早要醒來的時間，醒來時再看哪些工作到期，這樣就不會各自喚醒 CPU。
public struct Cadence: Equatable, Sendable {
    /// 面板或視窗至少露出一部分。
    public var isVisible = false
    /// 螢幕鎖定、關閉，或切換到其他使用者。
    public var isAway = false
    public var isOnBattery = false
    public var isLowPower = false
    /// 開了額度或登入通知，離開時也要繼續查，只是慢一點。
    public var isNotifying = false
    /// 開了異常消耗通知，離開時也要繼續讀紀錄。
    public var isWatchingSpikes = false
    /// 選單列顯示的是本機紀錄算出來的費用，而不是查到的額度。
    public var showsCost = false
    public init() {}

    /// 紀錄有變動時，隔多久才重讀一次；nil 是先不讀，等人回來。
    public var scanInterval: TimeInterval? {
        if isAway, !isWatchingSpikes { return nil }
        if isVisible, !isAway { return isLowPower ? 180 : 60 }
        let interval: TimeInterval = isLowPower ? 3600 : isOnBattery ? 1800 : 900
        return showsCost ? interval / 3 : interval
    }
    /// 多久看一次額度、登入與狀態頁。各自還有更長的間隔與退避，這裡只決定醒來的頻率。
    public var pollInterval: TimeInterval? {
        if isAway, !isNotifying { return nil }
        if isVisible, !isAway { return 60 }
        let interval: TimeInterval = isLowPower ? 1800 : isOnBattery ? 600 : 300
        return isAway ? max(interval, 900) : interval
    }
    /// 狀態頁。只有打開畫面才看得到，看不到時不必勤查。
    public var serviceInterval: TimeInterval { isVisible ? 0 : 1800 }
    /// 用 `git fetch` 或 GitHub Release 檢查新版。
    public var updateInterval: TimeInterval { isVisible ? 3600 : 6 * 3600 }
    /// 讓系統把喚醒和其他 app 合在一起。
    public var tolerance: TimeInterval { isVisible ? 10 : 60 }

    /// 上次各做到什麼時候。
    public struct Progress: Equatable, Sendable {
        public var polledAt = Date.distantPast
        public var scannedAt = Date.distantPast
        /// 有還沒讀的紀錄，而且現在沒有正在讀。
        public var needsScan = false
        /// 額度的重置時間。過了以後選單列的數字就不成立，要重新查。
        public var resets: [Date] = []
        public init() {}
    }

    public func isPollDue(_ progress: Progress, at now: Date) -> Bool { pollDate(progress).map { $0 <= now } ?? false }
    /// 看不到畫面時，快到期的就趁這次醒來一起做。
    public func isScanDue(_ progress: Progress, at now: Date) -> Bool { scanDate(progress).map { $0 <= now + (isVisible ? 0 : tolerance) } ?? false }
    /// 下一次要醒來的時間；nil 是沒有事要做，等事件發生。
    public func next(_ progress: Progress) -> Date? { [pollDate(progress), scanDate(progress)].compactMap(\.self).min() }

    private func pollDate(_ progress: Progress) -> Date? {
        guard let pollInterval else { return nil }
        return min(progress.polledAt + pollInterval, progress.resets.filter { $0 > progress.polledAt }.min() ?? .distantFuture)
    }
    private func scanDate(_ progress: Progress) -> Date? {
        guard progress.needsScan, let scanInterval else { return nil }
        return progress.scannedAt + scanInterval
    }
}
