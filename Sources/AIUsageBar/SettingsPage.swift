import ServiceManagement
import SwiftUI
import UsageCore

struct SettingsPage: View {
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
            MenuTextSection()
            PanelLayoutSection()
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
                    // 勾選框的名稱也是用 LabeledContent 排的，不能拉開到兩端。
                    .toggleStyle(.checkbox).labeledContentStyle(.automatic)
                }
            }
            CustomProviderSection()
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
            Section(loc("App updates")) {
                LabeledContent(loc("Version")) { Text(model.version).foregroundStyle(.secondary).textSelection(.enabled) }
                if model.canCheckForUpdate { UpdateCheckRow() }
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
        .formStyle(.cards)
    }
}

/// 有新版時換成和面板一樣的更新按鈕。
private struct UpdateCheckRow: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        if model.update != .none {
            VStack(alignment: .leading, spacing: 4) { UpdateRow() }
        } else {
            HStack {
                Button(loc("Check for updates"), systemImage: "arrow.clockwise") { Task { await model.checkForUpdate(manual: true) } }
                    .buttonStyle(.borderless).disabled(model.updateCheck == .running)
                Spacer(minLength: 12)
                switch model.updateCheck {
                case nil: EmptyView()
                case .running: ProgressView().controlSize(.mini)
                case .done: Text(loc("Up to date")).foregroundStyle(.secondary)
                case .failed(let reason): Label(loc("Couldn’t check for updates"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange).help(reason)
                }
            }
        }
    }
}

/// 和帳號額度頁一樣的卡片。系統的 grouped 樣式會限制寬度，左右對不齊其他頁。
private struct CardFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(sections: configuration.content) { section in
                    if !section.header.isEmpty { section.header.font(.headline).padding(.top, 8) }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(section.content) { row in
                            if row.id != section.content.first?.id { Divider() }
                            row
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.quinary, in: .rect(cornerRadius: 10))
                }
            }
            .padding(20)
        }
        .toggleStyle(RowToggleStyle()).labeledContentStyle(RowStyle())
    }
}
private extension FormStyle where Self == CardFormStyle { static var cards: Self { Self() } }

/// 名稱在左，控制項靠右。
private struct RowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack { configuration.label; Spacer(minLength: 12); configuration.content }
    }
}
private struct RowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }
}
