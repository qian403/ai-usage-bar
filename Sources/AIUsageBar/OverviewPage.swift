import SwiftUI
import UsageCore

/// 依 `CardGrid` 排列，高度由內容決定，所以內容不會被切掉。
struct CardGridLayout: Layout {
    struct Size: LayoutValueKey { static let defaultValue = CardSize.small }

    private func frames(_ subviews: Subviews, _ width: Double) -> [CGRect] {
        CardGrid.frames(subviews.map { $0[Size.self] }, width: width) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 720, height: 0)).width
        guard width.isFinite else { return CGSize(width: 720, height: 0) }
        return CGSize(width: width, height: frames(subviews, width).map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

struct OverviewPage: View {
    @Environment(UsageModel.self) private var model
    @State private var layout = OverviewLayout.load(from: .standard)
    @State private var isEditing = false
    @State private var isResetting = false
    /// 拖曳經過的卡片或區塊。
    @State private var target: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach($layout.sections) { $section in
                    VStack(alignment: .leading, spacing: 10) {
                        header($section)
                        if isEditing || !section.isCollapsed { cards($section) }
                    }
                }
                if isEditing {
                    Button("新增區塊", systemImage: "plus") { layout.sections.append(OverviewSection("新區塊")) }
                }
            }
            .padding(20)
            .animation(.snappy, value: layout)
            .animation(.snappy, value: isEditing)
        }
        .onChange(of: layout) { layout.save(to: .standard) }
        .task { await model.refreshAccounts(.panel) }
        .toolbar {
            if isEditing {
                ToolbarItem { Button("回復預設") { isResetting = true } }
            }
            ToolbarItem {
                Button(isEditing ? "完成" : "編輯", systemImage: isEditing ? "checkmark" : "slider.horizontal.3") { isEditing.toggle() }
                    .help(isEditing ? "完成" : "編輯總覽")
            }
        }
        .confirmationDialog("回復預設版面？", isPresented: $isResetting) {
            Button("回復預設", role: .destructive) { layout = .standard }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 區塊

    @ViewBuilder private func header(_ section: Binding<OverviewSection>) -> some View {
        let id = section.wrappedValue.id
        if isEditing {
            HStack(spacing: 8) {
                TextField("名稱", text: section.title).textFieldStyle(.roundedBorder).font(.title3).frame(maxWidth: 240)
                Spacer()
                Group {
                    Button("上移", systemImage: "arrow.up") { layout.moveSection(id, by: -1) }.disabled(layout.sections.first?.id == id)
                    Button("下移", systemImage: "arrow.down") { layout.moveSection(id, by: 1) }.disabled(layout.sections.last?.id == id)
                    Button("移除區塊", systemImage: "trash") { layout.sections.removeAll { $0.id == id } }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        } else {
            Button { section.wrappedValue.isCollapsed.toggle() } label: {
                HStack(spacing: 6) {
                    Text(section.wrappedValue.title).font(.title3.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(section.wrappedValue.isCollapsed ? -90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(section.wrappedValue.isCollapsed ? "已收合" : "已展開")
        }
    }

    private func cards(_ section: Binding<OverviewSection>) -> some View {
        CardGridLayout {
            ForEach(section.cards) { $card in
                tile($card).layoutValue(key: CardGridLayout.Size.self, value: card.size)
            }
            if isEditing { addButton(section) }
        }
    }

    // MARK: 卡片

    @ViewBuilder private func tile(_ card: Binding<OverviewCard>) -> some View {
        let value = card.wrappedValue
        let face = OverviewCardView(card: value)
            .allowsHitTesting(!isEditing)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quinary, in: .rect(cornerRadius: 10))
        if isEditing {
            face
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(target == value.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), lineWidth: target == value.id ? 2 : 1) }
                .contentShape(.rect)
                .draggable(value.id.uuidString) { Label(value.kind.title, systemImage: value.kind.icon).padding(10) }
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first.flatMap(UUID.init) else { return false }
                    layout.move(card: id, onto: value.id)
                    return true
                } isTargeted: { over in hover(value.id, over) }
                .overlay(alignment: .topLeading) {
                    Button("移除", systemImage: "minus.circle.fill") { layout.remove(card: value.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
                        .offset(x: -7, y: -7).help("移除")
                }
                .overlay(alignment: .topTrailing) { settings(card).offset(x: 7, y: -7) }
        } else { face }
    }

    private func hover(_ id: UUID, _ over: Bool) {
        if over { target = id } else if target == id { target = nil }
    }

    private func settings(_ card: Binding<OverviewCard>) -> some View {
        let kind = card.wrappedValue.kind
        return Menu {
            Picker("大小", selection: card.size) {
                ForEach(kind.sizes, id: \.self) { Text(["small": "小", "wide": "寬", "large": "大"][$0.rawValue]!) }
            }
            .pickerStyle(.inline)
            Button("往前移", systemImage: "arrow.left") { layout.move(card: card.wrappedValue.id, by: -1) }
            Button("往後移", systemImage: "arrow.right") { layout.move(card: card.wrappedValue.id, by: 1) }
            Divider()
            if kind.options.contains(.span) {
                Picker("範圍", selection: card.span) { ForEach(DateSpan.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.metric) {
                Picker("指標", selection: card.metric) { ForEach(Metric.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.tool) {
                Picker("工具", selection: card.tool) {
                    Text("全部工具").tag(String?.none)
                    Divider()
                    ForEach(model.snapshot.rows.byTool()) { Text($0.label).tag(Optional($0.id)) }
                }
            }
            if kind.options.contains(.account), kind == .quota || card.wrappedValue.tool == nil || card.wrappedValue.tool == "claude" {
                Picker("帳號", selection: card.account) {
                    Text("全部帳號").tag(String?.none)
                    Text("使用中").tag(Optional(OverviewCard.activeAccount))
                    Divider()
                    if kind == .quota { ForEach(model.accounts.filter { !$0.isUnused && !$0.meters.isEmpty }) { Text(model.title(of: $0)).tag(Optional($0.id)) } }
                    else { ForEach(model.usageAccounts, id: \.self) { Text(model.accountTitle($0)).tag(Optional($0)) } }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("設定").accessibilityLabel("\(kind.title)設定")
    }

    private func addButton(_ section: Binding<OverviewSection>) -> some View {
        let id = section.wrappedValue.id
        return Menu {
            ForEach(CardKind.allCases, id: \.self) { kind in
                Button(kind.title, systemImage: kind.icon) { section.wrappedValue.cards.append(OverviewCard(kind)) }
            }
        } label: {
            Image(systemName: "plus").font(.title2).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90, maxHeight: .infinity).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(target == id ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary), style: StrokeStyle(lineWidth: target == id ? 2 : 1, dash: [5])) }
        .dropDestination(for: String.self) { items, _ in
            guard let card = items.first.flatMap(UUID.init) else { return false }
            layout.move(card: card, toEndOf: id)
            return true
        } isTargeted: { over in hover(id, over) }
        .help("新增卡片").accessibilityLabel("新增卡片")
    }
}
