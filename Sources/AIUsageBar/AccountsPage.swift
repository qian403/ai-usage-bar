import Charts
import SwiftUI
import UsageCore

struct AccountsPage: View {
    @Environment(UsageModel.self) private var model

    var body: some View {
        TimelineView(.minutes(while: model.isVisible)) { context in
            ScrollView {
                LazyVStack(spacing: 12) {
                    let accounts = model.accounts
                    ServiceStatusSection(now: context.date)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.quinary, in: .rect(cornerRadius: 10))
                    ForEach(accounts.filter { !$0.isUnused }) { AccountCard(account: $0, title: model.title(of: $0), now: context.date) }
                    ForEach(model.customProviders) { BalanceCard(provider: $0, now: context.date) }
                    let unused = accounts.filter(\.isUnused)
                    if !unused.isEmpty {
                        DisclosureGroup(loc("Unused (%@)", "\(unused.count)")) {
                            ForEach(unused) { AccountCard(account: $0, title: model.title(of: $0), now: context.date) }.padding(.top, 8)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
        }
        .overlay { if model.accounts.isEmpty, model.customProviders.isEmpty { if model.isLoadingAccounts { ProgressView() } else { Text(loc("No signed-in accounts found")).foregroundStyle(.secondary) } } }
        .toolbar {
            ToolbarItem {
                Button(loc("Refresh"), systemImage: "arrow.clockwise") {
                    Task { await model.refreshAccounts(.all, manual: true) }
                    Task { await model.refreshBalances(manual: true) }
                }
                    .disabled(model.isLoadingAccounts).help(loc("Refresh"))
            }
        }
        // 只在分頁開著時更新，離開就停。改了自訂服務商就重來。
        .task(id: model.customProviders) {
            while !Task.isCancelled {
                async let balances: Void = model.refreshBalances()
                await model.refreshAccounts(.all)
                await balances
                try? await Task.sleep(for: .seconds(600), tolerance: .seconds(30))
            }
        }
    }
}

private struct AccountCard: View {
    @Environment(UsageModel.self) private var model
    let account: Account
    let title: String
    let now: Date
    @State private var isRenaming = false
    @State private var name = ""
    @State private var isEditingFee = false
    @State private var fee = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.headline).truncationMode(.middle).help(title).textSelection(.enabled)
                        if let plan = account.plan {
                            Text(loc(plan)).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: .capsule).fixedSize()
                        }
                    }
                    if !details.isEmpty { Text(details).font(.callout).foregroundStyle(.secondary).truncationMode(.middle).help(details) }
                }
                Spacer(minLength: 12)
                status.font(.callout).foregroundStyle(.secondary).layoutPriority(1)
            }
            .lineLimit(1)
            if !account.meters.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    ForEach(account.meters) { meter in
                        GridRow {
                            Text(meter.label).lineLimit(1).frame(width: 130, alignment: .leading).help(meter.label)
                            PaceBar(meter: meter, tint: Palette.slots[0], now: now)
                            Text("\(Int(meter.usedPercent.rounded()))%").frame(width: 48, alignment: .trailing)
                            Group {
                                if let runsOut = Forecast(meter, at: now)?.runsOutAt {
                                    Label(shortDuration(runsOut.timeIntervalSince(now)), systemImage: "hourglass").foregroundStyle(.orange)
                                        .help(loc("At this rate it runs out before the reset in %@", meter.resetsAt?.countdown ?? ""))
                                } else if let reset = meter.resetsAt {
                                    Label(shortDuration(reset.timeIntervalSince(now)), systemImage: "arrow.counterclockwise").help(loc("Reset"))
                                } else { Text("") }
                            }
                            .font(.callout).foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
                        }
                    }
                }
                .monospacedDigit()
                .opacity(now.timeIntervalSince(account.updatedAt ?? .distantPast) > 86_400 ? 0.5 : 1)
            }
            if let curve = model.history.curve(account: account.id, meter: "每週", since: now - 30 * 86_400) {
                Chart(curve, id: \.time) {
                    LineMark(x: .value(loc("Time"), $0.time), y: .value(loc("Weekly"), $0.used)).interpolationMethod(.stepEnd)
                }
                .foregroundStyle(Palette.slots[0])
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in AxisGridLine(); AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") } } }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { dateLabel($0, .day) } }
                .frame(height: 70)
                .accessibilityLabel(loc("Weekly quota history"))
            }
            if let worth = model.worth(of: account, at: now) { WorthLine(worth: worth) }
            if let credits = account.credits { Text(loc("Credits %@", credits)).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .contextMenu {
            Button(loc("Rename…"), systemImage: "pencil") {
                name = model.accountNames[account.id] ?? ""
                isRenaming = true
            }
            if model.snapshot.monthCost(of: account, at: now) != nil {
                Button(loc("Monthly fee…"), systemImage: "creditcard") {
                    fee = model.fee(of: account).map { $0.formatted(.number.grouping(.never)) } ?? ""
                    isEditingFee = true
                }
            }
        }
        .alert(loc("Monthly fee (US$)"), isPresented: $isEditingFee) {
            TextField(PlanPrice.monthly(account).map { $0.formatted(.number.grouping(.never)) } ?? "0", text: $fee)
            Button(loc("Done")) { model.setFee(Double(fee.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }, of: account) }
            Button(loc("Cancel"), role: .cancel) {}
        }
        .alert(loc("Rename"), isPresented: $isRenaming) {
            TextField(account.identity ?? account.provider.name, text: $name)
            Button(loc("Done")) { model.rename(account, to: name) }
            Button(loc("Cancel"), role: .cancel) {}
        }
    }

    /// 次要資訊：哪一家、組織、登入在哪些工具。
    private var details: String {
        ([title == account.provider.name ? nil : account.provider.name, model.accountNames[account.id] == nil || model.isPrivate ? nil : account.identity,
          model.isPrivate || title.contains(account.organization ?? "\u{0}") ? nil : account.organization]
            .compactMap(\.self) + [account.origins.filter { $0 != account.provider.name }.joined(separator: ", "), oldLogin])
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var oldLogin: String {
        guard account.meters.isEmpty, let date = account.loginUpdatedAt, now.timeIntervalSince(date) > 30 * 86_400 else { return "" }
        return loc("Last sign-in %@", date.text(.date))
    }

    private func sourceText(_ date: Date) -> String { "\(account.source.label) · " + loc("%@ ago", shortDuration(now.timeIntervalSince(date))) }

    /// 只看這個帳號自己的狀態；其他帳號查詢較慢時不能擋住這個按鈕。
    @ViewBuilder private var authorization: some View {
        if model.authorizing.contains(account.id) { ProgressView().controlSize(.small) }
        else {
            if let notice = account.notice { Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Button(loc("Allow access")) { Task { await model.authorizeAccount(account.id) } }
        }
    }

    @ViewBuilder private var status: some View {
        switch account.state {
        case .ready: HStack(spacing: 10) {
            if let date = account.updatedAt { Text(sourceText(date)) }
            if account.notice != nil { authorization }
        }
        case .needsAuthorization: HStack(spacing: 10) {
            if let date = account.updatedAt { Text(sourceText(date)) }
            authorization
        }
        case .needsLogin: HStack(spacing: 10) {
            if !account.meters.isEmpty, let date = account.updatedAt { Text(sourceText(date)) }
            Label(loc("Sign-in required"), systemImage: "person.crop.circle.badge.exclamationmark")
        }
        case .outdated: Label(loc("Data expired"), systemImage: "clock.badge.exclamationmark")
        case .failed(let message): Label(loc(message), systemImage: "exclamationmark.triangle")
        }
    }
}

/// 本月的 API 等值費用對月費。「≈」表示估算。
struct WorthLine: View {
    let worth: Worth
    var body: some View {
        HStack(spacing: 6) {
            Text(loc("Month ≈ %@", worth.cost.money))
            if let fee = worth.fee { Text("/ \(fee.axisMoney)").foregroundStyle(.secondary) }
            if let multiple = worth.multiple, !worth.isIdle { Text("\(multiple.formatted(.number.precision(.fractionLength(multiple < 10 ? 1 : 0))))×").fontWeight(.semibold) }
            if worth.isIdle { Label(loc("Idle"), systemImage: "moon.zzz").foregroundStyle(.secondary) }
        }
        .monospacedDigit().help(loc("Estimated from public API prices"))
    }
}
