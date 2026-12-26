import SwiftUI
import UsageCore

struct MenuPanel: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        TimelineView(.minutes(while: model.isVisible)) { context in
            let now = context.date, layout = model.panelLayout
            // 兩個區塊都隱藏時不算。
            let quotas = layout.isShown(.active) || layout.isShown(.quotas) ? model.panelQuotas(at: now) : []
            let active = layout.isShown(.active) ? ActiveUse(model, quotas: quotas, at: now) : nil
            // 上方區塊顯示過的 5h 不再重複。
            let hidden = active?.meter == nil ? nil : "5h"
            VStack(alignment: .leading, spacing: 14) {
                ForEach(layout.groups { hasContent($0, active: active, quotas: quotas) }, id: \.first?.id) { group in
                    if group[0].isNotice {
                        VStack(alignment: .leading, spacing: 6) { ForEach(group) { notice($0.kind) } }.font(.callout)
                    } else {
                        switch group[0].kind {
                        case .active: if let active { ActiveSection(use: active, isDetailed: group[0].isDetailed, now: now) }
                        case .quotas:
                            if group[0].isDetailed { ForEach(quotas) { QuotaSection(quota: $0, hidden: $0.tool == "claude" ? hidden : nil, now: now) } }
                            else { QuotaSummary(quotas: quotas, hidden: hidden, now: now) }
                        case .usage: UsageSection(rows: model.today, lifetime: model.snapshot.rows.total(), isDetailed: group[0].isDetailed)
                        case .services: ServiceStatusSection(isStacked: true, now: now).font(.callout)
                        case .update, .logins: EmptyView()
                        }
                    }
                    Divider()
                }
                footer
            }
            .padding(16)
        }
        .frame(width: 340)
        .task {
            await model.refreshAccounts(.panel)
            // 其他家較慢，分開查才不會拖住上面的數字。
            await model.refreshAccounts(.all)
        }
    }

    private func hasContent(_ item: PanelItem, active: ActiveUse?, quotas: [ToolQuota]) -> Bool {
        switch item.kind {
        case .active: active != nil
        case .quotas: !quotas.isEmpty
        case .usage: true
        case .services: item.isDetailed || !model.serviceEvents.isEmpty
        case .update: model.update != .none
        case .logins: model.accounts.contains { $0.loginIssue != nil }
        }
    }

    @ViewBuilder private func notice(_ kind: PanelItem.Kind) -> some View {
        switch kind {
        case .services: ForEach(model.serviceEvents) { ServiceEventRow(event: $0) }
        case .update: UpdateRow()
        case .logins:
            ForEach(LoginIssue.allCases.filter { issue in model.accounts.contains { $0.loginIssue == issue } }, id: \.self) { issue in
                LoginIssueRow(issue: issue, names: model.names(of: model.accounts.filter { $0.loginIssue == issue })) {
                    model.openStatistics(.accounts)
                }
            }
        case .active, .quotas, .usage: EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Button(loc("Open statistics")) { model.openStatistics() }
            Spacer()
            if model.isLoading {
                if let progress = model.progress { ProgressView(value: progress).frame(width: 60) }
                else { ProgressView().controlSize(.small) }
            } else if let error = model.error {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).help(error)
            }
            Button(loc("Settings"), systemImage: "gearshape") { model.openStatistics(.settings) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Settings"))
            Button(loc("Quit"), systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Quit"))
        }
    }
}

/// 正在使用的 Claude 帳號目前的 5 小時區間；沒有額度也沒有區間時是 nil。
@MainActor
private struct ActiveUse {
    let title: String
    let meter: Meter?
    let block: Block?
    /// 額度快用完時，同一家還有餘裕的帳號。
    let alternative: (name: String, remaining: Double)?

    init?(_ model: UsageModel, quotas: [ToolQuota], at now: Date) {
        let active = model.activeClaude
        meter = quotas.first { $0.tool == "claude" && !$0.isStale(at: now) }?.windows.first { $0.name == "5h" }
        block = model.snapshot.currentBlock(at: now, account: active?.id)
        guard meter != nil || block != nil else { return nil }
        title = active.map(model.title) ?? "Claude Code"
        alternative = active.flatMap { model.accounts.alternative(to: $0, at: now) }.map { (model.title(of: $0.account), $0.remaining) }
    }
}

/// 有官方百分比就以它為主，本機估算的費用當輔助。
private struct ActiveSection: View {
    let use: ActiveUse
    let isDetailed: Bool
    let now: Date

    var body: some View {
        gauge
        if let other = use.alternative {
            Label(loc("%1$@ has %2$@ left", other.name, "\(Int(other.remaining.rounded()))%"), systemImage: "arrow.turn.down.right")
                .font(.callout).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
    }

    private var gauge: some View {
        let meter = use.meter, block = use.block
        let value = meter.map { "\(Int($0.usedPercent.rounded()))%" } ?? block?.costUSD.money ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(use.title) · 5h").lineLimit(1).truncationMode(.middle)
                Spacer()
                if let reset = meter == nil ? block?.endTime : meter?.resetsAt { Text(loc("Resets in %@", reset.countdown)).fixedSize() }
            }
            .font(.caption).foregroundStyle(.secondary)
            if isDetailed {
                HStack(alignment: .firstTextBaseline) {
                    Text(value).font(.system(size: 30, weight: .semibold)).monospacedDigit()
                    Spacer()
                    if let block { Text((meter == nil ? "" : block.costUSD.money + " · ") + "\(block.totalTokens.compact) tokens").foregroundStyle(.secondary) }
                }
                bar
                pace
            } else {
                HStack(spacing: 10) {
                    bar
                    Text(value).fontWeight(.semibold).monospacedDigit().fixedSize()
                }
            }
        }
    }

    private var bar: some View {
        ProgressView(value: use.meter.map { min(1, $0.usedPercent / 100) } ?? use.block?.elapsedFraction(at: now) ?? 0).tint(Palette.tool("claude"))
            .accessibilityLabel(use.meter == nil ? loc("Window elapsed") : loc("Quota used"))
    }

    @ViewBuilder private var pace: some View {
        let meter = use.meter, block = use.block
        let forecast = meter.flatMap { Forecast($0, at: now) }
        if block?.burnRate != nil || forecast != nil {
            HStack {
                if let burn = block?.burnRate { Label("\(burn.costPerHour.money)/h", systemImage: "flame").help(loc("Burn rate")) }
                Spacer()
                if let runsOut = forecast?.runsOutAt { Label(loc("Runs out in %@", runsOut.countdown), systemImage: "hourglass").foregroundStyle(.orange) }
                else if let forecast { Label(loc("Projected %@", "\(Int(forecast.projectedPercent.rounded()))%"), systemImage: "chart.line.uptrend.xyaxis") }
                else if meter == nil, let projection = block?.projection { Label(loc("Projected %@", projection.totalCost.money), systemImage: "chart.line.uptrend.xyaxis") }
            }
            .font(.callout).monospacedDigit()
        }
    }
}

private struct UsageSection: View {
    let rows: [UsageRow]
    let lifetime: Summary
    /// 精簡時只有今日與全部時間的合計。
    let isDetailed: Bool

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
            if isDetailed {
                tools
                Divider().padding(.vertical, 4)
            } else {
                sum(loc("Today"), rows.total())
            }
            sum(loc("All time"), lifetime)
        }
        .monospacedDigit()
    }

    @ViewBuilder private var tools: some View {
        let used = rows.byTool()
        // Claude Code 與 Codex 固定顯示，其他工具有用到才出現。
        let idle = ["claude", "codex"].filter { id in !used.contains { $0.id == id } }
        GridRow {
            Text(loc("Today")).gridColumnAlignment(.leading)
            Text("tokens")
            Text(loc("Est. cost"))
        }
        .font(.caption).foregroundStyle(.secondary)
        ForEach(used) { line($0.label, $0.id, $0.total.compact, $0.costText) }
        ForEach(idle, id: \.self) { line(toolName($0), $0, "0", "—").foregroundStyle(.secondary) }
        if used.count > 1 { sum(loc("Total"), rows.total()) }
    }

    private func sum(_ name: String, _ total: Summary) -> some View {
        GridRow {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(total.total.compact)
            Text(total.costText)
        }
        .fontWeight(.semibold)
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
    /// 上方已經顯示過的區間。
    var hidden: String?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loc("%@ quota", toolName(quota.tool)))
                Spacer()
                Text("\(quota.source.label) · " + loc("%@ ago", shortDuration(now.timeIntervalSince(quota.updatedAt))))
            }
            .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(quota.windows.filter { $0.name != hidden }) { QuotaRow(label: $0.label, tool: quota.tool, meter: $0, now: now) }
            }
            .lineLimit(1).monospacedDigit()
            .opacity(quota.isStale(at: now) ? 0.45 : 1)
        }
    }
}

/// 每個工具一列，只看最緊的額度。
private struct QuotaSummary: View {
    let quotas: [ToolQuota]
    let hidden: String?
    let now: Date

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(quotas) { quota in
                if let meter = quota.windows.filter({ quota.tool != "claude" || $0.name != hidden }).max(by: { $0.usedPercent < $1.usedPercent }) {
                    QuotaRow(label: "\(quota.tool == "claude" ? "Claude" : toolName(quota.tool)) \(meter.label)", tool: quota.tool, meter: meter, now: now)
                        .opacity(quota.isStale(at: now) ? 0.45 : 1)
                }
            }
        }
        .lineLimit(1).monospacedDigit()
    }
}

private struct QuotaRow: View {
    let label: String
    let tool: String
    let meter: Meter
    let now: Date

    var body: some View {
        GridRow {
            Text(label).lineLimit(1).truncationMode(.middle).frame(width: 124, alignment: .leading).help(label)
            PaceBar(meter: meter, tint: Palette.tool(tool), now: now)
            Text("\(Int(meter.usedPercent.rounded()))%").frame(width: 40, alignment: .trailing)
            Label(meter.resetsAt.map { shortDuration($0.timeIntervalSince(now)) } ?? "—", systemImage: "arrow.counterclockwise")
                .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                .frame(width: 66, alignment: .trailing).help(loc("Reset"))
        }
    }
}
