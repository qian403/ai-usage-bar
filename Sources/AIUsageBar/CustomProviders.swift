import SwiftUI
import UsageCore

/// 設定頁的「自訂服務商」，可以放進任何 `Form`。
struct CustomProviderSection: View {
    @Environment(UsageModel.self) private var model
    @State private var editing: CustomProvider?

    var body: some View {
        Section(loc("Custom providers")) {
            ForEach(model.customProviders) { provider in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name)
                        if !model.isPrivate, let host = provider.host { Text(host).font(.callout).foregroundStyle(.secondary).truncationMode(.middle) }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 12)
                    Button(loc("Edit"), systemImage: "pencil") { editing = provider }.labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("Edit"))
                }
            }
            Button(loc("Add provider…"), systemImage: "plus") { editing = CustomProvider() }.buttonStyle(.borderless)
                // 掛在按鈕上，因為 Section 會被拆成一列一列。設定頁的列樣式不帶進視窗。
                .sheet(item: $editing) { ProviderEditor(original: $0).labeledContentStyle(.automatic) }
        }
    }
}

private struct ProviderEditor: View {
    @Environment(UsageModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let original: CustomProvider
    @State private var draft: CustomProvider
    /// 只在這個視窗開著時存在，存好就進 Keychain。
    @State private var key = ""
    @State private var isBusy = false
    @State private var isDeleting = false
    @State private var outcome: Outcome?
    /// 目前結果所屬的設定，改了別的才清掉結果。
    @State private var tested: CustomProvider?

    private enum Outcome { case balances([Balance]), failed(String) }

    init(original: CustomProvider) {
        self.original = original
        _draft = State(initialValue: original)
    }

    private var isExisting: Bool { model.customProviders.contains { $0.id == original.id } }
    private var hasStoredKey: Bool { isExisting && draft.normalized().sharesKey(with: original) }
    private var isReady: Bool { draft.normalized().isComplete && (hasStoredKey || !trimmedKey.isEmpty) }
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(loc("Name"), text: $draft.name)
                    TextField(loc("Base URL"), text: $draft.baseURL, prompt: Text(verbatim: "https://api.example.com/v1"))
                    SecureField(loc("API key"), text: $key, prompt: Text(verbatim: hasStoredKey ? "••••••••" : ""))
                    Picker(loc("Balance format"), selection: $draft.format) {
                        Text(loc("Detect automatically")).tag(CustomProvider.Format?.none)
                        Divider()
                        ForEach(CustomProvider.Format.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    if draft.format == .relayAccount { TextField(loc("User ID"), text: $draft.userID, prompt: Text(loc("Optional"))) }
                }
                if draft.format == .custom {
                    Section {
                        TextField(loc("Endpoint path"), text: $draft.path, prompt: Text(verbatim: "/v1/balance"))
                        TextField(loc("Balance field"), text: $draft.balanceField, prompt: Text(verbatim: "data.balance"))
                        TextField(loc("Total field"), text: $draft.totalField, prompt: Text(loc("Optional")))
                        TextField(loc("Currency field"), text: $draft.currencyField, prompt: Text(loc("Optional")))
                    }
                }
                if let outcome {
                    Section {
                        switch outcome {
                        case .balances(let balances): BalanceGrid(balances: balances)
                        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .autocorrectionDisabled()
            HStack {
                if isExisting { Button(loc("Delete"), role: .destructive) { isDeleting = true } }
                Button(loc("Test")) { run { _ = await test() } }.disabled(!isReady)
                if isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button(loc("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(loc("Save")) { run(save) }.keyboardShortcut(.defaultAction).disabled(!isReady)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .disabled(isBusy)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: draft) { if draft != tested { outcome = nil } }
        .onChange(of: key) { outcome = nil }
        .alert(loc("Delete %@?", original.name), isPresented: $isDeleting) {
            Button(loc("Delete"), role: .destructive) {
                run { if let failure = await model.delete(original) { outcome = .failed(failure.message) } else { dismiss() } }
            }
            Button(loc("Cancel"), role: .cancel) {}
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await work()
            isBusy = false
        }
    }

    /// 回傳可以儲存的設定，格式已經確定。
    private func test() async -> CustomProvider? {
        var provider = draft.normalized()
        guard !provider.contains(key: trimmedKey) else { outcome = .failed(loc("The API key is in another field")); return nil }
        switch await model.test(provider, key: trimmedKey) {
        case .success(let found):
            provider.format = found.format
            (draft, tested) = (provider, provider)
            outcome = .balances(found.balances)
            return provider
        case .failure(let failure):
            outcome = .failed(failure.message)
            return nil
        }
    }

    /// 格式已選好就直接存，離線也可以；沒選才要先連線找出來。
    private func save() async {
        var provider = draft.normalized()
        if provider.format == nil {
            guard let found = await test() else { return }
            provider = found
        }
        guard !provider.contains(key: trimmedKey) else { outcome = .failed(loc("The API key is in another field")); return }
        if let failure = await model.save(provider, key: trimmedKey) { outcome = .failed(failure.message); return }
        key = ""
        dismiss()
    }
}

/// 帳號額度頁的一列。
struct BalanceCard: View {
    @Environment(UsageModel.self) private var model
    let provider: CustomProvider
    let now: Date

    var body: some View {
        let reading = model.balances[provider.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(provider.name).font(.headline).truncationMode(.middle).help(provider.name)
                        if reading?.balances.contains(where: \.isKeyLimit) == true {
                            Text(loc("This key only")).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: .capsule).fixedSize()
                        }
                    }
                    if !model.isPrivate, let host = provider.host { Text(host).font(.callout).foregroundStyle(.secondary).truncationMode(.middle) }
                }
                Spacer(minLength: 12)
                HStack(spacing: 10) {
                    if let date = reading?.updatedAt { Text(loc("%@ ago", shortDuration(now.timeIntervalSince(date)))) }
                    if reading?.failure == .needsAuthorization { Button(loc("Allow access")) { Task { await model.authorize(provider) } } }
                    else if let failure = reading?.failure { Label(failure.message, systemImage: "exclamationmark.triangle") }
                }
                .font(.callout).foregroundStyle(.secondary).layoutPriority(1)
            }
            .lineLimit(1)
            if let reading, !reading.balances.isEmpty {
                BalanceGrid(balances: reading.balances)
                    .opacity(now.timeIntervalSince(reading.updatedAt ?? .distantPast) > 86_400 ? 0.5 : 1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: 10))
    }
}

/// 每種幣別一行，只有來源給的欄位才出現。
private struct BalanceGrid: View {
    let balances: [Balance]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 6) {
            ForEach(balances, id: \.self) { balance in
                GridRow {
                    column(loc("Balance"), balance.remaining, balance.currency)
                    column(loc("Used"), balance.used, balance.currency)
                    column(loc("Total"), balance.total, balance.currency)
                }
            }
        }
        .monospacedDigit()
    }
    @ViewBuilder private func column(_ title: String, _ value: Double?, _ currency: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value.amount(in: currency)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private extension Double {
    /// 美元和 app 其他地方寫法相同；其他幣別要看得出是哪一種。
    func amount(in currency: String?) -> String {
        guard let currency else { return formatted(.number.precision(.fractionLength(0...2)).locale(Localization.locale)) }
        if currency == "USD" { return money }
        if Locale.commonISOCurrencyCodes.contains(currency) { return formatted(.currency(code: currency).locale(Localization.locale)) }
        return formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(Locale(identifier: "en_US"))) + " " + currency
    }
}
