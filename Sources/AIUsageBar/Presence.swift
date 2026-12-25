import SwiftUI
import IOKit.ps
import UsageCore

/// 有沒有人在看，以及電力狀況。狀態改變時通知一次。
@MainActor
final class Presence {
    private(set) var isVisible = false
    private(set) var isAway = false
    private(set) var isOnBattery = false
    private(set) var isLowPower = false
    private var isLocked = false, isAsleep = false, isSwitchedOut = false
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ change: @escaping @MainActor (Presence) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { change(self); self.update() } }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        // 被其他視窗完全遮住、縮到最小、換到別的桌面都算看不到。
        observe(.default, NSWindow.didChangeOcclusionStateNotification) { _ in }
        observe(.default, .NSProcessInfoPowerStateDidChange) { _ in }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.isAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.isAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.isSwitchedOut = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.isSwitchedOut = false }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.isLocked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.isLocked = false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSCreateLimitedPowerNotification({ context in
            let presence = Unmanaged<Presence>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { presence.update() }
        }, context)?.takeRetainedValue() { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        read()
    }

    private func read() {
        isVisible = NSApp?.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) && $0.className != "NSStatusBarWindow" } ?? false
        isAway = isLocked || isAsleep || isSwitchedOut
        isOnBattery = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
        isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    private func update() {
        let before = [isVisible, isAway, isOnBattery, isLowPower]
        read()
        if before != [isVisible, isAway, isOnBattery, isLowPower] { onChange() }
    }
}

/// 每分鐘整點更新一次；看不到畫面時停下來。面板關上後檢視還留著，不停的話會一直重算。
struct MinuteSchedule: TimelineSchedule {
    let isRunning: Bool
    func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        isRunning ? AnySequence(EveryMinuteTimelineSchedule().entries(from: start, mode: mode)) : AnySequence([start])
    }
}
extension TimelineSchedule where Self == MinuteSchedule {
    static func minutes(while isRunning: Bool) -> MinuteSchedule { MinuteSchedule(isRunning: isRunning) }
}
