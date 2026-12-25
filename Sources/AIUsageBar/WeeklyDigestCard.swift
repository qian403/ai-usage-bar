import SwiftUI
import UsageCore
import UserNotifications

/// 每週一發一則上週摘要。
@MainActor @Observable
final class WeeklyDigestNotifier {
    static let shared = WeeklyDigestNotifier()
    private(set) var isOn = UserDefaults.standard.bool(forKey: "isSendingWeeklyDigest")
    @ObservationIgnored private var lastSent = UserDefaults.standard.string(forKey: "weeklyDigestSent") {
        didSet { UserDefaults.standard.set(lastSent, forKey: "weeklyDigestSent") }
    }

    func set(_ isOn: Bool) async {
        self.isOn = isOn ? (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false : false
        UserDefaults.standard.set(self.isOn, forKey: "isSendingWeeklyDigest")
        // 週間才打開的話，從下週一開始。
        let now = Date()
        if self.isOn, WeeklyDigest.isDue(at: now, lastSent: lastSent) { lastSent = WeeklyDigest.week(of: now) }
    }

    func check(_ rows: [UsageRow], updatedAt: Date?, isPrivate: Bool, at now: Date) {
        guard isOn, WeeklyDigest.isDue(at: now, lastSent: lastSent), WeeklyDigest.isComplete(updatedAt: updatedAt, at: now) else { return }
        // 先記下來，等待期間才不會重複發；發送失敗再還原。
        let before = lastSent
        lastSent = WeeklyDigest.week(of: now)
        Task {
            guard let digest = await Task.detached(operation: { await WeeklyDigest.load(rows, at: now) }).value else { return }
            let content = UNMutableNotificationContent()
            content.title = loc("Usage last week")
            content.body = digest.message(cost: digest.usage.costText, project: isPrivate ? nil : digest.topProject.map { ($0.id as NSString).lastPathComponent })
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "weekly-digest", content: content, trigger: nil)) }
            catch { lastSent = before }
        }
    }
}

/// 總覽卡片：上週用量，和前一週比較。
struct WeeklyDigestCard: View {
    @Environment(UsageModel.self) private var model
    @State private var digest: WeeklyDigest?

    private var icon: String {
        guard let change = digest?.change, abs(change) >= 0.005 else { return "equal" }
        return change > 0 ? "arrow.up.right" : "arrow.down.right"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(loc("Last week")).font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(digest.map { "\($0.usage.total.compact) tokens" } ?? "—").font(.system(size: 28, weight: .semibold))
                if let digest { Text(digest.usage.costText).font(.title3).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            if let text = digest?.changeText {
                Label(text, systemImage: icon).foregroundStyle(.secondary)
            }
            if !model.isPrivate, let project = digest?.topProject {
                HStack {
                    Label((project.id as NSString).lastPathComponent, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(project.label)
                    Spacer()
                    Text(project.costText)
                }
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: model.revision) {
            let rows = model.snapshot.rows
            digest = await Task.detached { await WeeklyDigest.load(rows, at: .now) }.value
        }
    }
}
