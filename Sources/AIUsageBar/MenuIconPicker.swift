import MenuIcons
import SwiftUI
import UniformTypeIdentifiers
import UsageCore

/// 選單列與設定頁共用的圖示。圖片或符號不能用時退回預設的符號。
struct MenuIconView: View {
    let icon: MenuIcon
    let image: Data?
    let percent: Int?
    /// 設定頁的格子比選單列窄，寬的圖片要縮小。
    var isPreview = false

    var body: some View {
        switch icon.kind {
        case .quota: Image(nsImage: QuotaRing.icon(percent))
        case .image:
            if let image = image.flatMap({ MenuImage.icon($0, isTemplate: icon.isTemplate) }) {
                if isPreview { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: image.size.width, maxHeight: image.size.height).padding(.horizontal, 4) } else { Image(nsImage: image) }
            } else { Image(systemName: MenuIcon.standardSymbol) }
        case .symbol: Image(systemName: Symbols.isValid(icon.symbol) ? icon.symbol : MenuIcon.standardSymbol)
        }
    }
}

struct MenuIconPicker: View {
    @Environment(UsageModel.self) private var model
    @State private var isSearching = false
    @State private var isImporting = false
    @State private var failure: MenuImage.Failure?

    var body: some View {
        @Bindable var model = model
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 8)], spacing: 8) {
            ForEach(symbols, id: \.self) { symbol in cell(symbol) { $0.kind = .symbol; $0.symbol = symbol } }
            cell(loc("Tightest quota")) { $0.kind = .quota }
            if model.menuImage != nil {
                cell(loc("Imported image")) { $0.kind = .image }
                    .contextMenu { Button(loc("Remove"), systemImage: "trash") { model.removeMenuImage() } }
                    .accessibilityAction(named: loc("Remove")) { model.removeMenuImage() }
            }
        }
        if model.menuIcon.kind == .image { Toggle(loc("Match menu bar color"), isOn: $model.menuIcon.isTemplate) }
        HStack(spacing: 16) {
            Button(loc("More symbols…"), systemImage: "magnifyingglass") { isSearching = true }
                .popover(isPresented: $isSearching, arrowEdge: .bottom) { SymbolSearch { choose($0) } }
            Button(loc("Import image…"), systemImage: "photo") { isImporting = true }
                .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image, .pdf]) { result in
                    guard case .success(let url) = result else { return }
                    Task {
                        do throws(MenuImage.Failure) {
                            try await model.importMenuImage(from: url)
                            failure = nil
                        } catch { failure = error }
                    }
                }
            Spacer()
        }
        .buttonStyle(.borderless)
        if let failure { Label(failure.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
    }

    /// 選了內建以外的符號時，也列出來。
    private var symbols: [String] {
        let chosen = model.menuIcon.symbol
        return MenuIcon.symbols + (MenuIcon.symbols.contains(chosen) || !Symbols.isValid(chosen) ? [] : [chosen])
    }

    private func choose(_ symbol: String) {
        guard Symbols.isValid(symbol) else { return }
        var icon = model.menuIcon
        (icon.kind, icon.symbol) = (.symbol, symbol)
        model.menuIcon = icon
        failure = nil
        isSearching = false
    }

    private func cell(_ name: String, change: @escaping (inout MenuIcon) -> Void) -> some View {
        var icon = model.menuIcon
        change(&icon)
        let chosen = icon
        return IconCell(name: name, isSelected: chosen == model.menuIcon) {
            model.menuIcon = chosen
            failure = nil
        } content: { MenuIconView(icon: chosen, image: model.menuImage, percent: model.menuIcon.kind == .quota ? model.menuPercent : 65, isPreview: true) }
    }
}

private struct IconCell<Content: View>: View {
    let name: String
    var isSelected = false
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content.frame(maxWidth: .infinity, minHeight: 30).clipped().contentShape(.rect)
                .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: .rect(cornerRadius: 6))
                .overlay { if isSelected { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 1.5) } }
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 搜尋 SF Symbols。只列出這台 Mac 有的，所以無效的名稱沒有東西可選。
private struct SymbolSearch: View {
    let choose: (String) -> Void
    @State private var query = ""
    @State private var entries: [Symbols.Entry]?
    @FocusState private var isFocused: Bool

    var body: some View {
        let found = entries.map { Symbols.search(query, in: $0) }
        VStack(spacing: 10) {
            TextField(loc("Search or enter a name"), text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().focused($isFocused)
                .onSubmit { if !query.isEmpty, let first = found?.first { choose(first) } }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 8)], spacing: 8) {
                    ForEach(found ?? [], id: \.self) { name in IconCell(name: name) { choose(name) } content: { Image(systemName: name) } }
                }
            }
            .overlay { if found?.isEmpty == true { Text(loc("No symbols found")).foregroundStyle(.secondary) } }
        }
        .padding(12).frame(width: 340, height: 320)
        .task {
            isFocused = true
            entries = await Task.detached { Symbols.all() }.value
        }
    }
}

private extension MenuImage.Failure {
    var message: String {
        switch self {
        case .fileTooLarge: loc("The file is larger than %@ MB", "\(MenuImage.maxBytes / 1_000_000)")
        case .tooManyPixels: loc("The image is wider or taller than %@ pixels", "\(MenuImage.maxPixels)")
        case .unreadable: loc("This file can’t be read as an image")
        case .empty: loc("The image is blank")
        case .notSaved: loc("Couldn’t save the image")
        }
    }
}
