import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(UsageModel.self) private var model
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("登入時啟動", isOn: Binding(get: { launchesAtLogin }, set: { isOn in
                try? isOn ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                launchesAtLogin = SMAppService.mainApp.status == .enabled
            }))
            Toggle("額度達 80%、95% 與重置時通知", isOn: Binding(get: { model.isNotifying }, set: { isOn in Task { await model.setNotifying(isOn) } }))
            Toggle("隱藏個人資訊", isOn: $model.isPrivate)
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize()
        .onAppear { NSApp.activate() }
    }
}
