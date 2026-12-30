import SwiftUI
import UsageCore

/// 服務事件，點了打開官方狀態頁。
struct ServiceEventRow: View {
    let event: ServiceEvent
    /// 最近一次讀取失敗時，註明這是多久以前的結果。
    var age = ""

    var body: some View {
        Link(destination: event.service.page) {
            HStack(spacing: 6) {
                Image(systemName: event.level == .maintenance ? "wrench.and.screwdriver" : "exclamationmark.icloud")
                    .foregroundStyle(event.level == .maintenance ? AnyShapeStyle(.secondary) : event.level == .outage ? AnyShapeStyle(.red) : AnyShapeStyle(.orange))
                    .frame(width: 18)
                Text("\(event.service.name) \(event.level.label)").layoutPriority(1)
                Text(event.title).foregroundStyle(.secondary).truncationMode(.tail)
                if !age.isEmpty { Spacer(minLength: 8); Text(age).foregroundStyle(.secondary).fixedSize() }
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
                Text("\(issue.label): \(names.joined(separator: ", "))").foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(names.joined(separator: "\n"))
    }
}

/// 有新版時才出現，點了就更新並重開。
struct UpdateRow: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        switch model.update {
        case .none: EmptyView()
        case .available: button(loc("Update to the latest version"), icon: "arrow.down.circle", action: install)
        case .released(let version):
            button(loc("Version %@ is available", version), icon: "arrow.down.circle") { NSWorkspace.shared.open(ReleaseUpdate.page) }
        case .installing(let progress):
            HStack(spacing: 6) {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.mini).frame(width: 18)
                Text(loc("Updating…")).foregroundStyle(.secondary)
            }
        case .failed(let reason):
            button(loc("Update failed. Try again"), icon: "exclamationmark.triangle", action: install)
            Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled).padding(.leading, 24).help(reason)
        }
    }

    private func install() { Task { await model.installUpdate() } }

    private func button(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(icon == "arrow.down.circle" ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange)).frame(width: 18)
                Text(title)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension LoginIssue {
    var label: String { self == .needsLogin ? loc("Sign-in required") : loc("Access required") }
}
