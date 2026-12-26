import SwiftUI
import UsageCore

extension Metric {
    var label: String { self == .cost ? loc("Est. cost") : "Tokens" }
    func text(_ value: Double) -> String { self == .cost ? value.money : Int(value).compact }
}
extension DayUse {
    var text: String { "\(tokens.compact) tokens · \(cost.money)" }
}

private struct HeatmapHeader: View {
    let title, reading: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            Text(reading).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }
}

/// 滑鼠指著的那一格。外框是另一個 view，滑鼠移動時底下的整張圖不必重畫。
private struct HoverFrame: View {
    let cell: CGRect?
    let radius: Double
    var body: some View {
        if let cell { RoundedRectangle(cornerRadius: radius).stroke(.primary).frame(width: cell.width, height: cell.height).offset(x: cell.minX, y: cell.minY).allowsHitTesting(false) }
    }
}

/// 星期乘小時的用量。
struct HourHeatmap: View {
    private struct Cell: Equatable { let day, hour: Int }
    var title = loc("Hour of week")
    let detail: String
    let grid: [[Int]]
    private static func moment(_ day: Int, _ hour: Int) -> String { "\(Calendar.mondayFirst.weekdays(\.shortStandaloneWeekdaySymbols)[day]) \(hour):00" }
    @State private var width = 0.0
    @State private var hovered: Cell?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HeatmapHeader(title: title, reading: hovered.map { "\(Self.moment($0.day, $0.hour)) · \(grid[$0.day][$0.hour].compact) tokens" } ?? detail)
            HourCells(grid: grid).equatable()
                .overlay(alignment: .topLeading) { HoverFrame(cell: hovered.map { HourCells.frame($0.day, $0.hour, width: width) }, radius: 3) }
                .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
                .onContinuousHover { phase in
                    var cell: Cell?
                    if case .active(let point) = phase, point.x >= HourCells.gutter, point.y >= 0 {
                        let hour = Int((point.x - HourCells.gutter) / HourCells.pitch(width)), day = Int(point.y / HourCells.row)
                        if hour < 24, day < 7 { cell = Cell(day: day, hour: hour) }
                    }
                    if cell != hovered { hovered = cell }
                }
                .accessibilityLabel(title)
                .accessibilityChildren {
                    ForEach(0..<168, id: \.self) { Text(Self.moment($0 / 24, $0 % 24)).accessibilityValue("\(grid[$0 / 24][$0 % 24].compact) tokens") }
                }
        }
    }
}

/// 畫在同一張圖上：168 個格子各自是一個 view 的話，拖曳和縮放時很慢。
private struct HourCells: View, Equatable {
    static let gutter = 21.0, row = 21.0
    static func pitch(_ width: Double) -> Double { max(4, (width + 3 - gutter) / 24) }
    static func frame(_ day: Int, _ hour: Int, width: Double) -> CGRect {
        CGRect(x: gutter + pitch(width) * Double(hour), y: row * Double(day), width: pitch(width) - 3, height: row - 3)
    }
    let grid: [[Int]]

    var body: some View {
        let scale = HeatScale(grid.joined().map(Double.init)), days = Calendar.mondayFirst.weekdays(\.veryShortStandaloneWeekdaySymbols)
        Canvas { context, size in
            for (day, name) in days.enumerated() {
                context.draw(Text(name).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: 9, y: Self.row * Double(day) + 9))
                for hour in 0..<24 {
                    let value = Double(grid[day][hour])
                    context.fill(Path(roundedRect: Self.frame(day, hour, width: size.width), cornerRadius: 3), with: value > 0 ? .color(Palette.slots[0].opacity(scale.level(value))) : .style(.quaternary))
                }
            }
            for hour in stride(from: 0, to: 24, by: 3) {
                context.draw(Text("\(hour)").font(.caption).monospacedDigit().foregroundStyle(.secondary),
                             at: CGPoint(x: Self.gutter + Self.pitch(size.width) * (Double(hour) + 0.5) - 1.5, y: Self.row * 7 + 7))
            }
        }
        .frame(height: Self.row * 7 + 14)
        .frame(maxWidth: .infinity)
    }
}

/// 最近一年，一天一格，一欄是一週。寬度不夠時少顯示幾週，格子不會縮到看不清楚。
struct DailyHeatmap: View {
    var title = loc("Daily")
    let days: [String: DayUse]
    let metric: Metric
    @State private var width = 0.0

    var body: some View {
        let weeks = Day.weeks(min(53, Int(max(0, width - DayCells.gutter) / 12.5)), through: Day.key(.now))
        DailyBoard(title: title, cells: DayCells(weeks: weeks, days: days, metric: metric, width: width),
                   total: weeks.joined().compactMap { days[$0] }.reduce(DayUse()) { DayUse(tokens: $0.tokens + $1.tokens, cost: $0.cost + $1.cost) })
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}

/// 滑鼠移動時只重算這一層，不必重排日期。
private struct DailyBoard: View {
    let title: String
    let cells: DayCells
    let total: DayUse
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HeatmapHeader(title: title, reading: hovered.map { "\(Day.date($0).text(.date)) · \((cells.days[$0] ?? DayUse()).text)" } ?? total.text)
            cells.equatable()
                .overlay(alignment: .topLeading) { HoverFrame(cell: hovered.flatMap(cells.frame), radius: 2.5) }
                .onContinuousHover { phase in
                    var day: String?
                    if case .active(let point) = phase { day = cells.day(at: point) }
                    if day != hovered { hovered = day }
                }
                .accessibilityLabel(title).accessibilityValue(total.text)
                .accessibilityChildren {
                    ForEach(cells.weeks.joined().filter { cells.days[$0] != nil }, id: \.self) { Text(Day.date($0).text(.date)).accessibilityValue(cells.days[$0]!.text) }
                }
        }
    }
}

private struct DayCells: View, Equatable {
    static let gutter = 22.0, labels = 16.0
    let weeks: [[String]]
    let days: [String: DayUse]
    let metric: Metric
    let width: Double
    private var pitch: Double { weeks.isEmpty ? 0 : max(0, width - Self.gutter) / Double(weeks.count) }

    private func frame(_ column: Int, _ row: Int) -> CGRect {
        CGRect(x: Self.gutter + pitch * Double(column), y: Self.labels + pitch * Double(row), width: pitch - 2.5, height: pitch - 2.5)
    }
    func frame(of day: String) -> CGRect? {
        for (column, week) in weeks.enumerated() { if let row = week.firstIndex(of: day) { return frame(column, row) } }
        return nil
    }
    func day(at point: CGPoint) -> String? {
        guard pitch > 0, point.x >= Self.gutter, point.y >= Self.labels else { return nil }
        let column = Int((point.x - Self.gutter) / pitch), row = Int((point.y - Self.labels) / pitch)
        return weeks.indices.contains(column) && weeks[column].indices.contains(row) ? weeks[column][row] : nil
    }

    var body: some View {
        let scale = HeatScale(weeks.joined().compactMap { days[$0]?.value(metric) })
        Canvas { context, _ in
            for (row, name) in Calendar.mondayFirst.weekdays(\.veryShortStandaloneWeekdaySymbols).enumerated() where [0, 2, 4].contains(row) {
                context.draw(Text(name).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: 9, y: Self.labels + pitch * (Double(row) + 0.5)))
            }
            var lastLabel = -100.0
            for (column, week) in weeks.enumerated() {
                let x = Self.gutter + pitch * Double(column)
                if let first = week.first(where: { $0.hasSuffix("-01") }) ?? (column == 0 ? week.first : nil), x - lastLabel > 34, x < width - 24 {
                    // 第一欄若緊接著下個月，讓給下個月標。
                    if column > 0 || !weeks.dropFirst().prefix(2).joined().contains(where: { $0.hasSuffix("-01") }) {
                        context.draw(Text(Day.date(first).text(.month)).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: x, y: 5), anchor: .leading)
                        lastLabel = x
                    }
                }
                for (row, day) in week.enumerated() {
                    let value = days[day]?.value(metric) ?? 0
                    context.fill(Path(roundedRect: frame(column, row), cornerRadius: 2.5), with: value > 0 ? .color(Palette.slots[0].opacity(scale.level(value))) : .style(.quaternary))
                }
            }
        }
        .frame(height: Self.labels + pitch * 7)
        .frame(maxWidth: .infinity)
    }
}

/// 每小時的用量要另外跑 ccusage，捲到看得見、視窗也看得到時才補。
private struct HoursLoader: ViewModifier {
    @Environment(UsageModel.self) private var model
    let isNeeded: Bool
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.01) { isShown = $0 }
            // 存下的只要讀檔，選單裡的帳號清單也要用。
            .task { await model.loadSavedHours() }
            .task(id: isNeeded && isShown && model.isVisible) { if isNeeded, isShown, model.isVisible { await model.loadHours() } }
    }
}
extension View {
    func loadsHours(_ isNeeded: Bool = true) -> some View { modifier(HoursLoader(isNeeded: isNeeded)) }
}

/// 帳號選單。只有 Claude 分得出帳號，而且要有兩個以上才需要選。
struct HeatmapAccountPicker: View {
    @Environment(UsageModel.self) private var model
    let tool: String?
    @Binding var account: String?

    var body: some View {
        let ids = model.usageAccounts
        if ids.count > 1, tool == nil || tool == "claude" {
            Picker(loc("Account"), selection: $account) {
                Text(loc("All accounts")).tag(String?.none)
                Divider()
                ForEach(ids, id: \.self) { Text(model.accountTitle($0)).tag(Optional($0)) }
            }
        }
    }
}

struct HeatmapPage: View {
    @Environment(UsageModel.self) private var model
    let tool: String?
    let bounds: (String, String)
    let scope: String
    @State private var account: String?
    @State private var metric: Metric = .cost

    var body: some View {
        let account = tool == nil || tool == "claude" ? account : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    Picker(loc("Metric"), selection: $metric) { ForEach(Metric.allCases, id: \.self) { Text($0.label) } }
                        .pickerStyle(.segmented).fixedSize()
                    Spacer()
                    HeatmapAccountPicker(tool: tool, account: $account).fixedSize()
                }
                .labelsHidden()
                DailyHeatmap(days: model.snapshot.rows.daily(tool: tool, account: account, hours: account == nil ? [] : model.hours), metric: metric)
                    .loadsHours(account != nil)
                HourHeatmap(detail: scope, grid: model.hours.heatmap(tool: tool, account: account, from: bounds.0, through: bounds.1))
                    .overlay { if model.hours.isEmpty { ProgressView() } }
                    .loadsHours()
            }
            .padding(20)
        }
    }
}
