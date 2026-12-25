import SwiftUI
import UsageCore

/// 額度進度條。刻度是「平均分配到重置時」此刻該用到的位置，超出的部分變成黃色。
struct PaceBar: View {
    let meter: Meter
    let tint: Color
    let now: Date

    var body: some View {
        let used = min(1, meter.usedPercent / 100), pace = meter.name.hasSuffix("每週") ? meter.elapsedFraction(at: now) : nil
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Rectangle().fill(meter.usedPercent >= 90 ? .red : tint).frame(width: width * used)
                if let pace, used > pace, meter.usedPercent < 90 {
                    Rectangle().fill(.yellow).frame(width: width * (used - pace)).offset(x: width * pace)
                }
            }
            .clipShape(.capsule)
            .overlay(alignment: .leading) {
                if let pace { Capsule().fill(.primary).frame(width: 2, height: 11).offset(x: width * pace - 1) }
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(meter.name)
        .accessibilityValue("\(Int(meter.usedPercent.rounded()))%" + (pace.map { "，平均節奏 \(Int(($0 * 100).rounded()))%" } ?? ""))
        .help(pace.map { "平均節奏 \(Int(($0 * 100).rounded()))%" } ?? "")
    }
}
