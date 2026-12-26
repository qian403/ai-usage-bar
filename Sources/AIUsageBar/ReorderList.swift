import SwiftUI
import UsageCore

/// 等高的清單，拖曳調整順序。手上那一列是拿起當時的圖片，其他列讓位；放下才寫回 `items`。
struct ReorderList<Item: Identifiable & Equatable, Row: View>: View {
    private struct Drag {
        let id: Item.ID
        let grip: Double
        var order: [Item]
        var isLanding = false
    }
    private let height = 32.0

    @Environment(UsageModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Binding var items: [Item]
    @ViewBuilder let row: (Binding<Item>) -> Row
    @State private var drag: Drag?
    @State private var held = HeldCardView()
    @State private var width = 0.0
    @GestureState private var isPressing = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(drag?.order ?? items) { item in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                    row(binding(item))
                }
                .frame(height: height)
                .contentShape(.rect)
                .opacity(drag?.id == item.id ? 0 : 1)
                .contextMenu {
                    Button(loc("Move up"), systemImage: "arrow.up") { shift(item, by: -1) }.disabled(items.first == item)
                    Button(loc("Move down"), systemImage: "arrow.down") { shift(item, by: 1) }.disabled(items.last == item)
                }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: loc("Move up")) { shift(item, by: -1) }
                .accessibilityAction(named: loc("Move down")) { shift(item, by: 1) }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .overlay { HeldCardLayer(view: held).allowsHitTesting(false).accessibilityHidden(true) }
        .gesture(DragGesture(minimumDistance: 3).updating($isPressing) { _, isPressing, _ in isPressing = true }
            .onChanged { move(from: $0.startLocation.y, to: $0.location.y) })
        .onChange(of: isPressing) { if !isPressing { drop() } }
        // 拖曳時先不換資料，和總覽相同。
        .onChange(of: drag == nil) { model.isPaused = drag != nil }
        .onDisappear { if drag != nil { model.isPaused = false } }
    }

    /// 移除後畫面還在淡出，所以找不到時回傳最後的內容。
    private func binding(_ item: Item) -> Binding<Item> {
        Binding { items.first { $0.id == item.id } ?? item } set: { new in
            if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = new }
        }
    }

    private func shift(_ item: Item, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == item.id }), items.indices.contains(index + offset) else { return }
        withAnimation(motion) { items.swapAt(index, index + offset) }
    }

    private var motion: Animation? { reducesMotion ? nil : .spring(duration: 0.3, bounce: 0.1) }
    private func frame(_ index: Int) -> CGRect { CGRect(x: 0, y: Double(index) * height, width: width, height: height) }

    private func move(from start: Double, to y: Double) {
        if drag == nil {
            let index = Int(start / height)
            guard items.count > 1, items.indices.contains(index), held.lift(frame(index), inset: 1, scale: 1) else { return }
            drag = Drag(id: items[index].id, grip: start - frame(index).midY, order: items)
        }
        guard let drag, !drag.isLanding, let from = drag.order.firstIndex(where: { $0.id == drag.id }) else { return }
        let last = drag.order.count - 1, center = min(max(y - drag.grip, frame(0).midY), frame(last).midY), to = Int(center / height)
        held.move(to: CGPoint(x: width / 2, y: center))
        guard to != from else { return }
        var order = drag.order
        order.insert(order.remove(at: from), at: to)
        withAnimation(motion) { self.drag?.order = order }
    }

    private func drop() {
        guard let drag, !drag.isLanding else { return }
        self.drag?.isLanding = true
        if drag.order != items { items = drag.order }
        held.land(in: drag.order.firstIndex { $0.id == drag.id }.map(frame), isAnimated: !reducesMotion) { self.drag = nil }
    }
}
