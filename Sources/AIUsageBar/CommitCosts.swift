import SwiftUI
import UsageCore

/// 頁面與卡片共用：資料或篩選改變時重新計算。
private struct CommitCostLoader: ViewModifier {
    struct Query: Hashable { var from, through: String; var tool: String?; var revision: Int }
    @Environment(UsageModel.self) private var model
    let from, through: String
    let tool: String?
    @Binding var costs: CommitCosts?

    func body(content: Content) -> some View {
        content.task(id: Query(from: from, through: through, tool: tool, revision: model.revision)) {
            let lifetime = model.snapshot.rows
            let new = await CommitLedger.shared.costs(rows: lifetime.filtered(tool: tool, from: from, through: through), lifetime: lifetime, from: from, through: through)
            if !Task.isCancelled { costs = new }
        }
    }
}

private extension CommitCosts {
    func hidingNames(_ isPrivate: Bool) -> [RepoCost] {
        guard isPrivate else { return repos }
        return repos.enumerated().map { index, item in var item = item; item.name = loc("Project %@", "\(index + 1)"); return item }
    }
}

struct CommitCostView: View {
    @Environment(UsageModel.self) private var model
    let from, through: String
    let tool: String?
    @State private var costs: CommitCosts?
    @State private var order = [KeyPathComparator(\RepoCost.cost, order: .reverse)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let costs {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(costs.average?.money ?? "—").font(.system(size: 36, weight: .semibold))
                    Text("/ commit").font(.title3).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(costs.commits.grouped) commits").font(.title3).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                Table(costs.hidingNames(model.isPrivate).sorted(using: order), sortOrder: $order) {
                    TableColumn("Repo", value: \.name) { Text($0.name).lineLimit(1).truncationMode(.middle).help(model.isPrivate ? "" : $0.id) }.width(min: 180, ideal: 260)
                    TableColumn(loc("Est. cost"), value: \.cost) { Text($0.usage.costText).monospacedDigit() }.width(min: 90, ideal: 110).alignment(.numeric)
                    TableColumn("Commits", value: \.commitOrder) { Text($0.commits?.grouped ?? "—").monospacedDigit().help($0.commits == nil ? loc("Couldn’t read git history") : "") }
                        .width(min: 80, ideal: 90).alignment(.numeric)
                    TableColumn(loc("Cost per commit"), value: \.averageOrder) { Text($0.average?.money ?? "—").monospacedDigit() }.width(min: 100, ideal: 120).alignment(.numeric)
                }
                if costs.unmatched.total > 0 {
                    HStack { Text(loc("No matching repo")); Spacer(); Text(costs.unmatched.costText).monospacedDigit() }
                        .foregroundStyle(.secondary).padding(.bottom, 14)
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .modifier(CommitCostLoader(from: from, through: through, tool: tool, costs: $costs))
    }
}

/// 總覽卡片：平均每次 commit 的費用。
struct CommitCostCard: View {
    @Environment(UsageModel.self) private var model
    var span: DateSpan = .d30
    var tool: String?
    var limit = 5
    @State private var costs: CommitCosts?

    var body: some View {
        let bounds = model.bounds(of: span)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(loc("Cost per commit")).font(.headline)
                Spacer()
                Text([span.label, tool.map(toolName)].compactMap(\.self).joined(separator: " · ")).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(costs?.average?.money ?? "—").font(.system(size: 28, weight: .semibold))
                Spacer()
                if let costs { Text("\(costs.commits.grouped) commits").foregroundStyle(.secondary) }
            }
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach((costs?.hidingNames(model.isPrivate) ?? []).filter { $0.average != nil }.prefix(limit)) { repo in
                    GridRow {
                        Text(repo.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(repo.commits?.grouped ?? "").foregroundStyle(.secondary)
                        Text(repo.average?.money ?? "")
                    }
                }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CommitCostLoader(from: bounds.from, through: bounds.through, tool: tool, costs: $costs))
    }
}
