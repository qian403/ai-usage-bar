import Charts
import SwiftUI
import UsageCore

enum Page: String, CaseIterable, Identifiable {
    case usage = "用量", models = "模型", projects = "專案", efficiency = "效率", sessions = "工作階段", blocks = "5h 區間", accounts = "帳號額度", sources = "資料來源"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .usage: "chart.bar"; case .models: "cpu"; case .projects: "folder"; case .efficiency: "speedometer"
        case .sessions: "bubble.left.and.bubble.right"; case .blocks: "clock"; case .accounts: "person.crop.circle"; case .sources: "externaldrive"
        }
    }
}

/// 工具列的範圍選單。nil 是自訂日期。
private let pickerSpans: [DateSpan] = [.d3, .d7, .d30, .d90, .all]

struct StatsView: View {
    @Environment(UsageModel.self) private var model
    @State private var page: Page = .usage
    @State private var tool: String?
    @State private var span: DateSpan? = .d30
    @State private var from = Calendar.current.date(byAdding: .day, value: -29, to: .now)!
    @State private var through = Date.now
    @State private var isPickingDates = false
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
        .frame(minWidth: 960, minHeight: 680)
        .onChange(of: span) { isPickingDates = span == nil }
        .task(id: Query(tool: tool, from: bounds.0, through: bounds.1, revision: model.revision)) {
            rows = model.snapshot.rows.filtered(tool: tool, from: bounds.0, through: bounds.1)
        }
        // 視窗開著時才出現在 Dock 與 Cmd-Tab。
        .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private struct Query: Hashable { let tool: String?; let from, through: String; let revision: Int }

    private var bounds: (String, String) {
        span?.bounds(at: .now) ?? (Day.key(from), Day.key(through))
    }

    private var dates: String {
        let style = Date.FormatStyle.dateTime.year().month(.twoDigits).day(.twoDigits).locale(.taiwan)
        return "\(from.formatted(style)) – \(through.formatted(style))"
    }
    /// 目前篩選的名稱，例如「30d · Codex」。
    private var scope: String {
        [span?.label ?? dates, tool.map(toolName)].compactMap(\.self).joined(separator: " · ")
    }

    private func hidingNames(_ projects: [Summary]) -> [Summary] {
        guard model.isPrivate else { return projects }
        return projects.enumerated().map { index, item in var item = item; item.label = "專案 \(index + 1)"; return item }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .usage: UsagePage(rows: rows, lifetime: model.snapshot.rows, scope: scope, tool: tool, bounds: bounds)
        case .models: BreakdownPage(items: rows.byModel(), title: "模型")
        case .projects: BreakdownPage(items: hidingNames(rows.byProject()), title: "專案")
        case .efficiency: EfficiencyPage(from: bounds.0, through: bounds.1, tool: tool)
        case .sessions: SummaryTable(items: rows.bySession().map { var item = $0; if model.isPrivate { item.project = "—" }; return item }, title: "工作階段", isSession: true)
        case .blocks: BlocksPage(blocks: model.snapshot.blocks.filter {
            let day = Day.key($0.startTime); return day >= bounds.0 && day <= bounds.1
        })
        case .accounts: AccountsPage()
        case .sources: SourcesPage(rows: model.snapshot.rows)
        }
    }

    private var datePickers: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading) {
                Text("從").font(.headline)
                DatePicker("從", selection: $from, in: ...through, displayedComponents: .date)
            }
            VStack(alignment: .leading) {
                Text("到").font(.headline)
                DatePicker("到", selection: $through, in: from...Date.now, displayedComponents: .date)
            }
        }
        .datePickerStyle(.graphical).labelsHidden().fixedSize().padding(20)
        .environment(\.locale, .taiwan)
    }

    @ToolbarContentBuilder private var filters: some ToolbarContent {
        if page != .sources && page != .accounts {
            ToolbarItemGroup {
                if page != .blocks {
                    Picker("工具", selection: $tool) {
                        Text("全部工具").tag(String?.none)
                        Divider()
                        ForEach(model.snapshot.rows.byTool()) { Text($0.label).tag(Optional($0.id)) }
                    }
                }
                Picker("日期範圍", selection: $span) {
                    ForEach(pickerSpans, id: \.self) { Text($0.label).tag(Optional($0)) }
                    Text("自訂").tag(DateSpan?.none)
                }
                if span == nil {
                    Button(dates) { isPickingDates = true }
                        .monospacedDigit().fixedSize()
                        .popover(isPresented: $isPickingDates, arrowEdge: .bottom) { datePickers }
                }
            }
        }
        if page != .accounts { ToolbarItem {
            if let progress = model.progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small).padding(.horizontal, 8).help("\(Int(progress * 100))%")
            } else {
                Button("重新掃描", systemImage: "arrow.clockwise") { Task { await model.refresh(full: true) } }
                    .disabled(model.isLoading).help("重新掃描")
            }
        } }
    }
}

// MARK: 用量

private struct UsagePage: View {
    enum Metric: String, CaseIterable { case cost = "估算費用", tokens = "Tokens" }
    let rows: [UsageRow]
    let lifetime: [UsageRow]
    let scope: String
    let tool: String?
    let bounds: (String, String)
    @Environment(UsageModel.self) private var model
    @State private var period: Period = .day
    @State private var showsHours = false
    @State private var account: String?
    @State private var metric: Metric = .cost
    @State private var hovered: Date?

    private struct Bar: Identifiable { let id, series: String; let color: Color; let date: Date; let value: Double }

    var body: some View {
        let table = rows.by(period), summary = RangeSummary(rows: rows)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .lastTextBaseline, spacing: 24) {
                figure(scope, summary.headline, size: 36)
                Spacer()
                if scope != DateSpan.all.label { figure(DateSpan.all.label, lifetime.total(), size: 17, alignment: .trailing) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 6) {
                ForEach(summary.tools) { tool in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.tool(tool.id)).frame(width: 8, height: 8)
                        Text(tool.label).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(tool.total.compact).monospacedDigit()
                    }
                    .lineLimit(1).help(tool.costText)
                }
            }
            Divider()
            HStack {
                if showsHours { accountPicker }
                else {
                    Picker("指標", selection: $metric) { ForEach(Metric.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Spacer()
                Picker("期間", selection: Binding(get: { showsHours ? nil : period }, set: { new in
                    showsHours = new == nil
                    if let new { period = new }
                })) {
                    Text("日").tag(Period?.some(.day)); Text("週").tag(Period?.some(.week)); Text("月").tag(Period?.some(.month))
                    Text("時段").tag(Period?.none)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if showsHours { heatmap }
            else {
                chart(table).frame(minHeight: 190, maxHeight: 230)
                SummaryTable(items: table, title: "日期", order: [KeyPathComparator(\.id, order: .reverse)])
            }
        }
        .padding([.horizontal, .top], 20)
    }

    /// 只有 Claude 分得出帳號，而且要有兩個以上才需要選。
    @ViewBuilder private var accountPicker: some View {
        let ids = Set(model.hours.compactMap(\.account)).sorted()
        if ids.count > 1, tool == nil || tool == "claude" {
            Picker("帳號", selection: $account) {
                Text("全部帳號").tag(String?.none)
                Divider()
                ForEach(ids, id: \.self) { Text(model.accountTitle($0)).tag(Optional($0)) }
            }
            .labelsHidden().fixedSize()
        }
    }

    private var heatmap: some View {
        Group {
            if model.hours.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                Heatmap(grid: model.hours.heatmap(tool: tool, account: tool == nil || tool == "claude" ? account : nil, from: bounds.0, through: bounds.1))
                Spacer(minLength: 0)
            }
        }
        .task { await model.loadHours() }
    }

    private func figure(_ label: String, _ total: Summary, size: CGFloat, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(total.total.compact) tokens").font(.system(size: size, weight: .semibold))
                Text(total.costText).font(.title3).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).fixedSize()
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
            // 週的預設刻度以週日起算，和表格的週一不同；月的預設刻度會重複同一個月。所以都自己給。
            if period != .day {
                let step = max(1, table.count / 8)
                AxisMarks(values: stride(from: 0, to: table.count, by: step).map { Day.date(table[$0].id) }) { _ in
                    AxisValueLabel(format: dayFormat(table))
                }
            } else {
                AxisMarks { _ in
                    AxisGridLine()
                    AxisValueLabel(format: dayFormat(table))
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Double.self) { Text(metric == .cost ? v.axisMoney : Int(v).compact) } }
            }
        }
    }

    /// 範圍長到會跨年時改標年月，避免同樣的月日分不清是哪一年。
    private func dayFormat(_ table: [Summary]) -> Date.FormatStyle {
        guard let first = table.last?.id, let last = table.first?.id else { return .dateTime }
        let isLong = Day.date(last).timeIntervalSince(Day.date(first)) > 200 * 86_400
        return period == .month || isLong ? .dateTime.year().month(.twoDigits) : .dateTime.month(.defaultDigits).day()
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
                        ForEach(top) { Text($0.label).lineLimit(1).truncationMode($0.truncation).frame(height: 26) }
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
    @State private var isNarrow = false

    init(items: [Summary], title: String, isSession: Bool = false, order: [KeyPathComparator<Summary>]? = nil) {
        (self.items, self.title, self.isSession) = (items, title, isSession)
        let standard = isSession ? KeyPathComparator(\Summary.activity, order: .reverse) : KeyPathComparator(\Summary.cost, order: .reverse)
        _order = State(initialValue: order ?? [standard])
    }

    // Table 依 ideal 而不是 min 排版，所以 ideal 的總和必須塞得進視窗最小寬度。
    var body: some View {
        Table(items.sorted(using: order), sortOrder: $order) {
            if isSession {
                TableColumn("最近活動", value: \.activity) { item in
                    if let date = item.lastActivity { Text(date, format: .stamp).monospacedDigit() }
                }.width(min: 86, ideal: 86, max: 110)
                TableColumn("工具", value: \.label) { item in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.tool(item.tool ?? "")).frame(width: 8, height: 8)
                        Text(toolName(item.tool ?? ""))
                    }
                }.width(min: 104, ideal: 104, max: 130)
                TableColumn("專案") { Text($0.project ?? "未知").lineLimit(1).truncationMode(.middle).help($0.project ?? $0.label) }.width(min: 110, ideal: 110)
            } else {
                TableColumn(title, value: \.label) { Text($0.label).lineLimit(1).truncationMode($0.truncation).help($0.label) }.width(min: 150, ideal: 150)
            }
            number("Input", \.tokens.input)
            number("Output", \.tokens.output)
            if isSession && isNarrow {
                TableColumn("Cache", value: \.tokens.cache) {
                    Text($0.tokens.cache.compact).monospacedDigit().help("write \($0.tokens.cacheWrite.compact)，read \($0.tokens.cacheRead.compact)")
                }.width(min: 60, ideal: 60, max: 90).alignment(.numeric)
            } else {
                number("Cache write", \.tokens.cacheWrite, min: 84)
                number("Cache read", \.tokens.cacheRead, min: 84)
            }
            number("合計", \.total)
            TableColumn("估算費用", value: \.cost) {
                Text($0.costText).monospacedDigit().help($0.hasUnpriced ? "部分用量沒有公開價格" : "")
            }.width(min: 78, ideal: 78, max: 100).alignment(.numeric)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 960 } action: { isNarrow = $0 }
    }

    private func number(_ title: String, _ path: KeyPath<Summary, Int> & Sendable, min: CGFloat = 60) -> some TableColumnContent<Summary, KeyPathComparator<Summary>> {
        TableColumn(title, value: path) { Text($0[keyPath: path].compact).monospacedDigit().help($0[keyPath: path].formatted()) }
            .width(min: min, ideal: min, max: min + 25).alignment(.numeric)
    }
}

// MARK: 5h 區間

private struct BlocksPage: View {
    @Environment(UsageModel.self) private var model
    let blocks: [Block]

    var body: some View {
        // 顏色跟著帳號固定下來，不隨日期篩選改變；無法歸屬的用灰色。
        let used = Set(model.snapshot.blocks.compactMap(\.account)), listed = model.accounts.map(\.id).filter(used.contains)
        let ids = listed + used.subtracting(listed).sorted()
        let shown = ids.filter { id in blocks.contains { $0.account == id } }
        let hasUnknown = blocks.contains { $0.account == nil }
        VStack(spacing: 16) {
            Chart(blocks) {
                BarMark(x: .value("開始", $0.startTime), y: .value("估算費用", $0.costUSD), width: blocks.count > 60 ? 4 : 8)
                    .foregroundStyle(by: .value("帳號", $0.account ?? ""))
            }
            .chartForegroundStyleScale(domain: shown + (hasUnknown ? [""] : []),
                                       range: shown.map { Palette.accounts[ids.firstIndex(of: $0)! % Palette.accounts.count] } + (hasUnknown ? [.gray] : []))
            .chartLegend(.hidden)
            .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.defaultDigits).day()) } }
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text((value.as(Double.self) ?? 0).axisMoney) } } }
            .frame(height: 230)
            Table(blocks.reversed()) {
                TableColumn("帳號") { block in
                    HStack(spacing: 6) {
                        Circle().fill(block.account.flatMap(ids.firstIndex).map { Palette.accounts[$0 % Palette.accounts.count] } ?? .gray).frame(width: 8, height: 8)
                        Text(model.accountTitle(block.account)).lineLimit(1).truncationMode(.middle)
                    }
                }.width(min: 150, ideal: 180)
                TableColumn("開始") { block in
                    HStack {
                        Text(block.startTime, format: .stamp).monospacedDigit()
                        if block.isCurrent(at: .now) { Text("進行中").font(.caption).foregroundStyle(.secondary) }
                    }
                }.width(min: 135)
                TableColumn("結束") { Text($0.endTime, format: .stamp).monospacedDigit() }.width(min: 85)
                TableColumn("Tokens") { Text($0.totalTokens.compact).monospacedDigit() }.width(min: 60).alignment(.numeric)
                TableColumn("估算費用") { Text($0.costUSD.money).monospacedDigit() }.width(min: 70).alignment(.numeric)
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
            }.width(min: 145)
            TableColumn("狀態") { Text($0.status).foregroundStyle($0.sessions > 0 ? .primary : .secondary) }.width(min: 185)
            TableColumn("期間") { Text($0.span).monospacedDigit() }.width(min: 185)
            TableColumn("工作階段") { Text($0.sessions > 0 ? $0.sessions.formatted() : "—").monospacedDigit() }.width(min: 70, max: 110).alignment(.numeric)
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
