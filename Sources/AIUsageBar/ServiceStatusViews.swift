import SwiftUI
import UsageCore

/// 帳號額度頁最上面固定的一行，也用在面板的詳細模式；有事件或讀不到的服務才往下列。
struct ServiceStatusSection: View {
    var isStacked = false
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ServiceHeader(font: .body, isStacked: isStacked, now: now)
            ServiceProblems(now: now)
        }
    }
}

/// 總覽卡片：同樣的摘要，再加上每家一個狀態點。
struct ServiceStatusCard: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        TimelineView(.minutes(while: model.isVisible)) { context in
            VStack(alignment: .leading, spacing: 10) {
                ServiceHeader(font: .headline, isStacked: true, now: context.date)
                if !model.serviceReports.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 6) {
                        ForEach(model.serviceReports) { report in
                            HStack(spacing: 6) {
                                ServiceDot(state: report.state)
                                Text(report.service.name).lineLimit(1)
                            }
                            .help(report.state.label)
                            .accessibilityElement(children: .ignore).accessibilityLabel(report.service.name).accessibilityValue(report.state.label)
                        }
                    }
                }
                ServiceProblems(now: context.date).font(.callout)
            }
        }
    }
}

private struct ServiceHeader: View {
    @Environment(UsageModel.self) private var model
    let font: Font
    /// 卡片較窄，家數另起一行。
    var isStacked = false
    let now: Date

    var body: some View {
        let summary = ServiceSummary(model.serviceReports)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(loc("Service status")).font(font).fixedSize()
                if !isStacked { Text(counts(summary)).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if let date = summary.checkedAt {
                    let age = shortDuration(now.timeIntervalSince(date)), checked = loc("Checked %@ ago", age)
                    Text(isStacked ? loc("%@ ago", age) : checked).foregroundStyle(.secondary).help(checked)
                }
            }
            .lineLimit(1)
            if isStacked { Text(counts(summary)).foregroundStyle(.secondary) }
        }
        .monospacedDigit()
    }

    private func counts(_ summary: ServiceSummary) -> String {
        if model.serviceReports.isEmpty { return model.isAwaitingServices ? loc("Not checked yet") : loc("Not monitored") }
        return [summary.affected > 0 ? loc("%@ affected", "\(summary.affected)") : nil,
                summary.failed > 0 ? loc("%@ unreadable", "\(summary.failed)") : nil,
                summary.normal > 0 ? loc("%@ operational", "\(summary.normal)") : nil,
                summary.pending > 0 ? loc("%@ not checked yet", "\(summary.pending)") : nil].compactMap(\.self).joined(separator: " · ")
    }
}

/// 有事件或讀不到的服務，點了打開官方狀態頁。
private struct ServiceProblems: View {
    @Environment(UsageModel.self) private var model
    let now: Date

    var body: some View {
        ForEach(model.serviceReports.filter { $0.event != nil || $0.state == .failed }) { report in
            let age = report.isFailing ? report.checkedAt.map { loc("%@ ago", shortDuration(now.timeIntervalSince($0))) } ?? "" : ""
            if let event = report.event {
                ServiceEventRow(event: event, age: age)
            } else {
                Link(destination: report.service.page) {
                    HStack(spacing: 6) {
                        Image(systemName: "icloud.slash").foregroundStyle(.secondary).frame(width: 18)
                        Text("\(report.service.name) \(report.state.label)")
                        Spacer(minLength: 0)
                        Text(age).foregroundStyle(.secondary).fixedSize()
                    }
                    .lineLimit(1).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 讀不到的是空心，不只靠顏色分辨。
private struct ServiceDot: View {
    let state: ServiceReport.State

    var body: some View {
        Group {
            switch state {
            case .normal: Circle().fill(.green)
            case .event(let event): Circle().fill(event.level == .outage ? .red : event.level == .degraded ? .orange : .blue)
            case .failed: Circle().strokeBorder(.secondary, lineWidth: 1.5)
            case .pending: Circle().fill(.quaternary)
            }
        }
        .frame(width: 8, height: 8)
    }
}

extension ServiceEvent.Level {
    var label: String { switch self { case .maintenance: loc("Maintenance"); case .degraded: loc("Degraded"); case .outage: loc("Outage") } }
}
extension ServiceReport.State {
    var label: String {
        switch self { case .normal: loc("Operational"); case .event(let event): event.level.label; case .failed: loc("Unreadable"); case .pending: loc("Not checked yet") }
    }
}
