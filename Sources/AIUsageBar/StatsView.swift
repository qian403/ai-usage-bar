import Charts
import SwiftUI
import UsageCore

enum Page: String, CaseIterable, Identifiable {
    case usage = "用量", models = "模型", projects = "專案", sessions = "工作階段", blocks = "5 小時區間", sources = "資料來源"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .usage: "chart.bar"; case .models: "cpu"; case .projects: "folder"
        case .sessions: "bubble.left.and.bubble.right"; case .blocks: "clock"; case .sources: "externaldrive"
        }
    }
}

enum Span: String, CaseIterable, Identifiable {
    case week = "7 天", month = "30 天", quarter = "90 天", all = "全部", custom = "自訂"
    var id: String { rawValue }
    var days: Int? { switch self { case .week: 7; case .month: 30; case .quarter: 90; default: nil } }
}

struct StatsView: View {
    @Environment(UsageModel.self) private var model
    @State private var page: Page = .usage
    @State private var tool: String?
    @State private var span: Span = .month
    @State private var from = Calendar.current.date(byAdding: .day, value: -29, to: .now)!
    @State private var through = Date.now
    @State private var rows: [UsageRow] = []

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) {
                Label($0.rawValue, systemImage: $0.icon).tag($0)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            content.navigationTitle(page.rawValue).toolbar { filters }
        }
        .task(id: Query(tool: tool, from: bounds.0, through: bounds.1, revision: model.revision)) {
            rows = model.snapshot.rows.filtered(tool: tool, from: bounds.0, through: bounds.1)
        }
        // 視窗開著時才出現在 Dock 與 Cmd-Tab。
        .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private struct Query: Hashable { let tool: String?; let from, through: String; let revision: Int }

    private var bounds: (String, String) {
        if span == .custom { return (Day.key(from), Day.key(through)) }
        guard let days = span.days else { return ("0000", "9999") }
        return (Day.key(Calendar.current.date(byAdding: .day, value: 1 - days, to: .now)!), "9999")
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .usage: UsagePage(rows: rows)
        case .models: BreakdownPage(items: rows.byModel(), title: "模型")
        case .projects: BreakdownPage(items: rows.byProject(), title: "專案")
        case .sessions: SummaryTable(items: rows.bySession(), title: "工作階段", isSession: true)
        case .blocks: BlocksPage(blocks: model.snapshot.blocks.filter {
            let day = Day.key($0.startTime); return day >= bounds.0 && day <= bounds.1
        })
        case .sources: SourcesPage(rows: model.snapshot.rows)
        }
    }

    @ToolbarContentBuilder private var filters: some ToolbarContent {
        if page != .sources {
            ToolbarItemGroup {
                if page != .blocks {
                    Picker("工具", selection: $tool) {
                        Text("全部工具").tag(String?.none)
                        Divider()
                        ForEach(model.snapshot.rows.byTool()) { Text($0.label).tag(Optional($0.id)) }
                    }
                }
                Picker("日期範圍", selection: $span) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }
                if span == .custom {
                    DatePicker("從", selection: $from, in: ...through, displayedComponents: .date).labelsHidden()
                    DatePicker("到", selection: $through, in: from...Date.now, displayedComponents: .date).labelsHidden()
                }
            }
        }
        ToolbarItem {
            Button("重新掃描", systemImage: "arrow.clockwise") { Task { await model.refresh(full: true) } }
                .disabled(model.isLoading).help("重新掃描")
        }
    }
}

// MARK: 用量

private struct UsagePage: View {
    enum Metric: String, CaseIterable { case cost = "估算費用", tokens = "Token" }
    let rows: [UsageRow]
    @State private var period: Period = .day
    @State private var metric: Metric = .cost
    @State private var hovered: Date?

    private struct Bar: Identifiable { let id, series: String; let color: Color; let date: Date; let value: Double }

    var body: some View {
        let table = rows.by(period), total = rows.total()
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                figure(total.costText, "估算費用")
                figure(total.total.compact, "token")
                Spacer()
                Picker("指標", selection: $metric) { ForEach(Metric.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("期間", selection: $period) { Text("日").tag(Period.day); Text("週").tag(Period.week); Text("月").tag(Period.month) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            chart(table).frame(height: 230)
            SummaryTable(items: table, title: "日期", order: [KeyPathComparator(\.id, order: .reverse)])
        }
        .padding([.horizontal, .top], 20)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bars() -> [Bar] {
        if metric == .tokens {
            let items = rows.by(period)
            return TokenKind.allCases.flatMap { kind in
                items.map { Bar(id: $0.id + kind.id, series: kind.id, color: kind.color, date: Day.date($0.id), value: Double(kind.value($0.tokens))) }
            }
        }
        let groups = Dictionary(grouping: rows) { $0.tool }
        let known = Palette.toolOrder.filter { groups[$0] != nil }
        return (known + groups.keys.filter { !known.contains($0) }.sorted()).flatMap { tool in
            groups[tool]!.by(period).filter { $0.cost > 0 }
                .map { Bar(id: $0.id + tool, series: toolName(tool), color: Palette.tool(tool), date: Day.date($0.id), value: $0.cost) }
        }
    }

    private func chart(_ table: [Summary]) -> some View {
        let bars = bars()
        var seen = Set<String>()
        let series = bars.filter { seen.insert($0.series).inserted }
        let selected = hovered.flatMap { date in table.first { $0.id == period.start(of: Day.key(date)) } }
        return Chart {
            ForEach(bars) {
                BarMark(x: .value("日期", $0.date, unit: period.component, calendar: .mondayFirst), y: .value(metric.rawValue, $0.value), width: .ratio(0.7))
                    .foregroundStyle(by: .value("分類", $0.series))
                    .opacity(selected == nil || Day.key($0.date) == selected?.id ? 1 : 0.4)
            }
            if let selected {
                RuleMark(x: .value("日期", Day.date(selected.id), unit: period.component, calendar: .mondayFirst)).foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(selected, bars.filter { Day.key($0.date) == selected.id && $0.value > 0 })
                    }
            }
        }
        .chartForegroundStyleScale(domain: series.map(\.series), range: series.map(\.color))
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartXSelection(value: $hovered)
        .chartXAxis {
            // 只有週需要自訂：預設刻度以週日起算，和表格的週一不同。
            if period == .week {
                let step = max(1, table.count / 8)
                AxisMarks(values: stride(from: 0, to: table.count, by: step).map { Day.date(table[$0].id) }) { _ in
                    AxisValueLabel(format: .dateTime.month().day())
                }
            } else {
                AxisMarks()
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Double.self) { Text(metric == .cost ? v.axisMoney : Int(v).compact) } }
            }
        }
    }

    private func text(_ value: Double) -> String { metric == .cost ? value.money : Int(value).compact }

    private func tooltip(_ item: Summary, _ bars: [Bar]) -> some View {
        Grid(alignment: .leading, verticalSpacing: 3) {
            GridRow { Text(item.label); Text(metric == .cost ? item.costText : item.total.compact).gridColumnAlignment(.trailing) }.fontWeight(.semibold)
            ForEach(bars) { bar in
                GridRow {
                    HStack(spacing: 5) { Circle().fill(bar.color).frame(width: 7, height: 7); Text(bar.series) }
                    Text(text(bar.value))
                }
            }
        }
        .font(.caption).monospacedDigit().padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }
}

// MARK: 模型與專案

private struct BreakdownPage: View {
    let items: [Summary]
    let title: String

    var body: some View {
        let top = items.filter { $0.cost > 0 }.prefix(8)
        VStack(spacing: 16) {
            if !top.isEmpty {
                HStack(spacing: 10) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(top) { Text($0.label).lineLimit(1).truncationMode(.middle).frame(height: 26) }
                    }
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: 240)
                    .fixedSize(horizontal: true, vertical: false)
                    Chart(top) { item in
                        BarMark(x: .value("估算費用", item.cost), y: .value(title, item.id), height: .fixed(14))
                            .foregroundStyle(Palette.slots[0]).cornerRadius(4)
                            .annotation(position: .trailing) { Text(item.costText).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                    .chartYScale(domain: top.map(\.id))
                }
                .frame(height: CGFloat(top.count) * 26)
            }
            SummaryTable(items: items, title: title)
        }
        .padding([.horizontal, .top], 20)
    }
}

private struct SummaryTable: View {
    let items: [Summary]
    let title: String
    let isSession: Bool
    @State private var order: [KeyPathComparator<Summary>]

    init(items: [Summary], title: String, isSession: Bool = false, order: [KeyPathComparator<Summary>]? = nil) {
        (self.items, self.title, self.isSession) = (items, title, isSession)
        let standard = isSession ? KeyPathComparator(\Summary.activity, order: .reverse) : KeyPathComparator(\Summary.cost, order: .reverse)
        _order = State(initialValue: order ?? [standard])
    }

    var body: some View {
        Table(items.sorted(using: order), sortOrder: $order) {
            if isSession {
                TableColumn("最近活動", value: \.activity) { item in
                    if let date = item.lastActivity { Text(date, format: .dateTime.month().day().hour(.twoDigits(amPM: .omitted)).minute()).monospacedDigit() }
                }.width(min: 110, ideal: 120)
                TableColumn("工具", value: \.label) { item in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.tool(item.tool ?? "")).frame(width: 8, height: 8)
                        Text(toolName(item.tool ?? ""))
                    }
                }.width(min: 110, ideal: 120)
                TableColumn("專案") { Text($0.project ?? "未知").help($0.label) }
            } else {
                TableColumn(title, value: \.label) { Text($0.label).lineLimit(1).truncationMode(.middle).help($0.label) }.width(min: 100, ideal: 200)
            }
            number("Input", \.tokens.input)
            number("Output", \.tokens.output)
            number("Cache write", \.tokens.cacheWrite)
            number("Cache read", \.tokens.cacheRead)
            number("合計", \.total)
            TableColumn("估算費用", value: \.cost) {
                Text($0.costText).monospacedDigit().help($0.hasUnpriced ? "部分用量沒有公開價格" : "")
            }.width(min: 70, ideal: 80).alignment(.numeric)
        }
    }

    private func number(_ title: String, _ path: KeyPath<Summary, Int> & Sendable) -> some TableColumnContent<Summary, KeyPathComparator<Summary>> {
        TableColumn(title, value: path) { Text($0[keyPath: path].compact).monospacedDigit().help($0[keyPath: path].formatted()) }
            .width(min: 76, ideal: 84).alignment(.numeric)
    }
}

// MARK: 5 小時區間

private struct BlocksPage: View {
    let blocks: [Block]

    var body: some View {
        VStack(spacing: 16) {
            Chart(blocks) {
                BarMark(x: .value("開始", $0.startTime), y: .value("估算費用", $0.costUSD), width: blocks.count > 60 ? 4 : 8)
                    .foregroundStyle(Palette.tool("claude"))
            }
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text((value.as(Double.self) ?? 0).axisMoney) } } }
            .frame(height: 230)
            Table(blocks.reversed()) {
                TableColumn("開始") { block in
                    HStack {
                        Text(block.startTime, format: .dateTime.month().day().weekday().hour().minute())
                        if block.isCurrent(at: .now) { Text("進行中").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                TableColumn("結束") { Text($0.endTime, format: .dateTime.hour().minute()) }
                TableColumn("token") { Text($0.totalTokens.compact).monospacedDigit() }.alignment(.numeric)
                TableColumn("估算費用") { Text($0.costUSD.money).monospacedDigit() }.alignment(.numeric)
            }
        }
        .padding([.horizontal, .top], 20)
    }
}

// MARK: 資料來源

private struct SourcesPage: View {
    struct Source: Identifiable { let id, name, status, span: String; let sessions: Int }
    let rows: [UsageRow]
    @State private var sources: [Source] = []

    var body: some View {
        Table(sources) {
            TableColumn("工具") { source in
                HStack(spacing: 6) {
                    Circle().fill(source.sessions > 0 ? Palette.tool(source.id) : .clear).frame(width: 8, height: 8)
                    Text(source.name)
                }
            }
            TableColumn("狀態") { Text($0.status).foregroundStyle($0.sessions > 0 ? .primary : .secondary) }
            TableColumn("期間") { Text($0.span) }
            TableColumn("工作階段") { Text($0.sessions > 0 ? $0.sessions.formatted() : "—").monospacedDigit() }.alignment(.numeric)
        }
        .task(id: rows.count) {
            let rows = rows
            sources = await Task.detached { Self.load(rows) }.value
        }
    }

    nonisolated private static func load(_ rows: [UsageRow]) -> [Source] {
        let groups = Dictionary(grouping: rows, by: \.tool)
        let known = Set(adapters.map(\.id))
        let ids = adapters.filter { groups[$0.id] != nil || $0.isInstalled }.map(\.id) + groups.keys.filter { !known.contains($0) }.sorted()
        return ids.map { id in
            if let rows = groups[id] {
                let days = rows.map(\.day)
                return Source(id: id, name: toolName(id), status: "本機用量紀錄", span: "\(days.min()!) – \(days.max()!)",
                              sessions: Set(rows.map(\.session)).count)
            }
            let inventory = adapters.first { $0.id == id }?.inventory()
            return Source(id: id, name: toolName(id), status: ["無本機用量資料", inventory].compactMap(\.self).joined(separator: "，"),
                          span: "", sessions: 0)
        }.sorted { ($0.sessions > 0 ? 0 : 1) < ($1.sessions > 0 ? 0 : 1) }
    }
}
