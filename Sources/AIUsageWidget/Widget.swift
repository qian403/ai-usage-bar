import SwiftUI
import UsageCore
import WidgetKit

@main
struct QuotaWidgets: WidgetBundle {
    var body: some Widget { QuotaWidget() }
}

struct QuotaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "quota", provider: Provider()) { entry in
            QuotaView(entry: entry).environment(\.locale, .taiwan).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("額度")
        .description("各帳號的 5h 與每週額度")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct Entry: TimelineEntry {
    let date: Date
    let accounts: [Status.Item]
}

/// 只讀 app 寫好的 status.json。數字改變時由 app 通知重讀，沒有通知也會每小時重讀一次。
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, accounts: []) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now, accounts: read())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // 倒數和「多久以前」每分鐘都會變，先排好一小時份。
        let accounts = read(), now = Date()
        completion(Timeline(entries: (0..<60).map { Entry(date: now + Double($0) * 60, accounts: accounts) }, policy: .atEnd))
    }
    private func read() -> [Status.Item] { Status.fileOutsideSandbox.flatMap { Status.read(from: $0) }?.glance ?? [] }
}

struct QuotaView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let first = entry.accounts.first {
            if family == .systemSmall { AccountView(account: first, now: entry.date) }
            else { AccountsView(accounts: Array(entry.accounts.prefix(4)), now: entry.date) }
        } else {
            Image(systemName: "gauge.with.dots.needle.0percent").font(.largeTitle).foregroundStyle(.tertiary)
        }
    }
}

/// 小尺寸：目前的帳號。
private struct AccountView: View {
    let account: Status.Item
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NameLabel(account: account, now: now).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            window("5h", size: 30)
            Spacer(minLength: 8)
            window("每週", size: 15)
        }
        .monospacedDigit().lineLimit(1)
    }

    private func window(_ name: String, size: CGFloat) -> some View {
        let meter = account.meter(name, at: now)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(meter.percent).font(.system(size: size, weight: .semibold)).dimmed(account, at: now)
                Text(name).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let reset = meter?.resetsAt { Text(shortDuration(reset.timeIntervalSince(now))).font(.caption).foregroundStyle(.secondary) }
            }
            Bar(meter: meter, account: account, now: now)
        }
    }
}

/// 中尺寸：每個帳號一列。
private struct AccountsView: View {
    let accounts: [Status.Item]
    let now: Date

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Text("5h")
                Text("每週")
            }
            .font(.caption2).foregroundStyle(.secondary)
            ForEach(Array(accounts.enumerated()), id: \.offset) { index, account in
                Spacer(minLength: 0).frame(maxHeight: index == 0 ? 3 : 10).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    NameLabel(account: account, now: now).font(.caption).fontWeight(account.isActive ? .semibold : .regular)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    cell("5h", account)
                    cell("每週", account)
                }
            }
        }
        .monospacedDigit().lineLimit(1)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func cell(_ name: String, _ account: Status.Item) -> some View {
        let meter = account.meter(name, at: now)
        return VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(meter.percent).font(.callout.weight(.semibold)).dimmed(account, at: now)
                Spacer(minLength: 0)
                if let reset = meter?.resetsAt { Text(shortDuration(reset.timeIntervalSince(now))).font(.caption2).foregroundStyle(.secondary) }
            }
            Bar(meter: meter, account: account, now: now)
        }
        .frame(width: 94)
    }
}

/// 帳號名稱；讀數太舊時附上是多久以前。
private struct NameLabel: View {
    let account: Status.Item
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(Palette.tool(account.provider)).frame(width: 7, height: 7)
                Text(account.name).truncationMode(.middle)
            }
            if let age = account.age(at: now) {
                Label("\(shortDuration(age)) 前", systemImage: "clock.badge.exclamationmark").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

private struct Bar: View {
    let meter: Meter?
    let account: Status.Item
    let now: Date
    var body: some View {
        if let meter { PaceBar(meter: meter, tint: Palette.tool(account.provider), now: now).dimmed(account, at: now) }
        else { Capsule().fill(.quaternary).frame(height: 6) }
    }
}

private extension Optional<Meter> {
    var percent: String { map { "\(Int($0.usedPercent.rounded()))%" } ?? "—" }
}
private extension View {
    func dimmed(_ account: Status.Item, at now: Date) -> some View { opacity(account.age(at: now) == nil ? 1 : 0.45) }
}
