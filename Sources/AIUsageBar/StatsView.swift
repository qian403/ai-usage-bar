import Charts
import SwiftUI
import UsageCore

/// 座標軸上的日期。
func dateLabel(_ value: AxisValue, _ style: DateText) -> some AxisMark {
    AxisValueLabel { if let date = value.as(Date.self) { Text(date.text(style)) } }
}

/// 工具列的範圍選單。nil 是自訂日期。
private let pickerSpans: [DateSpan] = [.today, .h24, .d3, .d7, .d30, .d90, .all]

struct StatsView: View {
    @Environment(UsageModel.self) private var model
    private var page: Page { get { model.page } nonmutating set { model.page = newValue } }
    @State private var tool: String?
    @State private var chosen: DateSpan? = .d30
    @State private var from = Calendar.current.date(byAdding: .day, value: -29, to: .now)!
    @State private var through = Date.now
    @State private var isPickingDates = false
    @State private var rows: [UsageRow] = []
    @State private var hours: (window: HourWindow, slots: [HourSlot])?
    @State private var failure: String?

    var body: some View {
        NavigationSplitView {
            // 上面的清單會佔滿剩下的高度，把設定推到最底部。
            VStack(spacing: 0) {
                sidebar(Page.statistics)
                sidebar([.settings]).scrollDisabled(true).frame(height: 48)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            content.navigationTitle(page.title).toolbar { filters }
        }
        .frame(minWidth: 960, minHeight: 680)
        .onChange(of: chosen) { isPickingDates = chosen == nil }
        .task(id: Query(tool: tool, from: bounds.0, through: bounds.1, revision: model.revision)) {
            rows = model.snapshot.rows.filtered(tool: tool, from: bounds.0, through: bounds.1)
        }
        .task(id: HourQuery(window: window, revision: model.revision, isVisible: window != .last24Hours || model.isVisible)) { await loadHours() }
    }

    private func sidebar(_ pages: [Page]) -> some View {
        List(pages, selection: Binding(get: { page }, set: { page = $0 ?? page })) {
            Label($0.title, systemImage: $0.icon).tag($0)
        }
    }

    private struct Query: Hashable { let tool: String?; let from, through: String; let revision: Int }

    private struct HourQuery: Hashable { let window: HourWindow?; let revision: Int; let isVisible: Bool }

    /// 不能看 24 小時的頁面改看今日，回到其他頁時還是 24 小時。
    private var span: DateSpan? { chosen == .h24 && !page.hasLast24Hours ? .today : chosen }
    /// 要用每小時用量的範圍。
    private var window: HourWindow? {
        if span == .h24 { return .last24Hours }
        return page == .usage ? DateSpan.singleDay(bounds, at: .now).map(HourWindow.day) : nil
    }
    /// 換範圍後，新的還沒算好以前不顯示上一個範圍的。
    private var slots: [HourSlot]? { hours.flatMap { $0.window == window ? $0.slots : nil } }
    /// 範圍內的紀錄。
    private var shown: [UsageRow] {
        guard span == .h24 else { return rows }
        return (slots ?? []).flatMap(\.rows).filter { tool == nil || $0.tool == tool }
    }

    private func loadHours() async {
        failure = nil
        guard let window else { return }
        while !Task.isCancelled, window != .last24Hours || model.isVisible {
            do { hours = (window, try await model.hours(of: window)) }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
            guard window == .last24Hours else { return }
            // 時間過了整點，最舊的那個小時就要拿掉；紀錄沒變時不會跑 ccusage。
            let now = Date.now.timeIntervalSince1970
            try? await Task.sleep(for: .seconds(3601 - now.truncatingRemainder(dividingBy: 3600)), tolerance: .seconds(30))
        }
    }

    private var bounds: (from: String, through: String) {
        span?.bounds(at: .now) ?? (Day.key(from), Day.key(through))
    }

    /// 只有這兩個工具有 5h 區間；在別頁選了其他工具時顯示全部。
    private let blockTools = ["claude", "codex"]
    private var blockTool: Binding<String?> { Binding { tool.flatMap { blockTools.contains($0) ? $0 : nil } } set: { tool = $0 } }

    private var dates: String {
        Day.key(from) == Day.key(through) ? from.text(.date) : "\(from.text(.date)) – \(through.text(.date))"
    }
    /// 目前篩選的名稱，例如「30d · Codex」。
    private var scope: String {
        let start = span == .h24 ? slots?.first.map { loc("since %@", $0.start.text(.stamp)) } : nil
        return [span?.label ?? dates, tool.map(toolName), start].compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder private var content: some View {
        pageContent.overlay {
            if span == .h24, slots == nil {
                if let failure { Text(failure).foregroundStyle(.secondary) } else { ProgressView() }
            }
        }
    }
    @ViewBuilder private var pageContent: some View {
        switch page {
        case .overview: OverviewPage()
        case .heatmap: HeatmapPage(tool: tool, bounds: bounds, scope: scope)
        case .usage: UsagePage(rows: shown, lifetime: model.snapshot.rows, scope: scope, window: window, slots: slots, failure: failure, tool: tool)
        case .models: BreakdownPage(items: shown.byModel(), title: loc("Model"))
        case .projects: BreakdownPage(items: model.hidingNames(shown.byProject()), title: loc("Project"))
        case .efficiency: EfficiencyPage(from: bounds.0, through: bounds.1, tool: tool)
        case .sessions: SummaryTable(items: shown.bySession().map { var item = $0; if model.isPrivate { item.project = "—" }; return item }, title: loc("Session"), isSession: true)
        case .blocks: BlocksPage(blocks: model.snapshot.blocks.filter {
            let day = Day.key($0.startTime); return day >= bounds.0 && day <= bounds.1 && (blockTool.wrappedValue == nil || $0.tool ?? "claude" == blockTool.wrappedValue)
        })
        case .accounts: AccountsPage()
        case .sources: SourcesPage(rows: model.snapshot.rows)
        case .settings: SettingsPage()
        }
    }

    private var datePickers: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading) {
                Text(loc("From")).font(.headline)
                DatePicker(loc("From"), selection: $from, in: ...Calendar.current.startOfDay(for: through).addingTimeInterval(86_399), displayedComponents: .date)
            }
            VStack(alignment: .leading) {
                Text(loc("To")).font(.headline)
                DatePicker(loc("To"), selection: $through, in: Calendar.current.startOfDay(for: from)...Date.now, displayedComponents: .date)
            }
        }
        .datePickerStyle(.graphical).labelsHidden().fixedSize().padding(20)
        .environment(\.locale, Localization.locale)
    }

    @ToolbarContentBuilder private var filters: some ToolbarContent {
        if page.isFilterable {
            ToolbarItemGroup {
                Picker(loc("Tool"), selection: page == .blocks ? blockTool : $tool) {
                    Text(loc("All tools")).tag(String?.none)
                    Divider()
                    ForEach(model.snapshot.rows.byTool().filter { page != .blocks || blockTools.contains($0.id) }) { Text($0.label).tag(Optional($0.id)) }
                }
                Picker(loc("Date range"), selection: Binding { span } set: { chosen = $0 }) {
                    ForEach(pickerSpans.filter { $0 != .h24 || page.hasLast24Hours }, id: \.self) { Text($0.label).tag(Optional($0)) }
                    Text(loc("Custom")).tag(DateSpan?.none)
                }
                if span == nil {
                    Button(dates) { isPickingDates = true }
                        .monospacedDigit().fixedSize()
                        .popover(isPresented: $isPickingDates, arrowEdge: .bottom) { datePickers }
                }
            }
        }
        if page.isRescannable { ToolbarItem {
            if let progress = model.progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small).padding(.horizontal, 8).help("\(Int(progress * 100))%")
            } else {
                Button(loc("Rescan"), systemImage: "arrow.clockwise") { Task { await model.refresh(full: true) } }
                    .disabled(model.isLoading).help(loc("Rescan"))
            }
        } }
    }
}

// MARK: 用量

private struct UsagePage: View {
    let rows: [UsageRow]
    let lifetime: [UsageRow]
    let scope: String
    /// 只看一天或 24 小時的時候，圖表和表格改用小時。
    let window: HourWindow?
    /// 還沒算好時是 nil。
    let slots: [HourSlot]?
    let failure: String?
    let tool: String?
    @State private var period: Period = .day
    @State private var metric: Metric = .cost
    @State private var hovered: Date?

    private struct Bar: Identifiable { let id, item, series: String; let color: Color; let date: Date; let value: Double }
    private func items(_ tool: String?) -> [Summary] {
        guard window == nil else {
            let items = (slots ?? []).byHour(tool: tool)
            // 跨過午夜，同一個時刻會出現兩次，所以加上日期。
            return window == .last24Hours ? items.map { var item = $0; item.label = date($0, \.start).text(.stamp); return item } : items
        }
        return rows.filter { tool == nil || $0.tool == tool }.by(period).map { var item = $0; item.label = Day.date(item.id).text(period == .month ? .yearMonth : .date); return item }
    }
    private func date(_ item: Summary, _ point: KeyPath<HourSlot, Date> = \.middle) -> Date {
        window == nil ? Day.date(item.id) : slots?.first { $0.id == item.id }?[keyPath: point] ?? .distantPast
    }

    var body: some View {
        let table = items(tool), summary = RangeSummary(rows: rows)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .lastTextBaseline, spacing: 24) {
                figure(scope, summary.headline, size: 36).opacity(window == .last24Hours && slots == nil ? 0 : 1)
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
                Picker(loc("Metric"), selection: $metric) { ForEach(Metric.allCases, id: \.self) { Text($0.label) } }
                Spacer()
                if window == nil {
                    Picker(loc("Period"), selection: $period) {
                        Text(loc("Day")).tag(Period.day); Text(loc("Week")).tag(Period.week); Text(loc("Month")).tag(Period.month)
                    }
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: false, vertical: true)
            chart(table).frame(minHeight: 190, maxHeight: 230).overlay {
                if window == .last24Hours, slots == nil {}
                else if rows.isEmpty { Text(loc("No usage")).foregroundStyle(.secondary) }
                else if window != nil, slots == nil {
                    if let failure { Text(failure).foregroundStyle(.secondary) } else { ProgressView() }
                }
            }
            SummaryTable(items: table, title: window == nil ? loc("Date") : loc("Hour"), sortKey: \.id, order: [KeyPathComparator(\.id, order: .reverse)])
        }
        .padding([.horizontal, .top], 20)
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
            let items = items(tool)
            return TokenKind.allCases.flatMap { kind in
                items.map { Bar(id: $0.id + kind.id, item: $0.id, series: kind.id, color: kind.color, date: date($0), value: Double(kind.value($0.tokens))) }
            }
        }
        return Set(rows.map(\.tool)).inToolOrder().flatMap { tool in
            items(tool).filter { $0.cost > 0 }
                .map { Bar(id: $0.id + tool, item: $0.id, series: toolName(tool), color: Palette.tool(tool), date: date($0), value: $0.cost) }
        }
    }

    @ViewBuilder private func chart(_ table: [Summary]) -> some View {
        if let window {
            // 一律畫出整段，看得出現在是幾點。
            plot(table).chartXScale(domain: window.range(at: .now))
        } else {
            plot(table)
        }
    }

    private func plot(_ table: [Summary]) -> some View {
        let bars = bars()
        var seen = Set<String>()
        let series = bars.filter { seen.insert($0.series).inserted }
        let selected = hovered.flatMap { date in
            let id = window == nil ? period.start(of: Day.key(date)) : slots?.first { $0.start <= date && date < $0.end }?.id
            return table.first { $0.id == id }
        }
        return Chart {
            ForEach(bars) {
                (window == nil
                    ? BarMark(x: .value(loc("Date"), $0.date, unit: period.component, calendar: .mondayFirst), y: .value(metric.label, $0.value), width: .ratio(0.7))
                    : BarMark(x: .value(loc("Hour"), $0.date), y: .value(metric.label, $0.value), width: .fixed(18)))
                    .foregroundStyle(by: .value(loc("Category"), $0.series))
                    .opacity(selected == nil || $0.item == selected?.id ? 1 : 0.4)
            }
            if let selected {
                (window == nil ? RuleMark(x: .value(loc("Date"), date(selected), unit: period.component, calendar: .mondayFirst)) : RuleMark(x: .value(loc("Hour"), date(selected))))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(selected, bars.filter { $0.item == selected.id && $0.value > 0 })
                    }
            }
        }
        .chartForegroundStyleScale(domain: series.map(\.series), range: series.map(\.color))
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartXSelection(value: $hovered)
        .chartXAxis {
            // 週的預設刻度以週日起算，和表格的週一不同；月的預設刻度會重複同一個月。所以都自己給。
            if window != nil {
                AxisMarks(values: .stride(by: .hour, count: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let date = value.as(Date.self) { Text(hourLabel(date)) } }
                }
            } else if period != .day {
                let step = max(1, table.count / 8)
                AxisMarks(values: stride(from: 0, to: table.count, by: step).map { Day.date(table[$0].id) }) {
                    dateLabel($0, dayFormat(table))
                }
            } else {
                AxisMarks {
                    AxisGridLine()
                    dateLabel($0, dayFormat(table))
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

    /// 24 小時的圖在午夜標日期，看得出從哪裡開始是今天。
    private func hourLabel(_ date: Date) -> String {
        let time = Day.time(date)
        return window == .last24Hours && time == "00:00" ? date.text(.day) : time
    }

    /// 範圍長到會跨年時改標年月，避免同樣的月日分不清是哪一年。
    private func dayFormat(_ table: [Summary]) -> DateText {
        guard let first = table.last?.id, let last = table.first?.id else { return .day }
        let isLong = Day.date(last).timeIntervalSince(Day.date(first)) > 200 * 86_400
        return period == .month || isLong ? .yearMonth : .day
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
                        BarMark(x: .value(loc("Est. cost"), item.cost), y: .value(title, item.id), height: .fixed(14))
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
    /// 日期與時段依代號排，文字的寫法隨語言不同，排出來的順序不對。
    let sortKey: KeyPath<Summary, String> & Sendable
    @State private var order: [KeyPathComparator<Summary>]
    @State private var isNarrow = false

    init(items: [Summary], title: String, isSession: Bool = false, sortKey: KeyPath<Summary, String> & Sendable = \.label, order: [KeyPathComparator<Summary>]? = nil) {
        (self.items, self.title, self.isSession, self.sortKey) = (items, title, isSession, sortKey)
        let standard = isSession ? KeyPathComparator(\Summary.activity, order: .reverse) : KeyPathComparator(\Summary.cost, order: .reverse)
        _order = State(initialValue: order ?? [standard])
    }

    // Table 依 ideal 而不是 min 排版，所以 ideal 的總和必須塞得進視窗最小寬度。
    var body: some View {
        Table(items.sorted(using: order), sortOrder: $order) {
            if isSession {
                TableColumn(loc("Last active"), value: \.activity) { item in
                    if let date = item.lastActivity { Text(date.text(.stamp)).monospacedDigit() }
                }.width(min: 86, ideal: 86, max: 110)
                TableColumn(loc("Tool"), value: \.label) { item in
                    HStack(spacing: 6) {
                        Circle().fill(Palette.tool(item.tool ?? "")).frame(width: 8, height: 8)
                        Text(toolName(item.tool ?? ""))
                    }
                }.width(min: 104, ideal: 104, max: 130)
                TableColumn(loc("Project")) { Text($0.project ?? loc("Unknown")).lineLimit(1).truncationMode(.middle).help($0.project ?? $0.label) }.width(min: 110, ideal: 110)
            } else {
                TableColumn(title, value: sortKey) { Text($0.label).lineLimit(1).truncationMode($0.truncation).help($0.label) }.width(min: 150, ideal: 150)
            }
            number("Input", \.tokens.input)
            number("Output", \.tokens.output)
            if isSession && isNarrow {
                TableColumn("Cache", value: \.tokens.cache) {
                    Text($0.tokens.cache.compact).monospacedDigit().help("write \($0.tokens.cacheWrite.compact), read \($0.tokens.cacheRead.compact)")
                }.width(min: 60, ideal: 60, max: 90).alignment(.numeric)
            } else {
                number("Cache write", \.tokens.cacheWrite, min: 84)
                number("Cache read", \.tokens.cacheRead, min: 84)
            }
            number(loc("Total"), \.total)
            TableColumn(loc("Est. cost"), value: \.cost) {
                Text($0.costText).monospacedDigit().help($0.hasUnpriced ? loc("Some usage has no public price") : "")
            }.width(min: 78, ideal: 78, max: 100).alignment(.numeric)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 960 } action: { isNarrow = $0 }
    }

    private func number(_ title: String, _ path: KeyPath<Summary, Int> & Sendable, min: CGFloat = 60) -> some TableColumnContent<Summary, KeyPathComparator<Summary>> {
        TableColumn(title, value: path) { Text($0[keyPath: path].compact).monospacedDigit().help($0[keyPath: path].grouped) }
            .width(min: min, ideal: min, max: min + 25).alignment(.numeric)
    }
}

// MARK: 5h 區間

private struct BlocksPage: View {
    @Environment(UsageModel.self) private var model
    let blocks: [Block]

    var body: some View {
        // 順序與顏色跟著帳號固定下來，不隨日期篩選或切換登入改變；無法歸屬的用灰色。
        let ids = Set(model.snapshot.blocks.compactMap(\.account)).sorted()
        let shown = ids.filter { id in blocks.contains { $0.account == id } }
        let hasUnknown = blocks.contains { $0.account == nil }, blocks = blocks.ordered(accounts: ids)
        VStack(spacing: 16) {
            Chart(blocks) {
                BarMark(x: .value(loc("Start"), $0.startTime), y: .value(loc("Est. cost"), $0.costUSD), width: blocks.count > 60 ? 4 : 8)
                    .foregroundStyle(by: .value(loc("Account"), $0.account ?? ""))
            }
            .chartForegroundStyleScale(domain: shown + (hasUnknown ? [""] : []),
                                       range: shown.map { Palette.accounts[ids.firstIndex(of: $0)! % Palette.accounts.count] } + (hasUnknown ? [.gray] : []))
            .chartLegend(.hidden)
            .chartXAxis { AxisMarks { AxisGridLine(); dateLabel($0, .day) } }
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text((value.as(Double.self) ?? 0).axisMoney) } } }
            .frame(height: 230)
            Table(blocks.reversed()) {
                TableColumn(loc("Account")) { block in
                    HStack(spacing: 6) {
                        Circle().fill(block.account.flatMap(ids.firstIndex).map { Palette.accounts[$0 % Palette.accounts.count] } ?? .gray).frame(width: 8, height: 8)
                        Text(model.accountTitle(block.account)).lineLimit(1).truncationMode(.middle)
                    }
                }.width(min: 150, ideal: 155)
                TableColumn(loc("Tool")) { Text(toolName($0.tool ?? "claude")) }.width(min: 80, ideal: 85)
                TableColumn(loc("Start")) { block in
                    HStack {
                        Text(block.startTime.text(.stamp)).monospacedDigit()
                        if block.isCurrent(at: .now) { Text(loc("In progress")).font(.caption).foregroundStyle(.secondary) }
                    }
                }.width(min: 135, ideal: 158)
                TableColumn(loc("End")) { Text($0.endTime.text(.stamp)).monospacedDigit() }.width(min: 85, ideal: 90)
                TableColumn("Tokens") { Text($0.totalTokens.compact).monospacedDigit() }.width(min: 60, ideal: 60).alignment(.numeric)
                TableColumn(loc("Est. cost")) { Text($0.costUSD.money).monospacedDigit() }.width(min: 70, ideal: 75).alignment(.numeric)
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
            TableColumn(loc("Tool")) { source in
                HStack(spacing: 6) {
                    Circle().fill(source.sessions > 0 ? Palette.tool(source.id) : .clear).frame(width: 8, height: 8)
                    Text(source.name)
                }
            }.width(min: 145)
            TableColumn(loc("Status")) { Text($0.status).foregroundStyle($0.sessions > 0 ? .primary : .secondary) }.width(min: 185)
            TableColumn(loc("Period")) { Text($0.span).monospacedDigit() }.width(min: 185)
            TableColumn(loc("Sessions")) { Text($0.sessions > 0 ? $0.sessions.grouped : "—").monospacedDigit() }.width(min: 70, max: 110).alignment(.numeric)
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
                return Source(id: id, name: toolName(id), status: loc("Local usage records"), span: "\(days.min()!) – \(days.max()!)",
                              sessions: Set(rows.map(\.session)).count)
            }
            let inventory = adapters.first { $0.id == id }?.inventory()
            return Source(id: id, name: toolName(id), status: [loc("No local usage data"), inventory].compactMap(\.self).joined(separator: " · "),
                          span: "", sessions: 0)
        }.sorted { ($0.sessions > 0 ? 0 : 1) < ($1.sessions > 0 ? 0 : 1) }
    }
}
