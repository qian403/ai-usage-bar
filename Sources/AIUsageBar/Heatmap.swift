import SwiftUI
import UsageCore

/// 星期乘小時的用量。
struct Heatmap: View {
    let grid: [[Int]]
    private static let days = ["一", "二", "三", "四", "五", "六", "日"]
    @State private var hovered: (day: Int, hour: Int)?

    var body: some View {
        // 用量集中在少數時段，開根號後低用量的格子才分得出深淺。
        let peak = Double(grid.joined().max() ?? 0).squareRoot()
        VStack(alignment: .leading, spacing: 10) {
            Text(hovered.map { "週\(Self.days[$0.day]) \($0.hour):00　\(grid[$0.day][$0.hour].compact) tokens" } ?? " ")
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                ForEach(0..<7, id: \.self) { day in
                    GridRow {
                        Text(Self.days[day]).font(.caption).foregroundStyle(.secondary).frame(width: 18)
                        ForEach(0..<24, id: \.self) { hour in
                            let value = grid[day][hour]
                            RoundedRectangle(cornerRadius: 3)
                                .fill(value == 0 ? AnyShapeStyle(.quinary) : AnyShapeStyle(Palette.slots[0].opacity(0.15 + 0.85 * Double(value).squareRoot() / peak)))
                                .overlay { if hovered?.day == day && hovered?.hour == hour { RoundedRectangle(cornerRadius: 3).stroke(.primary) } }
                                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 38)
                                .onHover { hovered = $0 ? (day, hour) : (hovered?.day == day && hovered?.hour == hour ? nil : hovered) }
                                .accessibilityLabel("週\(Self.days[day]) \(hour) 時")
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
