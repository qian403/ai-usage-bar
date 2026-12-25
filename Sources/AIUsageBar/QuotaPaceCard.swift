import SwiftUI
import UsageCore

/// 總覽卡片：有官方週期的額度，超前最多的在最上面。
struct QuotaPaceCard: View {
    @Environment(UsageModel.self) private var model
    var limit = 6

    var body: some View {
        TimelineView(.minutes(while: model.isVisible)) { context in
            let items = model.accounts.paces(at: context.date).prefix(limit)
            VStack(alignment: .leading, spacing: 10) {
                Text(loc("Quota pace")).font(.headline)
                if items.isEmpty { Text("—").foregroundStyle(.secondary) }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    ForEach(items) { item in
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model.title(of: item.account)).truncationMode(.middle).help(model.title(of: item.account))
                                Text("\(item.account.provider.name) · \(item.meter.label)").font(.caption).foregroundStyle(.secondary)
                            }
                            .lineLimit(1).frame(maxWidth: 190, alignment: .leading)
                            PaceBar(meter: item.meter, tint: Palette.slots[0], now: context.date)
                            Text("\(Int(item.meter.usedPercent.rounded()))%").frame(width: 42, alignment: .trailing)
                            Group {
                                if let runsOut = Forecast(item.meter, at: context.date)?.runsOutAt {
                                    Label(shortDuration(runsOut.timeIntervalSince(context.date)), systemImage: "hourglass").foregroundStyle(.orange).help(loc("At this rate it runs out before the reset"))
                                } else if let reset = item.meter.resetsAt {
                                    Label(shortDuration(reset.timeIntervalSince(context.date)), systemImage: "arrow.counterclockwise").foregroundStyle(.secondary).help(loc("Reset"))
                                }
                            }
                            .font(.callout).lineLimit(1).frame(width: 84, alignment: .trailing)
                        }
                    }
                }
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
