import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(UsageModel.self) private var model
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("登入時啟動", isOn: Binding(get: { launchesAtLogin }, set: { isOn in
                    try? isOn ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    launchesAtLogin = SMAppService.mainApp.status == .enabled
                }))
                // 從 build/ 執行時不給開，否則登入項目會指向下次 build 就消失的位置。
                .disabled(!Bundle.main.bundlePath.hasPrefix("/Applications/"))
                Toggle("隱藏個人資訊", isOn: $model.isPrivate)
            }
            Section("通知") {
                Toggle("額度達 80%、95% 與重置", isOn: Binding(get: { model.isNotifying }, set: { isOn in Task { await model.setNotifying(isOn) } }))
                Toggle("帳號需要重新登入或授權", isOn: Binding(get: { model.isNotifyingLogins }, set: { isOn in Task { await model.setNotifyingLogins(isOn) } }))
                Toggle("工作階段消耗異常", isOn: Binding(get: { model.isWatchingSpikes }, set: { isOn in Task { await model.setWatchingSpikes(isOn) } }))
                Toggle("每週摘要", isOn: Binding(get: { WeeklyDigestNotifier.shared.isOn }, set: { isOn in Task { await WeeklyDigestNotifier.shared.set(isOn) } }))
            }
            Section {
                Toggle("快捷鍵", isOn: $model.hasShortcut)
                if model.hasShortcut {
                    LabeledContent("打開面板") {
                        HStack {
                            if model.isShortcutTaken { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("已被其他 app 使用") }
                            ShortcutField(shortcut: $model.shortcut)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize()
        .onAppear { NSApp.activate() }
    }
}
