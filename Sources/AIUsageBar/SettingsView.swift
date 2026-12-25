import ServiceManagement
import SwiftUI
import UsageCore

struct SettingsView: View {
    @Environment(UsageModel.self) private var model
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @State private var hasCopied = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle(loc("Launch at login"), isOn: Binding(get: { launchesAtLogin }, set: { isOn in
                    try? isOn ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    launchesAtLogin = SMAppService.mainApp.status == .enabled
                }))
                // 從 build/ 執行時不給開，否則登入項目會指向下次 build 就消失的位置。
                .disabled(!Bundle.main.bundlePath.hasPrefix("/Applications/"))
                Toggle(loc("Hide personal info"), isOn: $model.isPrivate)
                Picker(loc("Language"), selection: $model.language) {
                    Text(loc("System")).tag(String?.none)
                    Divider()
                    ForEach(Localization.codes, id: \.self) { Text(Localization.name(of: $0)).tag(Optional($0)) }
                }
            }
            Section(loc("Notifications")) {
                Toggle(loc("Quota at 80%, 95% and reset"), isOn: Binding(get: { model.isNotifying }, set: { isOn in Task { await model.setNotifying(isOn) } }))
                Toggle(loc("Account needs sign-in or access"), isOn: Binding(get: { model.isNotifyingLogins }, set: { isOn in Task { await model.setNotifyingLogins(isOn) } }))
                Toggle(loc("Unusual session spending"), isOn: Binding(get: { model.isWatchingSpikes }, set: { isOn in Task { await model.setWatchingSpikes(isOn) } }))
                Toggle(loc("Weekly digest"), isOn: Binding(get: { WeeklyDigestNotifier.shared.isOn }, set: { isOn in Task { await WeeklyDigestNotifier.shared.set(isOn) } }))
            }
            Section {
                Toggle(loc("Service status"), isOn: $model.serviceSettings.isOn)
                if model.serviceSettings.isOn {
                    let selected = model.serviceSettings.selected(used: model.usedServices)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                        ForEach(Service.allCases, id: \.self) { service in
                            Toggle(service.name, isOn: Binding(get: { selected.contains(service) }, set: { model.serviceSettings[service] = $0 }))
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            Section {
                Toggle(loc("Keyboard shortcut"), isOn: $model.hasShortcut)
                if model.hasShortcut {
                    LabeledContent(loc("Open panel")) {
                        HStack {
                            if model.isShortcutTaken { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(loc("Used by another app")) }
                            ShortcutField(shortcut: $model.shortcut)
                        }
                    }
                }
            }
            Section {
                Button(hasCopied ? loc("Copied") : loc("Copy diagnostics"), systemImage: hasCopied ? "checkmark" : "doc.on.doc") {
                    Task {
                        await model.copyDiagnostics(launchesAtLogin: launchesAtLogin)
                        hasCopied = true
                        try? await Task.sleep(for: .seconds(2))
                        hasCopied = false
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize()
        .onAppear { NSApp.activate() }
    }
}
