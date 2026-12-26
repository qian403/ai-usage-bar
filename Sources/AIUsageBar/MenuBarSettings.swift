import SwiftUI
import UsageCore

/// 設定頁的「選單列」：圖示與旁邊的文字。
struct MenuTextSection: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section(loc("Menu bar")) {
            // 沒有文字時圖示一定在，所以關不掉。
            Toggle(loc("Icon"), isOn: Binding(get: { model.menuIcon.isShown(besides: model.menuText) }, set: { model.menuIcon.isShown = $0 }))
                .disabled(!model.menuText.hasContent)
            if model.menuIcon.isShown(besides: model.menuText) { MenuIconPicker() }
            Toggle(loc("Text"), isOn: $model.menuText.isShown)
            if model.menuText.isShown {
                if !model.menuText.items.isEmpty {
                    ReorderList(items: $model.menuText.items) { $item in
                        Text(title(item)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        Button(loc("Remove"), systemImage: "minus.circle") { remove(item) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Remove"))
                    }
                }
                Menu(loc("Add item"), systemImage: "plus") { choices }.menuStyle(.button).buttonStyle(.borderless).fixedSize()
            }
            Button(loc("Restore defaults")) { (model.menuIcon, model.menuText) = (MenuIcon(), MenuText()) }.buttonStyle(.borderless)
                .disabled(model.menuIcon == MenuIcon() && model.menuText == MenuText())
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private var choices: some View {
        ForEach([MenuItem.Kind.cost, .tokens, .tightest], id: \.self) { add(MenuItem($0), title(MenuItem($0))) }
        Divider()
        Menu(loc("Claude account in use")) {
            add(MenuItem(.current), "5h")
            add(.quota(OverviewCard.activeAccount, "每週"), Meter.label("每週"))
        }
        ForEach(model.accounts.filter { !$0.isUnused && !$0.meters.isEmpty }) { account in
            Menu(name(account)) {
                ForEach(account.meters) { add(.quota(account.id, $0.name), $0.label) }
            }
        }
    }
    /// `item` 要先取出來：在修改 `items` 的途中讀 binding 會同時存取同一份資料而當掉。
    private func remove(_ item: MenuItem) { model.menuText.items.removeAll { $0.id == item.id } }
    private func add(_ item: MenuItem, _ title: String) -> some View {
        Button(title) { model.menuText.items.append(item) }.disabled(model.menuText.items.contains { $0.id == item.id })
    }

    private func name(_ account: Account) -> String { model.names(of: [account])[0] }
    private func title(_ item: MenuItem) -> String {
        switch item.kind {
        case .current: return loc("Claude account in use") + " · 5h"
        case .cost: return loc("Cost today")
        case .tokens: return loc("Tokens today")
        case .tightest: return loc("Tightest quota")
        case .quota:
            let account = model.accounts.first { $0.id == item.account }.map(name)
            return (item.account == OverviewCard.activeAccount ? loc("Claude account in use") : account ?? model.accountTitle(item.account)) + " · " + Meter.label(item.meter ?? "")
        }
    }
}

/// 設定頁的「面板」：點開選單列後的區塊。
struct PanelLayoutSection: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section(loc("Panel")) {
            ReorderList(items: $model.panelLayout.items) { $item in
                Text(item.kind.title).lineLimit(1)
                Spacer(minLength: 12)
                if item.kind.hasDetail, item.isShown {
                    Picker(loc("%@ settings", item.kind.title), selection: $item.isDetailed) {
                        Text(loc("Compact")).tag(false)
                        Text(loc("Detailed")).tag(true)
                    }
                    .labelsHidden().buttonStyle(.borderless).fixedSize()
                }
                Toggle(item.kind.title, isOn: $item.isShown).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            Button(loc("Restore defaults")) { model.panelLayout = PanelLayout() }.buttonStyle(.borderless).disabled(model.panelLayout == PanelLayout())
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private extension PanelItem.Kind {
    var title: String {
        switch self {
        case .active: loc("Claude account in use"); case .quotas: loc("Quota"); case .usage: loc("Usage")
        case .services: loc("Service status"); case .update: loc("App updates"); case .logins: loc("Account needs sign-in or access")
        }
    }
}
