import MenuIcons
import SwiftUI
import UsageCore
import UserNotifications
import WidgetKit

@main
struct AIUsageBarApp: App {
    @State private var model = UsageModel()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environment(model).localized(model.language)
        } label: {
            MenuLabel(title: model.menuTitle, icon: model.menuIcon, image: model.menuImage, percent: model.menuPercent).onAppear { model.registerShortcut() }
        }
        .menuBarExtraStyle(.window)

        Window(loc("Usage statistics"), id: "stats") {
            StatsView().environment(model).localized(model.language)
                // 視窗開著時才出現在 Dock 與 Cmd-Tab。放在 localized 外面，換語言重建內容時才不會觸發。
                .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: 1080, height: 780)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .appSettings) { SettingsCommand(model: model) }
        }
    }
}

/// 圖示可能被 macOS 收進選單列的溢出區，所以再開一次 app 就直接打開統計視窗。
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 浮動面板不在 SwiftUI 的 scene 裡，開視窗都轉由選單列圖示代勞。
    static let reopened = Notification.Name("reopened")
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { NotificationCenter.default.post(name: Self.reopened, object: nil) }
        return true
    }
}

/// 選單裡的「設定…」。讀取語言，換語言時才會跟著更新。
private struct SettingsCommand: View {
    let model: UsageModel
    var body: some View {
        let _ = model.language
        Button(loc("Settings…")) { model.openStatistics(.settings) }.keyboardShortcut(",")
    }
}

private struct MenuLabel: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let icon: MenuIcon
    let image: Data?
    let percent: Int?
    var body: some View {
        HStack {
            if icon.isShown(besides: title) {
                MenuIconView(icon: icon, image: image, percent: percent)
                    .accessibilityLabel("AI Usage Bar").accessibilityValue(icon.kind == .quota ? percent.map { "\($0)%" } ?? "—" : "")
            }
            if !title.isEmpty { Text(title) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.reopened)) { _ in
            openWindow(id: "stats")
            NSApp.activate()
        }
    }
}

@MainActor @Observable
final class UsageModel {
    private(set) var snapshot = Snapshot()
    private(set) var quotas: [ToolQuota] = []
    private(set) var accounts: [Account] = []
    private(set) var customProviders = [CustomProvider](from: .standard) { didSet { customProviders.save(to: .standard) } }
    /// 自訂服務商的餘額，以 `CustomProvider.id` 為鍵。
    private(set) var balances: [UUID: BalanceReading] = [:]
    /// 正在發生的服務事件，平常是空的。
    private(set) var serviceEvents: [ServiceEvent] = []
    /// 有在監測的每一家。
    private(set) var serviceReports: [ServiceReport] = []
    var serviceSettings = ServiceSettings(from: .standard) {
        didSet {
            serviceSettings.save(to: .standard)
            let watched = watchedServices
            serviceEvents.removeAll { !watched.contains($0.service) }
            serviceReports.removeAll { !watched.contains($0.service) }
            Task {
                // 剛勾選的先列出來，不等連線。
                await showServices()
                await refreshServices()
            }
        }
    }
    /// 統計視窗目前的頁面。
    var page = Page.overview
    /// 面板或視窗看得到。看不到時畫面不隨時間重算。
    private(set) var isVisible = false
    private var loadingAccounts = 0
    /// 正在等系統授權視窗的帳號。
    private(set) var authorizing: Set<String> = []
    var isLoadingAccounts: Bool { loadingAccounts > 0 }
    private(set) var menuTitle = "—"
    var menuText = MenuText.load(from: .standard) {
        didSet {
            menuText.save(to: .standard)
            updateTitle()
            plan()
        }
    }
    var menuIcon = MenuIcon.load(from: .standard) {
        didSet {
            menuIcon.save(to: .standard)
            updateTitle()
        }
    }
    /// 匯入過的圖示，已經縮好。
    private(set) var menuImage = try? Data(contentsOf: UsageModel.menuImageFile)
    /// 圓環圖示的百分比，沒有用到時是 nil。
    private(set) var menuPercent: Int?
    var panelLayout = PanelLayout.load(from: .standard) { didSet { panelLayout.save(to: .standard) } }
    /// 介面語言；nil 是跟隨系統。
    var language = UserDefaults.standard.string(forKey: "language") {
        didSet {
            UserDefaults.standard.set(language, forKey: "language")
            Localization.use(language)
            updateQuotas()
        }
    }
    /// 自訂的帳號名稱，以 `Account.id` 為鍵。
    private(set) var accountNames = UserDefaults.standard.dictionary(forKey: "accountNames") as? [String: String] ?? [:]
    var isPrivate = UserDefaults.standard.bool(forKey: "isPrivate") { didSet { UserDefaults.standard.set(isPrivate, forKey: "isPrivate"); updateTitle() } }
    /// 使用者改過的月費，以 `Account.id` 為鍵。
    private(set) var fees = UserDefaults.standard.dictionary(forKey: "fees") as? [String: Double] ?? [:]
    private(set) var history = QuotaHistory(file: .applicationSupportDirectory.appending(path: "AIUsageBar/quota-history.jsonl"))
    private(set) var hours: [HourBucket] = []
    private(set) var isLoadingHours = false
    private(set) var isWatchingSpikes = UserDefaults.standard.bool(forKey: "isWatchingSpikes")
    var hasShortcut = UserDefaults.standard.object(forKey: "hasShortcut") as? Bool ?? true { didSet { registerShortcut() } }
    var shortcut = UserDefaults.standard.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard {
        didSet { registerShortcut() }
    }
    /// 組合被其他 app 佔用。
    private(set) var isShortcutTaken = false
    private(set) var isNotifying = UserDefaults.standard.bool(forKey: "isNotifying")
    private(set) var isNotifyingLogins = UserDefaults.standard.bool(forKey: "isNotifyingLogins")
    private(set) var isLoading = false
    private(set) var progress: Double?
    private(set) var error: String? { didSet { if let error { errors.add(error, from: "usage") } } }
    private(set) var updatedAt: Date?
    /// 每次有新資料就加一，讓檢視知道要重算。
    private(set) var revision = 0
    /// 拖曳卡片時先不換資料，免得所有卡片一起重算而卡住。
    @ObservationIgnored var isPaused = false

    /// available 是原始碼有新的 commit，released 是 GitHub 有新的發布版。
    enum Update: Equatable { case none, available, released(String), installing(Double?), failed(String) }
    private(set) var update = Update.none
    /// 最近一次檢查更新的結果，nil 是還沒檢查過。
    enum UpdateCheck: Equatable { case running, done, failed(String) }
    private(set) var updateCheck: UpdateCheck?
    var canCheckForUpdate: Bool { source != nil || release != nil }
    /// 自己建置的版本加上 commit，才分得出是哪一版。
    let version: String = {
        let info = Bundle.main.infoDictionary ?? [:], version = info["CFBundleShortVersionString"] as? String ?? "?"
        return (info["SourceCommit"] as? String).map { "\(version) (\($0.prefix(7)))" } ?? version
    }()

    @ObservationIgnored private var errors = ErrorLog()
    /// 自己建置的版本用 source，發布版用 release，不會兩個都有。
    @ObservationIgnored private let source = SourceUpdate(info: Bundle.main.infoDictionary ?? [:], log: .applicationSupportDirectory.appending(path: "AIUsageBar/update.log"))
    @ObservationIgnored private let release = ReleaseUpdate(info: Bundle.main.infoDictionary ?? [:])
    @ObservationIgnored private var updateCheckedAt = Date.distantPast
    @ObservationIgnored private let store: UsageStore
    @ObservationIgnored private let accountStore = AccountStore()
    @ObservationIgnored private let balanceStore = BalanceStore()
    @ObservationIgnored private let serviceStore = ServiceStatusStore()
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var localQuotas = LocalQuotas()
    @ObservationIgnored private var rawAccounts: [Account] = []
    @ObservationIgnored private var alerts = UserDefaults.standard.data(forKey: "quotaAlerts")
        .flatMap { try? JSONDecoder().decode(QuotaAlerts.self, from: $0) } ?? QuotaAlerts()
    @ObservationIgnored private var loginAlerts = UserDefaults.standard.data(forKey: "loginAlerts")
        .flatMap { try? JSONDecoder().decode(LoginAlerts.self, from: $0) } ?? LoginAlerts()
    @ObservationIgnored private var sweptAt = Date.distantPast
    @ObservationIgnored private var status: Status?
    @ObservationIgnored private var widgetReloadedAt = Date.distantPast
    @ObservationIgnored private var hoursReadAt = Date.distantPast
    @ObservationIgnored private var warnedSessions = UserDefaults.standard.stringArray(forKey: "warnedSessions") ?? []
    @ObservationIgnored private let hotKey = HotKey()
    @ObservationIgnored private let floatingPanel = FloatingPanel()
    @ObservationIgnored private var presence: Presence!
    @ObservationIgnored private var cadence = Cadence()
    @ObservationIgnored private var schedule = Cadence.Progress()
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// 紀錄有變動、還沒重讀的工具。
    @ObservationIgnored private var changed: Set<String> = []
    @ObservationIgnored private var servicesReadAt = Date.distantPast
    /// 看不到畫面時要求的查詢，等看得到再做。
    @ObservationIgnored private var waiting: [AccountStore.Scope] = []
    @ObservationIgnored private var isBalanceWaiting = false

    init() {
        Localization.use(UserDefaults.standard.string(forKey: "language"))
        let binary = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ccusage")
        store = UsageStore(binary: binary, directory: .applicationSupportDirectory.appending(path: "AIUsageBar"))
        watcher = Watcher(adapters) { [weak self] tools in
            Task { @MainActor in self?.noteChange(in: tools) }
        }
        presence = Presence { [weak self] in self?.presenceChanged() }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.revision += 1
                self?.updateTitle()
                self?.noteChange(in: Set(adapters.map(\.id)))
            }
        }
        Task {
            snapshot = await store.load()
            revision += 1
            updateQuotas()
            await refresh()
        }
        if let reason = source?.unfinished() { failUpdate(reason) }
        plan()
    }

    // MARK: 排程

    /// 排定下一次醒來。狀態改變或做完一件事就重排。
    private func plan() {
        timer?.cancel()
        (cadence.isVisible, cadence.isAway, cadence.isOnBattery, cadence.isLowPower) = (presence.isVisible, presence.isAway, presence.isOnBattery, presence.isLowPower)
        (cadence.isNotifying, cadence.isWatchingSpikes) = (isNotifying || isNotifyingLogins, isWatchingSpikes)
        cadence.showsCost = menuText.readsUsage(hasCurrentQuota: panelQuotas(at: .now).claudeFiveHour(at: .now) != nil)
        schedule.needsScan = !changed.isEmpty && !isLoading
        schedule.resets = quotas.flatMap(\.windows).compactMap(\.resetsAt) + accounts.flatMap(\.meters).compactMap(\.resetsAt)
        guard let next = cadence.next(schedule) else { return }
        let wait = max(0, next.timeIntervalSinceNow), tolerance = cadence.tolerance
        timer = Task { [weak self] in
            // 只取消等待，已經開始的查詢不中斷，否則會被當成連線失敗。
            guard (try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(tolerance))) != nil else { return }
            self?.wake()
        }
    }

    private func wake() {
        let now = Date()
        if cadence.isPollDue(schedule, at: now) {
            schedule.polledAt = now
            Task { await poll() }
        }
        if cadence.isScanDue(schedule, at: now) { Task { await refresh(tools: changed) } }
        else { plan() }
    }

    private func poll(isOpening: Bool = false) async {
        await updateAccounts { await $0.refresh(.background, isOpening: isOpening) }
        await sweepLogins()
        if Date().timeIntervalSince(servicesReadAt) >= cadence.serviceInterval { await refreshServices() }
        await checkForUpdate()
        plan()
    }

    private func noteChange(in tools: Set<String>) {
        let isFirst = changed.isEmpty
        changed.formUnion(tools)
        if isFirst { plan() }
    }

    private func presenceChanged() {
        let isOpening = presence.isVisible && !cadence.isVisible
        if isVisible != presence.isVisible { isVisible = presence.isVisible }
        defer { plan() }
        guard isOpening else { return }
        // 打開時馬上補到最新：還在合併的檔案事件先送出，額度立刻查一次。
        watcher?.flush()
        schedule.polledAt = Date()
        let scopes = waiting, isBalanceWaiting = isBalanceWaiting
        (waiting, self.isBalanceWaiting) = ([], false)
        Task {
            await poll(isOpening: true)
            for scope in scopes { await refreshAccounts(scope) }
            if isBalanceWaiting { await refreshBalances() }
        }
    }

    /// 即時查詢優先，其次是工具自己的快照，最後才是其他 app 的快取。
    private func updateQuotas() {
        let local = localQuotas.read(codex: snapshot.codexLimits), now = Date()
        let resolved = ToolQuota.resolve(rawAccounts.liveQuotas + local, at: now)
        if resolved != quotas { quotas = resolved }
        let filled = rawAccounts.filling(from: ToolQuota.resolve(local, at: now) + (local.filter(\.isForOneAccount) + localQuotas.readDesktop()).current(at: now))
        if filled != accounts {
            for account in filled {
                guard case .failed(let message) = account.state, accounts.first(where: { $0.id == account.id })?.state != account.state else { continue }
                errors.add(message, from: account.provider.rawValue)
            }
            accounts = filled
        }
        updateTitle(at: now)
        history.record(accounts)
        notify(at: now)
        notifyLogins(at: now)
        if !isLoading, error == nil { WeeklyDigestNotifier.shared.check(snapshot.rows, updatedAt: updatedAt, isPrivate: isPrivate, at: now) }
        writeStatus(at: now)
    }

    private func writeStatus(at now: Date) {
        guard !accounts.isEmpty else { return }
        let active = activeClaude?.id
        let new = Status(accounts: accounts, titles: Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, title(of: $0)) }), active: active,
                         block: snapshot.currentBlock(at: now, account: active), language: language)
        guard new != status, (try? new.write()) != nil else { return }
        // 系統限制小工具每天更新的次數，畫面沒變就半小時才通知一次。
        if !new.looksSame(as: status) || now.timeIntervalSince(widgetReloadedAt) > 1800 {
            WidgetCenter.shared.reloadAllTimelines()
            widgetReloadedAt = now
        }
        status = new
    }

    /// 先顯示上次存下的，不跑 ccusage。
    func loadSavedHours() async {
        guard hours.isEmpty, !isLoadingHours else { return }
        let saved = await store.savedHours()
        if hours.isEmpty, !saved.isEmpty { hours = saved }
    }
    func loadHours() async {
        guard !isLoadingHours, Date().timeIntervalSince(hoursReadAt) > 3600 else { return }
        isLoadingHours = true
        let read = try? await store.hours { partial in Task { @MainActor in if self.isLoadingHours, self.hours != partial { self.hours = partial } } }
        if let read {
            if hours != read { hours = read }
            hoursReadAt = Date()
        }
        isLoadingHours = false
    }

    func hours(of window: HourWindow) async throws -> [HourSlot] { try await store.hours(of: window) }

    /// 換日時 `revision` 會改變，讀過它的畫面才會跟著換到新的一天。
    func bounds(of span: DateSpan) -> (from: String, through: String) {
        _ = revision
        return span.bounds(at: .now)
    }

    // MARK: 快捷鍵

    func registerShortcut() {
        UserDefaults.standard.set(hasShortcut, forKey: "hasShortcut")
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut")
        isShortcutTaken = !hotKey.register(hasShortcut ? shortcut : nil) { [weak self] in
            guard let self else { return }
            floatingPanel.toggle(MenuPanel().environment(self).localized(language))
        }
    }

    // MARK: 選單列圖示

    private nonisolated static let menuImageFile = URL.applicationSupportDirectory.appending(path: "AIUsageBar/menu-icon.png")

    func importMenuImage(from url: URL) async throws(MenuImage.Failure) {
        let result = await Task.detached { Result { () throws(MenuImage.Failure) in
            let image = try MenuImage(contentsOf: url)
            try image.write(to: Self.menuImageFile)
            return image
        } }.value
        let image = try result.get()
        menuImage = image.png
        var icon = menuIcon
        (icon.kind, icon.isTemplate) = (.image, image.suitsTemplate)
        menuIcon = icon
    }
    func removeMenuImage() {
        try? FileManager.default.removeItem(at: Self.menuImageFile)
        menuImage = nil
        if menuIcon.kind == .image { menuIcon.kind = .symbol }
    }

    // MARK: 視窗

    /// 打開統計視窗；沒有指定頁面就留在原本那頁。
    func openStatistics(_ requested: Page? = nil) {
        floatingPanel.close()
        page = .opening(requested, from: page)
        NotificationCenter.default.post(name: AppDelegate.reopened, object: nil)
    }

    // MARK: 帳號

    func fee(of account: Account) -> Double? { fees[account.id] ?? PlanPrice.monthly(account) }
    /// nil 會回到方案的公開價格。
    func setFee(_ fee: Double?, of account: Account) {
        fees[account.id] = fee
        UserDefaults.standard.set(fees, forKey: "fees")
    }
    func worth(of account: Account, at now: Date) -> Worth? {
        Worth(cost: snapshot.monthCost(of: account, at: now), fee: fee(of: account), dayOfMonth: Calendar.current.component(.day, from: now))
    }

    func title(of account: Account) -> String { accounts.title(of: account, names: accountNames, isPrivate: isPrivate) }

    /// 區間紀錄裡的帳號代號轉成顯示名稱。帳號已不在清單裡時，代號本身就含有 email。
    func accountTitle(_ id: String?) -> String {
        guard let id else { return loc("Unattributed") }
        if let account = accounts.first(where: { $0.id == id }) { return title(of: account) }
        let parts = id.split(separator: "|").map(String.init), name = Provider(rawValue: parts[0])?.name ?? parts[0]
        if isPrivate || parts.count < 2 { return name }
        // 已經登出的帳號只剩帳號 ID，取開頭幾碼區分。
        return parts[1].contains("@") ? parts[1] : "\(name) \(parts[1].prefix(8))"
    }

    func hidingNames(_ projects: [Summary]) -> [Summary] {
        guard isPrivate else { return projects }
        return projects.enumerated().map { index, item in var item = item; item.label = loc("Project %@", "\(index + 1)"); return item }
    }
    /// 每小時紀錄裡出現過的帳號。
    var usageAccounts: [String] { Set(hours.compactMap(\.account)).sorted() }

    func rename(_ account: Account, to name: String) {
        accountNames[account.id] = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(accountNames, forKey: "accountNames")
        updateTitle()
    }

    // MARK: 自訂服務商

    /// 只有帳號額度頁會顯示，所以只在那一頁開著時呼叫。
    func refreshBalances(manual: Bool = false) async {
        if !manual, !presence.isVisible { return isBalanceWaiting = true }
        show(await balanceStore.refresh(customProviders, manual: manual))
    }
    func authorize(_ provider: CustomProvider) async { show(await balanceStore.authorize(provider)) }
    func test(_ provider: CustomProvider, key: String) async -> Result<(format: CustomProvider.Format, balances: [Balance]), BalanceFailure> {
        await balanceStore.test(provider, key: key)
    }

    private func show(_ readings: [UUID: BalanceReading]) {
        let new = readings.filter { id, _ in customProviders.contains { $0.id == id } }
        for (id, reading) in new where reading.failure != balances[id]?.failure {
            if let failure = reading.failure { errors.add(failure.code, from: "custom provider") }
        }
        if new != balances { balances = new }
    }

    /// 新增或修改。`key` 空白表示沿用存著的。
    func save(_ provider: CustomProvider, key: String) async -> BalanceFailure? {
        if let failure = await balanceStore.save(provider, key: key) { return failure }
        balances[provider.id] = nil
        if let index = customProviders.firstIndex(where: { $0.id == provider.id }) { customProviders[index] = provider } else { customProviders.append(provider) }
        return nil
    }
    func delete(_ provider: CustomProvider) async -> BalanceFailure? {
        if let failure = await balanceStore.delete(provider.id) { return failure }
        customProviders.removeAll { $0.id == provider.id }
        balances[provider.id] = nil
        return nil
    }

    /// 正在使用的 Claude 帳號：最近一次回應用的那個，沒有紀錄時用預設登入。
    var activeClaude: Account? {
        accounts.first { $0.id == snapshot.activeClaudeAccount } ?? accounts.first { $0.provider == .claude && $0.origins.contains("Claude Code") }
    }
    /// 面板上的 Claude 額度跟著正在使用的帳號走。
    func panelQuotas(at now: Date) -> [ToolQuota] {
        guard let active = activeClaude, let date = active.updatedAt, !active.meters.isEmpty else { return quotas.current(at: now) }
        let claude = ToolQuota(tool: "claude", source: active.source, updatedAt: date, windows: active.meters)
        return ([claude] + quotas.filter { $0.tool != "claude" }).current(at: now)
    }

    /// 帳號名稱多半是 email，看不出是哪一家，所以前面加上供應商。
    func names(of accounts: [Account]) -> [String] {
        accounts.map { account in
            let title = title(of: account), provider = account.provider == .codex ? "Codex" : account.provider.name
            if title.hasPrefix(account.provider.name) { return title }
            return self.accounts.count { $0.provider == account.provider } == 1 ? provider : "\(provider) \(title)"
        }
    }

    // MARK: 更新

    /// 看 GitHub 的 main 或 Release 有沒有更新。使用者自己按的不受間隔限制，隱藏了面板的「app 更新」也能查。
    func checkForUpdate(manual: Bool = false) async {
        guard manual || panelLayout.isShown(.update) && Date().timeIntervalSince(updateCheckedAt) >= cadence.updateInterval,
              release != nil || source != nil && update == .none, updateCheck != .running else { return }
        (updateCheckedAt, updateCheck) = (Date(), .running)
        do {
            if let source {
                if try await source.isAvailable(), update == .none { update = .available }
            } else if let release {
                update = try await release.newerVersion().map(Update.released) ?? .none
            }
            updateCheck = .done
        } catch {
            updateCheck = .failed(error.localizedDescription)
            errors.add(error.localizedDescription, from: "update check")
        }
    }

    func installUpdate() async {
        guard let source else { return }
        if case .installing = update { return }
        update = .installing(nil)
        do {
            try await source.install { value in
                Task { @MainActor in if case .installing = self.update { self.update = .installing(value) } }
            }
            update = .none
        } catch { failUpdate(error.localizedDescription) }
    }
    private func failUpdate(_ reason: String) {
        update = .failed(reason)
        errors.add(reason, from: "update")
    }

    // MARK: 診斷

    func copyDiagnostics(launchesAtLogin: Bool) async {
        var report = Diagnostics()
        let info = Bundle.main.infoDictionary ?? [:]
        report.version = info["CFBundleShortVersionString"] as? String ?? "?"
        report.commit = (info["SourceCommit"] as? String).map { String($0.prefix(7)) }
        report.system = ProcessInfo.processInfo.operatingSystemVersionString.replacing("Version ", with: "")
        report.language = language ?? "system"
        (report.updatedAt, report.rows, report.accounts, report.serviceReports, report.errors) = (updatedAt, snapshot.rows, accounts, serviceReports, errors.entries)
        (report.services, report.serviceSettings) = (usedServices, serviceSettings)
        report.customProviders = customProviders.map { ($0, balances[$0.id]) }
        report.privateNames = Array(accountNames.values)
        report.settings = [("launch at login", launchesAtLogin), ("hide personal info", isPrivate), ("quota notifications", isNotifying), ("sign-in notifications", isNotifyingLogins),
                           ("spending notifications", isWatchingSpikes), ("weekly digest", WeeklyDigestNotifier.shared.isOn), ("keyboard shortcut", hasShortcut), ("updates from source", source != nil)]
        let text = await Task.detached { [report] in report.text() }.value
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: 服務狀態

    var usedServices: Set<Service> { Service.used(rows: snapshot.rows, accounts: accounts, at: .now) }
    private var watchedServices: Set<Service> { serviceSettings.watched(used: usedServices) }

    /// 有要監測的服務，但還沒有任何結果，例如剛啟動時。
    var isAwaitingServices: Bool { serviceSettings.isOn && serviceReports.isEmpty && !watchedServices.isEmpty }

    private func refreshServices() async {
        servicesReadAt = Date()
        await serviceStore.refresh(watchedServices)
        await showServices()
    }
    private func showServices() async {
        let known = await serviceStore.reports(of: Set(Service.allCases))
        await resumed()
        // 等待期間設定可能改過，以現在的為準。
        let watched = watchedServices, reports = known.filter { watched.contains($0.service) }, events = reports.compactMap(\.event)
        if reports != serviceReports { serviceReports = reports }
        if events != serviceEvents { serviceEvents = events }
    }

    // MARK: 通知

    func setNotifyingLogins(_ isOn: Bool) async {
        isNotifyingLogins = isOn ? await isAllowedToNotify() : false
        // 上次可能只查了選單列用到的。
        sweptAt = .distantPast
        UserDefaults.standard.set(isNotifyingLogins, forKey: "isNotifyingLogins")
        await sweepLogins()
    }

    /// 背景平常只查 Claude 和 Codex；開了登入通知，或選單列有顯示其他家，才每小時看一次。
    private func sweepLogins() async {
        let extra = cadence.isAway ? [] : menuText.extraProviders.union(menuIcon.extraProviders(besides: menuText))
        guard isNotifyingLogins || !extra.isEmpty, Date().timeIntervalSince(sweptAt) > 3600 else { return }
        sweptAt = Date()
        let scope: AccountStore.Scope = isNotifyingLogins ? .all : .only(extra)
        await updateAccounts { await $0.refresh(scope) }
    }

    private func notifyLogins(at now: Date) {
        guard isNotifyingLogins else { return }
        let before = loginAlerts, due = loginAlerts.check(accounts, at: now)
        for issue in LoginIssue.allCases {
            let names = names(of: due.filter { $0.issue == issue }.map(\.account))
            if !names.isEmpty { send(issue.label, names.joined(separator: ", ")) }
        }
        if loginAlerts != before { UserDefaults.standard.set(try? JSONEncoder().encode(loginAlerts), forKey: "loginAlerts") }
    }

    private func isAllowedToNotify() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
    private func send(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, body)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func setWatchingSpikes(_ isOn: Bool) async {
        isWatchingSpikes = isOn ? await isAllowedToNotify() : false
        UserDefaults.standard.set(isWatchingSpikes, forKey: "isWatchingSpikes")
        await checkSpikes()
    }

    /// 每個工作階段只提醒一次。
    private func checkSpikes() async {
        guard isWatchingSpikes, let spikes = try? await store.spikes() else { return }
        for spike in spikes where !warnedSessions.contains(spike.tool + "/" + spike.session) {
            warnedSessions.append(spike.tool + "/" + spike.session)
            let project = isPrivate ? nil : spike.project.map { ($0 as NSString).lastPathComponent }
            send([project, toolName(spike.tool)].compactMap(\.self).joined(separator: " · "),
                 loc("Session %1$@ used %2$@ this hour; usually about %3$@", "\(spike.session.suffix(8))", spike.cost.money, spike.typical.money))
        }
        warnedSessions = warnedSessions.suffix(500)
        UserDefaults.standard.set(warnedSessions, forKey: "warnedSessions")
    }

    func setNotifying(_ isOn: Bool) async {
        isNotifying = isOn ? await isAllowedToNotify() : false
        UserDefaults.standard.set(isNotifying, forKey: "isNotifying")
        updateQuotas()
    }

    private func notify(at now: Date) {
        guard isNotifying else { return }
        let before = alerts
        for alert in alerts.check(accounts, at: now) {
            let name = "\(alert.account.provider.name) \(alert.meter.label)"
            switch alert.kind {
            case .reached:
                let used = "\(Int(alert.meter.usedPercent.rounded()))%"
                send(title(of: alert.account), alert.meter.resetsAt.map { loc("%1$@ at %2$@, resets in %3$@", name, used, $0.countdown) } ?? loc("%1$@ at %2$@", name, used))
            case .reset: send(title(of: alert.account), loc("%@ has reset", name))
            }
        }
        if alerts != before { UserDefaults.standard.set(try? JSONEncoder().encode(alerts), forKey: "quotaAlerts") }
    }

    var today: [UsageRow] {
        let day = Day.key(Date())
        return snapshot.rows.filter { $0.day == day }
    }

    /// 只在資料或設定改變時算，文字沒變就不更新選單列。
    private func updateTitle(at now: Date = .now) {
        lazy var claude = panelQuotas(at: now).first { $0.tool == "claude" && !$0.isStale(at: now) }
        lazy var total = today.total()
        lazy var tightest = accounts.tightest(at: now)
        lazy var names = accounts.menuNames(custom: accountNames, isPrivate: isPrivate)
        let title = menuText.text { item in
            switch item.kind {
            case .current:
                if let meter = claude?.windows.first(where: { $0.name == "5h" }) { return MenuPart(meter) }
                return MenuPart((snapshot.currentBlock(at: now, account: activeClaude?.id)?.costUSD ?? total.cost).money)
            case .cost: return MenuPart(total.cost.money)
            case .tokens: return MenuPart("\(total.total.compact) tokens")
            case .tightest: return tightest.map { MenuPart($0.meter, name: names[$0.account.id]) }
            case .quota:
                guard let id = item.account, let name = item.meter else { return nil }
                if id == OverviewCard.activeAccount { return claude?.windows.first { $0.name == name }.map { MenuPart($0) } }
                guard let account = accounts.first(where: { $0.id == id }) else { return nil }
                return account.reading(name, at: now).map { MenuPart($0, name: names[id]) } ?? MenuPart(missing: name, name: names[id])
            }
        }
        if title != menuTitle { menuTitle = title }
        let percent = menuIcon.kind == .quota && menuIcon.isShown(besides: title) ? tightest.map { Int($0.meter.usedPercent.rounded()) } : nil
        if percent != menuPercent { menuPercent = percent }
    }

    func refreshAccounts(_ scope: AccountStore.Scope, manual: Bool = false) async {
        // 被遮住的頁面和收起來的面板不必查。
        if !manual, !presence.isVisible { return waiting.contains(scope) ? () : waiting.append(scope) }
        await updateAccounts { await $0.refresh(scope, manual: manual) }
    }
    func authorizeAccount(_ id: String) async {
        guard authorizing.insert(id).inserted else { return }
        await updateAccounts { await $0.authorize(id) }
        authorizing.remove(id)
    }

    private func updateAccounts(_ work: (AccountStore) async -> [Account]) async {
        loadingAccounts += 1
        let new = await work(accountStore)
        await resumed()
        rawAccounts = new
        loadingAccounts -= 1
        updateQuotas()
    }

    private func resumed() async {
        while isPaused { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// `tools` 是要重讀的工具；nil 是全部。
    func refresh(full: Bool = false, tools: Set<String>? = nil) async {
        guard !isLoading else { return }
        isLoading = true
        // 讀取期間又有變動的，留到下一次。
        let reading = tools ?? Set(adapters.map(\.id))
        changed.subtract(reading)
        defer {
            (isLoading, progress, updatedAt) = (false, nil, Date())
            schedule.scannedAt = Date()
            updateQuotas()
            plan()
        }
        do {
            let new = try await store.refresh(full: full, tools: tools) { value, partial in
                Task { @MainActor in
                    guard self.isLoading, !self.isPaused else { return }
                    (self.progress, self.snapshot) = (value, partial)
                    self.revision += 1
                }
            }
            await resumed()
            // 用量沒變就不必讓整頁重算。
            if !new.hasSameUsage(as: snapshot) {
                snapshot = new
                revision += 1
            }
            if error != nil { error = nil }
            Task {
                await checkSpikes()
                // 第一次要讀全部歷史，先在背景備妥，看到熱力圖時就不必等。之後看到時才補上次以後的。
                if await !store.hasHours { await loadHours() }
            }
        } catch {
            changed.formUnion(reading)
            self.error = error.localizedDescription
        }
    }
}
