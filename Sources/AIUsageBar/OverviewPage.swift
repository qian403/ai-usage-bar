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
            guard let frame = subview[Item.self].flatMap({ slots[$0] }) else { continue }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// 卡片直接用終點的大小排版，讓位的動畫只移動位置。
/// 大小也跟著動的話，圖表和文字每一幀都要重新排版與重畫。
private struct SteadyLayout: Layout {
    let item: BoardItem
    let memory: BoardMemory

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let target = memory.last.slots[item]?.size ?? bounds.size
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(target))
    }
}

/// 蓋在版面上的透明 view，拖曳時在這裡顯示手上的卡片。
/// 卡片是拿起當時的圖片，移動時只改圖層的位置，所以內容再複雜（圖表、熱力圖）也不會重畫，SwiftUI 也不必更新整頁。
private final class HeldCardView: NSView {
    private var card: CALayer?
    override var isFlipped: Bool { true }

    func lift(_ frame: CGRect, inset: Double, scale: Double) -> Bool {
        // 從捲動的內容拍，捲到畫面外的部分才不會被切掉。
        guard let page = enclosingScrollView?.documentView else { return false }
        let content = frame.insetBy(dx: inset, dy: inset), area = convert(content, to: page)
        guard let photo = page.bitmapImageRepForCachingDisplay(in: area) else { return false }
        page.cacheDisplay(in: area, to: photo)

        let card = CALayer(), fill = CALayer(), picture = CALayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.backgroundColor = NSColor.windowBackgroundColor.cgColor
            fill.backgroundColor = NSColor.quinaryLabelColor.cgColor
            fill.borderColor = NSColor.quaternaryLabelColor.cgColor
        }
        (card.cornerRadius, fill.cornerRadius, fill.borderWidth) = (10, 10, 1)
        (card.bounds, card.position) = (CGRect(origin: .zero, size: frame.size), CGPoint(x: frame.midX, y: frame.midY))
        fill.frame = card.bounds
        fill.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        fill.masksToBounds = true
        picture.frame = CGRect(x: inset, y: inset, width: content.width, height: content.height)
        picture.contents = photo.cgImage
        // 有 shadowPath 就不必每一幀從內容算輪廓。
        card.shadowPath = CGPath(roundedRect: card.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        (card.shadowRadius, card.shadowOffset) = (14, CGSize(width: 0, height: 8))
        fill.addSublayer(picture)
        card.addSublayer(fill)
        wantsLayer = true
        layer?.addSublayer(card)
        self.card = card
        set(card, scale: scale, shadow: 0.3, spring: CASpringAnimation(perceptualDuration: 0.25, bounce: 0))
        return true
    }

    func move(to center: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card?.position = center
        CATransaction.commit()
    }

    /// 滑回空位，結束後移除。
    func land(in frame: CGRect?, isAnimated: Bool, completion: @escaping @MainActor () -> Void) {
        guard let card else { return completion() }
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                completion()
                // 等真正的卡片畫出來才拿掉圖片，不會閃一下。
                DispatchQueue.main.async { card.removeFromSuperlayer() }
            }
        }
        set(card, frame: frame, scale: 1, shadow: 0, spring: isAnimated ? CASpringAnimation(perceptualDuration: 0.35, bounce: 0.12) : nil)
        CATransaction.commit()
        self.card = nil
    }

    private func set(_ card: CALayer, frame: CGRect? = nil, scale: Double, shadow: Float, spring: CASpringAnimation?) {
        var changes: [(String, Any)] = [("transform.scale", scale), ("shadowOpacity", shadow)]
        if let frame { changes += [("position", CGPoint(x: frame.midX, y: frame.midY)), ("bounds.size", frame.size)] }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, value) in changes {
            if let animation = spring?.copy() as? CASpringAnimation {
                (animation.keyPath, animation.fromValue, animation.toValue) = (key, (card.presentation() ?? card).value(forKeyPath: key), value)
                card.add(animation, forKey: key)
            }
            card.setValue(value, forKeyPath: key)
        }
        CATransaction.commit()
    }

    func scroll(by distance: Double) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance))
        scroll.reflectScrolledClipView(clip)
    }
}
private struct HeldCardLayer: NSViewRepresentable {
    let view: HeldCardView
    func makeNSView(context: Context) -> HeldCardView { view }
    func updateNSView(_ view: HeldCardView, context: Context) {}
}

/// 一張卡片與它的編輯按鈕。只在自己的內容改變時重算，其他卡片換位置時不必跟著算。
private struct Tile: View, Equatable {
    static let inset = 14.0
    @Environment(UsageModel.self) private var model
    /// 目前的內容，用來比較有沒有變；`card` 用來修改。
    let value: OverviewCard
    @Binding var card: OverviewCard
    let isEditing, isHeld: Bool
    /// 選單裡的工具清單，由外層算一次。
    let tools: [Summary]
    let memory: BoardMemory
    let remove: () -> Void
    let shift: (Int) -> Void

    nonisolated static func == (a: Tile, b: Tile) -> Bool {
        (a.value, a.isEditing, a.isHeld) == (b.value, b.isEditing, b.isHeld) && a.tools == b.tools
    }

    var body: some View {
        SteadyLayout(item: .card(value.id, value.size), memory: memory) {
            face.transaction { $0.animation = nil }
        }
        .geometryGroup()
    }

    private var face: some View {
        OverviewCardView(card: value)
            .allowsHitTesting(!isEditing)
            .padding(Self.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quinary, in: .rect(cornerRadius: 10))
            // 底色半透明，讓位時要墊一層才不會和別的卡片疊在一起。
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay { if isEditing { RoundedRectangle(cornerRadius: 10).stroke(.quaternary) } }
            .overlay(alignment: .topLeading) {
                if isEditing {
                    Button(loc("Remove"), systemImage: "minus.circle.fill") { remove() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
                        .offset(x: -7, y: -7).help(loc("Remove"))
                }
            }
            .overlay(alignment: .topTrailing) { if isEditing { settings.offset(x: 7, y: -7) } }
            .opacity(isHeld ? 0 : 1)
            .background { if isHeld { RoundedRectangle(cornerRadius: 10).fill(.quinary).opacity(0.5) } }
    }

    private var settings: some View {
        let kind = value.kind
        return Menu {
            Picker(loc("Size"), selection: $card.size) {
                ForEach(kind.sizes, id: \.self) { Text(["small": loc("Small"), "wide": loc("Wide"), "large": loc("Large")][$0.rawValue]!) }
            }
            .pickerStyle(.inline)
            Button(loc("Move earlier"), systemImage: "arrow.left") { shift(-1) }
            Button(loc("Move later"), systemImage: "arrow.right") { shift(1) }
            Divider()
            if kind.options.contains(.span) {
                Picker(loc("Range"), selection: $card.span) { ForEach(DateSpan.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.metric) {
                Picker(loc("Metric"), selection: $card.metric) { ForEach(Metric.allCases, id: \.self) { Text($0.label) } }
            }
            if kind.options.contains(.tool) {
                Picker(loc("Tool"), selection: $card.tool) {
                    Text(loc("All tools")).tag(String?.none)
                    Divider()
                    ForEach(tools) { Text($0.label).tag(Optional($0.id)) }
                }
            }
            if kind.options.contains(.account), kind == .quota || value.tool == nil || value.tool == "claude" {
                Picker(loc("Account"), selection: $card.account) {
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
}

struct OverviewPage: View {
    /// 拖曳中的卡片。高度在拿起來時記下，拖曳途中的判斷才不會隨版面變動。
    private struct Drag {
        let card: UUID
        let size: CGSize, grip: CGSize
        let heights: [BoardItem: Double]
    }
    /// 會隨滑鼠與捲動不斷改變、但不該觸發重繪的值。
    private final class Tracking {
        var visible = CGRect.zero
        /// 最後一次滑鼠事件的位置，以及當時捲動到哪裡。
        var pointer = CGPoint.zero, scroll = 0.0
        /// 已經放下，正在滑回空位。
        var isLanding = false
    }

    @Environment(UsageModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var layout = OverviewLayout.load(from: .standard)
    @State private var isEditing = false
    @State private var isResetting = false
    @State private var memory = BoardMemory()
    @State private var drag: Drag?
    @State private var tracking = Tracking()
    @State private var held = HeldCardView()
    /// 卡片選單裡的工具清單。每張卡片各算一次太慢。
    @State private var tools: [Summary] = []
    @GestureState private var isPressing = false

    private static let padding = 20.0
    private var motion: Animation? { reducesMotion ? nil : .spring(duration: 0.35, bounce: 0.12) }

    var body: some View {
        let items = layout.items(isEditing: isEditing)
        ScrollView {
            BoardLayout(items: items, memory: memory) {
                ForEach($layout.sections) { $section in
                    header($section).layoutValue(key: BoardLayout.Item.self, value: .header(section.id))
                }
                // 不分區塊放在一起，卡片換區塊時才不會重新載入。
                ForEach(shownCards) { card in
                    Tile(value: card, card: binding(card), isEditing: isEditing, isHeld: drag?.card == card.id, tools: tools, memory: memory,
                         remove: { layout.remove(card: card.id) }, shift: { layout.move(card: card.id, by: $0) })
                        .equatable()
                        .layoutValue(key: BoardLayout.Item.self, value: .card(card.id, card.size))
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
            .overlay { HeldCardLayer(view: held).allowsHitTesting(false).accessibilityHidden(true) }
            .contentShape(.rect)
            .coordinateSpace(.named("board"))
            .gesture(dragging, isEnabled: isEditing)
            .padding(Self.padding)
        }
        .onScrollGeometryChange(for: CGRect.self) { geometry in
            // 扣掉工具列蓋住的部分。
            var rect = geometry.visibleRect
            rect.origin.y += geometry.contentInsets.top
            rect.size.height -= geometry.contentInsets.top
            return rect
        } action: { tracking.visible = $1; follow() }
        .onChange(of: isPressing) { if !isPressing { drop() } }
        .task(id: drag?.card) { await scrollAtEdges() }
        // 拖曳途中的順序不存，放下才存。
        .onChange(of: layout) { if drag == nil { layout.save(to: .standard) } }
        .onChange(of: drag == nil) { model.isPaused = drag != nil }
        .onDisappear { model.isPaused = false }
        .task(id: model.revision) { tools = model.snapshot.rows.byTool() }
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
    private var pointer: CGPoint { CGPoint(x: tracking.pointer.x, y: tracking.pointer.y + tracking.visible.minY - tracking.scroll) }

    private var dragging: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .updating($isPressing) { _, isPressing, _ in isPressing = true }
            .onChanged { move(from: $0.startLocation, to: $0.location) }
    }

    private func move(from start: CGPoint, to point: CGPoint) {
        if drag == nil { lift(at: start) }
        (tracking.pointer, tracking.scroll) = (point, tracking.visible.minY)
        follow()
    }

    private func lift(at start: CGPoint) {
        guard let (item, slot) = memory.last.slots.first(where: { if case .card = $0.key { $0.value.contains(start) } else { false } }), case .card(let id, _) = item,
              held.lift(slot, inset: Tile.inset, scale: reducesMotion ? 1 : 1.03) else { return }
        tracking.isLanding = false
        drag = Drag(card: id, size: slot.size, grip: CGSize(width: start.x - slot.minX, height: start.y - slot.minY), heights: memory.last.heights)
    }

    /// 手上的卡片跟著滑鼠，其他卡片讓位。
    private func follow() {
        guard let drag, !tracking.isLanding else { return }
        let center = CGPoint(x: pointer.x - drag.grip.width + drag.size.width / 2, y: pointer.y - drag.grip.height + drag.size.height / 2)
        held.move(to: center)
        guard let slot = layout.slot(for: drag.card, at: center, width: memory.last.width, height: { drag.heights[$0] ?? 0 }) else { return }
        var new = layout
        new.move(card: drag.card, to: slot)
        if new != layout { withAnimation(motion) { layout = new } }
    }

    private func drop() {
        guard let card = drag?.card, !tracking.isLanding else { return }
        tracking.isLanding = true
        layout.save(to: .standard)
        let slot = memory.last.slots.first { if case .card(card, _) = $0.key { true } else { false } }?.value
        held.land(in: slot, isAnimated: !reducesMotion) { drag = nil }
    }

    /// 拖到上下邊緣時自動捲動，越靠近邊緣越快。
    private func scrollAtEdges() async {
        while drag != nil, !tracking.isLanding, !Task.isCancelled {
            let visible = tracking.visible, y = pointer.y + Self.padding, edge = 60.0
            let speed = max(-1, min(0, (y - visible.minY - edge) / edge)) + min(1, max(0, (y - visible.maxY + edge) / edge))
            let limit = (memory.last.slots.values.map(\.maxY).max() ?? 0) + 2 * Self.padding - visible.height
            let target = max(0, min(limit, visible.minY + speed * 14))
            if abs(target - visible.minY) > 0.5 { held.scroll(by: target - visible.minY) }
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
