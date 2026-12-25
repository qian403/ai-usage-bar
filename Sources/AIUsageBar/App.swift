import SwiftUI
import UsageCore

@main
struct AIUsageBarApp: App {
    @State private var model = UsageModel()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environment(model).environment(\.locale, .taiwan)
        } label: {
            Image(systemName: "gauge.with.dots.needle.50percent")
            Text(model.menuTitle)
        }
        .menuBarExtraStyle(.window)

        Window("用量統計", id: "stats") {
            StatsView().environment(model).environment(\.locale, .taiwan)
        }
        .defaultSize(width: 1080, height: 780)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

@MainActor @Observable
final class UsageModel {
    private(set) var snapshot = Snapshot()
    private(set) var quotas: [ToolQuota] = []
    private(set) var menuTitle = "—"
    private(set) var isLoading = false
    private(set) var progress: Double?
    private(set) var error: String?
    private(set) var updatedAt: Date?
    /// 每次有新資料就加一，讓檢視知道要重算。
    private(set) var revision = 0

    @ObservationIgnored private let store: UsageStore
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var orcaQuotas: [ToolQuota] = []
    @ObservationIgnored private var quotaFileDate: Date?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    private let interval: TimeInterval = 60

    init() {
        let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ccusage")
        store = UsageStore(binary: binary, directory: .applicationSupportDirectory.appending(path: "AIUsageBar"))
        watcher = Watcher(paths: adapters.flatMap(\.watched)) { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }
        Task {
            snapshot = await store.load()
            revision += 1
            updateQuotas()
            await refresh()
        }
        // 額度檔很小，而且標題會隨區間重置改變，所以每分鐘看一次；檔案沒變就不重讀。
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                self?.updateQuotas()
            }
        }
    }

    private func updateQuotas() {
        let modified = (try? FileManager.default.attributesOfItem(atPath: OrcaQuota.file.path))?[.modificationDate] as? Date
        if modified != quotaFileDate {
            quotaFileDate = modified
            orcaQuotas = (try? Data(contentsOf: OrcaQuota.file)).map { OrcaQuota.parse($0) } ?? []
        }
        let merged = orcaQuotas.merging(codex: snapshot.codexLimits)
        if merged != quotas { quotas = merged }
        let title = title(at: Date())
        if title != menuTitle { menuTitle = title }
    }

    var today: [UsageRow] {
        let day = Day.key(Date())
        return snapshot.rows.filter { $0.day == day }
    }

    private func title(at now: Date) -> String {
        if let used = quotas.claudeFiveHour(at: now) { return "5h \(Int(used.rounded()))%" }
        if let block = snapshot.currentBlock(at: now) { return block.costUSD.money }
        return today.total().cost.money
    }

    /// 檔案變動後更新，最多每 60 秒一次。
    private func schedule() {
        guard scheduled == nil else { return }
        let wait = max(0, interval - Date().timeIntervalSince(updatedAt ?? .distantPast))
        scheduled = Task {
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(5))
            scheduled = nil
            await refresh()
        }
    }

    func refresh(full: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer {
            (isLoading, progress, updatedAt) = (false, nil, Date())
            updateQuotas()
        }
        do {
            snapshot = try await store.refresh(full: full) { value, partial in
                Task { @MainActor in
                    guard self.isLoading else { return }
                    (self.progress, self.snapshot) = (value, partial)
                    self.revision += 1
                }
            }
            revision += 1
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
