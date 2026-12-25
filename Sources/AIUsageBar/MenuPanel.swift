import SwiftUI
import UsageCore

struct MenuPanel: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 14) {
                let quotas = model.panelQuotas(at: context.date), active = model.activeClaude
                let meter = quotas.first { $0.tool == "claude" && !$0.isStale(at: context.date) }?.windows.first { $0.name == "5h" }
                let block = model.snapshot.currentBlock(at: context.date, account: active?.id)
                if meter != nil || block != nil {
                    ActiveSection(title: active.map(model.title) ?? "Claude Code", meter: meter, block: block, now: context.date)
                    if let active, let other = model.accounts.alternative(to: active, at: context.date) {
                        Label(loc("%1$@ has %2$@ left", model.title(of: other.account), "\(Int(other.remaining.rounded()))%"), systemImage: "arrow.turn.down.right")
                            .font(.callout).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    }
                    Divider()
                }
                ForEach(quotas) { QuotaSection(quota: $0, hidden: meter != nil && $0.tool == "claude" ? "5h" : nil, now: context.date) }
                if !quotas.isEmpty { Divider() }
                TodaySection(rows: model.today, lifetime: model.snapshot.rows.total())
                Divider()
                notices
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

    @ViewBuilder private var notices: some View {
        let issues = LoginIssue.allCases.filter { issue in model.accounts.contains { $0.loginIssue == issue } }
        if !issues.isEmpty || !model.serviceEvents.isEmpty || model.update != .none {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.serviceEvents) { ServiceEventRow(event: $0) }
                UpdateRow()
                ForEach(issues, id: \.self) { issue in
                    LoginIssueRow(issue: issue, names: model.names(of: model.accounts.filter { $0.loginIssue == issue })) {
                        model.closeFloatingPanel()
                        model.page = .accounts
                        NotificationCenter.default.post(name: AppDelegate.reopened, object: nil)
                    }
                }
            }
            .font(.callout)
            Divider()
        }
    }

    private var footer: some View {
        HStack {
            Button(loc("Open statistics")) {
                model.closeFloatingPanel()
                NotificationCenter.default.post(name: AppDelegate.reopened, object: nil)
            }
            Spacer()
            if model.isLoading {
                if let progress = model.progress { ProgressView(value: progress).frame(width: 60) }
                else { ProgressView().controlSize(.small) }
            } else if let error = model.error {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).help(error)
            }
            Button(loc("Settings"), systemImage: "gearshape") {
                model.closeFloatingPanel()
                NotificationCenter.default.post(name: AppDelegate.openSettings, object: nil)
            }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Settings"))
            Button(loc("Quit"), systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Quit"))
        }
    }
}

/// 正在使用的 Claude 帳號。有官方百分比就以它為主，本機估算的費用當輔助。
private struct ActiveSection: View {
    let title: String
    let meter: Meter?
    let block: Block?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(title) · 5h").lineLimit(1).truncationMode(.middle)
                Spacer()
                if let reset = meter == nil ? block?.endTime : meter?.resetsAt { Text(loc("Resets in %@", reset.countdown)).fixedSize() }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(meter.map { "\(Int($0.usedPercent.rounded()))%" } ?? block?.costUSD.money ?? "").font(.system(size: 30, weight: .semibold)).monospacedDigit()
                Spacer()
                if let block { Text((meter == nil ? "" : block.costUSD.money + " · ") + "\(block.totalTokens.compact) tokens").foregroundStyle(.secondary) }
            }
            ProgressView(value: meter.map { min(1, $0.usedPercent / 100) } ?? block?.elapsedFraction(at: now) ?? 0).tint(Palette.tool("claude"))
                .accessibilityLabel(meter == nil ? loc("Window elapsed") : loc("Quota used"))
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
                Text(loc("Today")).gridColumnAlignment(.leading)
                Text("tokens")
                Text(loc("Est. cost"))
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(used) { line($0.label, $0.id, $0.total.compact, $0.costText) }
            ForEach(idle, id: \.self) { line(toolName($0), $0, "0", "—").foregroundStyle(.secondary) }
            if used.count > 1 {
                let total = rows.total()
                GridRow {
                    Text(loc("Total")).frame(maxWidth: .infinity, alignment: .leading)
                    Text(total.total.compact)
                    Text(total.costText)
                }
                .fontWeight(.semibold)
            }
            Divider().padding(.vertical, 4)
            GridRow {
                Text(loc("All time")).frame(maxWidth: .infinity, alignment: .leading)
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
                ForEach(quota.windows.filter { $0.name != hidden }) { window in
                    GridRow {
                        Text(window.label).lineLimit(1).frame(width: 124, alignment: .leading)
                        PaceBar(meter: window, tint: Palette.tool(quota.tool), now: now)
                        Text("\(Int(window.usedPercent.rounded()))%").frame(width: 40, alignment: .trailing)
                        Label(window.resetsAt.map { shortDuration($0.timeIntervalSince(now)) } ?? "—", systemImage: "arrow.counterclockwise")
                            .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                            .frame(width: 66, alignment: .trailing).help(loc("Reset"))
                    }
                }
            }
            .lineLimit(1).monospacedDigit()
            .opacity(quota.isStale(at: now) ? 0.45 : 1)
        }
    }
}
