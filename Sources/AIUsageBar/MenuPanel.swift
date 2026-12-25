import SwiftUI
import UsageCore

struct MenuPanel: View {
    @Environment(UsageModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 14) {
                if let block = model.snapshot.currentBlock(at: context.date) {
                    BlockSection(block: block, now: context.date)
                    Divider()
                }
                let quotas = model.quotas.current(at: context.date)
                ForEach(quotas) { QuotaSection(quota: $0, now: context.date) }
                if !quotas.isEmpty { Divider() }
                TodaySection(rows: model.today, lifetime: model.snapshot.rows.total())
                Divider()
                footer
            }
            .padding(16)
        }
        .frame(width: 340)
        .task { await model.refreshAccounts(.panel) }
    }

    private var footer: some View {
        HStack {
            Button("開啟統計視窗") {
                openWindow(id: "stats")
                NSApp.activate()
            }
            Spacer()
            if model.isLoading {
                if let progress = model.progress { ProgressView(value: progress).frame(width: 60) }
                else { ProgressView().controlSize(.small) }
            } else if let error = model.error {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).help(error)
            }
            Button("結束", systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("結束")
        }
    }
}

private struct BlockSection: View {
    let block: Block
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Claude Code 5h 區間")
                Spacer()
                Text("\(block.endTime.countdown) 後重置")
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(block.costUSD.money).font(.system(size: 30, weight: .semibold)).monospacedDigit()
                Spacer()
                Text("\(block.totalTokens.compact) tokens").foregroundStyle(.secondary)
            }
            ProgressView(value: block.elapsedFraction(at: now)).tint(Palette.tool("claude"))
                .accessibilityLabel("區間已過時間")
            HStack {
                if let burn = block.burnRate { Label("\(burn.costPerHour.money)/h", systemImage: "flame").help("燃燒速率") }
                Spacer()
                if let projection = block.projection { Label("推估 \(projection.totalCost.money)", systemImage: "chart.line.uptrend.xyaxis") }
            }
            .font(.callout).monospacedDigit()
        }
    }
}

private struct TodaySection: View {
    let rows: [UsageRow]
    let lifetime: Summary

    var body: some View {
        let used = rows.byTool()
        // Claude Code 與 Codex 固定顯示，其他工具有用到才出現。
        let idle = ["claude", "codex"].filter { id in !used.contains { $0.id == id } }
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("今天").gridColumnAlignment(.leading)
                Text("tokens")
                Text("估算費用")
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(used) { line($0.label, $0.id, $0.total.compact, $0.costText) }
            ForEach(idle, id: \.self) { line(toolName($0), $0, "0", "—").foregroundStyle(.secondary) }
            if used.count > 1 {
                let total = rows.total()
                GridRow {
                    Text("合計").frame(maxWidth: .infinity, alignment: .leading)
                    Text(total.total.compact)
                    Text(total.costText)
                }
                .fontWeight(.semibold)
            }
            Divider().padding(.vertical, 4)
            GridRow {
                Text("全部時間").frame(maxWidth: .infinity, alignment: .leading)
                Text(lifetime.total.compact)
                Text(lifetime.costText)
            }
            .fontWeight(.semibold)
        }
        .monospacedDigit()
    }

    private func line(_ name: String, _ id: String, _ tokens: String, _ cost: String) -> some View {
        GridRow {
            HStack(spacing: 7) {
                Circle().fill(Palette.tool(id)).frame(width: 8, height: 8)
                Text(name)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(tokens)
            Text(cost)
        }
    }
}

private struct QuotaSection: View {
    let quota: ToolQuota
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(toolName(quota.tool)) 額度")
                Spacer()
                Text("\(quota.source.label) · \(shortDuration(now.timeIntervalSince(quota.updatedAt))) 前")
            }
            .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(quota.windows) { window in
                    GridRow {
                        Text(window.name).frame(width: 104, alignment: .leading)
                        ProgressView(value: min(100, window.usedPercent), total: 100).tint(Palette.tool(quota.tool))
                        Text("\(Int(window.usedPercent.rounded()))%").frame(width: 40, alignment: .trailing)
                        Label(window.resetsAt.map { shortDuration($0.timeIntervalSince(now)) } ?? "—", systemImage: "arrow.counterclockwise")
                            .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                            .frame(width: 66, alignment: .trailing).help("重置")
                    }
                }
            }
            .lineLimit(1).monospacedDigit()
            .opacity(quota.isStale(at: now) ? 0.45 : 1)
        }
    }
}
