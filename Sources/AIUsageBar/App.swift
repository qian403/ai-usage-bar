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
    private(set) var accounts: [Account] = []
    private var loadingAccounts = 0
    var isLoadingAccounts: Bool { loadingAccounts > 0 }
    private(set) var menuTitle = "—"
    private(set) var isLoading = false
    private(set) var progress: Double?
    private(set) var error: String?
    private(set) var updatedAt: Date?
    /// 每次有新資料就加一，讓檢視知道要重算。
    private(set) var revision = 0

    @ObservationIgnored private let store: UsageStore
    @ObservationIgnored private let accountStore = AccountStore()
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var localQuotas = LocalQuotas()
    @ObservationIgnored private var rawAccounts: [Account] = []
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
        // 標題會隨區間重置改變，所以每分鐘看一次；檔案沒變就不重讀，網路查詢另有 10 分鐘間隔。
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAccounts(.background)
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
            }
        }
    }

    /// 即時查詢優先，其次是工具自己的快照，最後才是其他 app 的快取。
    private func updateQuotas() {
        let local = localQuotas.read(codex: snapshot.codexLimits), now = Date()
        let resolved = ToolQuota.resolve(rawAccounts.liveQuotas + local, at: now)
        if resolved != quotas { quotas = resolved }
        let filled = rawAccounts.filling(from: ToolQuota.resolve(local, at: now) + localQuotas.readDesktop().current(at: now))
        if filled != accounts { accounts = filled }
        let title = title(at: now)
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

    func refreshAccounts(_ scope: AccountStore.Scope, manual: Bool = false) async {
        await updateAccounts { await $0.refresh(scope, manual: manual) }
    }
    func authorizeAccount(_ id: String) async { await updateAccounts { await $0.authorize(id) } }

    private func updateAccounts(_ work: (AccountStore) async -> [Account]) async {
        loadingAccounts += 1
        rawAccounts = await work(accountStore)
        loadingAccounts -= 1
        updateQuotas()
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
