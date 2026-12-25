import Charts
import SwiftUI
import UsageCore

extension CardKind {
    var title: String {
        switch self {
        case .lifetime: loc("All time"); case .usage: loc("Usage"); case .trend: loc("Trend"); case .dailyHeatmap: loc("Daily heatmap"); case .hourHeatmap: loc("Hour heatmap")
        case .quota: loc("Account quotas"); case .quotaPace: loc("Quota pace"); case .worth: loc("Plan value"); case .tools: loc("Tools"); case .models: loc("Models"); case .projects: loc("Projects")
        case .sessions: loc("Recent sessions"); case .cacheRate: loc("Cache hit rate"); case .commitCost: loc("Cost per commit"); case .weeklyDigest: loc("Last week")
        }
    }
    var icon: String {
        switch self {
        case .lifetime: "infinity"; case .usage: "number"; case .trend: "chart.bar"; case .dailyHeatmap: "calendar"; case .hourHeatmap: "clock"
        case .quota: "person.crop.circle"; case .quotaPace: "gauge.with.needle"; case .worth: "creditcard"; case .tools: "wrench.and.screwdriver"; case .models: "cpu"
        case .projects: "folder"; case .sessions: "bubble.left.and.bubble.right"; case .cacheRate: "bolt"; case .commitCost: "arrow.triangle.branch"; case .weeklyDigest: "calendar.badge.clock"
        }
    }
}

/// 一種卡片對應一個畫面。
struct OverviewCardView: View {
    @Environment(UsageModel.self) private var model
    let card: OverviewCard

    private var limit: Int { card.size == .large ? 10 : 5 }
    private var rows: [UsageRow] {
        let bounds = card.span.bounds(at: .now)
        return model.snapshot.rows.filtered(tool: card.tool, from: bounds.from, through: bounds.through)
    }
    private var scope: String { [card.span.label, card.tool.map(toolName)].compactMap(\.self).joined(separator: " · ") }
    /// 只有 Claude 分得出帳號。
    private var account: String? { card.tool == nil || card.tool == "claude" ? card.account == OverviewCard.activeAccount ? model.activeClaude?.id : card.account : nil }

    var body: some View {
        switch card.kind {
        case .lifetime: FigureCard(title: card.kind.title, rows: model.snapshot.rows, tools: card.size == .small ? 2 : limit + 1)
        case .usage: FigureCard(title: scope, rows: rows, tools: card.size == .small ? 2 : limit + 1)
        case .trend: TrendCard(scope: scope, rows: rows, metric: card.metric)
        case .dailyHeatmap:
            DailyHeatmap(title: heading(loc("Daily")), days: model.snapshot.rows.daily(tool: card.tool, account: account, hours: model.hours), metric: card.metric)
                .task { await model.loadHours() }
        case .hourHeatmap:
            let bounds = card.span.bounds(at: .now)
            HourHeatmap(title: heading(loc("Hour of week")), detail: card.span.label, grid: model.hours.heatmap(tool: card.tool, account: account, from: bounds.from, through: bounds.through))
                .overlay { if model.hours.isEmpty { ProgressView() } }
                .task { await model.loadHours() }
        case .quota: QuotaCard(account: card.account)
        case .quotaPace: QuotaPaceCard()
        case .worth: WorthCard()
        case .tools: RankCard(title: card.kind.title, scope: scope, items: rows.byTool(), limit: limit)
        case .models: RankCard(title: card.kind.title, scope: scope, items: rows.byModel(), limit: limit)
        case .projects: RankCard(title: card.kind.title, scope: scope, items: model.hidingNames(rows.byProject()), limit: limit)
        case .sessions: SessionsCard(scope: scope, items: rows.bySession(), limit: limit)
        case .cacheRate: CacheRateCard(span: card.span, tool: card.tool, limit: limit)
        case .commitCost: CommitCostCard(span: card.span, tool: card.tool, limit: limit)
        case .weeklyDigest: WeeklyDigestCard()
        }
    }

    private func heading(_ title: String) -> String {
        [title, card.tool.map(toolName), account.map(model.accountTitle)].compactMap(\.self).joined(separator: " · ")
    }
}

private struct CardHeader: View {
    let title: String
    var detail = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }
}

private struct FigureCard: View {
    let title: String
    let rows: [UsageRow]
    let tools: Int

    var body: some View {
        let total = rows.total()
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: title)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(total.total.compact) tokens").font(.system(size: 28, weight: .semibold))
                Text(total.costText).font(.title3).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 20)], spacing: 6) {
                ForEach(rows.byTool().sorted { $0.total > $1.total }.prefix(tools)) { tool in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.tool(tool.id)).frame(width: 8, height: 8)
                        Text(tool.label).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(tool.total.compact)
                    }
                    .lineLimit(1).help(tool.costText)
                }
            }
        }
        .monospacedDigit()
    }
}

private struct TrendCard: View {
    private struct Bar: Identifiable { let id, tool: String; let date: Date; let value: Double }
    let scope: String
    let rows: [UsageRow]
    let metric: Metric

    var body: some View {
        // 範圍長時一天一根會細到看不見，改成一週一根。
        let days = Set(rows.map(\.day)), long = days.min().map { Day.date($0).timeIntervalSinceNow < -100 * 86_400 } ?? false
        let period: Period = long ? .week : .day
        let bars = Dictionary(grouping: rows, by: \.tool).flatMap { tool, rows in
            rows.by(period).map { Bar(id: $0.id + tool, tool: tool, date: Day.date($0.id), value: metric == .cost ? $0.cost : Double($0.total)) }
        }.filter { $0.value > 0 }
        let used = Set(bars.map(\.tool)), known = Palette.toolOrder.filter(used.contains), tools = known + used.subtracting(known).sorted()
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: metric.label, detail: scope)
            Chart(bars) {
                BarMark(x: .value(loc("Date"), $0.date, unit: period.component, calendar: .mondayFirst), y: .value(metric.label, $0.value), width: .ratio(0.7))
                    .foregroundStyle(by: .value(loc("Tools"), toolName($0.tool)))
            }
            .chartForegroundStyleScale(domain: tools.map(toolName), range: tools.map(Palette.tool))
            .chartLegend(tools.count > 1 ? .visible : .hidden)
            .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel(format: long ? .dateTime.year().month(.twoDigits) : .dateTime.month(.defaultDigits).day()) } }
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { if let v = value.as(Double.self) { Text(metric == .cost ? v.axisMoney : Int(v).compact) } } } }
            .frame(height: 190)
        }
    }
}

private struct RankCard: View {
    let title, scope: String
    let items: [Summary]
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: title, detail: scope)
            if items.isEmpty { Text("—").foregroundStyle(.secondary) }
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(items.prefix(limit)) { item in
                    GridRow {
                        Text(item.label).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading).help(item.label)
                        Text(item.total.compact).foregroundStyle(.secondary).fixedSize()
                        Text(item.costText).fixedSize()
                    }
                }
            }
        }
        .monospacedDigit()
    }
}

private struct SessionsCard: View {
    @Environment(UsageModel.self) private var model
    let scope: String
    let items: [Summary]
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: CardKind.sessions.title, detail: scope)
            if items.isEmpty { Text("—").foregroundStyle(.secondary) }
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(items.prefix(limit)) { item in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(Palette.tool(item.tool ?? "")).frame(width: 8, height: 8).help(toolName(item.tool ?? ""))
                            Text(model.isPrivate ? toolName(item.tool ?? "") : item.project ?? loc("Unknown")).lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let date = item.lastActivity { Text(date, format: Calendar.current.isDateInToday(date) ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits) : .dateTime.month(.twoDigits).day(.twoDigits)).foregroundStyle(.secondary).fixedSize() } else { Text("—") }
                        Text(item.costText).fixedSize()
                    }
                }
            }
        }
        .monospacedDigit()
    }
}

/// 沒有指定帳號時，每個帳號列出最主要的兩項額度；指定帳號時列出全部。
private struct QuotaCard: View {
    @Environment(UsageModel.self) private var model
    let account: String?

    var body: some View {
        TimelineView(.everyMinute) { context in
            let accounts = shown
            VStack(alignment: .leading, spacing: 10) {
                Text(account == nil ? CardKind.quota.title : accounts.first.map(model.title) ?? "—").font(.headline).lineLimit(1).truncationMode(.middle)
                if accounts.isEmpty { Text("—").foregroundStyle(.secondary) }
                CardGridLayout {
                    ForEach(accounts) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            if account == nil { Text(model.title(of: item)).lineLimit(1).truncationMode(.middle).help("\(item.provider.name) · \(model.title(of: item))") }
                            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                                ForEach(meters(item)) { meter in
                                    GridRow {
                                        Text(meter.label).lineLimit(1).foregroundStyle(.secondary).help(meter.label)
                                        PaceBar(meter: meter, tint: Palette.slots[0], now: context.date).frame(minWidth: 60)
                                        Text("\(Int(meter.usedPercent.rounded()))%").fixedSize().gridColumnAlignment(.trailing)
                                        Text(meter.resetsAt.map { shortDuration($0.timeIntervalSince(context.date)) } ?? "").foregroundStyle(.secondary).fixedSize().help(loc("Reset")).gridColumnAlignment(.trailing)
                                    }
                                }
                            }
                            .font(.callout)
                        }
                        .opacity(context.date.timeIntervalSince(item.updatedAt ?? .distantPast) > 86_400 ? 0.5 : 1)
                    }
                }
            }
            .monospacedDigit()
        }
    }

    private var shown: [Account] {
        switch account {
        case nil: model.accounts.filter { !$0.isUnused && !$0.meters.isEmpty }
        case OverviewCard.activeAccount: [model.activeClaude].compactMap(\.self)
        default: model.accounts.filter { $0.id == account }
        }
    }
    private func meters(_ item: Account) -> [Meter] {
        guard account == nil else { return item.meters }
        let main = item.meters.filter { $0.name == "5h" || $0.name == "每週" }
        return main.isEmpty ? Array(item.meters.prefix(2)) : main
    }
}

private struct WorthCard: View {
    @Environment(UsageModel.self) private var model
    var body: some View {
        let now = Date(), items = model.accounts.filter { !$0.isUnused }.compactMap { account in model.worth(of: account, at: now).map { (account: account, worth: $0) } }
        VStack(alignment: .leading, spacing: 10) {
            Text(CardKind.worth.title).font(.headline)
            if items.isEmpty { Text("—").foregroundStyle(.secondary) }
            ForEach(items, id: \.account.id) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title(of: item.account)).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                    WorthLine(worth: item.worth)
                }
                .lineLimit(1)
            }
        }
    }
}
