import SwiftUI
import UsageCore

/// 服務事件，點了打開官方狀態頁。
struct ServiceEventRow: View {
    let event: ServiceEvent
    private var state: String { switch event.level { case .maintenance: "維護中"; case .degraded: "異常"; case .outage: "中斷" } }

    var body: some View {
        Link(destination: event.service.page) {
            HStack(spacing: 6) {
                Image(systemName: event.level == .maintenance ? "wrench.and.screwdriver" : "exclamationmark.icloud")
                    .foregroundStyle(event.level == .maintenance ? AnyShapeStyle(.secondary) : event.level == .outage ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
                    .frame(width: 18)
                Text("\(event.service.name) \(state)").fixedSize()
                Text(event.title).foregroundStyle(.secondary).truncationMode(.tail)
            }
            .lineLimit(1).contentShape(.rect)
        }
        .buttonStyle(.plain).help(event.title)
    }
}

/// 登入有問題的帳號，點了打開帳號額度頁。
struct LoginIssueRow: View {
    let issue: LoginIssue
    let names: [String]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: issue == .needsLogin ? "person.crop.circle.badge.exclamationmark" : "lock").foregroundStyle(.orange).frame(width: 18)
                Text("\(issue.label)：\(names.joined(separator: "、"))").foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(names.joined(separator: "\n"))
    }
}

extension LoginIssue {
    var label: String { self == .needsLogin ? "需要重新登入" : "需要授權" }
}
