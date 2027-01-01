import SwiftUI
import UsageCore

private struct CacheRateLoader: ViewModifier {
    struct Query: Hashable { var from, through: String; var tool: String?; var revision: Int }
    @Environment(UsageModel.self) private var model
    let from, through: String
    let tool: String?
    @Binding var rates: CacheRates?

    func body(content: Content) -> some View {
        content.task(id: Query(from: from, through: through, tool: tool, revision: model.revision)) {
            let rows = model.snapshot.rows.filtered(tool: tool, from: from, through: through)
            let new = await Task.detached { await CacheRates.load(rows) }.value
            if !Task.isCancelled { rates = new }
        }
    }
}

private extension Summary {
    var cacheText: String { cacheRate.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—" }
}

/// 各工具一條橫條，長度就是命中率。
private struct ToolRates: View {
    let tools: [Summary]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
            ForEach(tools) { tool in
                GridRow {
                    Text(tool.label).lineLimit(1)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(Palette.tool(tool.id)).frame(width: geometry.size.width * (tool.cacheRate ?? 0))
                        }
                    }
                    .frame(height: 6)
                    Text(tool.cacheText).gridColumnAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .monospacedDigit()
    }
}

struct CacheRateView: View {
    @Environment(UsageModel.self) private var model
    let from, through: String
    let tool: String?
    @State private var rates: CacheRates?
    @State private var order = [KeyPathComparator(\Summary.inputTotal, order: .reverse)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let rates {
                Text(rates.overall.cacheText).font(.system(size: 36, weight: .semibold)).monospacedDigit()
                ToolRates(tools: rates.tools)
                Table(projects(rates).sorted(using: order), sortOrder: $order) {
                    TableColumn(loc("Project"), value: \.label) { Text($0.label).lineLimit(1).truncationMode($0.truncation).help($0.label) }.width(min: 180, ideal: 260)
                    TableColumn("Cache read", value: \.tokens.cacheRead) { Text($0.tokens.cacheRead.compact).monospacedDigit() }.width(min: 90, ideal: 100).alignment(.numeric)
                    TableColumn(loc("Total input"), value: \.inputTotal) { Text($0.inputTotal.compact).monospacedDigit() }.width(min: 90, ideal: 100).alignment(.numeric)
                    TableColumn(loc("Hit rate"), value: \.cacheOrder) { Text($0.cacheText).monospacedDigit() }.width(min: 80, ideal: 90).alignment(.numeric)
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .modifier(CacheRateLoader(from: from, through: through, tool: tool, rates: $rates))
    }

    private func projects(_ rates: CacheRates) -> [Summary] {
        guard model.isPrivate else { return rates.projects }
        return rates.projects.enumerated().map { index, item in var item = item; item.label = loc("Project %@", "\(index + 1)"); return item }
    }
}

/// 總覽卡片：整體與各工具的快取命中率。
struct CacheRateCard: View {
    @Environment(UsageModel.self) private var model
    var span: DateSpan = .d30
    var tool: String?
    var limit = 5
    @State private var rates: CacheRates?

    var body: some View {
        let bounds = model.bounds(of: span)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(loc("Cache hit rate")).font(.headline)
                Spacer()
                Text([span.label, tool.map(toolName)].compactMap(\.self).joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Text(rates?.overall.cacheText ?? "—").font(.system(size: 28, weight: .semibold)).monospacedDigit()
            ToolRates(tools: Array(rates?.tools.prefix(limit) ?? []))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CacheRateLoader(from: bounds.from, through: bounds.through, tool: tool, rates: $rates))
    }
}
