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

/// 星期乘小時的用量。
struct HourHeatmap: View {
    var title = loc("Hour of week")
    let detail: String
    let grid: [[Int]]
    private static var days: [String] { Calendar.mondayFirst.weekdays(\.veryShortStandaloneWeekdaySymbols) }
    private static func moment(_ day: Int, _ hour: Int) -> String { "\(Calendar.mondayFirst.weekdays(\.shortStandaloneWeekdaySymbols)[day]) \(hour):00" }
    @State private var hovered: (day: Int, hour: Int)?

    var body: some View {
        let scale = HeatScale(grid.joined().map(Double.init))
        VStack(alignment: .leading, spacing: 10) {
            HeatmapHeader(title: title, reading: hovered.map { "\(Self.moment($0.day, $0.hour)) · \(grid[$0.day][$0.hour].compact) tokens" } ?? detail)
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                ForEach(0..<7, id: \.self) { day in
                    GridRow {
                        Text(Self.days[day]).font(.caption).foregroundStyle(.secondary).frame(width: 18)
                        ForEach(0..<24, id: \.self) { hour in
                            let value = grid[day][hour]
                            RoundedRectangle(cornerRadius: 3)
                                .fill(value == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Palette.slots[0].opacity(scale.level(Double(value)))))
                                .overlay { if hovered?.day == day && hovered?.hour == hour { RoundedRectangle(cornerRadius: 3).stroke(.primary) } }
                                .frame(maxWidth: .infinity).frame(height: 18)
                                .onHover { hovered = $0 ? (day, hour) : (hovered?.day == day && hovered?.hour == hour ? nil : hovered) }
                                .accessibilityLabel(Self.moment(day, hour))
                                .accessibilityValue("\(value.compact) tokens")
                        }
                    }
                }
                GridRow {
                    Text("")
                    ForEach(0..<24, id: \.self) { hour in
                        Text(hour % 3 == 0 ? "\(hour)" : "").font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize().frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

/// 最近一年，一天一格，一欄是一週。寬度不夠時少顯示幾週，格子不會縮到看不清楚。
struct DailyHeatmap: View {
    var title = loc("Daily")
    let days: [String: DayUse]
    let metric: Metric
    @State private var width = 0.0
    @State private var hovered: String?
    private static let gutter = 22.0, labels = 16.0

    var body: some View {
        let today = Day.key(.now), space = max(0, width - Self.gutter)
        let weeks = Day.weeks(min(53, Int(space / 12.5)), through: today)
        let pitch = weeks.isEmpty ? 0 : space / Double(weeks.count)
        let shown = weeks.joined().compactMap { days[$0] }, scale = HeatScale(shown.map { $0.value(metric) })
        let total = shown.reduce(DayUse()) { DayUse(tokens: $0.tokens + $1.tokens, cost: $0.cost + $1.cost) }
        VStack(alignment: .leading, spacing: 10) {
            HeatmapHeader(title: title, reading: hovered.map { "\($0) · \((days[$0] ?? DayUse()).text)" } ?? total.text)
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
                            context.draw(Text(Day.date(first).formatted(.dateTime.month(.abbreviated).locale(Localization.locale))).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: x, y: 5), anchor: .leading)
                            lastLabel = x
                        }
                    }
                    for (row, day) in week.enumerated() {
                        let cell = Path(roundedRect: CGRect(x: x, y: Self.labels + pitch * Double(row), width: pitch - 2.5, height: pitch - 2.5), cornerRadius: 2.5)
                        let value = days[day]?.value(metric) ?? 0
                        context.fill(cell, with: value > 0 ? .color(Palette.slots[0].opacity(scale.level(value))) : .style(.quaternary))
                        if day == hovered { context.stroke(cell, with: .style(.primary)) }
                    }
                }
            }
            .frame(height: Self.labels + pitch * 7)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .onContinuousHover { phase in
                guard case .active(let point) = phase, pitch > 0, point.x >= Self.gutter, point.y >= Self.labels else { return hovered = nil }
                let column = Int((point.x - Self.gutter) / pitch), row = Int((point.y - Self.labels) / pitch)
                hovered = weeks.indices.contains(column) && weeks[column].indices.contains(row) ? weeks[column][row] : nil
            }
            .accessibilityLabel(title).accessibilityValue(total.text)
            .accessibilityChildren {
                ForEach(weeks.joined().filter { days[$0] != nil }, id: \.self) { Text($0).accessibilityValue(days[$0]!.text) }
            }
        }
    }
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
                DailyHeatmap(days: model.snapshot.rows.daily(tool: tool, account: account, hours: model.hours), metric: metric)
                HourHeatmap(detail: scope, grid: model.hours.heatmap(tool: tool, account: account, from: bounds.0, through: bounds.1))
                    .overlay { if model.hours.isEmpty { ProgressView() } }
            }
            .padding(20)
        }
        .task { await model.loadHours() }
    }
}
