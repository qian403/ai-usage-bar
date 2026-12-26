import Foundation
import Testing
@testable import UsageCore

private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let name = "test.menubar.\(UUID())", defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func account(_ provider: Provider, _ identity: String?, _ meters: [(String, Double)] = [], organization: String = "", age: TimeInterval = 60) -> Account {
    var account = Account(id: Account.key(provider, identity: identity, organizationID: organization, fallback: "x"), provider: provider, identity: identity,
                          organization: organization, organizationID: organization, origins: [], updatedAt: now - age, state: .ready)
    account.meters = meters.map { Meter($0.0, used: $0.1, resetsAt: now + 3600)! }
    return account
}

@Suite("選單列文字") struct MenuTextTests {
    /// 沒有設定過的人，更新後看到的不變。
    @Test func defaultIsTheCurrentAccount() {
        withDefaults { defaults in
            let text = MenuText.load(from: defaults)
            #expect(text.isShown && text.items == [MenuItem(.current)])
            #expect(text.text { _ in MenuPart(Meter("5h", used: 41.6, resetsAt: nil)!) } == "5h 42%")
            #expect(text.extraProviders.isEmpty)
        }
    }
    @Test func savesOrderAndChoices() {
        withDefaults { defaults in
            var text = MenuText()
            text.items = [MenuItem(.tokens), .quota("codex|a@b.c|", "每週"), MenuItem(.current)]
            text.isShown = false
            text.save(to: defaults)
            #expect(MenuText.load(from: defaults) == text)
            // 全部移除也是一種選擇，不能變回預設。
            text.items = []
            text.save(to: defaults)
            #expect(MenuText.load(from: defaults).items.isEmpty)
        }
    }
    @Test func skipsWhatItCannotRead() {
        withDefaults { defaults in
            defaults.set(Data(#"{"items":[{"kind":"cost"},{"kind":"future"},{"kind":"quota","account":"x"},{"kind":"cost"},{"kind":"tokens"}]}"#.utf8), forKey: "menuText")
            #expect(MenuText.load(from: defaults).items.map(\.kind) == [.cost, .tokens] && MenuText.load(from: defaults).isShown)
            defaults.set(Data("x".utf8), forKey: "menuText")
            #expect(MenuText.load(from: defaults) == MenuText())
        }
    }
    @Test func iconOnlyComputesNothing() {
        var text = MenuText(), asked = 0
        text.isShown = false
        #expect(text.text { _ in asked += 1; return MenuPart("1") } == "" && asked == 0)
        #expect(!text.readsUsage(hasCurrentQuota: false))
        (text.isShown, text.items) = (true, [])
        #expect(text.text { _ in MenuPart("1") } == "")
    }
    @Test func onlyAsksForChosenItemsInOrder() {
        var text = MenuText(), asked: [MenuItem.Kind] = []
        text.items = [MenuItem(.tokens), MenuItem(.tightest), MenuItem(.cost)]
        #expect(text.text { asked.append($0.kind); return $0.kind == .tightest ? nil : MenuPart($0.kind.rawValue) } == "tokens · cost")
        #expect(asked == [.tokens, .tightest, .cost])
    }
    @Test func joinsPartsOfTheSameAccount() {
        #expect(MenuText.join([MenuPart("5h 42%", name: "you@"), MenuPart("wk 51%", name: "you@"), MenuPart("5h 3%", name: "Codex"), MenuPart("$1.20")], limit: 60)
                == "you@ 5h 42% wk 51% · Codex 5h 3% · $1.20")
        // 沒有名稱的不能接在別人後面。
        #expect(MenuText.join([MenuPart("5h 42%"), MenuPart("wk 51%")], limit: 60) == "5h 42% · wk 51%")
    }
    @Test func dropsWholeItemsWhenTooLong() {
        let parts = (1...9).map { MenuPart("$\($0)00.00") }
        #expect(MenuText.join(parts, limit: 20) == "$100.00 · $200.00 …")
        #expect(MenuText.join(Array(parts.prefix(2)), limit: 17) == "$100.00 · $200.00")
        for limit in 8...80 { #expect(MenuText.width(MenuText.join(parts, limit: limit)) <= max(limit, 9)) }
        #expect(MenuText.join([MenuPart("$123456.00")], limit: 4) == "$123456.00")
    }
    @Test func shortensLongNamesInTheMiddle() {
        #expect(MenuText.shorten("you@") == "you@")
        #expect(MenuText.shorten("development-team-work") == "develop…m-work")
        #expect(MenuText.shorten("研究發展部門第二組主帳號").hasPrefix("研究發…") && MenuText.width(MenuText.shorten("研究發展部門第二組主帳號")) <= 14)
    }
    @Test func readsLocalUsageOnlyWhenShown() {
        var text = MenuText()
        #expect(!text.readsUsage(hasCurrentQuota: true) && text.readsUsage(hasCurrentQuota: false))
        text.items = [MenuItem(.tightest)]
        #expect(!text.readsUsage(hasCurrentQuota: false))
        text.items = [MenuItem(.cost)]
        #expect(text.readsUsage(hasCurrentQuota: true))
    }
    /// 背景本來就會查 Claude 和 Codex，其他家有選到才查。
    @Test func checksOtherProvidersOnlyWhenChosen() {
        var text = MenuText()
        text.items = [.quota("claude|a@b.c|", "5h"), .quota(OverviewCard.activeAccount, "每週"), .quota("cursor|a@b.c|", "每月"), .quota("antigravity", "Gemini 5h")]
        #expect(text.extraProviders == [.cursor, .antigravity])
        #expect(AccountStore.Scope.only(text.extraProviders).includes(.cursor) && !AccountStore.Scope.only(text.extraProviders).includes(.claude))
        text.items = [MenuItem(.tightest)]
        #expect(text.extraProviders == Set(Provider.allCases).subtracting([.claude, .codex]))
        text.isShown = false
        #expect(text.extraProviders.isEmpty)
    }
    @Test func findsTheTightestQuota() {
        var unused = account(.claude, "old@b.c", [("5h", 99)])
        unused.isUnused = true
        let accounts = [account(.claude, "a@b.c", [("5h", 40), ("每週", 70)]), account(.codex, "a@b.c", [("每週", 70), ("額外用量", 95)]),
                        account(.cursor, "a@b.c", [("每月", 98)], age: 90_000), unused]
        let found = accounts.tightest(at: now)
        #expect(found?.account.provider == .claude && found?.meter.name == "每週")
        #expect([Account]().tightest(at: now) == nil)
        #expect(accounts.tightest(at: now + 7200) == nil) // 已過重置時間
    }
    @Test func readingsExpire() {
        let one = account(.claude, "a@b.c", [("5h", 40)])
        #expect(one.reading("5h", at: now)?.usedPercent == 40 && one.reading("每週", at: now) == nil && one.reading("5h", at: now + 3601) == nil)
    }
    @Test func namesTellAccountsApart() {
        let a = account(.claude, "me@a.com"), b = account(.claude, "you@b.com", organization: "Team"), c = account(.claude, "you@b.com", organization: "Lab")
        let d = account(.codex, "me@a.com"), e = account(.codex, "work@a.com")
        #expect([a, d].menuNames() == [a.id: "Claude", d.id: "Codex"])
        let names = [a, b, c, d, e].menuNames(custom: [e.id: "Office"])
        #expect(names == [a.id: "Claude me@", b.id: "Team", c.id: "Lab", d.id: "Codex me@", e.id: "Office"])
        #expect([a, b, d, e].menuNames(isPrivate: true) == [a.id: "Claude 1", b.id: "Claude 2", d.id: "Codex 1", e.id: "Codex 2"])
    }
}

@Suite("面板版面") struct PanelLayoutTests {
    private typealias Kind = PanelItem.Kind

    @Test func defaultMatchesThePanelBefore() {
        withDefaults { defaults in
            let layout = PanelLayout.load(from: defaults)
            #expect(layout.items.map(\.kind) == [.active, .quotas, .usage, .services, .update, .logins] && layout.items.allSatisfy(\.isShown))
            #expect(layout.items.filter(\.isDetailed).map(\.kind) == [.active, .quotas, .usage])
            // 三種提示排在一起，中間沒有分隔線。
            #expect(layout.groups { _ in true }.map { $0.map(\.kind) } == [[.active], [.quotas], [.usage], [.services, .update, .logins]])
            #expect(layout.groups { [.usage, .logins].contains($0.kind) }.map { $0.map(\.kind) } == [[.usage], [.logins]])
        }
    }
    @Test func savesOrderVisibilityAndDetail() {
        withDefaults { defaults in
            var layout = PanelLayout()
            layout.items.swapAt(0, 2)
            layout.items[0].isDetailed = false
            layout.items[1].isShown = false
            layout.save(to: defaults)
            let saved = PanelLayout.load(from: defaults)
            #expect(saved == layout && saved != PanelLayout() && !saved.isShown(.quotas))
            #expect(saved.groups { _ in true }.first?.first?.kind == .usage)
        }
    }
    @Test func hiddenSectionsAreNotComputed() {
        var layout = PanelLayout(), asked: [Kind] = []
        for index in [0, 1, 4] { layout.items[index].isShown = false }
        let groups = layout.groups { asked.append($0.kind); return true }
        #expect(asked == [.usage, .services, .logins] && groups.flatMap(\.self).map(\.kind) == asked)
        for index in layout.items.indices { layout.items[index].isShown = false }
        #expect(layout.groups { _ in Issue.record("隱藏的也算了"); return true }.isEmpty)
    }
    @Test func detailedServicesStandAlone() {
        var layout = PanelLayout()
        layout.items[3].isDetailed = true
        #expect(layout.groups { _ in true }.suffix(2).map { $0.map(\.kind) } == [[.services], [.update, .logins]])
    }
    /// 少了的區塊補回來，多的略過，重複的只留一個。
    @Test func migrates() {
        withDefaults { defaults in
            defaults.set(Data(#"{"items":[{"kind":"usage","isShown":false},{"kind":"future"},{"kind":"active","isDetailed":false},{"kind":"usage"},{"kind":"logins","isDetailed":true}]}"#.utf8), forKey: "panelLayout")
            let layout = PanelLayout.load(from: defaults)
            #expect(layout.items.map(\.kind) == [.usage, .services, .update, .active, .quotas, .logins])
            #expect(layout.items.map(\.isShown) == [false, true, true, true, true, true])
            #expect(layout.items.map(\.isDetailed) == [true, false, false, false, true, false])
            defaults.set(Data("x".utf8), forKey: "panelLayout")
            #expect(PanelLayout.load(from: defaults) == PanelLayout())
        }
    }
}
