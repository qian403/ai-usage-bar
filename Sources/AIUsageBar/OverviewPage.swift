import SwiftUI
import Synchronization
import UsageCore

/// 依 `CardGrid` 排列一樣大的小卡片，高度由內容決定。
struct CardGridLayout: Layout {
    private func frames(_ subviews: Subviews, _ width: Double) -> [CGRect] {
        CardGrid.frames(subviews.map { _ in .small }, width: width) { index, width in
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

/// 最近一次排好的位置，拖曳時用來判斷拿起哪張、量過的高度是多少。不觸發重繪。
private final class BoardMemory: Sendable {
    struct Frames {
        var width = 0.0
        /// 動畫的終點，不是動畫途中的位置。
        var slots: [BoardItem: CGRect] = [:]
        var heights: [BoardItem: Double] = [:]
    }
    /// SwiftUI 可能在背景執行緒排版。
    private let frames = Mutex(Frames())
    var last: Frames {
        get { frames.withLock(\.self) }
        set { frames.withLock { $0 = newValue } }
    }
}

/// 依 `Board` 排列，高度由內容決定，所以內容不會被切掉。
private struct BoardLayout: Layout {
    struct Item: LayoutValueKey { static let defaultValue: BoardItem? = nil }

    let items: [BoardItem]
    let memory: BoardMemory
    /// 拿在手上的卡片與它的位置；它原本的格子由沒有標記 `Item` 的空位佔著。
    let held: (item: BoardItem, frame: CGRect)?

    private func frames(_ subviews: Subviews, _ width: Double) -> BoardMemory.Frames {
        let views = Dictionary(subviews.compactMap { view in view[Item.self].map { ($0, view) } }) { $1 }
        var heights: [BoardItem: Double] = [:]
        let frames = Board.frames(items, width: width) { index, width in
            let height = views[items[index]]?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
            heights[items[index]] = height
            return height
        }
        return BoardMemory.Frames(width: width, slots: Dictionary(zip(items, frames)) { $1 }, heights: heights)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 720, height: 0)).width
        guard width.isFinite else { return CGSize(width: 720, height: 0) }
        return CGSize(width: width, height: frames(subviews, width).slots.values.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let new = frames(subviews, bounds.width), slots = new.slots
        memory.last = new
        for subview in subviews {
            let item = subview[Item.self]
            guard let frame = item == held?.item ? held?.frame : (item ?? held?.item).flatMap({ slots[$0] }) else { continue }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

struct OverviewPage: View {
    /// 拖曳中的卡片。高度在拿起來時記下，拖曳途中的判斷才不會隨版面變動。
    private struct Drag {
        let item: BoardItem, card: UUID
        let size: CGSize, grip: CGSize
        let heights: [BoardItem: Double]
        /// 最後一次滑鼠事件的位置，以及當時捲動到哪裡。
        var pointer: CGPoint, scroll: Double
    }

    @Environment(UsageModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var layout = OverviewLayout.load(from: .standard)
    @State private var isEditing = false
    @State private var isResetting = false
    @State private var memory = BoardMemory()
    @State private var drag: Drag?
    /// 放下後還在歸位的卡片也要維持在最上層。
    @State private var raised: UUID?
    @GestureState private var isPressing = false
    @State private var position = ScrollPosition()
    @State private var visible = CGRect.zero

    private static let padding = 20.0
    private var motion: Animation? { reducesMotion ? nil : .spring(duration: 0.35, bounce: 0.12) }

    var body: some View {
        let items = layout.items(isEditing: isEditing)
        ScrollView {
            BoardLayout(items: items, memory: memory, held: drag.map { ($0.item, frame(of: $0)) }) {
                if drag != nil {
                    RoundedRectangle(cornerRadius: 10).fill(.quinary).opacity(0.5).transition(.identity).zIndex(-1)
                }
                ForEach($layout.sections) { $section in
                    header($section).layoutValue(key: BoardLayout.Item.self, value: .header(section.id))
                }
                // 不分區塊放在一起，卡片換區塊時才不會重新載入。
                ForEach(shownCards) { card in
                    tile(binding(card)).layoutValue(key: BoardLayout.Item.self, value: .card(card.id, card.size)).zIndex(raised == card.id ? 1 : 0)
                }
                if isEditing {
                    ForEach($layout.sections) { $section in addButton($section).layoutValue(key: BoardLayout.Item.self, value: .add(section.id)) }
                    Button(loc("Add section"), systemImage: "plus") { layout.sections.append(OverviewSection(locKey("New section"))) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutValue(key: BoardLayout.Item.self, value: .footer)
                }
            }
            .animation(motion, value: layout)
            .animation(motion, value: isEditing)
            .contentShape(.rect)
            .coordinateSpace(.named("board"))
            .gesture(dragging, isEnabled: isEditing)
            .padding(Self.padding)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { geometry in
            // 扣掉工具列蓋住的部分。
            var rect = geometry.visibleRect
            rect.origin.y += geometry.contentInsets.top
            rect.size.height -= geometry.contentInsets.top
            return rect
        } action: { visible = $1; follow() }
        .onChange(of: isPressing) { if !isPressing { drop() } }
        .task(id: drag?.card) { await scrollAtEdges() }
        .onChange(of: layout) { layout.save(to: .standard) }
        .task { await model.refreshAccounts(.panel) }
        .toolbar {
            if isEditing {
                ToolbarItem { Button(loc("Restore defaults")) { isResetting = true } }
            }
            ToolbarItem {
                Button(isEditing ? loc("Done") : loc("Edit"), systemImage: isEditing ? "checkmark" : "slider.horizontal.3") { isEditing.toggle() }
                    .help(isEditing ? loc("Done") : loc("Edit overview"))
            }
        }
        .confirmationDialog(loc("Restore the default layout?"), isPresented: $isResetting) {
            Button(loc("Restore defaults"), role: .destructive) { layout = .standard }
            Button(loc("Cancel"), role: .cancel) {}
        }
    }

    // MARK: 拖曳

    private var shownCards: [OverviewCard] { layout.sections.filter { isEditing || !$0.isCollapsed }.flatMap(\.cards) }

    /// 卡片移除後畫面還在淡出，所以找不到時回傳最後的內容。
    private func binding(_ card: OverviewCard) -> Binding<OverviewCard> {
        Binding {
            layout.position(of: card.id).map { layout.sections[$0.section].cards[$0.card] } ?? card
        } set: { new in
            if let at = layout.position(of: card.id) { layout.sections[at.section].cards[at.card] = new }
        }
    }

    /// 捲動時滑鼠沒動也不會有新事件，所以補上之後捲動的距離。
    private func pointer(_ drag: Drag) -> CGPoint { CGPoint(x: drag.pointer.x, y: drag.pointer.y + visible.minY - drag.scroll) }
    private func frame(of drag: Drag) -> CGRect {
        let pointer = pointer(drag)
        return CGRect(origin: CGPoint(x: pointer.x - drag.grip.width, y: pointer.y - drag.grip.height), size: drag.size)
    }

    private var dragging: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .updating($isPressing) { _, isPressing, _ in isPressing = true }
            .onChanged { value in
                if drag == nil { lift(at: value.startLocation) }
                drag?.pointer = value.location
                drag?.scroll = visible.minY
                follow()
            }
    }

    private func lift(at start: CGPoint) {
        guard let (item, slot) = memory.last.slots.first(where: { if case .card = $0.key { $0.value.contains(start) } else { false } }), case .card(let id, _) = item else { return }
        raised = id
        drag = Drag(item: item, card: id, size: slot.size, grip: CGSize(width: start.x - slot.minX, height: start.y - slot.minY),
                    heights: memory.last.heights, pointer: start, scroll: visible.minY)
    }

    /// 其他卡片讓位。
    private func follow() {
        guard let drag else { return }
        let frame = frame(of: drag)
        guard let slot = layout.slot(for: drag.card, at: CGPoint(x: frame.midX, y: frame.midY), width: memory.last.width, height: { drag.heights[$0] ?? 0 }) else { return }
        var new = layout
        new.move(card: drag.card, to: slot)
        if new != layout { withAnimation(motion) { layout = new } }
    }

    private func drop() {
        guard let card = drag?.card else { return }
        withAnimation(motion) { drag = nil } completion: { if drag == nil, raised == card { raised = nil } }
    }

    /// 拖到上下邊緣時自動捲動，越靠近邊緣越快。
    private func scrollAtEdges() async {
        while let drag, !Task.isCancelled {
            let y = pointer(drag).y + Self.padding, edge = 60.0
            let speed = max(-1, min(0, (y - visible.minY - edge) / edge)) + min(1, max(0, (y - visible.maxY + edge) / edge))
            let limit = (memory.last.slots.values.map(\.maxY).max() ?? 0) + 2 * Self.padding - visible.height
            let target = max(0, min(limit, visible.minY + speed * 14))
            if abs(target - visible.minY) > 0.5 { position.scrollTo(y: target) }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    // MARK: 區塊

    @ViewBuilder private func header(_ section: Binding<OverviewSection>) -> some View {
        let id = section.wrappedValue.id
        if isEditing {
            HStack(spacing: 8) {
                TextField(loc("Name"), text: section.name).textFieldStyle(.roundedBorder).font(.title3).frame(maxWidth: 240)
                Spacer()
                Group {
                    Button(loc("Move up"), systemImage: "arrow.up") { layout.moveSection(id, by: -1) }.disabled(layout.sections.first?.id == id)
                    Button(loc("Move down"), systemImage: "arrow.down") { layout.moveSection(id, by: 1) }.disabled(layout.sections.last?.id == id)
                    Button(loc("Remove section"), systemImage: "trash") { layout.sections.removeAll { $0.id == id } }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        } else {
            Button { section.wrappedValue.isCollapsed.toggle() } label: {
                HStack(spacing: 6) {
                    Text(section.wrappedValue.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(section.wrappedValue.isCollapsed ? -90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(section.wrappedValue.isCollapsed ? loc("Collapsed") : loc("Expanded"))
        }
    }

    // MARK: 卡片

    private func tile(_ card: Binding<OverviewCard>) -> some View {
        let value = card.wrappedValue
        let isHeld = drag?.card == value.id
        return OverviewCardView(card: value)
            .allowsHitTesting(!isEditing)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quinary, in: .rect(cornerRadius: 10))
            // 底色半透明，拖曳時要墊一層才不會和下面的卡片疊在一起。
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay { if isEditing { RoundedRectangle(cornerRadius: 10).stroke(.quaternary) } }
            .overlay(alignment: .topLeading) {
                if isEditing {
                    Button(loc("Remove"), systemImage: "minus.circle.fill") { layout.remove(card: value.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
                        .offset(x: -7, y: -7).help(loc("Remove")).opacity(isHeld ? 0 : 1)
                }
            }
            .overlay(alignment: .topTrailing) { if isEditing { settings(card).offset(x: 7, y: -7).opacity(isHeld ? 0 : 1) } }
            .compositingGroup()
            .shadow(color: .black.opacity(isHeld ? 0.3 : 0), radius: isHeld ? 14 : 0, y: isHeld ? 8 : 0)
            .scaleEffect(isHeld && !reducesMotion ? 1.03 : 1)
            .animation(reducesMotion ? nil : .spring(duration: 0.25), value: isHeld)
    }

    private func settings(_ card: Binding<OverviewCard>) -> some View {
        let kind = card.wrappedValue.kind
        return Menu {
            Picker(loc("Size"), selection: card.size) {
                ForEach(kind.sizes, id: \.self) { Text(["small": loc("Small"), "wide": loc("Wide"), "large": loc("Large")][$0.rawValue]!) }
            }
            .pickerStyle(.inline)
            Button(loc("Move earlier"), systemImage: "arrow.left") { layout.move(card: card.wrappedValue.id, by: -1) }
            Button(loc("Move later"), systemImage: "arrow.right") { layout.move(card: card.wrappedValue.id, by: 1) }
            Divider()
            if kind.options.contains(.span) {
                Picker(loc("Range"), selection: card.span) { ForEach(DateSpan.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.metric) {
                Picker(loc("Metric"), selection: card.metric) { ForEach(Metric.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.tool) {
                Picker(loc("Tool"), selection: card.tool) {
                    Text(loc("All tools")).tag(String?.none)
                    Divider()
                    ForEach(model.snapshot.rows.byTool()) { Text($0.label).tag(Optional($0.id)) }
                }
            }
            if kind.options.contains(.account), kind == .quota || card.wrappedValue.tool == nil || card.wrappedValue.tool == "claude" {
                Picker(loc("Account"), selection: card.account) {
                    Text(loc("All accounts")).tag(String?.none)
                    Text(loc("In use")).tag(Optional(OverviewCard.activeAccount))
                    Divider()
                    if kind == .quota { ForEach(model.accounts.filter { !$0.isUnused && !$0.meters.isEmpty }) { Text(model.title(of: $0)).tag(Optional($0.id)) } }
                    else { ForEach(model.usageAccounts, id: \.self) { Text(model.accountTitle($0)).tag(Optional($0)) } }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(loc("Settings")).accessibilityLabel(loc("%@ settings", kind.title))
    }

    private func addButton(_ section: Binding<OverviewSection>) -> some View {
        Menu {
            ForEach(CardKind.allCases, id: \.self) { kind in
                Button(kind.title, systemImage: kind.icon) { section.wrappedValue.cards.append(OverviewCard(kind)) }
            }
        } label: {
            Image(systemName: "plus").font(.title2).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90, maxHeight: .infinity).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5])) }
        .help(loc("Add card")).accessibilityLabel(loc("Add card"))
    }
}
